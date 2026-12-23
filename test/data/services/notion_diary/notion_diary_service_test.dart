import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:path/path.dart' as p;

class _FakeVault extends DiaryVault {
  final profiles = <String, DiaryCredentials>{};
  @override
  Future<DiaryCredentials?> read(String uid) async => profiles[uid];
  @override
  Future<void> save(String uid, DiaryCredentials value) async {
    profiles[uid] = value;
  }

  @override
  Future<void> delete(String uid) async {
    profiles.remove(uid);
  }
}

const _owner = 'owner';
const _page = 'aabbccddaabbccddaabbccddaabbccdd';
const _day = '2026-01-02';
const _question = '2026年1月2日的日记写了什么？';

class _Source implements DiaryReader {
  final pages = <String, String>{_page: 'version one'};
  int lists = 0, reads = 0;
  String? error;
  Completer<void>? gate;
  @override
  Future<List<DiaryPage>> list(String rootId, {required bool shared}) async {
    lists++;
    await gate?.future;
    if (error != null) throw DiaryReadException(error!);
    return [
      for (final e in pages.entries)
        DiaryPage(
            id: e.key,
            title: _day,
            date: _day,
            edited: e.value,
            shared: shared,
            parentId: rootId)
    ];
  }

  @override
  Future<String?> read(DiaryPage page) async {
    reads++;
    return pages[page.id];
  }

  @override
  void close() {}
}

void main() {
  late Directory directory;
  late _Source source;
  late _FakeVault vault;
  late NotionDiaryService service;
  late String current;
  setUp(() async {
    current = _owner;
    directory = await Directory.systemTemp.createTemp('memex-diary-test-');
    source = _Source();
    vault = _FakeVault();
    service = NotionDiaryService(
        user: () async => current,
        vault: vault,
        reader: (_) => source,
        cache: (uid, settings) async =>
            DiaryCache(p.join(directory.path, uid), settings.cacheKey));
    addTearDown(() async {
      source.gate?.complete();
      await service.waitForRefresh();
      service.release();
      await directory.delete(recursive: true);
    });
  });
  Future<void> connect() async {
    await service.connect(_owner,
        token: 'fake-test-token', personal: _page, shared: '');
    await service.waitForRefresh();
  }

  Future<void> refresh() async {
    await service.refresh(_owner);
    await service.waitForRefresh();
  }

  test(
      'reuses a local encrypted copy, reloads changed pages and prunes removals',
      () async {
    await connect();
    expect(source.reads, 1);
    await service.refresh(_owner, automatic: true);
    expect(source.lists, 1);
    await refresh();
    expect(source.reads, 1);
    final encrypted = directory
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.bin'))
        .single;
    final raw = latin1.decode(await encrypted.readAsBytes());
    expect(raw, isNot(contains('version one')));
    expect(raw, isNot(contains(_page)));
    source.pages[_page] = 'version two';
    await refresh();
    expect(source.reads, 2);
    expect(await service.recall(_owner, _question), contains('version two'));
    source.pages.clear();
    await refresh();
    expect((await service.status(_owner)).ready, 0);
    expect(encrypted.existsSync(), isFalse);
  });

  test('offline refresh retains the cache, revoked access removes it',
      () async {
    await connect();
    service.release();
    source.error = 'network';
    await refresh();
    final answer = await service.recall(_owner, _question);
    expect(answer, contains('version one'));
    expect(answer, contains('network'));
    source.error = 'auth';
    await refresh();
    expect((await service.status(_owner)).ready, 0);
    expect(await service.recall(_owner, _question),
        isNot(contains('version one')));
    service.release();
    expect((await service.status(_owner)).ready, 0);
  });

  test('disconnect blocks an in-flight refresh and does not recreate its cache',
      () async {
    await connect();
    final version = service.revision(_owner);
    final gate = source.gate = Completer<void>();
    await service.refresh(_owner);
    final finished = service.waitForRefresh();
    await service.refresh(_owner);
    await service.disconnect(_owner);
    gate.complete();
    source.gate = null;
    await finished;
    expect(service.revision(_owner), greaterThan(version));
    expect(await service.recall(_owner, _question), isNull);
    expect(vault.profiles, isEmpty);
    expect(directory.listSync(), isEmpty);
  });

  test('changing account does not reuse another account credentials or entries',
      () async {
    await connect();
    current = 'visitor';
    expect(await service.recall(current, _question), isNull);
    expect((await service.status(current)).connected, isFalse);
    await expectLater(
        service.recall(_owner, _question), throwsA(isA<DiaryReadException>()));
    expect(source.lists, 1);
  });

  test('empty and repeated roots do not activate a connection', () async {
    for (final root in ['', _page]) {
      await expectLater(
          service.connect(_owner, token: 't', personal: root, shared: root),
          throwsA(isA<DiaryReadException>()));
    }
    expect(vault.profiles, isEmpty);
    expect(source.lists, 0);
  });
}
