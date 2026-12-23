import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image_picker/image_picker.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memex/data/model/chat_events.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/ui/chat/widgets/agent_chat_dialog.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await initializeDateFormatting('en');
    await UserStorage.initL10n();
  });

  testWidgets('reply streams as plain text and finishes as selectable Markdown',
      (tester) async {
    final events = await _openChat(tester);
    events.add(ChatResponseChunkEvent('turn', '**Answer'));
    await _renderBatch(tester);
    expect(find.text('**Answer'), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);

    events.add(ChatResponseChunkEvent('turn', ' with more text**'));
    await _renderBatch(tester);
    expect(find.text('**Answer with more text**'), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);

    events.add(ChatResponseChunkEvent('turn', '', isDone: true));
    await _renderBatch(tester);
    final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(markdown.data, '**Answer with more text**');
    expect(markdown.selectable, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('closing a stream flushes a buffered final chunk into Markdown',
      (tester) async {
    final events = await _openChat(tester);
    events.add(ChatResponseChunkEvent('turn', '**Last chunk**'));
    await events.close();
    await tester.pump();

    final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(markdown.data, '**Last chunk**');
    expect(markdown.selectable, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a diary citation opens its original Notion page on tap',
      (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    const url = 'https://www.notion.so/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final events = await _openChat(tester);
    events.add(
        ChatResponseChunkEvent('turn', '[2026-01-02]($url)', isDone: true));
    await _renderBatch(tester);
    final md = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    md.onTapLink!('bad', 'https://www.notion.so.example.org/account', '');
    expect(calls, isEmpty);
    md.onTapLink!('2026-01-02', url, '');
    await tester.pump();
    expect(calls, [url]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a long Markdown reply stays intact through a stop event',
      (tester) async {
    final events = await _openChat(tester);
    final text = List.filled(120, '一段 **日记原文** 和后续的内容。').join('\n\n');
    events.add(ChatResponseChunkEvent('turn', text));
    await _renderBatch(tester);
    expect(find.text(text), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);

    events.add(ChatResponseChunkEvent('turn', '\n\n最后一段'));
    events.add(ChatAgentStoppedEvent('turn'));
    await _renderBatch(tester);
    final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(markdown.data, '$text\n\n最后一段');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a long Markdown reply opens formatted with live citations',
      (tester) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    const url = 'https://www.notion.so/aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
    final calls = <String>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call.arguments['url'] as String);
      return true;
    });
    addTearDown(() => messenger.setMockMethodCallHandler(channel, null));
    final events = await _openChat(tester);
    final content = '[Date link]($url)\n\n# First heading\n\n'
        '${'**one** paragraph\n\n' * 700}Last paragraph';
    events.add(ChatResponseChunkEvent('turn', content, isDone: true));
    await _renderBatch(tester);
    await tester.pumpAndSettle();
    final open = find.byKey(const ValueKey('chat_read_full_text'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 450));
    final link = find.text('Date link', findRichText: true);
    for (var i = 0; i < 120 && link.evaluate().isEmpty; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)));
      await tester.pump(const Duration(milliseconds: 20));
    }
    expect(link, findsOneWidget);
    expect(find.text('First heading', findRichText: true), findsOneWidget);
    expect(find.textContaining('Last paragraph', findRichText: true),
        findsNothing);
    await tester.tapAt(tester.getTopLeft(link) + const Offset(8, 8));
    await tester.pump();
    expect(calls, [url]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets(
      'very long replies bound live layout and lazily show the original',
      (tester) async {
    String? copied;
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
      if (call.method == 'Clipboard.setData') {
        copied = (call.arguments as Map)['text'] as String;
      }
      return null;
    });
    addTearDown(
      () => messenger.setMockMethodCallHandler(SystemChannels.platform, null),
    );
    final events = await _openChat(tester);
    final first = 'BEGIN'.padRight(1199, 'x');
    final text = '$first🙂${List.filled(14000, "字").join()}END';
    events.add(ChatResponseChunkEvent('turn', text));
    await _renderBatch(tester);
    expect(find.textContaining('BEGIN'), findsNothing);
    expect(tester.widget<Text>(find.textContaining('END')).data!.length,
        lessThan(512));

    events.add(ChatResponseChunkEvent('turn', ' more', isDone: true));
    await _renderBatch(tester);
    await tester.pumpAndSettle();
    expect(find.textContaining('BEGIN'), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);
    final open = find.byKey(const ValueKey('chat_read_full_text'));
    await tester.ensureVisible(open);
    await tester.tap(open);
    await tester.pumpAndSettle();
    // The emoji straddles a potential split. The reader keeps it intact.
    expect(find.text(first), findsOneWidget);
    expect(find.textContaining('END'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('chat_copy_full_text')));
    await tester.pump();
    expect(copied, '$text more');
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('review after a tool limit sends one read-only turn, no draft',
      (tester) async {
    final router = _RecordingRouter();
    final events =
        await _openChat(tester, router: router, draft: 'private draft');
    events.add(ChatSessionCreatedEvent('original'));
    events.add(ChatAgentStartedEvent('turn'));
    events.add(ChatResponseChunkEvent('turn', 'So far'));
    events.add(ChatAgentStoppedEvent('turn'));
    events.add(ChatErrorEvent('turn', 'Maximum turns reached (80).'));
    await _renderBatch(tester);
    await tester.pumpAndSettle();
    expect(router.sent, isEmpty);
    expect(find.text('So far', findRichText: true), findsOneWidget);

    final review = find.byKey(const ValueKey('chat_review_follow_up'));
    await tester.tap(review);
    await tester.pumpAndSettle();
    final prompt = find.byKey(const ValueKey('chat_follow_up_prompt'));
    expect(tester.widget<TextFormField>(prompt).initialValue,
        isNot(contains('private draft')));
    await tester.tap(find.text(UserStorage.l10n.cancel));
    await tester.pumpAndSettle();
    expect(router.sent, isEmpty);
    expect(find.text('private draft'), findsOneWidget);

    await tester.tap(review);
    await tester.pumpAndSettle();
    await tester.enterText(prompt, 'Finish the explanation.');
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat_send_follow_up')));
    await tester.pumpAndSettle();
    expect(router.sent,
        [('original', 'Finish the explanation.', true, 'read_only')]);
    expect(find.text('private draft'), findsOneWidget);
    expect(review, findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('an interruption cannot resume against a newer turn',
      (tester) async {
    final router = _RecordingRouter();
    final events = await _openChat(tester, router: router);
    events.add(ChatSessionCreatedEvent('original'));
    events.add(ChatAgentStartedEvent('first'));
    events.addError(StateError('Connection closed'));
    await _renderBatch(tester);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('chat_review_follow_up')));
    await tester.pumpAndSettle();
    events.add(ChatAgentStartedEvent('newer'));
    events.add(ChatResponseChunkEvent('newer', 'New reply', isDone: true));
    events.add(ChatAgentStoppedEvent('newer'));
    await _renderBatch(tester);
    await tester.tap(find.byKey(const ValueKey('chat_send_follow_up')));
    await tester.pumpAndSettle();
    expect(router.sent, isEmpty);
    expect(find.byKey(const ValueKey('chat_review_follow_up')), findsNothing);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('stream error keeps the pending reply and displays the error',
      (tester) async {
    final events = await _openChat(tester);
    events.add(ChatResponseChunkEvent('turn', '**Partial answer**'));
    events.addError(StateError('Connection ended'));
    // Deliver both async events, then draw the requested frame without
    // advancing time past the batch timer.
    await tester.pump();
    await tester.pump();

    final markdown = tester.widget<MarkdownBody>(find.byType(MarkdownBody));
    expect(markdown.data, '**Partial answer**');
    expect(find.textContaining('Connection ended'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('expanding a live thought shows text, then renders Markdown',
      (tester) async {
    final events = await _openChat(tester);
    events.add(ChatThoughtChunkEvent('**Thinking'));
    await _renderBatch(tester);
    final toggle = find.byKey(const ValueKey('agent_chat_process_toggle'));
    await tester.tap(toggle);
    await tester.pump();
    expect(find.text('**Thinking'), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);

    events.add(ChatThoughtChunkEvent(' finished**'));
    await _renderBatch(tester);
    expect(find.text('**Thinking finished**'), findsOneWidget);
    expect(find.byType(MarkdownBody), findsNothing);

    events.add(ChatResponseChunkEvent('turn', 'Reply', isDone: true));
    await _renderBatch(tester);
    await tester.pumpAndSettle();
    await tester.ensureVisible(toggle);
    await tester.pump();
    await tester.tap(toggle);
    await tester.pump();
    expect(
      find.byWidgetPredicate(
        (widget) =>
            widget is MarkdownBody && widget.data == '**Thinking finished**',
      ),
      findsOneWidget,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}

class _RecordingRouter extends Fake implements MemexRouter {
  final sent = <(String?, String, bool, String)>[];

  @override
  Stream<ChatEvent> sendMessage(
    String message, {
    String? sessionId,
    String? requestId,
    String? agentName,
    String? scene,
    String? sceneId,
    List<Map<String, String>>? refs,
    List<XFile> images = const [],
    Map<String, String>? imageOriginalFilenames,
    bool isQuickQuery = false,
    String runMode = 'auto',
  }) {
    expect(images, isEmpty);
    expect(refs, isNull);
    sent.add((sessionId, message, isQuickQuery, runMode));
    return const Stream.empty();
  }
}

Future<StreamController<ChatEvent>> _openChat(
  WidgetTester tester, {
  MemexRouter? router,
  String? draft,
}) async {
  final events = StreamController<ChatEvent>();
  addTearDown(() async {
    if (!events.isClosed) await events.close();
  });
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: AgentChatDialog(
        chatEventsForTesting: events.stream,
        routerForTesting: router,
        initialDraftText: draft,
      ),
    ),
  ));
  await tester.pumpAndSettle();
  return events;
}

Future<void> _renderBatch(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 40));
}
