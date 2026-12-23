import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/date_symbol_data_local.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/character_emoji.dart';
import 'package:memex/domain/models/character_message.dart';
import 'package:memex/domain/models/persona_chat.dart';
import 'package:memex/ui/character/view_models/persona_chat_viewmodel.dart';
import 'package:memex/ui/character/widgets/persona_chat_screen.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _OfflineRouter extends Fake implements MemexRouter {}

class _PreviewThread extends PersonaChatViewModel {
  _PreviewThread(String text, bool fromCharacter)
      : super(router: _OfflineRouter(), initialCharacterId: 'test') {
    isLoading = false;
    hasMoreHistory = false;
    messages = [
      PersonaChatMessageModel(
        id: 1,
        characterId: 'test',
        isFromCharacter: fromCharacter,
        content: text,
        isRead: true,
        timestamp: DateTime.now(),
        messageType: PersonaChatMessageTypes.text,
        origin: 'test',
      ),
    ];
  }

  @override
  Future<void> init() async {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('long chat messages', () {
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({'language': 'en'});
      await UserStorage.initL10n();
      await initializeDateFormatting('en');
    });
    for (final fromCharacter in [true, false]) {
      final sender = fromCharacter ? 'character' : 'user';
      testWidgets('$sender bubble opens complete text using the reader theme',
          (tester) async {
        final source = '## Heading\n\n${'**entry**\n\n' * 800}Final paragraph';
        await tester.pumpWidget(MaterialApp(
          home: PersonaChatScreen(
              viewModel: _PreviewThread(source, fromCharacter)),
        ));
        expect(find.textContaining('Final paragraph', findRichText: true),
            findsNothing);
        final button = find.byKey(const ValueKey('markdown_open_full'));
        await tester.ensureVisible(button);
        await tester.pump();
        await tester.tap(button);
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 400));
        final page =
            tester.widget<MarkdownReaderPage>(find.byType(MarkdownReaderPage));
        expect(page.data, source);
        expect(page.styleSheet, isNull);
        expect(page.initialSource, !fromCharacter);
      });
    }
  });

  test('loading older chat does not request an automatic bottom scroll', () {
    expect(
      shouldAutoScrollPersonaChat(
        previousCharacterId: 'yaoyao',
        currentCharacterId: 'yaoyao',
        previousNewestMessageId: 9,
        currentNewestMessageId: 9,
      ),
      isFalse,
    );
    expect(
      shouldAutoScrollPersonaChat(
        previousCharacterId: 'yaoyao',
        currentCharacterId: 'yaoyao',
        previousNewestMessageId: 9,
        currentNewestMessageId: 10,
      ),
      isTrue,
    );
  });

  Widget buildSubject({
    required TextEditingController controller,
    required FocusNode focusNode,
    required VoidCallback onSend,
  }) {
    return MaterialApp(
      home: Scaffold(
        body: PersonaChatInputBar(
          controller: controller,
          focusNode: focusNode,
          onSend: onSend,
          hintText: 'Message...',
        ),
      ),
    );
  }

  testWidgets('send button is disabled until the user enters text',
      (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    var sends = 0;
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(buildSubject(
      controller: controller,
      focusNode: focusNode,
      onSend: () => sends++,
    ));

    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    expect(sends, 0);

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();

    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    expect(sends, 1);
  });

  testWidgets('input remains enabled for consecutive sends', (tester) async {
    final controller = TextEditingController(text: 'hello');
    final focusNode = FocusNode();
    var sends = 0;
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(buildSubject(
      controller: controller,
      focusNode: focusNode,
      onSend: () => sends++,
    ));

    final textField = tester.widget<TextField>(find.byType(TextField));
    expect(textField.enabled, isNot(false));

    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    expect(sends, 1);

    await tester.enterText(find.byType(TextField), 'another message');
    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();
    expect(sends, 2);
  });

  testWidgets('sending keeps the input focused for the next message',
      (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    var sends = 0;
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(buildSubject(
      controller: controller,
      focusNode: focusNode,
      onSend: () {
        sends++;
        controller.clear();
      },
    ));

    await tester.tap(find.byType(TextField));
    await tester.enterText(find.byType(TextField), 'hello');
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    await tester.tap(find.bySemanticsLabel('Send message'));
    await tester.pump();

    expect(sends, 1);
    expect(controller.text, isEmpty);
    expect(focusNode.hasFocus, isTrue);
  });

  testWidgets('tapping the message area dismisses the input focus',
      (tester) async {
    final controller = TextEditingController();
    final focusNode = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focusNode.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Column(
            children: [
              TextField(
                controller: controller,
                focusNode: focusNode,
              ),
              Expanded(
                child: PersonaChatKeyboardDismissRegion(
                  focusNode: focusNode,
                  child: const SizedBox.expand(),
                ),
              ),
            ],
          ),
        ),
      ),
    );

    await tester.tap(find.byType(TextField));
    await tester.pump();
    expect(focusNode.hasFocus, isTrue);

    await tester.tap(find.byType(PersonaChatKeyboardDismissRegion));
    await tester.pump();
    expect(focusNode.hasFocus, isFalse);
  });

  testWidgets('supported emoji uses the Fluent 3D asset', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PersonaChatEmojiGlyph(emoji: '😊'),
        ),
      ),
    );

    final image = tester.widget<Image>(
      find.descendant(
        of: find.byType(PersonaChatEmojiGlyph),
        matching: find.byType(Image),
      ),
    );
    expect(
      (image.image as AssetImage).assetName,
      'assets/fluent_emoji/smiling_face_with_smiling_eyes_3d.png',
    );
    expect(image.width, 36);
    expect(image.height, 36);
    final semantics = tester.widget<Semantics>(
      find.byWidgetPredicate(
        (widget) =>
            widget is Semantics &&
            widget.properties.label == 'Emoji message: 😊',
      ),
    );
    expect(semantics.properties.label, 'Emoji message: 😊');
    expect(semantics.properties.image, isTrue);
  });

  testWidgets('unsupported emoji falls back to a smaller system glyph',
      (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: PersonaChatEmojiGlyph(emoji: '🙂🙂'),
        ),
      ),
    );

    final text = tester.widget<Text>(find.text('🙂🙂'));
    expect(text.style?.fontSize, 32);
    expect(find.byType(Image), findsNothing);
  });

  testWidgets('every protocol emoji has a bundled Fluent asset',
      (tester) async {
    for (final emoji in CharacterEmoji.values) {
      final data = await rootBundle.load(
        'assets/fluent_emoji/${emoji.assetFileName}',
      );
      expect(data.lengthInBytes, greaterThan(0), reason: emoji.agentId);
    }
  });

  test('reversed chat list reserves index zero for the typing indicator', () {
    expect(
      personaChatMessageIndexForReversedList(
        listIndex: 1,
        extraItems: 1,
      ),
      0,
    );
    expect(
      personaChatMessageIndexForReversedList(
        listIndex: 0,
        extraItems: 0,
      ),
      0,
    );
  });

  test('marks chat read after open even without a scroll client', () async {
    final events = <String>[];

    await markPersonaChatReadAfterOpen(
      hasScrollClients: false,
      scrollToLatest: () async => events.add('scroll'),
      markRead: () async => events.add('read'),
    );

    expect(events, ['read']);
  });

  test('scrolls to latest then marks chat read when a client is attached',
      () async {
    final events = <String>[];

    await markPersonaChatReadAfterOpen(
      hasScrollClients: true,
      scrollToLatest: () async => events.add('scroll'),
      markRead: () async => events.add('read'),
    );

    expect(events, ['scroll', 'read']);
  });
}
