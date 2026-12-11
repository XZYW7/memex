import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/ui/core/widgets/html_webview_card.dart';

void main() {
  testWidgets('Windows renders readable HTML without a WebView plugin',
      (tester) async {
    var taps = 0;

    Future<void> render(String content) => tester.pumpWidget(MaterialApp(
          home: Scaffold(
            body: HtmlWebViewCard(
              html: content,
              onContentTap: () => taps++,
            ),
          ),
        ));

    await render('''
      <style>.card { color: brown; }</style>
      <h2>Day &amp; Night</h2><p>One<br>two</p>
      <script>shouldNotAppear();</script>
      <span hidden>hidden content</span>
    ''');
    final preview = find.text('Day & Night\nOne\ntwo', findRichText: true);
    expect(preview, findsOneWidget);
    await tester.tap(preview);
    expect(taps, 1);

    await render('<p>Updated preview</p>');
    expect(find.text('Updated preview'), findsOneWidget);
    expect(tester.takeException(), isNull);
  }, variant: TargetPlatformVariant({TargetPlatform.windows}));
}
