import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

import 'theme.dart';

/// One tab of a [Hub]: an existing page, opened by its view id.
class HubTab {
  const HubTab(
    this.id,
    this.label,
    this.icon, {
    this.pageTitle,
    required this.hint,
    this.related = const [],
  });
  final String id, label;
  final IconData icon;

  /// The page's own fixed title, hidden under the tabs because the tab
  /// already says it. Any other title (a gig's name, a fix list) still shows.
  final String? pageTitle;

  /// What the page is for, shown when the mouse rests on its tab or link.
  final String hint;

  /// Pages worth jumping to from here (shown as links under the tabs).
  final List<String> related;

  bool repeats(String title) {
    final x = title.toLowerCase();
    return x == label.toLowerCase() || x == pageTitle?.toLowerCase();
  }
}

/// A sidebar entry that groups related pages as tabs, so the app has a few
/// clear places instead of a long list of pages. Each hub has its own colour,
/// used for its sidebar icon, its tabs and its tiles on Home.
class Hub {
  const Hub(
    this.id,
    this.label,
    this.icon,
    this.hint,
    this.dark,
    this.light,
    this.tabs,
  );
  final String id, label, hint;
  final IconData icon;
  final Color dark, light;
  final List<HubTab> tabs;

  bool owns(String viewId) => tabs.any((t) => t.id == viewId);

  /// The hub's colour for the current theme (readable on its surfaces).
  Color color(BuildContext context) =>
      Theme.of(context).brightness == Brightness.light ? light : dark;
}

/// Home: the bento overview. Not a hub; it links to every hub.
const homePage = HubTab(
  'home',
  'Home',
  Icons.dashboard_outlined,
  hint: 'Overview of your library with a link to everything. Ctrl+0',
);
const homeDark = Color(0xFF6A8FFF), homeLight = Color(0xFF2F5CE6);

Color homeColor(BuildContext context) =>
    Theme.of(context).brightness == Brightness.light ? homeLight : homeDark;

/// The app's three hubs in sidebar order (Ctrl+1…3 opens them).
const hubs = <Hub>[
  Hub(
    'hub:crates',
    'Serato Crates',
    Icons.album_outlined,
    'Your Serato crates: tree, editor, smart crates and templates.',
    Color(0xFFFBBF24),
    Color(0xFFB45309),
    [
      HubTab(
        'serato',
        'Crates',
        Icons.album_outlined,
        pageTitle: 'Serato crates',
        hint:
            'The crates saved in Serato: rename, move, sort, edit and delete '
            'them. Serato must be closed while you change them.',
        related: ['crates', 'backups'],
      ),
      HubTab(
        'templates',
        'Templates',
        Icons.account_tree_outlined,
        pageTitle: 'Crate templates',
        hint:
            'Auto-organise: nested crates by genre, decade, energy, BPM, key… '
            'sorted harmonically and written into Serato.',
      ),
      HubTab(
        'crates',
        'Smart crates',
        Icons.rule_folder_outlined,
        pageTitle: 'Virtual Crates',
        hint: 'Rule-based smart crates and hand-picked crates, saved into Serato.',
      ),
    ],
  ),
  Hub(
    'hub:metadata',
    'Metadata & Analysis',
    Icons.insights_outlined,
    'Your tracks, cloud analysis with Gemini, duplicates and discovery, synced to files and Serato.',
    Color(0xFFA78BFA),
    Color(0xFF6D28D9),
    [
      HubTab(
        'library',
        'Tracks',
        Icons.library_music_outlined,
        pageTitle: 'Music Library',
        hint: 'Search, filter, select and edit every track. Ctrl+F searches.',
        related: ['analyse', 'serato'],
      ),
      HubTab(
        'analyse',
        'Analyse',
        Icons.travel_explore_outlined,
        hint:
            'Looks up genre, year, artist and title on Google and YouTube, '
            'and lets Gemini hear energy, mood and cues.',
        related: ['suggestions', 'duplicates'],
      ),
      HubTab(
        'suggestions',
        'Changes',
        Icons.history,
        pageTitle: 'Suggestions',
        hint:
            'Every finding and change, with its sources. Accept, reject, or '
            'Undo to put the old value back in the file.',
        related: ['analyse', 'health'],
      ),
      HubTab(
        'duplicates',
        'Duplicates',
        Icons.content_copy_outlined,
        hint:
            'Songs saved twice: keep the best copy and trash the rest. Also '
            'tracks that sound the same, and tracks that fit a crate.',
        related: ['discovery', 'analyse'],
      ),
      HubTab(
        'discovery',
        'Discovery',
        Icons.explore_outlined,
        hint:
            'Which songs of a Spotify, YouTube or CSV tracklist you already '
            'have, and tracks like a seed.',
        related: ['duplicates'],
      ),
      HubTab(
        'health',
        'Health',
        Icons.favorite_outline,
        pageTitle: 'Library Health',
        hint: 'Tracks missing genre, year, BPM or key, unreadable or missing files.',
        related: ['analyse'],
      ),
      HubTab(
        'activity',
        'Sources',
        Icons.refresh,
        pageTitle: 'Scan Activity',
        hint: 'Add music folders and scan them. New songs are tagged automatically.',
        related: ['analyse', 'health'],
      ),
      HubTab(
        'import',
        'Import',
        Icons.download_outlined,
        pageTitle: 'Import music',
        hint: 'Copy new music into your library with clean names, then tag it.',
        related: ['clean'],
      ),
      HubTab(
        'clean',
        'Clean up',
        Icons.cleaning_services_outlined,
        pageTitle: 'Clean up source folder',
        hint: 'Trash the files in a downloads folder that your library already has.',
        related: ['import', 'history'],
      ),
      HubTab(
        'rename',
        'Rename',
        Icons.drive_file_rename_outline,
        pageTitle: 'Batch rename',
        hint: 'Give files clean “Artist - Title (Mix)” names. Serato follows.',
        related: ['history'],
      ),
      HubTab(
        'convert',
        'Convert',
        Icons.swap_horiz,
        pageTitle: 'Convert FLAC to MP3',
        hint: 'Turn FLAC files into 320 kbps MP3s with tags and covers.',
        related: ['history'],
      ),
      HubTab(
        'folders',
        'Genre folders',
        Icons.folder_copy_outlined,
        hint: 'Sort your library into one folder per genre. Serato follows.',
        related: ['history'],
      ),
    ],
  ),
  Hub(
    'hub:settings',
    'Backups & Settings',
    Icons.settings_outlined,
    'Serato backups, app settings, reset and updates.',
    Color(0xFF38BDF8),
    Color(0xFF0369A1),
    [
      HubTab(
        'settings',
        'Settings',
        Icons.settings_outlined,
        hint: 'Appearance, library, Serato folder, file changes, reset. Ctrl+,',
        related: ['backups'],
      ),
      HubTab(
        'backups',
        'Serato backups',
        Icons.archive_outlined,
        pageTitle: 'Serato backups',
        hint:
            "ZIPs of Serato's crates and library, taken before every change. "
            'Restore puts one back.',
        related: ['serato'],
      ),
      HubTab(
        'history',
        'History & trash',
        Icons.delete_sweep_outlined,
        hint: 'Undo what the file tools did, and empty the trash.',
        related: ['suggestions'],
      ),
    ],
  ),
];

/// The hub a page belongs to, if any. A crate or a source folder is shown as
/// part of Serato Crates or Metadata & Analysis in the sidebar, but without the hub's tabs.
Hub? hubOf(String viewId) => switch (viewId) {
  'crate' => hubs[0],
  'root' => hubs[1],
  _ => hubs.where((h) => h.owns(viewId)).firstOrNull,
};

/// The tab (or Home) with this view id.
HubTab? tabOf(String viewId) => viewId == homePage.id
    ? homePage
    : [for (final h in hubs) ...h.tabs]
          .where((t) => t.id == viewId)
          .firstOrNull;

/// The tab [step] places after [viewId] in its hub, wrapping round
/// (Ctrl+Tab / Ctrl+Shift+Tab, the mouse wheel over the tabs).
String? stepTab(String viewId, int step) {
  final h = hubOf(viewId);
  if (h == null || !h.owns(viewId)) return null;
  final i = h.tabs.indexWhere((t) => t.id == viewId);
  final n = h.tabs.length;
  return h.tabs[((i + step) % n + n) % n].id;
}

/// The shortcut that opens a hub (or Home), for hints.
String? shortcutOf(String viewId) {
  if (viewId == homePage.id) return 'Ctrl+0';
  final i = hubs.indexWhere((h) => h.tabs.first.id == viewId);
  return i < 0 ? null : 'Ctrl+${i + 1}';
}

/// Tells [PageFrame] that its page is a tab of [hub], so the header shows the
/// hub's name and tabs instead of a lone page title.
class HubScope extends InheritedWidget {
  const HubScope({
    super.key,
    required this.hub,
    required this.current,
    required this.onSelect,
    required super.child,
  });
  final Hub hub;
  final String current;
  final ValueChanged<String> onSelect;

  static HubScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<HubScope>();

  @override
  bool updateShouldNotify(HubScope old) =>
      old.hub != hub || old.current != current;
}

/// The hub's tabs: one pill per page in the hub's colour, the open one
/// filled. Hovering a tab explains it; the mouse wheel over the row steps
/// through the tabs.
class HubTabs extends StatelessWidget {
  const HubTabs({super.key, required this.scope});
  final HubScope scope;

  @override
  Widget build(BuildContext context) {
    final t = DjTokens.of(context);
    final text = Theme.of(context).textTheme;
    final c = scope.hub.color(context);
    return Listener(
      onPointerSignal: (e) {
        if (e is! PointerScrollEvent) return;
        final d = e.scrollDelta.dy + e.scrollDelta.dx;
        if (d == 0) return;
        final next = stepTab(scope.current, d > 0 ? 1 : -1);
        if (next != null) scope.onSelect(next);
      },
      child: Wrap(
        spacing: Space.x2,
        runSpacing: Space.x2,
        children: [
          for (final (i, tab) in scope.hub.tabs.indexed)
            Builder(
              builder: (context) {
                final on = tab.id == scope.current;
                final key = i == 0 ? '${shortcutOf(tab.id)} · ' : '';
                return Tooltip(
                  message:
                      '${tab.hint}\n${key}Ctrl+Tab: next tab · '
                      'mouse wheel over the tabs',
                  waitDuration: const Duration(milliseconds: 350),
                  child: Semantics(
                    button: true,
                    selected: on,
                    child: Material(
                      color: on ? t.tint(c, 0.20) : t.tint(c, 0.05),
                      shape: StadiumBorder(
                        side: BorderSide(color: on ? c : t.tint(c, 0.30)),
                      ),
                      child: InkWell(
                        customBorder: const StadiumBorder(),
                        onTap: on ? null : () => scope.onSelect(tab.id),
                        hoverColor: t.tint(c, 0.12),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: Space.x3,
                            vertical: Space.x1 + 2,
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(tab.icon, size: IconSizes.md, color: c),
                              const SizedBox(width: Space.x2),
                              Text(
                                tab.label,
                                style: text.labelLarge?.copyWith(
                                  color: on ? c : t.text,
                                  fontWeight: on
                                      ? FontWeight.w700
                                      : FontWeight.w500,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }
}

/// A hyperlink: coloured text that underlines on hover, shows a hand cursor
/// and explains where it goes. Enter or Space opens it from the keyboard.
class DjLink extends StatefulWidget {
  const DjLink({
    super.key,
    required this.label,
    required this.onTap,
    this.hint,
    this.color,
    this.icon,
    this.style,
  });
  final String label;
  final String? hint;
  final Color? color;
  final IconData? icon;
  final TextStyle? style;
  final VoidCallback onTap;

  @override
  State<DjLink> createState() => _DjLinkState();
}

class _DjLinkState extends State<DjLink> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = DjTokens.of(context);
    final c = widget.color ?? t.accent;
    final style = (widget.style ?? const TextStyle(fontSize: DjType.body))
        .copyWith(
          color: c,
          fontWeight: FontWeight.w600,
          decoration: _hover ? TextDecoration.underline : TextDecoration.none,
          decorationColor: c,
        );
    Widget link = InkWell(
      onTap: widget.onTap,
      onHover: (v) => setState(() => _hover = v),
      borderRadius: Radii.small,
      mouseCursor: SystemMouseCursors.click,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 2, vertical: 1),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (widget.icon != null) ...[
              Icon(widget.icon, size: IconSizes.sm, color: c),
              const SizedBox(width: Space.x1),
            ],
            Flexible(
              child: Text(
                widget.label,
                style: style,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            AnimatedOpacity(
              opacity: _hover ? 1 : 0,
              duration: const Duration(milliseconds: 120),
              child: Icon(Icons.arrow_outward, size: 13, color: c),
            ),
          ],
        ),
      ),
    );
    if (widget.hint != null) {
      link = Tooltip(
        message: widget.hint,
        waitDuration: const Duration(milliseconds: 350),
        child: link,
      );
    }
    return Semantics(link: true, label: widget.label, child: link);
  }
}
