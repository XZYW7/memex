import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/peer_sync/peer_sync_engine.dart';
import 'package:memex/l10n/app_localizations.dart';
import 'package:memex/ui/settings/view_models/peer_sync_viewmodel.dart';
import 'package:memex/ui/settings/widgets/peer_sync_screen.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../../../data/services/peer_sync/test_support.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    await UserStorage.initL10n();
  });

  testWidgets('pairing enables sync and disconnect removes the peer',
      (tester) async {
    PeerSyncState? state;
    var calls = 0;
    final vm = PeerSyncViewModel.forTesting(
        load: () async => Ok(state),
        pair: (code) async {
          state = testState();
          return Ok(state!);
        },
        forget: () async {
          state = null;
          return const Ok.v();
        },
        sync: () async {
          calls++;
          return const Ok(PeerSyncReport(1, 2, []));
        });
    addTearDown(vm.dispose);
    await tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: PeerSyncScreen(viewModel: vm)));
    await tester.pumpAndSettle();
    expect(find.text(UserStorage.l10n.peerSyncScope), findsOneWidget);
    await tester.enterText(
        find.byKey(const Key('peer-pairing-code')), 'test-code');
    await tester.tap(find.text(UserStorage.l10n.peerSyncPair));
    await tester.pumpAndSettle();
    expect(find.text(UserStorage.l10n.peerSyncPaired), findsOneWidget);
    await tester.tap(find.text(UserStorage.l10n.peerSyncNow));
    await tester.pumpAndSettle();
    expect(calls, 1);
    expect(find.text(UserStorage.l10n.peerSyncResult(1, 2, 0)), findsOneWidget);
    await tester.tap(find.text(UserStorage.l10n.peerSyncForget));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('peer-pairing-code')), findsOneWidget);
  });

  testWidgets(
      'failed sync leaves a visible retry button without revealing errors',
      (tester) async {
    final vm = PeerSyncViewModel.forTesting(
        load: () async => Ok(testState()),
        pair: (_) async => Ok(testState()),
        forget: () async => const Ok.v(),
        sync: () async => Error(StateError('secret internal request')));
    addTearDown(vm.dispose);
    await tester.pumpWidget(MaterialApp(home: PeerSyncScreen(viewModel: vm)));
    await tester.pumpAndSettle();
    await tester.tap(find.text(UserStorage.l10n.peerSyncNow));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('peer-sync-error')), findsOneWidget);
    expect(find.textContaining('secret internal request'), findsNothing);
    final button = tester.widget<FilledButton>(
        find.widgetWithText(FilledButton, UserStorage.l10n.peerSyncNow));
    expect(button.onPressed, isNotNull);
  });
}
