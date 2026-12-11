import 'dart:io';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/file_system_service.dart';
import 'package:memex/data/services/global_event_bus.dart';
import 'package:memex/db/app_database.dart';
import 'package:memex/domain/models/card_model.dart';
import 'package:memex/domain/models/system_event.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  late FileSystemService fs;
  late List<SystemEvent<DataChangeRecord>> events;
  const id = '2026/12/06.md#ts_9';
  const original = CardData(
      factId: id,
      timestamp: 1,
      status: 'completed',
      tags: [],
      uiConfigs: [],
      fact: 'Original');
  setUp(() async {
    final root = await Directory.systemTemp.createTemp('memex-peer-cas');
    addTearDown(() => root.delete(recursive: true));
    fs = FileSystemService.detached(dataRoot: root.path);
    AppDatabase.setTestInstance(
        AppDatabase.forTesting(NativeDatabase.memory()));
    addTearDown(AppDatabase.closeCurrent);
    events = [];
    GlobalEventBus.instance.subscribeSync<DataChangeRecord>(
        eventType: SystemEventTypes.dataChanged,
        subscription: EventSyncSubscription(
            subscriptionId: 'peer-test',
            handler: (_, event) async {
              events.add(event);
            }));
    addTearDown(() => GlobalEventBus.instance.unsubscribeSync(
        eventType: SystemEventTypes.dataChanged, subscriptionId: 'peer-test'));
  });

  test('CAS imports and updates cache/events, but refuses a stale revision',
      () async {
    expect(
        await fs.compareAndWriteCard('user', id, original,
            matches: (current) => current == null),
        isTrue);
    expect(events.single.payload.op, DataChangeOp.insert);
    await fs.updateCardFile(
        'user', id, (current) => current.copyWith(fact: 'User edit'));
    expect(
        await fs.compareAndWriteCard(
            'user', id, original.copyWith(fact: 'PC edit'),
            matches: (current) => current?.fact == 'Original'),
        isFalse);
    expect((await fs.readCardFile('user', id))!.fact, 'User edit');
    expect(events.length, 2);
    final current = (await fs.readCardFile('user', id))!;
    expect(
        await fs.compareAndWriteCard('user', id, current, matches: (_) => true),
        isTrue);
    expect(events.length, 2,
        reason: 'Unchanged sync acknowledgements emit no new event');
  });

  test('unreadable existing card is never treated as a missing import target',
      () async {
    final file = File(fs.getCardPath('user', id));
    await file.parent.create(recursive: true);
    await file.writeAsString('title: [broken');
    expect(
        await fs.compareAndWriteCard('user', id, original,
            matches: (current) => current == null),
        isFalse);
    expect(await file.readAsString(), 'title: [broken');
    expect(events, isEmpty);
  });
}
