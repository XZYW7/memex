import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/ui/core/cards/templates/classic_card.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/timeline/widgets/timeline_card_detail_screen.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Router extends Fake implements MemexRouter {
  String text = '';
  final batches = <List<String>>[];

  @override
  Future<Map<String, dynamic>> readPkmFile(String filePath) async =>
      {'content': text};

  @override
  Future<List<TimelineCardModel>> fetchCardByIds(List<String> ids) async {
    batches.add(ids);
    return [
      for (final id in ids)
        TimelineCardModel(
            id: id,
            timestamp: DateTime.now(),
            tags: const [],
            status: 'completed',
            uiConfigs: const [],
            rawText: 'Card $id'),
    ];
  }
}

class _Observer extends NavigatorObserver {
  Route<dynamic>? pushed;
  @override
  void didPush(Route<dynamic> route, Route<dynamic>? previousRoute) {
    pushed = route;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() => initializeDateFormatting('en'));
  late _Router router;
  late _Observer observer;
  setUp(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
    router = _Router();
    observer = _Observer();
  });

  Future<void> open(WidgetTester tester) async {
    await tester.pumpWidget(Provider<MemexRouter>.value(
      value: router,
      child: MaterialApp(
        navigatorObservers: [observer],
        home: const KnowledgeFilePage(filePath: 'notes.md'),
      ),
    ));
    await tester.pumpAndSettle();
  }

  testWidgets('a large PKM file paints the first section before fetching cards',
      (tester) async {
    router.text = '# first PKM heading\n\n<!-- fact_id: doc-source -->\n\n'
        '${'entry with **detail**\n\n' * 3200}last PKM paragraph';
    await tester.pumpWidget(Provider<MemexRouter>.value(
      value: router,
      child: const MaterialApp(home: KnowledgeFilePage(filePath: 'long.md')),
    ));
    final title = find.textContaining('first PKM heading', findRichText: true);
    for (var attempt = 0;
        attempt < 160 && title.evaluate().isEmpty;
        attempt++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(title, findsWidgets);
    expect(find.textContaining('source 🔗', findRichText: true), findsWidgets);
    expect(find.textContaining('last PKM paragraph', findRichText: true),
        findsNothing);
    expect(router.batches, isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('hides processing markers and opens only canonical diary URLs',
      (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    const id = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    const url = 'https://www.notion.so/$id';
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    router.text = '<!-- memex-pkm:v1 notion:$id $id$id $id$id -->\n'
        'Example\n\n[2026-01-02]($url) · Notion\n<!-- /memex-pkm:v1 -->';
    await open(tester);
    final markdown = tester.widget<MarkdownSliver>(find.byType(MarkdownSliver));
    expect(markdown.data, isNot(contains('memex-pkm')));
    expect(markdown.data, contains('[2026-01-02]($url)'));
    for (final link in [
      'https://www.notion.so.example.org/$id',
      '$url?x=1',
      'file:///tmp/example',
      'javascript:void(0)'
    ]) {
      markdown.onTapLink!('2026-01-02', link, '');
    }
    expect(calls, isEmpty);
    markdown.onTapLink!('2026-01-02', url, '');
    await tester.pump();
    expect(calls, [url]);
    expect(router.batches, isEmpty);
  });

  testWidgets('short files keep selection, styles, download and source links',
      (tester) async {
    router.text = '# Notes\n\nHello <!-- fact_id: abc --> <!--fact_id: abc-->';
    await open(tester);
    final markdown = tester.widget<MarkdownSliver>(find.byType(MarkdownSliver));
    expect(markdown.data,
        '# Notes\n\nHello [source 🔗](fact:abc) [source 🔗](fact:abc)');
    expect(markdown.selectable, isTrue);
    expect(markdown.styleSheet?.h1?.fontSize, 24);
    expect(markdown.styleSheet?.p?.height, 1.8);
    expect(find.byTooltip(UserStorage.l10n.downloadFile), findsOneWidget);
    expect(find.text(UserStorage.l10n.sourceTraceWithCount(1)), findsOneWidget);
    expect(router.batches.single, ['abc']);
    expect(find.text('Card abc'), findsOneWidget);
    // Inspect the pushed route before mounting the real detail screen.
    markdown.onTapLink!('source 🔗', 'fact:abc', '');
    final route = observer.pushed as MaterialPageRoute;
    final detail =
        route.buildContent(tester.element(find.byType(KnowledgeFilePage)));
    expect((detail as TimelineCardDetailScreen).cardId, 'abc');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('one scroll reaches the sources and fetches only nearby batches',
      (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(380, 520);
    addTearDown(tester.view.reset);
    final links = List.generate(25, (i) => '<!-- fact_id: $i -->').join(' ');
    router.text = '${'notes ' * 270}\n\n$links';
    await open(tester);
    expect(find.byType(CustomScrollView), findsOneWidget);
    expect(router.batches, isEmpty);
    expect(find.byType(ClassicCard), findsNothing);

    Future<void> readCard(int id) async {
      await tester.scrollUntilVisible(find.text('Card $id'), 300,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
    }

    await readCard(0);
    expect(router.batches.single, hasLength(12));
    expect(find.byType(ClassicCard).evaluate().length, lessThan(12));
    await readCard(24);
    expect(router.batches.map((batch) => batch.length), [12, 12, 1]);
    expect(find.text('Card 0'), findsNothing);
    expect(find.text('Card 24'), findsOneWidget);
  });
}
