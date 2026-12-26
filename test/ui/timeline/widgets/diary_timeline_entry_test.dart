import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/ui/core/widgets/back_button.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/timeline/view_models/diary_feed_viewmodel.dart';
import 'package:memex/ui/timeline/widgets/diary_timeline_entry.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _id = '0123456789abcdef0123456789abcdef';
const _path = 'Areas/Travel.md';

DiaryFeedItem _entry({
  String id = _id,
  bool shared = false,
  DiaryLinkState link = DiaryLinkState.unknown,
  String? path,
  Object? session,
  String preview = 'Preview',
}) =>
    DiaryFeedItem(
      id: id,
      date: '2026-12-24',
      shared: shared,
      preview: preview,
      session: session ?? Object(),
      link: link,
      pkmPath: path,
    );

class _Feed extends Fake with ChangeNotifier implements DiaryFeedViewModel {
  _Feed(this.shown);
  DiaryFeedItem? shown;
  int reads = 0;
  Future<String?> text = Future.value('Full **entry**');

  @override
  DiaryFeedItem? current(DiaryFeedItem item) => shown;

  @override
  Future<String?> body(DiaryFeedItem item) {
    reads++;
    return text;
  }

  void replace(DiaryFeedItem? next) {
    shown = next;
    notifyListeners();
  }
}

class _Router extends Fake implements MemexRouter {
  final paths = <String>[];
  @override
  Future<Map<String, dynamic>> readPkmFile(String filePath) async {
    paths.add(filePath);
    return {'content': 'Local travel note'};
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late _Router router;

  Future<_Feed> show(
    WidgetTester tester,
    DiaryFeedItem item, {
    String language = 'zh',
    VoidCallback? openCard,
  }) async {
    SharedPreferences.setMockInitialValues({'language': language});
    await UserStorage.initL10n();
    router = _Router();
    final feed = _Feed(item);
    addTearDown(feed.dispose);
    await tester.pumpWidget(Provider<MemexRouter>.value(
      value: router,
      child: MaterialApp(
        home: Scaffold(
          body: DiaryTimelineEntry(
            viewModel: feed,
            item: item,
            onOpenImportedCard: openCard,
          ),
        ),
      ),
    ));
    return feed;
  }

  testWidgets('timeline previews are bounded and never request the body',
      (tester) async {
    final preview = 'This is a paragraph of *plain* text. ' * 5;
    final feed = await show(tester, _entry(shared: true, preview: preview));
    expect(find.byKey(const ValueKey('timeline-diary-$_id')), findsOneWidget);
    expect(find.text('2026-12-24'), findsOneWidget);
    expect(find.text('Notion'), findsOneWidget);
    expect(find.text('鹅卵石 · 七'), findsOneWidget);
    expect(find.text('查看旧卡片'), findsNothing);
    expect(find.text('已整理'), findsNothing);
    expect(find.text('未找到关联'), findsNothing);
    expect(tester.widget<Text>(find.text(preview)).maxLines, 3);
    expect(find.byType(MarkdownBody), findsNothing);
    for (final badge in {
      DiaryLinkState.linked: '已整理',
      DiaryLinkState.changed: '来源变化',
      DiaryLinkState.conflict: '关联冲突',
      DiaryLinkState.unmatched: '未找到关联',
    }.entries) {
      feed.replace(_entry(link: badge.key));
      await tester.pump();
      expect(find.text(badge.value), findsOneWidget);
      if (badge.key != DiaryLinkState.linked) {
        expect(find.text('已整理'), findsNothing);
      }
    }
    expect(feed.reads, 0);
    feed.replace(null);
    await tester.pump();
    expect(find.text('Preview'), findsNothing);
  });

  testWidgets(
      'a cached diary renders Notion breaks without changing its source',
      (tester) async {
    final feed = await show(
        tester, _entry(shared: true, link: DiaryLinkState.linked, path: _path));
    const source = '第一段。<br />第二段。<br/><BR>最后一段。\n原本的换行。';
    feed.text = Future.value(source);
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();

    expect(find.text('已整理'), findsWidgets);
    expect(find.text('第一段。\n第二段。\n\n最后一段。\n原本的换行。', findRichText: true),
        findsWidgets);
    expect(find.textContaining('<br', findRichText: true), findsNothing);
    expect(tester.widget<MarkdownSliver>(find.byType(MarkdownSliver)).data,
        source);
    expect(feed.reads, 1);
    expect(router.paths, isEmpty);
  });

  testWidgets('legacy card action is separate from the diary reader',
      (tester) async {
    var opened = 0;
    final feed = await show(tester, _entry(), openCard: () => opened++);
    await tester.tap(find.text('查看旧卡片'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(feed.reads, 0);
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(feed.reads, 1);
  });

  testWidgets('only a verified note path and the canonical Notion URL open',
      (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final feed = await show(
        tester, _entry(link: DiaryLinkState.changed, path: _path),
        language: 'en');
    feed.text = Future.value('[untrusted](file:///tmp/memo.md)\n\n'
        '![image](https://example.invalid/image.png)');
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(find.text('Personal diary'), findsOneWidget);
    expect(find.text('Source changed'), findsOneWidget);
    feed.replace(_entry(
        link: DiaryLinkState.linked,
        path: _path,
        session: feed.shown!.session));
    await tester.pump();
    expect(find.text('Organized'), findsOneWidget);
    expect(find.text('Source changed'), findsNothing);
    expect(feed.reads, 1);
    expect(find.text('View image in Notion'), findsOneWidget);
    expect(find.byType(Image), findsNothing);
    expect(tester.widget<MarkdownSliver>(find.byType(MarkdownSliver)).onTapLink,
        isNull);
    await tester
        .tap(find.textContaining('untrusted', findRichText: true).first);
    await tester.pumpAndSettle();
    expect(calls, isEmpty);
    expect(router.paths, isEmpty);
    await tester.tap(find.text('Open in Notion'));
    await tester.pumpAndSettle();
    expect(calls, ['https://www.notion.so/$_id']);
    await tester.tap(find.text('Linked note'));
    await tester.pumpAndSettle();
    expect(find.byType(KnowledgeFilePage), findsOneWidget);
    expect(router.paths, [_path]);
    await tester.tap(find.byType(AppBackButton));
    await tester.pumpAndSettle();
    expect(feed.reads, 1);
  });

  testWidgets('invalid IDs and ambiguous PKM matches expose no actions',
      (tester) async {
    await show(
        tester,
        _entry(
            id: '$_id?next=other', link: DiaryLinkState.conflict, path: _path));
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(find.text('在 Notion 打开'), findsNothing);
    expect(find.text('关联知识库'), findsNothing);
    expect(find.text('关联冲突'), findsOneWidget);
  });

  testWidgets('invalidation clears visible content and rejects a late read',
      (tester) async {
    final feed = await show(tester, _entry());
    await tester.tap(find.text('Preview'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Full entry', findRichText: true), findsWidgets);
    final next = Completer<String?>();
    feed.text = next.future;
    feed.replace(_entry(link: DiaryLinkState.linked, path: _path));
    await tester.pump();
    expect(find.textContaining('Full entry', findRichText: true), findsNothing);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    feed.replace(null);
    await tester.pump();
    next.complete('No longer allowed');
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法查看'), findsOneWidget);
    expect(find.text('2026-12-24'), findsNothing);
    expect(find.byType(MarkdownSliver), findsNothing);
    expect(find.text('关联知识库'), findsNothing);
    expect(find.text('在 Notion 打开'), findsNothing);
  });

  testWidgets('long entries lazily mount blocks and suppress external images',
      (tester) async {
    final feed = await show(tester, _entry());
    feed.text = Future.value('开头<br />接着写\n\n'
        '![img](https://example.invalid/track)\n\n'
        '${'diary **paragraph**\n\n' * 1200}end of entry');
    await tester.tap(find.text('Preview'));
    await tester.pump();
    final image = find.text('在 Notion 查看图片');
    for (var i = 0; i < 160 && image.evaluate().isEmpty; ++i) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    await tester.pump(const Duration(milliseconds: 400));
    expect(image, findsOneWidget);
    expect(find.text('开头\n接着写', findRichText: true), findsWidgets);
    expect(find.textContaining('<br', findRichText: true), findsNothing);
    expect(find.byType(MarkdownBody), findsNothing);
    expect(find.byType(Image), findsNothing);
    expect(
        find.textContaining('paragraph', findRichText: true).evaluate().length,
        inInclusiveRange(1, 90));
    expect(
        find.textContaining('end of entry', findRichText: true), findsNothing);
    feed.replace(null);
    await tester.pumpAndSettle();
    expect(find.textContaining('暂时无法查看'), findsOneWidget);
    expect(find.byType(MarkdownSliver), findsNothing);
  });
}
