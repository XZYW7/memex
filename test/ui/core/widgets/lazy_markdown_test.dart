import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

Finder _text(String text) => find.textContaining(text, findRichText: true);

Future<void> _waitForParse(WidgetTester tester) async {
  for (var i = 0; i < 150; ++i) {
    if (find.byType(CircularProgressIndicator).evaluate().isEmpty) return;
    await tester
        .runAsync(() => Future<void>.delayed(const Duration(milliseconds: 20)));
    await tester.pump(const Duration(milliseconds: 20));
  }
  fail('The parser did not finish');
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
  });

  testWidgets(
      'a 5000-paragraph file mounts only the viewport and preserves end links',
      (tester) async {
    final content = List.generate(
            5000, (i) => 'Paragraph $i with **formatted text** in this test.')
        .join('\n\n');
    final source = '[First][id]\n\n$content\n\nLast block\n\n[id]: fact:007';
    final controller = ScrollController();
    addTearDown(controller.dispose);
    String? href;
    await tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: CustomScrollView(
      controller: controller,
      slivers: [
        MarkdownSliver(data: source, onTapLink: (_, url, __) => href = url),
      ],
    ))));
    await _waitForParse(tester);
    expect(find.byType(MarkdownBody), findsNothing);
    expect(_text('First'), findsOneWidget);
    expect(_text('formatted text').evaluate().length, inInclusiveRange(1, 80));
    expect(_text('**formatted text**'), findsNothing);
    expect(_text('Last block'), findsNothing);
    final link = tester.getTopLeft(_text('First'));
    await tester.tapAt(link + const Offset(8, 8));
    await tester.pump();
    expect(href, 'fact:007');
    await tester.fling(
        find.byType(CustomScrollView), const Offset(0, -1200), 2200);
    await tester.pumpAndSettle();
    expect(controller.offset, greaterThan(500));
    expect(_text('First'), findsNothing);
    expect(_text('formatted text').evaluate().length, lessThan(100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('long tables, lists and fences create only visible sections',
      (tester) async {
    final rows = List.generate(500, (i) => '| row$i | 28 |\n').join();
    final data = '| Name | N |\n| --- | --- |\n$rows';
    Future<void> show(String text) async {
      await tester.pumpWidget(MaterialApp(
          home: Scaffold(
              body: CustomScrollView(
                  slivers: [MarkdownSliver(data: text, selectable: true)]))));
      await _waitForParse(tester);
      expect(tester.takeException(), isNull);
    }

    await show(data);
    expect(find.byType(Table).evaluate().length, inInclusiveRange(1, 6));
    expect(_text('row499'), findsNothing);
    final items = List.generate(1200, (i) => '$i. test item $i\n').join();
    await show(items);
    expect(_text('test item 0'), findsWidgets);
    expect(_text('test item 1199'), findsNothing);
    final code = '~~~\nstart here\n' + '# line\n' * 3000 + 'end here\n~~~';
    await show(code);
    expect(_text('start here'), findsWidgets);
    expect(_text('end here'), findsNothing);
  });

  testWidgets('reader toggles source and copies the exact unmodified file',
      (tester) async {
    String? clipboard;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData')
        clipboard = call.arguments['text'] as String;
      return null;
    });
    addTearDown(() =>
        messenger.setMockMethodCallHandler(SystemChannels.platform, null));
    final source = '# Heading\r\n\r\n' + 'Text with **bold**.\r\n\r\n' * 1000;
    await tester
        .pumpWidget(MaterialApp(home: MarkdownReaderPage(data: source)));
    await _waitForParse(tester);
    expect(_text('Heading'), findsOneWidget);
    expect(_text('# Heading'), findsNothing);
    final toggle = find.byKey(const ValueKey('markdown_toggle_source'));
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(_text('# Heading'), findsWidgets);
    await tester.tap(toggle);
    await tester.pumpAndSettle();
    expect(_text('# Heading'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('markdown_copy_full')));
    await tester.pump();
    expect(clipboard, source);
  });

  testWidgets('a stale worker result cannot replace the next document',
      (tester) async {
    Widget page(String text) => MaterialApp(
            home: Scaffold(
                body: CustomScrollView(slivers: [
          MarkdownSliver(data: text),
        ])));
    await tester.pumpWidget(page('old text\n\n' * 7000));
    await tester.pumpWidget(page('new **document**'));
    await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)));
    await tester.pumpAndSettle();
    expect(_text('new document'), findsOneWidget);
    expect(_text('old text'), findsNothing);
  });
}
