import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/ui/core/cards/templates/textual/article_card.dart';
import 'package:memex/ui/core/cards/templates/textual/snippet_card.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
  });

  Future<void> pumpCard(WidgetTester tester, Widget card) => tester.pumpWidget(
        MaterialApp(
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: Scaffold(body: SingleChildScrollView(child: card)),
        ),
      );

  const open = ValueKey('markdown_open_full');
  final long = '## 开头\n\n${'A **short** paragraph.\n\n' * 1500}最后一段';

  for (final article in [true, false]) {
    final name = article ? 'article' : 'snippet';
    testWidgets(
        '$name previews long Markdown and opens the reader without triggering the card tap',
        (tester) async {
      var taps = 0;
      void onTap() => taps++;
      await pumpCard(
        tester,
        article
            ? ArticleCard(data: {'title': 'Sample', 'body': long}, onTap: onTap)
            : SnippetCard(data: {
                'text': long,
                'tags': const ['sample']
              }, onTap: onTap),
      );

      final button = find.byKey(open);
      expect(button, findsOneWidget);
      expect(find.textContaining('最后一段', findRichText: true), findsNothing);
      final label = find.text(article ? 'Sample' : '#sample');
      expect(label, findsOneWidget);
      await tester.ensureVisible(button);
      await tester.pumpAndSettle();
      await tester.tap(button);
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(MarkdownReaderPage), findsOneWidget);
      expect(taps, 0);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.ensureVisible(label);
      await tester.pumpAndSettle();
      await tester.tap(label);
      expect(taps, 1);
    });
  }

  testWidgets('short snippets retain inline Markdown, line breaks and style',
      (tester) async {
    await pumpCard(
      tester,
      const SnippetCard(data: {'text': '**bold**\nnext line', 'style': 'mono'}),
    );
    expect(find.byKey(open), findsNothing);
    expect(find.textContaining('bold', findRichText: true), findsOneWidget);
    expect(find.textContaining('**bold**', findRichText: true), findsNothing);
    final body = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(body.softLineBreak, isTrue);
    expect(body.styleSheet?.p?.fontFamily, 'monospace');
  });
}
