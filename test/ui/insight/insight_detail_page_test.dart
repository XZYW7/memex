import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/get_knowledge_insight_detail.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/insight_detail_model.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/insight/widgets/insight_detail_page.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../../helpers/bundled_test_fonts.dart';

class _Router extends Fake implements MemexRouter {
  final opened = <String>[];
  @override
  Future<Map<String, dynamic>> readPkmFile(String filePath) async {
    opened.add(filePath);
    return {'content': 'Walk notes'};
  }
}

void main() {
  setUpAll(loadBundledTestFonts);
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserStorage.initL10n();
  });

  Future<void> pumpInsight(
    WidgetTester tester, {
    required String content,
    bool native = false,
    List<RelatedCardModel> relatedCards = const [],
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: InsightDetailPage(
          id: 'insight',
          detailLoader: (id) async => InsightDetailModel(
            insight: InsightMetadataModel(
              id: id,
              title: 'Review',
              icon: '',
              type: 'default',
            ),
            content: content,
            analysis: '',
            widgetType: native ? 'native' : null,
            widgetTemplate: native ? 'highlight_card_v1' : null,
            widgetData: native ? {'quote_content': 'Opening quote'} : null,
            relatedCards: relatedCards,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  testWidgets('plain insight scrolls to its footer below a fixed header',
      (tester) async {
    await pumpInsight(tester, content: '# Review\n\n${'Insight text. ' * 210}');

    final body = find.byType(MarkdownSliver);
    final markdown = tester.widget<MarkdownSliver>(body);
    expect(markdown.softLineBreak, isTrue);
    expect(markdown.styleSheet?.p?.fontSize, 17);
    expect(find.text('Review', findRichText: true), findsOneWidget);
    expect(
        tester
            .widget<CustomScrollView>(find.byType(CustomScrollView))
            .shrinkWrap,
        isFalse);

    final title = find.text(UserStorage.l10n.aiInsightDetail);
    final titleOffset = tester.getTopLeft(title);
    final position = Scrollable.of(tester.element(body)).position;
    expect(position.maxScrollExtent, greaterThan(0));
    position.jumpTo(position.maxScrollExtent);
    await tester.pumpAndSettle();
    expect(find.text(UserStorage.l10n.noRelatedRecords).hitTestable(),
        findsOneWidget);
    expect(tester.getTopLeft(title), titleOffset);
  });

  testWidgets('native insight, comment and related records share one viewport',
      (tester) async {
    await pumpInsight(
      tester,
      native: true,
      content: '**Comment**\n\n${'Observation. ' * 200}',
      relatedCards: [
        for (var index = 0; index < 24; index++)
          RelatedCardModel(
            id: 'card-$index',
            createdAt: index,
            uiConfigs: [
              UiConfig(templateId: 'snippet', data: {'text': 'Related $index'}),
            ],
          ),
      ],
    );
    expect(find.text('Opening quote'), findsOneWidget);
    expect(find.byIcon(Icons.auto_awesome), findsOneWidget);
    expect(find.text('Comment', findRichText: true), findsOneWidget);
    final comment = tester.widget<MarkdownSliver>(
      find.descendant(
        of: find.byType(SliverCrossAxisGroup),
        matching: find.byType(MarkdownSliver),
      ),
    );
    expect(comment.styleSheet?.p?.fontSize, 14);
    expect(comment.softLineBreak, isTrue);
    expect(find.byType(CustomScrollView), findsOneWidget);

    final lastCard = find.text('Related 23', findRichText: true);
    expect(lastCard, findsNothing);
    await tester.scrollUntilVisible(lastCard, 350,
        scrollable: find.byType(Scrollable).first);
    await tester.pumpAndSettle();
    expect(lastCard.hitTestable(), findsOneWidget);
  });

  testWidgets('a note-only insight opens its verified local source',
      (tester) async {
    final router = _Router();
    await tester.pumpWidget(Provider<MemexRouter>.value(
      value: router,
      child: MaterialApp(
        home: InsightDetailPage(
          id: 'review',
          detailLoader: (id) async => InsightDetailModel(
            insight: InsightMetadataModel(
              id: id,
              title: 'Review',
              icon: '',
              type: 'default',
            ),
            content: 'Overview',
            analysis: '',
            relatedCards: const [],
            relatedPkm: const ['Areas/Walking.md', 'Projects/Walking.md'],
          ),
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text(UserStorage.l10n.insightSourceNotes), findsOneWidget);
    expect(find.text(UserStorage.l10n.noRelatedRecords), findsNothing);
    expect(find.text('Walking'), findsNWidgets(2));
    expect(router.opened, isEmpty);
    await tester.tap(find.text('Projects'));
    await tester.pumpAndSettle();
    expect(find.byType(KnowledgeFilePage), findsOneWidget);
    expect(router.opened, ['Projects/Walking.md']);
  });

  testWidgets('shows friendly message for missing insight links',
      (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: InsightDetailPage(
          id: 'missing-insight',
          detailLoader: (_) async {
            throw KnowledgeInsightNotFoundException('missing-insight');
          },
        ),
      ),
    );

    await tester.pumpAndSettle();

    expect(
      find.text(
        'This insight is still being generated or was updated. Refresh insights and try again later.',
      ),
      findsWidgets,
    );
    expect(
        find.textContaining('Knowledge insight card not found'), findsNothing);
  });
}
