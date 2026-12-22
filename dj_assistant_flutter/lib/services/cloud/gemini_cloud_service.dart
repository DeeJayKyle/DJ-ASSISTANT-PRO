import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

import '../../core/cloud_cache.dart';
import '../../core/embeddings.dart';
import '../../online/gemini_api.dart';
import '../../online/http_online.dart' show userAgent;

export '../../online/gemini_api.dart';

/// Vector size asked of gemini-embedding-2 (128–3072; 768 is one of the
/// recommended sizes and keeps a big library's vectors in memory).
const embeddingDimensions = 768;

/// File names per naming request.
const nameBatchSize = 40;

class GeminiException implements Exception {
  GeminiException(this.message, {this.retryable = false, this.status});
  final String message;
  final bool retryable;
  final int? status;
  @override
  String toString() => message;
}

/// A file name read by Gemini.
class FixedName {
  const FixedName(this.artist, this.title, this.mix);
  final String artist, title, mix;
}

/// An Action Card the Assistant proposes. Nothing runs until the DJ presses
/// its button, and only the read-only actions in [assistantActions] exist.
class ActionCard {
  const ActionCard(this.name, this.args);
  final String name;
  final Map<String, Object?> args;
}

class AssistantReply {
  const AssistantReply(this.text, this.actions, this.history);
  final String text;
  final List<ActionCard> actions;

  /// The conversation to send with the next message (model turns kept
  /// exactly as received, with their thought signatures).
  final List<Map<String, Object?>> history;
}

/// One line of an external tracklist and the local tracks it might be.
class MatchQuestion {
  const MatchQuestion(this.artist, this.title, this.candidates);
  final String artist, title;

  /// (track id, "Artist – Title (Version) · BPM · length") of local tracks.
  final List<(int, String)> candidates;
}

/// Everything the app asks Gemini. Fakeable for tests.
abstract interface class GeminiCloud {
  /// Method A: energy, mood, intro/outro and cues heard in a 25-second Ogg
  /// Opus snippet. (BPM and key come from Serato; genre from the race.)
  Future<CloudAnalysis> analyzeAudioSnippet(
    Uint8List opusBytes,
    String filenameHint, {
    int startSec,
  });

  /// Method B: artist, title and mix read out of messy file names (no
  /// extension). One answer per name, null where there is none.
  Future<List<FixedName?>> fixNames(List<String> names);

  /// Method C: one normalised vector for the audio and its metadata.
  Future<Float32List> generateTrackEmbedding(
    Uint8List audioBytes,
    String metadataText, {
    String mimeType,
  });

  /// Method D: the Assistant panel, with read-only Action Cards.
  Future<AssistantReply> assistantChatAndActions(
    List<Map<String, Object?>> history,
    String message, {
    String libraryContext,
  });

  /// Discovery: which local track (if any) each external line is.
  /// Returns, per question, the chosen track id (or null) and confidence.
  Future<List<(int?, int)>> verifyMatches(List<MatchQuestion> questions);
}

/// The Assistant's only tools. None changes a file or a setting: each is
/// shown as a card and runs only when the DJ presses it.
const assistantActions = {
  'create_smart_crate',
  'run_discovery_search',
  'queue_cloud_analysis',
};

final _assistantTools = [
  {
    'functionDeclarations': [
      {
        'name': 'create_smart_crate',
        'description':
            'Propose a rule-based smart crate in DJ Assistant (catalogue only; '
            'never changes music files). The DJ confirms before it is made.',
        'parametersJsonSchema': {
          'type': 'object',
          'properties': {
            'name': {'type': 'string'},
            'match': {
              'type': 'string',
              'enum': ['all', 'any'],
            },
            'rules': {
              'type': 'array',
              'items': {
                'type': 'object',
                'properties': {
                  'field': {
                    'type': 'string',
                    'enum': [
                      'genre',
                      'bpm',
                      'key',
                      'energy',
                      'year',
                      'artist',
                      'title',
                      'album',
                      'label',
                      'comment',
                    ],
                  },
                  'op': {
                    'type': 'string',
                    'enum': [
                      'is',
                      'contains',
                      'between',
                      'gte',
                      'lte',
                      'compatible',
                    ],
                  },
                  'value': {'type': 'string'},
                  'value2': {'type': 'string'},
                },
                'required': ['field', 'op', 'value'],
              },
            },
          },
          'required': ['name', 'rules'],
        },
      },
      {
        'name': 'run_discovery_search',
        'description':
            'Propose a Discovery search: tracks similar to a seed track or '
            'matching a description, from the DJ\'s library.',
        'parametersJsonSchema': {
          'type': 'object',
          'properties': {
            'seed_artist': {'type': 'string'},
            'seed_title': {'type': 'string'},
            'description': {'type': 'string'},
          },
        },
      },
      {
        'name': 'queue_cloud_analysis',
        'description':
            'Propose running the Cloud Analysis crew (Scout, Tag race, '
            'Gemini Brain, Clerk). Every change is listed under Changes.',
        'parametersJsonSchema': {
          'type': 'object',
          'properties': {
            'scope': {
              'type': 'string',
              'enum': ['new', 'all'],
            },
          },
          'required': ['scope'],
        },
      },
    ],
  },
];

const _analysisSchema = {
  'type': 'object',
  'properties': {
    'energy': {'type': 'integer', 'minimum': 1, 'maximum': 10},
    'mood_tags': {
      'type': 'array',
      'items': {'type': 'string'},
    },
    'intro_end_sec': {
      'type': 'number',
      'description': 'Estimated end of the intro in the full track (seconds).',
    },
    'outro_start_sec': {
      'type': 'number',
      'description': 'Estimated start of the outro in the full track.',
    },
    'suggested_cues': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'sec': {'type': 'number'},
          'label': {'type': 'string'},
        },
        'required': ['sec', 'label'],
      },
    },
  },
  'required': [
    'energy',
    'mood_tags',
    'intro_end_sec',
    'outro_start_sec',
    'suggested_cues',
  ],
};

const _namesSchema = {
  'type': 'object',
  'properties': {
    'names': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer'},
          'artist': {'type': 'string'},
          'title': {'type': 'string'},
          'mix': {'type': 'string'},
        },
        'required': ['index', 'artist', 'title', 'mix'],
      },
    },
  },
  'required': ['names'],
};

const _matchSchema = {
  'type': 'object',
  'properties': {
    'matches': {
      'type': 'array',
      'items': {
        'type': 'object',
        'properties': {
          'index': {'type': 'integer'},
          'track_id': {
            'type': 'integer',
            'description': 'The matching local track id, or 0 for none.',
          },
          'confidence': {'type': 'integer', 'minimum': 0, 'maximum': 100},
        },
        'required': ['index', 'track_id', 'confidence'],
      },
    },
  },
  'required': ['matches'],
};

const _analysisPrompt = '''
You are an expert DJ and audio engineer. Listen to this 25-second mono
snippet of a track and answer as structured JSON.
- energy: 1 (ambient) to 10 (peak-time).
- mood_tags: a few words such as "Dark", "Uplifting" or "Driving".
- intro_end_sec, outro_start_sec and suggested_cues are estimates for the
  FULL track (the snippet starts {start} s in); suggested_cues are 2 to 6
  DJ cue points with short labels such as "Drop", "Vocal in", "Breakdown".
The file name (a hint only, it may be wrong): {name}''';

/// Ported from CrateMate (MIT).
const _namesPrompt = '''
You are a music file name parser for a DJ library organiser. Extract artist,
title and mix from each raw file name.
Remove track numbers (01, A1, Track 03), web addresses, release hashes
(-e55b3645, -zzzz), BPM and key (128, 6A 144), years in brackets, underscores
and junk such as [FREE DOWNLOAD], (OUT NOW), [PREVIEW].
- artist: proper title case; DJ, MC, VIP, UK and US stay capitals. Join
  several artists with "&" ("x", "vs" become "&"); keep "feat.". Use an empty
  string when the name does not say who it is.
- title: proper title case, without the mix.
- mix: "Extended Mix", "Radio Edit", "Skrillex Remix"...; empty when the name
  has none.
Use only what is in the file name. Never add, guess or correct anything from
your own knowledge of music. Answer once per input, with its index.''';

const _assistantSystem = '''
You are the DJ Assistant inside a Windows app that manages a DJ's music
library alongside Serato. Be brief and practical. You can only PROPOSE
actions with the provided tools: creating smart crates, running Discovery
searches and queuing cloud analysis. You cannot edit, move, rename or
delete files, and cannot change settings; if asked, explain that the DJ
does that in the app (Library or Settings). Use the library summary given
to ground your answers.''';

/// Gemini over REST with the API key in the `x-goog-api-key` header (never
/// in the URL). JSON answers use `responseMimeType: application/json` with
/// a strict `responseJsonSchema`.
class GeminiCloudService implements GeminiCloud {
  GeminiCloudService(
    this.apiKey, {
    http.Client? client,
    this.model = geminiFlashModel,
    this.embeddingModel = geminiEmbeddingModel,
    this.retries = 3,
    this.baseDelay = const Duration(seconds: 2),
    this.timeout = const Duration(seconds: 120),
  }) : _web = client ?? _defaultClient();

  final String apiKey;
  final String model, embeddingModel;
  final int retries;
  final Duration baseDelay, timeout;
  final http.Client _web;

  /// Called on every busy answer (HTTP 429), before the retry, so the crew
  /// can send fewer requests at once (see AdaptiveLimiter).
  void Function()? onThrottle;

  static http.Client _defaultClient() {
    final c = HttpClient()
      ..userAgent = userAgent
      ..connectionTimeout = const Duration(seconds: 20);
    c.findProxy = HttpClient.findProxyFromEnvironment;
    return IOClient(c);
  }

  void close() => _web.close();

  Future<Map<String, Object?>> _post(
    String modelId,
    String method,
    Map<String, Object?> body,
  ) async {
    var wait = baseDelay;
    for (var attempt = 0; ; attempt++) {
      try {
        return await _postOnce(modelId, method, body);
      } on GeminiException catch (e) {
        if (e.status == 429) onThrottle?.call();
        if (!e.retryable || attempt >= retries) rethrow;
        await Future<void>.delayed(wait);
        wait *= 2;
      }
    }
  }

  Future<Map<String, Object?>> _postOnce(
    String modelId,
    String method,
    Map<String, Object?> body,
  ) async {
    if (apiKey.trim().isEmpty) {
      throw GeminiException('Add your Gemini API key on the Analyse page.');
    }
    final http.Response r;
    try {
      r = await _web
          .post(
            Uri.parse('$geminiApiBase/models/$modelId:$method'),
            headers: {
              'Content-Type': 'application/json',
              'x-goog-api-key': apiKey,
            },
            body: jsonEncode(body),
          )
          .timeout(timeout);
    } on TimeoutException {
      throw GeminiException('Gemini did not answer in time', retryable: true);
    } on Exception catch (e) {
      throw GeminiException('network error: $e', retryable: true);
    }
    Object? v;
    try {
      v = jsonDecode(utf8.decode(r.bodyBytes));
    } on FormatException {
      v = null;
    }
    if (r.statusCode >= 400) {
      final msg = v is Map && v['error'] is Map
          ? '${(v['error'] as Map)['message'] ?? ''}'
          : '';
      throw switch (r.statusCode) {
        400 when msg.contains('API key') => GeminiException(
          'Gemini rejected the API key. Check it on the Analyse page.',
          status: 400,
        ),
        401 || 403 => GeminiException(
          'Gemini refused the request: the API key is not allowed to use '
          '$modelId${msg.isEmpty ? '' : ' ($msg)'}',
          status: r.statusCode,
        ),
        429 => GeminiException(
          'Gemini rate limit or quota reached; waiting and trying again',
          retryable: true,
          status: 429,
        ),
        >= 500 => GeminiException(
          'Gemini is having trouble (HTTP ${r.statusCode})',
          retryable: true,
          status: r.statusCode,
        ),
        _ => GeminiException(
          'Gemini error (HTTP ${r.statusCode})${msg.isEmpty ? '' : ': $msg'}',
          status: r.statusCode,
        ),
      };
    }
    if (v is! Map) throw GeminiException('Gemini sent an unreadable answer');
    return v.cast<String, Object?>();
  }

  /// The answer's text (thought parts left out), or an error naming why
  /// there is none.
  static String answerText(Map<String, Object?> res) {
    final block = (res['promptFeedback'] as Map?)?['blockReason'];
    if (block != null) {
      throw GeminiException('Gemini declined this request ($block)');
    }
    final cands = res['candidates'];
    if (cands is! List || cands.isEmpty) {
      throw GeminiException('Gemini gave no answer', retryable: true);
    }
    final c = cands.first as Map;
    final parts = ((c['content'] as Map?)?['parts'] as List?) ?? const [];
    final text = [
      for (final p in parts)
        if (p is Map && p['thought'] != true && p['text'] is String) p['text'],
    ].join();
    if (text.isEmpty) {
      throw GeminiException(
        'Gemini gave no answer (${c['finishReason'] ?? 'empty'})',
        retryable: c['finishReason'] == 'MAX_TOKENS',
      );
    }
    return text;
  }

  static Map<String, Object?> _decodeJson(String text) {
    var t = text.trim();
    // tolerate a fenced block, though the schema asks for bare JSON
    if (t.startsWith('```')) {
      t = t.replaceFirst(RegExp(r'^```[a-z]*\s*'), '');
      t = t.replaceFirst(RegExp(r'```\s*$'), '');
    }
    try {
      final v = jsonDecode(t);
      if (v is Map) return v.cast<String, Object?>();
    } on FormatException {
      // fall through
    }
    throw GeminiException('Gemini answered in an unexpected format');
  }

  Future<Map<String, Object?>> _json(
    List<Map<String, Object?>> parts,
    Map<String, Object?> schema, {
    String? system,
  }) async {
    final res = await _post(model, 'generateContent', {
      'systemInstruction': ?(system == null
          ? null
          : {
              'parts': [
                {'text': system},
              ],
            }),
      'contents': [
        {'role': 'user', 'parts': parts},
      ],
      'generationConfig': {
        'responseMimeType': 'application/json',
        'responseJsonSchema': schema,
        'thinkingConfig': {'thinkingLevel': 'low'},
      },
    });
    return _decodeJson(answerText(res));
  }

  @override
  Future<CloudAnalysis> analyzeAudioSnippet(
    Uint8List opusBytes,
    String filenameHint, {
    int startSec = 30,
  }) async {
    final j = await _json([
      {
        'inlineData': {
          'mimeType': 'audio/ogg',
          'data': base64Encode(opusBytes),
        },
      },
      {
        'text': _analysisPrompt
            .replaceAll('{start}', '$startSec')
            .replaceAll('{name}', filenameHint),
      },
    ], _analysisSchema);
    return CloudAnalysis.fromModelJson(j, model);
  }

  @override
  Future<List<FixedName?>> fixNames(List<String> names) async {
    if (names.isEmpty) return const [];
    final j = await _json(
      [
        {
          'text': jsonEncode({
            'file_names': [
              for (final (i, n) in names.indexed) {'index': i, 'name': n},
            ],
          }),
        },
      ],
      _namesSchema,
      system: _namesPrompt,
    );
    final out = List<FixedName?>.filled(names.length, null);
    for (final v in (j['names'] as List? ?? const [])) {
      if (v is! Map) continue;
      final i = v['index'];
      if (i is! int || i < 0 || i >= names.length) continue;
      String s(String k) => v[k] is String ? (v[k] as String).trim() : '';
      if (s('title').isEmpty) continue;
      out[i] = FixedName(s('artist'), s('title'), s('mix'));
    }
    return out;
  }

  @override
  Future<Float32List> generateTrackEmbedding(
    Uint8List audioBytes,
    String metadataText, {
    String mimeType = 'audio/mpeg',
  }) async {
    final res = await _post(embeddingModel, 'embedContent', {
      'content': {
        'parts': [
          if (metadataText.trim().isNotEmpty) {'text': metadataText.trim()},
          {
            'inlineData': {
              'mimeType': mimeType,
              'data': base64Encode(audioBytes),
            },
          },
        ],
      },
      'outputDimensionality': embeddingDimensions,
    });
    final values = (res['embedding'] as Map?)?['values'];
    if (values is! List || values.isEmpty) {
      throw GeminiException('Gemini returned no embedding');
    }
    return normalized([for (final x in values) (x as num).toDouble()]);
  }

  @override
  Future<AssistantReply> assistantChatAndActions(
    List<Map<String, Object?>> history,
    String message, {
    String libraryContext = '',
  }) async {
    // A model turn that called tools must be answered before the next
    // message: tell it the cards were shown to the DJ.
    final pending = <Map<String, Object?>>[];
    if (history.isNotEmpty && history.last['role'] == 'model') {
      for (final p in (history.last['parts'] as List? ?? const [])) {
        if (p is Map && p['functionCall'] is Map) {
          final fc = p['functionCall'] as Map;
          pending.add({
            'functionResponse': {
              'name': fc['name'],
              'id': ?fc['id'],
              'response': {'result': 'shown to the DJ as an action card'},
            },
          });
        }
      }
    }
    final contents = [
      ...history,
      {
        'role': 'user',
        'parts': [
          ...pending,
          {'text': message},
        ],
      },
    ];
    final res = await _post(model, 'generateContent', {
      'systemInstruction': {
        'parts': [
          {
            'text':
                '$_assistantSystem\n\nLibrary summary:\n'
                '${libraryContext.isEmpty ? '(not available)' : libraryContext}',
          },
        ],
      },
      'contents': contents,
      'tools': _assistantTools,
      'toolConfig': {
        'functionCallingConfig': {'mode': 'AUTO'},
      },
      'generationConfig': {
        'thinkingConfig': {'thinkingLevel': 'low'},
      },
    });
    final cands = res['candidates'];
    if (cands is! List || cands.isEmpty) {
      throw GeminiException('Gemini gave no answer', retryable: true);
    }
    final content = ((cands.first as Map)['content'] as Map?)
        ?.cast<String, Object?>();
    final parts = (content?['parts'] as List?) ?? const [];
    final text = [
      for (final p in parts)
        if (p is Map && p['thought'] != true && p['text'] is String) p['text'],
    ].join().trim();
    final actions = <ActionCard>[
      for (final p in parts)
        if (p is Map && p['functionCall'] is Map)
          if ((p['functionCall'] as Map)['name'] case final String n
              when assistantActions.contains(n))
            ActionCard(
              n,
              ((p['functionCall'] as Map)['args'] as Map?)
                      ?.cast<String, Object?>() ??
                  const {},
            ),
    ];
    return AssistantReply(
      text.isEmpty && actions.isEmpty ? '(no answer)' : text,
      actions,
      [...contents, ?content],
    );
  }

  @override
  Future<List<(int?, int)>> verifyMatches(List<MatchQuestion> questions) async {
    if (questions.isEmpty) return const [];
    final j = await _json(
      [
        {
          'text': jsonEncode({
            'lines': [
              for (final (i, q) in questions.indexed)
                {
                  'index': i,
                  'artist': q.artist,
                  'title': q.title,
                  'local_candidates': [
                    for (final (id, d) in q.candidates)
                      {'track_id': id, 'track': d},
                  ],
                },
            ],
          }),
        },
      ],
      _matchSchema,
      system:
          'Match each line of a DJ tracklist to the same recording in the '
          'local candidates. Different versions (Radio Edit vs Extended Mix) '
          'count as a match only when the line does not name a version. '
          'Answer track_id 0 when none is the same song.',
    );
    final out = List<(int?, int)>.filled(questions.length, (null, 0));
    for (final m in (j['matches'] as List? ?? const [])) {
      if (m is! Map) continue;
      final i = m['index'];
      if (i is! int || i < 0 || i >= questions.length) continue;
      final id = m['track_id'];
      final ok =
          id is int && id > 0 && questions[i].candidates.any((c) => c.$1 == id);
      out[i] = (
        ok ? id : null,
        m['confidence'] is num ? (m['confidence'] as num).round() : 0,
      );
    }
    return out;
  }
}
