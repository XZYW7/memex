import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:path/path.dart' as p;

const _owner = 'person';
const _root = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _shared = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';

DiaryEntry _entry(int id, String date,
        {String? title,
        bool shared = true,
        String text = '今天散步',
        String edited = 'one'}) =>
    (
      page: DiaryPage(
          id: id.toRadixString(16).padLeft(32, '0'),
          date: date,
          title: title ?? (shared ? '$date-七' : date),
          parentId: shared ? _shared : _root,
          shared: shared,
          edited: edited),
      text: text
    );

class _Vault extends DiaryVault {
  final accounts = <String, DiaryCredentials>{};

  @override
  Future<DiaryCredentials?> read(String uid) async => accounts[uid];

  @override
  Future<void> delete(String uid) async {
    accounts.remove(uid);
  }

  @override
  Future<void> save(String uid, DiaryCredentials value) async {
    accounts[uid] = value;
  }
}

class _Remote implements DiaryReader {
  DiaryEntry entry = _entry(1, '2026-12-20');
  String? error;
  Completer<void>? gate;
  int calls = 0;

  @override
  Future<List<DiaryPage>> list(String rootId, {required bool shared}) async {
    calls++;
    await gate?.future;
    if (error != null) throw DiaryReadException(error!);
    return [entry.page];
  }

  @override
  Future<String?> read(DiaryPage page) async {
    calls++;
    return entry.text;
  }

  @override
  void close() {}
}

void main() {
  late Directory temp;
  late _Remote remote;
  late _Vault vault;
  late NotionDiaryService service;
  late String current;
  Future<DiaryCache> cache(String uid, DiaryCredentials cfg) async =>
      DiaryCache(p.join(temp.path, 'encrypted', uid), cfg.cacheKey);
  Future<void> seed(List<DiaryEntry> entries, {String personal = ''}) async {
    final config =
        await DiaryCredentials.create('fake-token', personal, _shared);
    await vault.save(current, config);
    final local = await cache(current, config);
    for (final entry in entries) {
      await local.put(entry);
    }
  }

  setUp(() async {
    current = _owner;
    temp = await Directory.systemTemp.createTemp('memex-feed-');
    remote = _Remote();
    vault = _Vault();
    service = NotionDiaryService(
        user: () async => current,
        vault: vault,
        files: FileSystemService.detached(dataRoot: temp.path),
        reader: (_) => remote,
        cache: cache);
    addTearDown(() async {
      remote.gate?.complete();
      await service.waitForRefresh();
      service.release();
      await temp.delete(recursive: true);
    });
  });

  test('offline feed validates authors, dates and configured roots', () async {
    final signed = _entry(1, '2026-10-30', title: '七 20261030');
    final newest = _entry(2, '2026-12-22');
    await seed([
      signed,
      newest,
      _entry(3, '2026-12-23', title: '20261223-檬'),
      _entry(4, '2026-12-24', title: '20261224'),
      _entry(5, '2026-12-25', shared: false),
      _entry(6, '2026-12-26', title: '七 20261225'),
      _entry(7, '2026-12-27', title: '七 20261227-檬'),
      _entry(8, '2026-12-28', text: ' '),
    ]);
    final feed = await service.timeline(_owner, includePkm: false);
    expect(feed.connected, isTrue);
    expect(feed.items.map((i) => i.date), ['2026-12-22', '2026-10-30']);
    expect(feed.items.first.legacyCardId, legacyDiaryId(newest.page));
    expect(feed.items.first.link, DiaryLinkState.unknown);
    expect(await service.timelineBody(_owner, feed.items.last), signed.text);
    final crossed = DiaryFeedItem(
        id: newest.page.id,
        date: newest.page.date,
        shared: true,
        preview: '',
        session: feed.items.last.session);
    expect(await service.timelineBody(_owner, crossed), isNull);
    expect(remote.calls, 0);
  });

  test('long Markdown has a short plain preview and an unchanged detail',
      () async {
    final markdown = '## 今日 **散步** [公园](https://example.org/x?token=secret)\n'
        '![隐私照片](attachment:private_file) <image src="private.png"/>\n'
        'secret_testtoken ntn_hidden sk-notforpreview bearer credential '
        'https://example.org/key token=hidden\n'
        '${'🌱' * 26000}\n正文末尾';
    final page = _entry(4, '2026-11-28', shared: false, text: markdown);
    await seed([page], personal: _root);
    final item =
        (await service.timeline(_owner, includePkm: false)).items.single;
    expect(item.shared, isFalse);
    expect(item.preview, startsWith('今日 散步 公园 🌱'));
    expect(item.preview.runes.length, 111);
    expect(item.preview, endsWith('…'));
    expect(item.preview, isNot(contains('正文末尾')));
    expect(await service.timelineBody(_owner, item), markdown);
    final checked = (await service.timeline(_owner)).items.single;
    expect(checked.session, same(item.session));
    expect(checked.link, DiaryLinkState.unmatched);
    expect(remote.calls, 0);
  });

  test('cross-account, disconnected and reconnected handles cannot read',
      () async {
    await seed([remote.entry]);
    final original = (await service.timeline(_owner)).items.single;
    current = 'other';
    await seed([(page: remote.entry.page, text: '另一个账号')]);
    expect(await service.timelineBody(_owner, original), isNull);
    final other = (await service.timeline(current)).items.single;
    expect(await service.timelineBody(current, original), isNull);
    expect(await service.timelineBody(current, other), '另一个账号');
    await service.disconnect(current);
    expect((await service.timeline(current)).connected, isFalse);
    expect(await service.timelineBody(current, other), isNull);
    await service.connect(current,
        token: 'fake-token', personal: '', shared: _shared);
    await service.waitForRefresh();
    expect((await service.timeline(current)).items.single.session,
        isNot(same(other.session)));
    expect(await service.timelineBody(current, other), isNull);
  });

  test('available during refresh, retained offline, withdrawn on revocation',
      () async {
    await seed([remote.entry]);
    remote.gate = Completer<void>();
    await service.refresh(_owner);
    final loading = await service.timeline(_owner);
    expect(loading.busy, isTrue);
    final old = loading.items.single;
    remote.error = 'network';
    remote.gate!.complete();
    remote.gate = null;
    await service.waitForRefresh();
    final offline = await service.timeline(_owner);
    expect(offline.error, 'network');
    expect(offline.items.single.session, same(old.session));
    expect(await service.timelineBody(_owner, old), remote.entry.text);
    remote.error = 'permission';
    await service.refresh(_owner);
    await service.waitForRefresh();
    expect((await service.timeline(_owner)).items, isEmpty);
    expect(await service.timelineBody(_owner, old), isNull);
    service.release();
    expect((await service.timeline(_owner)).items, isEmpty);
  });

  test('changing content invalidates only that preview, a recheck does not',
      () async {
    await seed([remote.entry]);
    final original = (await service.timeline(_owner)).items.single;
    remote.entry = _entry(1, '2026-12-20', edited: 'two');
    await service.refresh(_owner);
    await service.waitForRefresh();
    expect((await service.timeline(_owner)).items.single.session,
        same(original.session));
    remote.entry = _entry(1, '2026-12-20', text: '修订后的内容', edited: 'three');
    await service.refresh(_owner);
    await service.waitForRefresh();
    final changed = (await service.timeline(_owner)).items.single;
    expect(await service.timelineBody(_owner, original), isNull);
    expect(await service.timelineBody(_owner, changed), '修订后的内容');
  });
}
