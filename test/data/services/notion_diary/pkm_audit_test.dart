import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/pkm_audit.dart';

// Only the two read operations are implemented. Any workspace write or card
// lookup would raise a Fake error and fail these assertions.
class _Files extends Fake implements FileSystemService {
  _Files(this.documents);

  final Map<String, String?> documents;
  final reads = <String>[];
  final sizes = <String, int>{};
  bool listed = false;
  bool failListing = false;
  bool concurrent = false;
  bool _reading = false;

  @override
  Future<List<Map<String, dynamic>>> getRecentPkmFiles(String userId,
      {int limit = 10, bool forceRefresh = false, bool strict = false}) async {
    listed = true;
    if (failListing || !forceRefresh || !strict || userId != 'fake') {
      throw StateError('listing unavailable');
    }
    return [
      for (final path in documents.keys.take(limit))
        {'path': path, 'size': sizes[path] ?? documents[path]?.length ?? 0},
    ];
  }

  @override
  Future<String> readLibraryMarkdown(String userId, String relativePath) async {
    if (_reading) concurrent = true;
    _reading = true;
    reads.add(relativePath);
    await Future<void>.delayed(Duration.zero);
    _reading = false;
    return documents[relativePath] ?? (throw StateError('unreadable'));
  }
}

void main() {
  const legacy = '2024/03/09.md#ts_73829419232';
  const missing = '2024/03/09.md#ts_4';

  test('direct diary references are distinct from verified and other cards',
      () async {
    final page = 'a' * 32, second = 'b' * 32, hash = '0' * 64;
    String section(String id, String revision) =>
        '<!-- memex-pkm:v1 notion:$id $revision $hash -->\n'
        'Edited text\n\n[2026-01-02](https://www.notion.so/$id) · Notion\n'
        '<!-- /memex-pkm:v1 -->';
    final direct = section(page, hash);
    final other = section(second, hash);
    final repeated = section(page, '1' * 64);
    final mixed = '$direct\n$other\n$repeated\n'
        '<!-- fact_id: $legacy -->\n<!-- fact_id: $missing -->';
    final fs = _Files({
      'a.md': direct,
      'b.md': '$direct\n<!-- fact_id: $legacy -->',
      'c.md': mixed,
      'd.md': mixed.replaceAll('\n', '\r\n'),
    });
    final result = await PkmAudit.scanWith(fs, 'fake', {legacy, page});
    expect(result.failed, 0);
    expect(
        result.items.map((row) => (
              row.sourceCount,
              row.directCount,
              row.legacyCount,
              row.otherCount
            )),
        [
          (1, 1, 0, 0),
          (2, 1, 1, 0),
          (4, 2, 1, 1),
          (4, 2, 1, 1),
        ]);
    expect(result.items.last.duplicateOf, 'c.md');
  });

  test('links, incomplete headers and other versions do not imply a diary',
      () async {
    final id = 'b' * 32, hash = 'a' * 64;
    final fs = _Files({
      'manual.md': '''
[2026-01-02](https://www.notion.so/$id)
notion:$id
<!-- memex-pkm:v1 notion:$id -->
<!-- memex-pkm:v1 notion:$id $hash short -->
<!-- memex-pkm:v1 notion:bad $hash $hash -->
<!-- memex-pkm:v2 notion:$id $hash $hash -->
Quoted <!-- memex-pkm:v1 notion:$id $hash $hash -->
''',
    });
    final result = await PkmAudit.scanWith(fs, 'fake', {});
    expect(result.items.single.sourceCount, 0);
    expect(result.items.single.directCount, 0);
  });

  test('counts every distinct source even without a backing card', () async {
    final fs = _Files({
      'Projects/mixed.md': '''
<!-- fact_id: $legacy -->
[source](fact:$legacy)
<!--fact_id:$legacy-->
[original](../Facts/$legacy)
<id:$missing>
<!-- fact_id: detached -->
''',
      'Resources/old.md': '''
[source](fact:2024%2F03%2F09.md%23ts_73829419232)
Cards/2024/03/09_ts_73829419232.yaml
''',
      'Areas/notes.md': '[memex]fs://picture.jpg\n[URL](https://example.org/)',
    });
    final result = await PkmAudit.scanWith(fs, 'fake', {legacy});
    expect(result.failed, 0);
    expect(result.items.map((i) => (i.path, i.sourceCount, i.legacyCount)), [
      ('Areas/notes.md', 0, 0),
      ('Projects/mixed.md', 3, 1),
      ('Resources/old.md', 1, 1),
    ]);
    expect(fs.concurrent, isFalse);
  });

  test('also recognizes opaque, unindexed IDs without matching prefixes',
      () async {
    final fs = _Files({
      'notes.md': '<!--fact_id:old-1--><!-- FACT_ID: old-10 -->\n'
          '[source](fact:old-1) [source](fact://orphan)\n'
          'fact_id = "manual"\n<!-- fact_id: -->',
    });
    final result = await PkmAudit.scanWith(fs, 'fake', {'old-1'});
    expect(result.items.single.sourceCount, 4);
    expect(result.items.single.legacyCount, 1);
  });

  test('only line endings vary in nonblank duplicate groups', () async {
    final fs = _Files({
      'z.md': '# One\r\nTwo\r\n',
      'a.md': '# One\nTwo\n',
      'b.md': '# One\rTwo\r',
      'c.md': '# One\nTwo \n',
      'd.md': '# One\nTwo',
      'e.md': '',
      'f.md': '',
      'g.md': ' \n',
      'h.md': ' \n',
      'i.md': '# One\nTwo\n<!-- fact_id: $legacy -->',
    });
    final result = await PkmAudit.scanWith(fs, 'fake', {legacy});
    expect(result.items.length, fs.documents.length);
    expect(result.items.first.path, 'a.md');
    expect(result.items.first.duplicateOf, isNull);
    expect({
      for (final item in result.items)
        if (item.duplicateOf != null) item.path: item.duplicateOf,
    }, {
      'b.md': 'a.md',
      'z.md': 'a.md'
    });
  });

  test(
      'reads all visible pages in sequence, skipping failures and oversize files',
      () async {
    final fs = _Files({
      '.history/old.md': 'hidden',
      'ignore.txt': 'not Markdown',
      'bad.md': null,
      'oversize.md': '',
      for (var i = 0; i < 15; i++) 'Areas/sub/note-$i.MD': 'note $i',
      'z.md': '${'paragraph\n' * 2100}<!-- fact_id: $legacy -->',
    })
      ..sizes['oversize.md'] = 10 * 1024 * 1024 + 1;
    final result = await PkmAudit.scanWith(fs, 'fake', {legacy});
    expect(result.failed, 2);
    expect(result.items, hasLength(16));
    expect(result.items.last.legacyCount, 1);
    expect(fs.reads, hasLength(17));
    expect(fs.reads, isNot(contains('oversize.md')));
    expect(fs.concurrent, isFalse);
  });

  test('a failed listing is reported without attempting to read', () async {
    final fs = _Files({'a.md': ''})..failListing = true;
    final result = await PkmAudit.scanWith(fs, 'fake', {});
    expect(result.items, isEmpty);
    expect(result.failed, 1);
    expect(fs.reads, isEmpty);
  });

  test('cancellation stops before listing or between document reads', () async {
    final fs = _Files({'a.md': 'one', 'b.md': 'two', 'c.md': 'three'});
    await PkmAudit.scanWith(fs, 'fake', {}, cancelled: () => true);
    expect(fs.listed, isFalse);
    final result = await PkmAudit.scanWith(fs, 'fake', {},
        cancelled: () => fs.reads.length >= 2);
    expect(fs.reads, ['a.md', 'b.md']);
    expect(result.items.single.path, 'a.md');
    expect(result.failed, 0);
  });
}
