import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/domain/models/card_detail_model.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/timeline/widgets/timeline_card_detail_screen.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  group('long card detail', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      await UserStorage.initL10n();
    });

    const open = ValueKey('markdown_open_full');
    final source =
        '## Raw heading\n\n${'A **bold** entry.\n\n' * 1600}End of note';
    Future<void> pumpSliver(WidgetTester tester, Widget sliver) =>
        tester.pumpWidget(MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: CustomScrollView(slivers: [sliver])),
        ));

    testWidgets(
        'keeps original markers and tappable tags outside the full record',
        (tester) async {
      String? tappedTag;
      final detail =
          _detail(rawContent: source, uiConfigs: const [], tags: const ['Day']);
      await pumpSliver(
          tester,
          SliverToBoxAdapter(
            child: TimelineCardDetailBodySection(
                detail: detail, onTagTap: (tag) => tappedTag = tag),
          ));

      final preview = tester
          .widget<AdaptiveMarkdownBody>(find.byType(AdaptiveMarkdownBody));
      expect(preview.data, source);
      expect(preview.plainText, isTrue);
      expect(find.textContaining('## Raw heading', findRichText: true),
          findsOneWidget);
      expect(
          find.textContaining('End of note', findRichText: true), findsNothing);
      final tag = find.textContaining('#Day', findRichText: true);
      await tester.ensureVisible(tag);
      await tester.pumpAndSettle();
      await tester.tap(tag);
      expect(tappedTag, 'Day');
      final button = find.byKey(open);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pumpAndSettle();
      expect(find.byType(MarkdownReaderPage), findsOneWidget);
      expect(find.byType(TimelineCardDetailBodySection), findsNothing);
      expect(find.textContaining('## Raw heading', findRichText: true),
          findsOneWidget);
      expect(find.textContaining('#Day', findRichText: true), findsNothing);
    });

    testWidgets(
        'only visible comments are built and reading a long one does not reply',
        (tester) async {
      final comments = List.generate(
          100,
          (i) => Comment(
                id: 'comment-$i',
                content: i == 0 ? source : 'Comment $i',
                isAi: true,
                timestamp: 1700000000 + i,
              ));
      final detail = _detail(rawContent: '', uiConfigs: const []).copyWith(
        insight:
            InsightData(text: '', relatedCards: const [], comments: comments),
      );
      String? reply;
      await pumpSliver(
          tester,
          TimelineCardDetailComments(
            detail: detail,
            showInsightText: true,
            userName: 'Reader',
            onReply: (id, _) => reply = id,
            onCharacterTap: (_) {},
          ));
      expect(
          find.textContaining('Comment 99', findRichText: true), findsNothing);
      final button = find.byKey(open);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(MarkdownReaderPage), findsOneWidget);
      expect(reply, isNull);
      Navigator.of(tester.element(find.byType(MarkdownReaderPage))).pop();
      await tester.pumpAndSettle();
      final next = find.text('Comment 1', findRichText: true);
      await tester.scrollUntilVisible(next, 150,
          scrollable: find.byType(Scrollable).first);
      await tester.pumpAndSettle();
      await tester.tap(next);
      expect(reply, 'comment-1');
    });
  });

  testWidgets('ignores structured card content and preserves raw fact text',
      (tester) async {
    final detail = _detail(
      rawContent: '## 晚餐记录\n- 家常菜\n- 太顺杨梅',
      uiConfigs: const [
        UiConfig(
          templateId: 'article',
          data: {
            'title': '端午的温馨家常晚餐和太顺杨梅',
            'body': '一家人吃了家常晚餐，还尝到了太顺杨梅。',
          },
        ),
      ],
      tags: const ['Visual'],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineCardDetailBodySection(detail: detail),
        ),
      ),
    );

    expect(
      find.textContaining('## 晚餐记录', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('- 家常菜', findRichText: true), findsOneWidget);
    expect(find.textContaining('#Visual', findRichText: true), findsOneWidget);
    expect(find.byType(SelectionArea), findsOneWidget);
    expect(find.text('端午的温馨家常晚餐和太顺杨梅'), findsNothing);
    expect(find.text('一家人吃了家常晚餐，还尝到了太顺杨梅。'), findsNothing);
  });

  testWidgets('preserves raw fact markdown markers as plain text',
      (tester) async {
    final detail = _detail(
      rawContent: '## 晚餐记录\n- 家常菜\n- 太顺杨梅',
      uiConfigs: const [],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineCardDetailBodySection(detail: detail),
        ),
      ),
    );

    expect(
      find.textContaining('## 晚餐记录', findRichText: true),
      findsOneWidget,
    );
    expect(find.textContaining('- 家常菜', findRichText: true), findsOneWidget);
    expect(find.text('晚餐记录'), findsNothing);
  });

  testWidgets('ignores legacy html config and renders raw fact',
      (tester) async {
    final detail = _detail(
      rawContent: '普通正文',
      uiConfigs: const [
        UiConfig(templateId: 'legacy_html', data: {'html': ''}),
      ],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineCardDetailBodySection(detail: detail),
        ),
      ),
    );

    expect(find.text('普通正文'), findsOneWidget);
  });

  testWidgets('keeps tag taps working when content is selectable',
      (tester) async {
    String? tappedTag;
    final detail = _detail(
      rawContent: '',
      uiConfigs: const [],
      tags: const ['Visual'],
    );

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineCardDetailBodySection(
            detail: detail,
            onTagTap: (tag) => tappedTag = tag,
          ),
        ),
      ),
    );

    await tester.tap(find.textContaining('#Visual', findRichText: true));

    expect(tappedTag, 'Visual');
  });
}

CardDetailModel _detail({
  required String rawContent,
  required List<UiConfig> uiConfigs,
  List<String> tags = const [],
}) {
  return CardDetailModel(
    id: '2026/06/20.md#ts_2',
    title: '端午的温馨家常晚餐和太顺杨梅',
    timestamp: DateTime(2026, 6, 20),
    address: '',
    tags: tags,
    rawContent: rawContent,
    insight: InsightData(
      text: '',
      relatedCards: const [],
      comments: const [],
    ),
    assets: const [],
    uiConfigs: uiConfigs,
  );
}
