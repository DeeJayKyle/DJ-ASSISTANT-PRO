import 'dart:io';

import 'package:dj_assistant/app/session.dart';
import 'package:dj_assistant/core/accounts.dart';
import 'package:dj_assistant/online/online.dart';
import 'package:dj_assistant/ui/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  test('the Library reopens with the search, filters and sort it had', () {
    final dir = Directory.systemTemp.createTempSync('dja_view');
    addTearDown(() => dir.deleteSync(recursive: true));
    ProviderContainer open(AccountsService accounts) => ProviderContainer(
      overrides: [
        accountsProvider.overrideWithValue(accounts),
        sessionFactoryProvider.overrideWithValue(
          (db) => AppSession(
            dbPath: db,
            online: NoOnline(),
            secrets: MemorySecrets(),
          ),
        ),
      ],
    );
    const filters = {
      'match': 'all',
      'rules': [
        {'kind': 'condition', 'field': 'bpm', 'op': 'gt', 'value': 120},
      ],
    };
    var accounts = AccountsService.open(p.join(dir.path, 'data'));
    var c = open(accounts);
    expect(c.read(libraryQueryProvider).text, '');
    c
        .read(libraryQueryProvider.notifier)
        .set(
          const LibraryQuery(
            text: 'house',
            filters: filters,
            sort: 'bpm',
            desc: true,
          ),
        );
    c.dispose();
    accounts.close();

    accounts = AccountsService.open(p.join(dir.path, 'data'));
    c = open(accounts);
    final q = c.read(libraryQueryProvider);
    expect(q.text, 'house');
    expect(q.sort, 'bpm');
    expect(q.desc, isTrue);
    expect(q.filters, filters);
    c.dispose();
    accounts.close();
  });
}
