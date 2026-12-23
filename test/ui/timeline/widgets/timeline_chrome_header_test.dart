import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/data/services/event_bus_service.dart';
import 'package:memex/ui/character/view_models/persona_avatar_viewmodel.dart';
import 'package:memex/ui/core/widgets/memex_brand_title.dart';
import 'package:memex/ui/insight/view_models/insight_viewmodel.dart';
import 'package:memex/ui/timeline/view_models/timeline_viewmodel.dart';
import 'package:memex/ui/timeline/widgets/timeline_screen.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() async {
    EventBusService.instance.clearHandlers();
    SharedPreferences.setMockInitialValues({'language': 'en'});
    await UserStorage.initL10n();
  });

  tearDown(EventBusService.instance.clearHandlers);

  Future<TimelineViewModel> pumpTimeline(
    WidgetTester tester, {
    VoidCallback? onWriteDiary,
    VoidCallback? onInputTap,
  }) async {
    final timeline = TimelineViewModel.forTest(autoLoad: false);
    final insight = InsightViewModel(router: MemexRouter());
    final persona = PersonaAvatarViewModel(router: MemexRouter());
    addTearDown(timeline.dispose);
    addTearDown(insight.dispose);
    addTearDown(persona.dispose);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: TimelineScreen(
            viewModel: timeline,
            insightViewModel: insight,
            personaAvatarViewModel: persona,
            onInputTap: onInputTap ?? () {},
            diaryEditor: (context, {required router}) async {
              expect(router, same(MemexRouter()));
              onWriteDiary?.call();
            },
          ),
        ),
      ),
    );
    return timeline;
  }

  testWidgets('chrome header stays mounted when the timeline list notifies',
      (tester) async {
    final timeline = await pumpTimeline(tester);
    final title = find.byType(MemexBrandTitle);
    final mountedTitle = tester.element(title);
    timeline.notifyListeners();
    await tester.pump();
    expect(tester.element(title), same(mountedTitle));
  });

  testWidgets('Write diary opens the editor directly from the timeline',
      (tester) async {
    var diaryTaps = 0;
    var inputTaps = 0;
    await pumpTimeline(
      tester,
      onWriteDiary: () => diaryTaps++,
      onInputTap: () => inputTaps++,
    );

    expect(find.text('Write diary'), findsOneWidget);
    expect(find.byTooltip('Write diary'), findsOneWidget);
    await tester.tap(find.text('Write diary'));
    await tester.pump();
    expect(diaryTaps, 1);
    expect(inputTaps, 0);
  },
      variant: const TargetPlatformVariant({
        TargetPlatform.android,
        TargetPlatform.windows,
      }));

  testWidgets('narrow screens retain a tappable localized diary icon',
      (tester) async {
    await UserStorage.setLocale(const Locale('zh'));
    var diaryTaps = 0;
    await pumpTimeline(tester, onWriteDiary: () => diaryTaps++);
    expect(find.text('写日记'), findsOneWidget);

    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pump();
    expect(tester.takeException(), isNull);
    expect(find.text('写日记'), findsNothing);
    expect(find.byTooltip('写日记'), findsOneWidget);
    await tester.tap(find.byTooltip('写日记'));
    await tester.pump();
    expect(diaryTaps, 1);
  }, variant: const TargetPlatformVariant({TargetPlatform.android}));

  testWidgets('unsupported platforms keep the existing timeline actions',
      (tester) async {
    await pumpTimeline(tester);
    expect(find.byTooltip('Write diary'), findsNothing);
    expect(find.byType(MemexBrandTitle), findsOneWidget);
  }, variant: const TargetPlatformVariant({TargetPlatform.iOS}));
}
