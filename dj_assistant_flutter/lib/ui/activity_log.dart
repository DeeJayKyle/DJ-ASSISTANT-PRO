import 'package:flutter/material.dart';

import 'format.dart';
import 'theme.dart';
import 'widgets.dart';

/// One line of the activity log.
class LogLine {
  LogLine(this.text, {this.error = false}) : at = DateTime.now();
  final DateTime at;
  final String text;
  final bool error;
}

/// What the app did since it started, newest last. Everything shown as a
/// message is kept here, so one that was missed can still be read.
final activityLog = ValueNotifier<List<LogLine>>(const []);

void logActivity(String text, {bool error = false}) {
  final all = [...activityLog.value, LogLine(text, error: error)];
  activityLog.value = all.length > 300 ? all.sublist(all.length - 300) : all;
}

Future<void> showActivityLog(BuildContext context) => showDialog<void>(
  context: context,
  builder: (c) => AlertDialog(
    title: const Text('Activity log'),
    content: SizedBox(
      width: 620,
      height: 420,
      child: ValueListenableBuilder(
        valueListenable: activityLog,
        builder: (context, lines, _) {
          final t = DjTokens.of(context);
          if (lines.isEmpty) {
            return const EmptyState(
              icon: Icons.receipt_long_outlined,
              title: 'Nothing yet',
              message: 'What the app does is listed here as it happens.',
            );
          }
          return SelectionArea(
            child: ListView.builder(
              itemCount: lines.length,
              itemBuilder: (_, i) {
                final l = lines[lines.length - 1 - i];
                return Padding(
                  padding: const EdgeInsets.symmetric(vertical: 3),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 130,
                        child: Text(
                          fmtDateTime(l.at.millisecondsSinceEpoch),
                          style: TextStyle(color: t.faint),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          l.text,
                          style: TextStyle(color: l.error ? t.danger : t.text),
                        ),
                      ),
                    ],
                  ),
                );
              },
            ),
          );
        },
      ),
    ),
    actions: [
      TextButton(
        onPressed: () => activityLog.value = const [],
        child: const Text('Clear'),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(c),
        child: const Text('Close'),
      ),
    ],
  ),
);
