import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/event_bus_service.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/domain/models/knowledge_insight_card.dart';
import 'package:memex/domain/models/persona_chat.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/domain/models/tag_model.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/ui/character/view_models/persona_avatar_viewmodel.dart';
import 'package:memex/ui/core/cards/card_action_notification.dart';
import 'package:memex/ui/insight/view_models/insight_viewmodel.dart';
import 'package:memex/ui/insight/widgets/insight_screen.dart';
import 'package:memex/ui/timeline/view_models/diary_feed_viewmodel.dart';
import 'package:memex/ui/timeline/view_models/timeline_viewmodel.dart';
import 'package:memex/ui/timeline/widgets/diary_timeline_entry.dart';
import 'package:memex/ui/timeline/widgets/timeline_screen.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Router extends Fake implements MemexRouter {
  final changes = StreamController<DiaryStatus>.broadcast();
  int syncRequests = 0;
  DiaryFeed feed = const DiaryFeed(connected: true, items: [
    DiaryFeedItem(
      id: 'day',
      date: '2026-12-23',
      shared: true,
      preview: 'A newer entry',
      session: Object(),
    ),
  ]);

  @override
  Stream<DiaryStatus> get notionDiaryChanges => changes.stream;
  @override
  Stream<PkmProgress> get pkmProcessingChanges => const Stream.empty();
  @override
  Stream<PkmStructureProgress> get pkmStructureChanges => const Stream.empty();
  @override
  Future<Result<DiaryFeed>> fetchDiaryFeed({bool includePkm = true}) async =>
      Ok(feed);
  @override
  Future<Result<DiaryStatus>> refreshNotionDiary(
      {bool automatic = false}) async {
    syncRequests++;
    return const Ok(DiaryStatus(shared: 'test', ready: 1, total: 1));
  }

  @override
  Future<Result<PersonaAvatarSummary>> loadPersonaAvatarSummary() async =>
      const Ok(PersonaAvatarSummary(character: null, unreadCount: 0));
  @override
  Future<Result<List<KnowledgeInsightCard>>> fetchKnowledgeInsights() async =>
      const Error('offline');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('zh'));

  late _Router router;
  late List<String?> queries;
  setUp(() async {
    EventBusService.instance.clearHandlers();
    SharedPreferences.setMockInitialValues({'language': 'zh'});
    await UserStorage.initL10n();
    router = _Router();
    queries = [];
  });
  tearDown(() async {
    await router.changes.close();
    EventBusService.instance.clearHandlers();
  });

  // Home includes ongoing animations. Only wait for the page transition,
  // the selected chip's scroll animation and deferred page mounting.
  Future<void> pumpPage(WidgetTester tester) async {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 600));
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pump();
  }

  Future<void> pumpHome(WidgetTester tester) async {
    final diary = DiaryFeedViewModel(router: router);
    final timeline = TimelineViewModel.forTest(
      diaryFeed: diary,
      fetchTags: () async =>
          Ok([TagModel(name: 'Knowledge'), TagModel(name: 'diary')]),
      fetchTimelineCards: ({
        int page = 1,
        int limit = TimelineViewModel.pageLimit,
        List<String>? tags,
        DateTime? dateFrom,
        DateTime? dateTo,
      }) async {
        queries.add(tags?.single);
        return Ok([
          TimelineCardModel(
            id: 'memo',
            timestamp: DateTime(2026, 9, 30, 23, 59),
            status: 'completed',
            tags: const ['Knowledge', 'diary'],
            uiConfigs: const [
              UiConfig(templateId: 'classic_card', data: {'content': 'Memo'}),
            ],
          ),
        ]);
      },
    );
    final insight = InsightViewModel(router: router);
    final persona = PersonaAvatarViewModel(router: router);
    addTearDown(timeline.dispose);
    addTearDown(insight.dispose);
    addTearDown(persona.dispose);
    diary.init();
    await timeline.refresh();
    await tester.pumpWidget(MaterialApp(
      home: Scaffold(
        body: TimelineScreen(
          viewModel: timeline,
          insightViewModel: insight,
          personaAvatarViewModel: persona,
          onInputTap: () {},
        ),
      ),
    ));
    await pumpPage(tester);
  }

  final diary = find.byType(DiaryTimelineEntry);
  final card = find.byType(TimelineEntryItem);
  final pages = find.byType(PageView);
  Finder chip(String name) => find.descendant(
        of: find.byType(TimelineFilterBar),
        matching: find.text(name),
      );

  testWidgets('newer diaries precede cards and disappear on disconnection',
      (tester) async {
    await pumpHome(tester);
    expect(tester.getTopLeft(diary).dy, lessThan(tester.getTopLeft(card).dy));
    router.feed = const DiaryFeed();
    router.changes.add(const DiaryStatus());
    await pumpPage(tester);
    expect(diary, findsNothing);
    expect(card, findsOneWidget);
    expect(queries, [null]);
  });

  testWidgets('diary pull refreshes Notion without requesting cards',
      (tester) async {
    await pumpHome(tester);
    await tester.tap(chip('日记'));
    await pumpPage(tester);
    expect(router.syncRequests, 0);
    await tester.drag(diary, const Offset(0, 360));
    await pumpPage(tester);
    expect(router.syncRequests, 1);
    expect(queries, [null]);
  });

  testWidgets('feed tabs, swipes and card actions share the same page order',
      (tester) async {
    await pumpHome(tester);
    final chips = find.descendant(
      of: find.byType(TimelineFilterBar),
      matching: find.byType(Text),
    );
    expect(tester.widgetList<Text>(chips).map((text) => text.data),
        ['全部', '日记', '卡片', '洞察', 'Knowledge', 'diary']);

    await tester.tap(chip('日记'));
    await pumpPage(tester);
    expect(diary, findsOneWidget);
    expect(card, findsNothing);

    await tester.drag(pages, Offset(-tester.getSize(pages).width * .75, 0));
    await pumpPage(tester);
    expect(diary, findsNothing);
    expect(card, findsOneWidget);
    expect(queries.whereType<String>(), isEmpty);

    const CardActionNotification({'action': 'filter_tag', 'tag': 'diary'})
        .dispatch(tester.element(card));
    await pumpPage(tester);
    expect(tester.widget<PageView>(pages).controller!.page, 5);
    expect(queries.last, 'diary');
    expect(diary, findsNothing);
    expect(card, findsOneWidget);

    await tester.tap(chip('Knowledge'));
    await pumpPage(tester);
    expect(tester.widget<PageView>(pages).controller!.page, 4);
    expect(queries.last, 'Knowledge');
    expect(diary, findsNothing);

    await tester.tap(chip('洞察'));
    await pumpPage(tester);
    expect(find.byType(InsightScreen), findsOneWidget);
    expect(diary, findsNothing);
    expect(card, findsNothing);

    await tester.tap(chip('全部'));
    await pumpPage(tester);
    expect(queries.last, isNull);
    expect(diary, findsOneWidget);
    expect(card, findsOneWidget);
  });
}
