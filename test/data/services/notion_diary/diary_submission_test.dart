import 'dart:async';
import 'dart:io';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/diary_draft.dart';

const _private = '11111111111111111111111111111111';
const _shared = '22222222222222222222222222222222';
const _day = '33333333333333333333333333333333';
const _draft = DiaryDraft(date: '2026-01-02', shared: false, text: '仅供测试的小树');

Matcher _failure(String code) =>
    throwsA(isA<DiaryReadException>().having((e) => e.code, 'code', code));

class _Notebook implements DiaryWriter, DiaryReader {
  int writes = 0;
  String? root, error, body;
  Completer<void>? writing, listing;
  final started = Completer<void>();
  bool include = false;
  final page = const DiaryPage(
      id: _day,
      title: '2026-01-02',
      date: '2026-01-02',
      edited: 'same-minute',
      shared: false,
      parentId: _private);

  @override
  Future<DiaryWriteResult> write({
    required String rootId,
    required bool shared,
    required String date,
    required String text,
  }) async {
    root = rootId;
    writes++;
    if (!started.isCompleted) started.complete();
    await writing?.future;
    if (error != null) throw DiaryReadException(error!);
    final created = !include;
    include = true;
    body = text;
    return DiaryWriteResult(page: page, created: created);
  }

  @override
  Future<List<DiaryPage>> list(String rootId, {required bool shared}) async {
    final listed = !shared && include;
    await listing?.future;
    return [if (listed) page];
  }

  @override
  Future<String?> read(DiaryPage page) async => body ?? '先前内容';

  @override
  void close() {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const user = 'alice';
  const vault = DiaryVault();
  late String account;
  late NotionDiaryService service;
  late _Notebook api;
  late Directory tmp;
  late String editor;
  setUp(() async {
    account = user;
    FlutterSecureStorage.setMockInitialValues({});
    api = _Notebook();
    tmp = await Directory.systemTemp.createTemp('memex-editor-');
    service = NotionDiaryService(
      user: () async => account,
      vault: vault,
      reader: (_) => api,
      writer: (_) => api,
      cache: (uid, config) async =>
          DiaryCache('${tmp.path}/$uid', config.cacheKey),
    );
    addTearDown(() async {
      for (final gate in [api.listing, api.writing]) {
        if (gate != null && !gate.isCompleted) gate.complete();
      }
      await service.waitForRefresh();
      service.release();
      await tmp.delete(recursive: true);
    });
    await service.connect(user,
        token: 'fake', personal: _private, shared: _shared);
    await service.waitForRefresh();
    editor = (await service.loadEditor(user)).session;
    await service.saveDraft(user, editor, _draft);
  });

  test('draft stays local through reopen and disconnect, isolated by account',
      () async {
    service.release();
    account = 'bob';
    expect((await service.loadEditor(account)).draft, isNull);
    await expectLater(
        service.saveDraft(account, editor, null), _failure('account'));
    account = user;
    final restored = await service.loadEditor(user);
    expect(restored.draft!.text, _draft.text);
    expect(restored.draft!.shared, isFalse);
    await service.disconnect(user);
    final disconnected = await service.loadEditor(user);
    expect(disconnected.connected, isFalse);
    expect(disconnected.draft!.date, _draft.date);
    await expectLater(
        service.write(user, restored.session, _draft), _failure('account'));
    await service.disconnect(user, deleteDraft: true);
    expect(await vault.readDraft(user), isNull);
    expect(api.writes, 0);
  });

  test('a stale editor or a changed destination cannot send a draft', () async {
    final other = await service.loadEditor(user);
    await expectLater(service.write(user, editor, _draft), _failure('account'));
    const changed = DiaryDraft(date: '2026-01-02', shared: true, text: '共享');
    await expectLater(
        service.write(user, other.session, changed), _failure('changed'));
    expect(api.writes, 0);
    await service.saveDraft(user, other.session, changed);
    await service.write(user, other.session, changed);
    expect(api.root, _shared);
  });

  test('one pending submission, no duplicate after success, no saved draft',
      () async {
    final gate = api.writing = Completer<void>();
    final submit = service.write(user, editor, _draft);
    await api.started.future;
    expect((await vault.readDraft(user))!.uncertain, isTrue);
    await expectLater(service.write(user, editor, _draft), _failure('busy'));
    await expectLater(service.saveDraft(user, editor, null), _failure('busy'));
    gate.complete();
    final result = await submit;
    expect(result.created, isTrue);
    expect(result.url, 'https://www.notion.so/$_day');
    expect(await vault.readDraft(user), isNull);
    await expectLater(service.write(user, editor, _draft), _failure('changed'));
    expect(api.writes, 1);
    expect(api.root, _private);
  });

  test('known rejection preserves text and uncertain result never replays',
      () async {
    api.error = 'permission';
    await expectLater(
        service.write(user, editor, _draft), _failure('permission'));
    expect((await vault.readDraft(user))!.uncertain, isFalse);
    api.error = 'uncertain';
    await expectLater(
        service.write(user, editor, _draft), _failure('uncertain'));
    service.release();
    final recovered = await service.loadEditor(user);
    expect(recovered.draft!.text, _draft.text);
    expect(recovered.draft!.uncertain, isTrue);
    await service.refresh(user);
    await service.waitForRefresh();
    expect(api.writes, 2);
    await expectLater(
        service.write(user, recovered.session, _draft), _failure('changed'));
    expect(api.writes, 2);
  });

  test('an interrupted write cannot clear a different account draft', () async {
    final gate = api.writing = Completer<void>();
    final submit = service.write(user, editor, _draft);
    await api.started.future;
    account = 'bob';
    service.release();
    final b = await service.loadEditor(account);
    await service.saveDraft(account, b.session, _draft);
    gate.complete();
    await expectLater(submit, _failure('account'));
    expect((await vault.readDraft(account))!.uncertain, isFalse);
    expect((await vault.readDraft(user))!.uncertain, isTrue);
  });

  test('new page interrupts an old listing and same-minute append is refreshed',
      () async {
    final gate = api.listing = Completer<void>();
    await service.refresh(user);
    await service.write(user, editor, _draft);
    gate.complete();
    await service.waitForRefresh();
    expect((await service.status(user)).ready, 1);
    expect(
        await service.recall(user, '2026年1月2日的日记写了什么？'), contains(_draft.text));
    const extra = DiaryDraft(date: '2026-01-02', shared: false, text: '一棵长大的树');
    await service.saveDraft(user, editor, extra);
    final receipt = await service.write(user, editor, extra);
    expect(receipt.created, isFalse);
    await service.waitForRefresh();
    expect(
        await service.recall(user, '2026年1月2日的日记写了什么？'), contains(extra.text));
  });
}
