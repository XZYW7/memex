import 'dart:convert';
import 'dart:io';

import 'package:dart_agent_core/dart_agent_core.dart';
import 'package:dio/dio.dart' show CancelToken;
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memex/agent/super_agent/diary_recall_hook.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/pkm_processing/pkm_sources.dart';
import 'package:memex/data/services/pkm_processing/pkm_store.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/data/services/notion_diary/diary_cache.dart';
import 'package:memex/data/services/notion_diary/legacy_diary_match.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:memex/domain/models/diary_draft.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:path/path.dart' as p;

const _user = 'diary-owner';
const _personal = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _shared = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _ownDay = 'cccccccccccccccccccccccccccccccc';
const _signedDay = 'dddddddddddddddddddddddddddddddd';
const _otherDay = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const _token = 'synthetic-notion-token';
const _question = '2026年1月2日我在日记里写了什么？';

void main() {
  test('offline home feed checks managed sections without recovery or writes',
      () async {
    final temp = await Directory.systemTemp.createTemp('memex-home-pkm-');
    final files = FileSystemService.detached(dataRoot: temp.path);
    final entries = <DiaryEntry>[
      for (final day in ['22', '21', '20', '19'])
        (
          page: DiaryPage(
            id: day.padLeft(32, 'a'),
            date: '2026-12-$day',
            title: '202612$day-七',
            parentId: _shared,
            edited: '',
            shared: true,
          ),
          text: '散步 $day https://example.com/photo?token=new',
        )
    ];
    final vault = _MemoryVault();
    var readers = 0;
    final service = NotionDiaryService(
      files: files,
      user: () async => _user,
      vault: vault,
      cache: (uid, config) async =>
          DiaryCache(p.join(temp.path, 'diary', uid), config.cacheKey),
      reader: (_) {
        readers++;
        return _SharedArchive(entries);
      },
    );
    addTearDown(() async {
      service.release();
      await temp.delete(recursive: true);
    });
    await service.connect(_user, token: _token, personal: '', shared: _shared);
    await service.waitForRefresh();
    service.release(); // cold start, only the encrypted cache is available
    final store = PkmStore(files, _user);
    await store.load();
    const path = 'Areas/散步.md';
    for (final entry in entries.take(3)) {
      final day = entry.page.date;
      final original = day.endsWith('21')
          ? '旧版日记'
          : entry.text.replaceFirst('token=new', 'token=old');
      await store.apply(diarySource((page: entry.page, text: original))!,
          PkmProposal(path: path, body: '活动 $day', insight: ''));
    }
    final file = File(p.join(files.getPkmPath(_user), path));
    await file.writeAsString(
        (await file.readAsString()).replaceFirst('活动 2026-12-20', '手工修改'));
    final before = await file.readAsBytes();
    final pending = File(
        p.join(files.getSystemPath(_user), 'pkm-structure-pending-v1.json'));
    await pending.parent.create(recursive: true);
    await pending.writeAsString('interrupted');

    final fast = await service.timeline(_user, includePkm: false);
    expect(fast.items.map((i) => i.link), everyElement(DiaryLinkState.unknown));
    final feed = await service.timeline(_user);
    expect(feed.items.map((i) => i.link), [
      DiaryLinkState.linked,
      DiaryLinkState.changed,
      DiaryLinkState.conflict,
      DiaryLinkState.unmatched,
    ]);
    expect(feed.items.map((i) => i.pkmPath), [path, path, null, null]);
    expect(feed.items.first.session, same(fast.items.first.session));
    expect(await service.timelineBody(_user, fast.items.first),
        entries.first.text);
    final again = await service.timeline(_user, includePkm: false);
    expect(
        again.items.map((i) => i.link), everyElement(DiaryLinkState.unknown));
    expect(again.items.map((i) => i.pkmPath), everyElement(isNull));
    expect(await pending.readAsString(), 'interrupted');
    expect(await file.readAsBytes(), before);
    expect(readers, 1);

    // A failed PKM scan cannot imply the diary has never been processed.
    final oversized = await File(p.join(file.parent.path, '过大.md'))
        .open(mode: FileMode.write);
    await oversized.truncate(10 * 1024 * 1024 + 1);
    await oversized.close();
    final unavailable = await service.timeline(_user);
    expect(unavailable.items, hasLength(4));
    expect(unavailable.items.map((i) => i.link),
        everyElement(DiaryLinkState.unknown));
  });

  test('shared-only month overview checks all PKM links outside the sample',
      () async {
    final temp = await Directory.systemTemp.createTemp('memex-overview-');
    final files = FileSystemService.detached(dataRoot: temp.path);
    final now = DateTime.now();
    final year = now.month < 10 ? now.year - 1 : now.year;
    final entries = <DiaryEntry>[];
    for (final month in [9, 10, 11, 12]) {
      for (final day in [4, 12, 27]) {
        final date =
            DateTime(year, month, day).toIso8601String().substring(0, 10);
        entries.add((
          page: DiaryPage(
            id: entries.length.toRadixString(16).padLeft(32, 'a'),
            date: date,
            title: '${date.replaceAll('-', '')}-七',
            parentId: _shared,
            edited: '',
            shared: true,
          ),
          text: '散步记录 $date',
        ));
      }
    }
    final service = NotionDiaryService(
      files: files,
      user: () async => _user,
      vault: _MemoryVault(),
      cache: (uid, config) async =>
          DiaryCache(p.join(temp.path, uid), config.cacheKey),
      reader: (_) => _SharedArchive(entries),
    );
    addTearDown(() async {
      service.release();
      await temp.delete(recursive: true);
    });
    await service.connect(_user, token: _token, personal: '', shared: _shared);
    await service.waitForRefresh();
    expect((await service.status(_user)).ready, 12);
    final store = PkmStore(files, _user);
    await store.load();
    const path = 'Areas/户外.md';
    // Only middle days have been processed. The prompt excerpts use the
    // first and last days, so sample-only matching would give zero links.
    for (final entry in entries.where((e) => e.page.date.endsWith('-12'))) {
      await store.apply(
          diarySource(entry)!,
          PkmProposal(
              path: path, body: '户外活动 ${entry.page.date}', insight: '个人猜测'));
    }
    final file = File(p.join(files.getPkmPath(_user), path));
    final before = await file.readAsBytes();
    const question = '10-12月的日记怎么样了，以及pkm';
    final sent = await _ask(service, question);
    expect(sent.last, question);
    final report = sent.first;
    expect(report, contains('Diary coverage report'));
    expect(report, contains('鹅卵石（仅署名「七」）'));
    expect(report, isNot(contains('Personal Diary=false')));
    expect(report, contains('$year-10-01 至 $year-12-31'));
    expect(report, contains('共 9 篇，版本一致 3 篇（涉及 1 篇笔记）'));
    expect(report, contains(path));
    expect(report, isNot(contains('散步记录 $year-09')));
    for (final month in [10, 11, 12]) {
      expect(report, contains('散步记录 $year-$month-'));
      expect(report, contains('$year-$month 3/1/0/0/2'));
    }
    final plain = (await _ask(service, '10-12月的日记怎么样了')).first;
    expect(plain, isNot(contains(path)));
    final personal = (await _ask(service, '10-12月的个人日记怎么样了')).first;
    expect(personal, contains('未选择个人日记'));
    expect(personal, isNot(contains('散步记录')));
    expect(await file.readAsBytes(), before);
  });

  test('save and append on one device, then recall on a separate device',
      () async {
    final dir = await Directory.systemTemp.createTemp('memex-two-devices-');
    final mutations = <String>[];
    final paragraphs = <String>[];
    final timestamp = DateTime.now().toUtc().toIso8601String();
    final metadata = _notionResponse('/v1/pages/$_ownDay')
      ..['last_edited_time'] = '2026-01-02T18:45:00Z';
    Future<http.Response> notion(http.Request req) async {
      expect(req.url.origin, 'https://api.notion.com');
      expect(req.headers['Authorization'], 'Bearer $_token');
      const blocks = '/v1/blocks/$_personal/children';
      final path = req.url.path;
      http.Response respond(Map data) =>
          http.Response.bytes(utf8.encode(jsonEncode(data)), 200);
      if (req.method == 'GET') {
        if (path == blocks) {
          if (paragraphs.isEmpty) return respond({'results': []});
          final list = _notionResponse(path);
          // A rapid second edit may keep the very same timestamp.
          list['results'].single['last_edited_time'] = timestamp;
          return respond(list);
        }
        if (path == '/v1/pages/$_personal') return respond({'id': _personal});
        if (path == '/v1/pages/$_ownDay/markdown') {
          return respond({'markdown': paragraphs.join('\n\n')});
        }
        return respond(_notionResponse(path));
      }
      mutations.add('${req.method} $path');
      final data = jsonDecode(utf8.decode(req.bodyBytes)) as Map;
      final paragraph = data['children'].single['paragraph'];
      paragraphs
          .add(paragraph['rich_text'].single['text']['content'] as String);
      if (req.method == 'POST') {
        expect(data['parent']['page_id'], _personal);
        expect(data['properties']['title']['title'].single['text']['content'],
            '2026-01-02');
        return respond(metadata);
      }
      return respond({
        'results': [
          {
            'id': _otherDay,
            'type': 'paragraph',
            'parent': {'type': 'page_id', 'page_id': _ownDay},
            'last_edited_time': '2026-01-02T18:45:00Z',
          }
        ]
      });
    }

    NotionReader client(String token) => NotionReader(token,
        interval: Duration.zero, client: MockClient(notion));
    NotionDiaryService device(String name) => NotionDiaryService(
          user: () async => _user,
          vault: _MemoryVault(),
          cache: (_, config) async =>
              DiaryCache(p.join(dir.path, name), config.cacheKey),
          reader: client,
          writer: client,
        );
    final phone = device('phone');
    final desktop = device('desktop');
    addTearDown(() async {
      phone.release();
      desktop.release();
      await dir.delete(recursive: true);
    });
    for (final app in [phone, desktop]) {
      await app.connect(_user, token: _token, personal: _personal, shared: '');
      await app.waitForRefresh();
    }
    desktop.release();
    final editor = await phone.loadEditor(_user);
    for (final text in ['早上去公园', '晚上看星星']) {
      final draft = DiaryDraft(date: '2026-01-02', shared: false, text: text);
      await phone.saveDraft(_user, editor.session, draft);
      final receipt = await phone.write(_user, editor.session, draft);
      expect(receipt.created, text == '早上去公园');
      expect(receipt.url, 'https://www.notion.so/$_ownDay');
      await phone.waitForRefresh();
      if (receipt.created) {
        await desktop.refresh(_user, automatic: true);
        await desktop.waitForRefresh();
        expect((await _ask(desktop, _question)).first, contains(text));
        desktop.release();
      }
    }
    expect(mutations, ['POST /v1/pages', 'PATCH /v1/blocks/$_ownDay/children']);
    final immediate = await _ask(phone, _question);
    expect(immediate.first, contains('晚上看星星'));
    phone.release();
    await desktop.refresh(_user, automatic: true);
    await desktop.waitForRefresh();
    final remote = await _ask(desktop, _question);
    expect(remote.first, contains('早上去公园'));
    expect(remote.first, contains('晚上看星星'));
    expect(remote.first, contains('https://www.notion.so/$_ownDay'));
    expect((await desktop.loadEditor(_user)).draft, isNull);
    expect(mutations, hasLength(2));
  });

  test('a home-chat question uses both authorized Notion sources directly',
      () async {
    final temp = await Directory.systemTemp.createTemp('memex-diary-chat-');
    final vault = _MemoryVault();
    final paths = <String>[];
    final service = NotionDiaryService(
      user: () async => _user,
      vault: vault,
      cache: (uid, config) async =>
          DiaryCache(p.join(temp.path, uid), config.cacheKey),
      reader: (token) => NotionReader(
        token,
        interval: Duration.zero,
        client: MockClient((request) async {
          paths.add(request.url.path);
          expect(request.method, 'GET');
          expect(request.url.origin, 'https://api.notion.com');
          expect(request.headers['Authorization'], 'Bearer $_token');
          return http.Response.bytes(
              utf8.encode(jsonEncode(_notionResponse(request.url.path))), 200);
        }),
      ),
    );
    addTearDown(() async {
      service.release();
      await temp.delete(recursive: true);
    });

    // A question before the first connection should use normal chat.
    expect(await _ask(service, _question), [_question]);
    expect(paths, isEmpty);
    await service.connect(_user,
        token: _token,
        personal: 'https://www.notion.so/Diary-$_personal',
        shared: 'https://www.notion.so/$_shared');
    await service.waitForRefresh();
    final status = await service.status(_user);
    expect(status.error, isNull);
    expect(status.ready, 2);
    expect(status.total, 2);
    expect(
        paths,
        unorderedEquals([
          '/v1/blocks/$_personal/children',
          '/v1/blocks/$_shared/children',
          '/v1/pages/$_ownDay',
          '/v1/pages/$_ownDay/markdown',
          '/v1/pages/$_signedDay',
          '/v1/pages/$_signedDay/markdown',
        ]));

    final sent = await _ask(service, _question, verifySources: true);
    expect(sent.last, _question);
    final evidence = sent.first;
    expect(evidence, contains('2026-01-02'));
    expect(evidence, contains('个人记录里的果园'));
    expect(evidence, contains('鹅卵石里的散步'));
    expect(evidence, contains('https://www.notion.so/$_ownDay'));
    expect(evidence, contains('https://www.notion.so/$_signedDay'));
    expect(evidence, isNot(contains(_otherDay)));
    expect(evidence, isNot(contains(_token)));

    // After reopening, unrelated questions must not open the vault or
    // refresh the diary. The real encrypted cache survives the new session.
    service.release();
    final reads = vault.reads;
    const unrelated = '帮我写一个排序函数';
    expect(await _ask(service, unrelated), [unrelated]);
    expect(vault.reads, reads);
    expect(paths, hasLength(6));
    expect((await service.status(_user)).ready, 2);
    await service.disconnect(_user);
    expect(await _ask(service, _question), [_question]);
    expect(paths, hasLength(6));
  });
}

Map<String, dynamic> _notionResponse(String path) {
  Map<String, dynamic> child(String id, String title) => {
        'id': id,
        'type': 'child_page',
        'child_page': {'title': title},
        'last_edited_time': '2026-01-02T18:45:00Z',
      };
  Map<String, dynamic> metadata(String id, String parent, String title) => {
        'id': id,
        'parent': {'type': 'page_id', 'page_id': parent},
        'properties': {
          'Name': {
            'type': 'title',
            'title': [
              {'plain_text': title}
            ]
          }
        },
      };

  return switch (path) {
    '/v1/blocks/$_personal/children' => {
        'results': [child(_ownDay, '2026-01-02')]
      },
    '/v1/blocks/$_shared/children' => {
        'results': [
          child(_otherDay, '20260102-檬'),
          child(_signedDay, '20260102-七')
        ]
      },
    '/v1/pages/$_ownDay' => metadata(_ownDay, _personal, '2026-01-02'),
    '/v1/pages/$_signedDay' => metadata(_signedDay, _shared, '20260102-七'),
    '/v1/pages/$_ownDay/markdown' => {'markdown': '个人记录里的果园'},
    '/v1/pages/$_signedDay/markdown' => {'markdown': '鹅卵石里的散步'},
    _ => fail('Unexpected Notion path $path'),
  };
}

class _SharedArchive implements DiaryReader {
  _SharedArchive(this.entries);
  final List<DiaryEntry> entries;

  @override
  Future<List<DiaryPage>> list(String rootId, {required bool shared}) async {
    expect(rootId, _shared);
    expect(shared, isTrue);
    return entries.map((e) => e.page).toList();
  }

  @override
  Future<String?> read(DiaryPage page) async =>
      entries.singleWhere((e) => e.page.id == page.id).text;

  @override
  void close() {}
}

class _MemoryVault extends DiaryVault {
  DiaryCredentials? value;
  DiaryDraft? draft;
  @override
  Future<DiaryDraft?> readDraft(String uid) async => draft;
  @override
  Future<void> saveDraft(String uid, DiaryDraft? draft) async {
    this.draft = draft;
  }

  int reads = 0;
  @override
  Future<DiaryCredentials?> read(String uid) async {
    reads++;
    return value;
  }

  @override
  Future<void> save(String uid, DiaryCredentials value) async {
    this.value = value;
  }

  @override
  Future<void> delete(String uid) async {
    value = null;
  }
}

Future<List<String>> _ask(NotionDiaryService service, String question,
    {bool verifySources = false}) async {
  const turn = 'typed-turn';
  final sources = <String, DiaryEntry>{};
  final hook = DiaryRecallHook.forChat(
      userId: _user,
      turnId: turn,
      agentName: 'memex_agent',
      isCustomAgent: false,
      scene: 'super_agent_home',
      sceneId: null,
      hasReferences: false,
      message: question,
      diarySources: sources,
      lookup: (uid, text, {previousQuestion}) => service.recall(uid, text,
          previousQuestion: previousQuestion, diarySources: sources),
      revision: service.revision);
  final client = _Model();
  final agent = StatefulAgent(
    name: 'memex_agent',
    state: AgentState(sessionId: 'home', metadata: {'userId': _user}),
    client: client,
    modelConfig: ModelConfig(model: 'synthetic'),
    withGeneralPrinciples: false,
    hooks: [if (hook != null) hook],
  );
  await agent.run([
    UserMessage([
      TextPart('<system-reminder>time</system-reminder>'),
      TextPart(question),
    ], metadata: {
      DiaryRecallHook.homeTurnKey: turn
    }),
  ], useStream: false);
  final history = jsonEncode(agent.state.toJson());
  if (verifySources) {
    expect(sources.values.map((entry) => entry.page.id),
        unorderedEquals([_ownDay, _signedDay]));
    for (final entry in sources.values) {
      final id = legacyDiaryId(entry.page)!;
      expect(history, isNot(contains(id)));
      final card = CardData(
          factId: id,
          timestamp: 1,
          status: 'completed',
          title: entry.page.title,
          fact: entry.text,
          tags: const [
            'Notion'
          ],
          uiConfigs: [
            UiConfig(templateId: 'classic_card', data: {'content': entry.text})
          ]);
      expect(hook!.isRecalledDiaryCopy(_user, card), isTrue);
      expect(hook.isRecalledDiaryCopy('other', card), isFalse);
    }
  }
  expect(history, isNot(contains('个人记录里的果园')));
  expect(history, isNot(contains('鹅卵石里的散步')));
  expect(history, isNot(contains('散步记录')));
  expect(history, isNot(contains('Areas/户外.md')));
  return client.requests.single.contents
      .skip(1)
      .whereType<TextPart>()
      .map((part) => part.text)
      .toList();
}

class _Model extends LLMClient {
  final requests = <UserMessage>[];

  @override
  Future<ModelMessage> generate(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) async {
    requests.add(messages.whereType<UserMessage>().last);
    return ModelMessage(
        model: modelConfig.model, textOutput: 'ok', stopReason: 'stop');
  }

  @override
  Future<Stream<StreamingMessage>> stream(
    List<LLMMessage> messages, {
    List<Tool>? tools,
    ToolChoice? toolChoice,
    required ModelConfig modelConfig,
    bool? jsonOutput,
    CancelToken? cancelToken,
  }) =>
      throw UnsupportedError('This test uses non-streaming requests');
}
