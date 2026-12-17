import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memex/data/model/chat_events.dart';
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

Future<StreamController<ChatEvent>> _openChat(WidgetTester tester) async {
  final events = StreamController<ChatEvent>();
  addTearDown(() async {
    if (!events.isClosed) await events.close();
  });
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Scaffold(
      body: AgentChatDialog(chatEventsForTesting: events.stream),
    ),
  ));
  await tester.pumpAndSettle();
  return events;
}

Future<void> _renderBatch(WidgetTester tester) async {
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 40));
}
