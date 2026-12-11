import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memex/data/services/peer_sync/peer_sync_engine.dart';
import 'package:memex/data/services/peer_sync/peer_sync_protocol.dart';
import 'test_support.dart';

void main() {
  late PeerSyncState state;
  late MemoryCardStore store;
  late PeerSyncCipher cipher;
  setUp(() {
    state = testState();
    store = MemoryCardStore(state);
    cipher = PeerSyncCipher(state.pairing.key);
  });

  http.Client server(
          Future<Map<String, dynamic>> Function(Map<String, dynamic>)
              handler) =>
      MockClient((request) async {
        final incoming = await cipher.decrypt(request.body, response: false);
        final value = await handler(incoming);
        return http.Response(await cipher.encrypt(value, response: true), 200);
      });

  test(
      'upload acknowledgement persists baseline and retry sends no unchanged card',
      () async {
    final local = card('手机日记');
    store.cards[local.id] = local;
    final counts = <int>[];
    final client = server((request) async {
      counts.add((request['cards'] as List).length);
      return {
        'requestId': request['requestId'],
        'cards': [local.toJson()],
        'conflicts': []
      };
    });
    final engine = PeerSyncEngine(client);
    expect((await engine.exchange(state, store)).uploaded, 1);
    expect((await engine.exchange(store.state, store)).uploaded, 0);
    expect(counts, [1, 0]);
    expect(store.writes, 1, reason: 'Confirmed unchanged cards skip writes');
  });

  test('PC payload normalization keeps remote base and avoids reupload loop',
      () async {
    final original = card('电脑 Notion 日记');
    final payload =
        jsonEncode({...original.data, 'unknown_future_field': true});
    final remote = PeerSyncCard(id: original.id, payload: payload);
    final counts = <int>[];
    final client = server((request) async {
      counts.add((request['cards'] as List).length);
      return {
        'requestId': request['requestId'],
        'cards': [remote.toJson()],
        'conflicts': []
      };
    });
    final engine = PeerSyncEngine(client);
    expect((await engine.exchange(state, store)).downloaded, 1);
    expect(store.state.baselines[remote.id]!.remoteRevision, remote.revision);
    expect(store.state.baselines[remote.id]!.localRevision,
        isNot(remote.revision));
    await engine.exchange(store.state, store);
    expect(counts, [0, 0]);
    expect(store.writes, 1);
  });

  test('concurrent local edit while HTTP is running survives incoming data',
      () async {
    final initial = card('初始');
    store.cards[initial.id] = initial;
    final edited = card('网络期间用户的新编辑');
    final client = server((request) async {
      store.cards[edited.id] = edited;
      return {
        'requestId': request['requestId'],
        'cards': [card('电脑修改').toJson()],
        'conflicts': []
      };
    });
    final report = await PeerSyncEngine(client).exchange(state, store);
    expect(report.conflicts, [initial.id]);
    expect(store.cards[initial.id]!.data['fact'], '网络期间用户的新编辑');
    expect(store.state.baselines, isEmpty);
  });

  test('server conflict preserves local content and old baseline', () async {
    final local = card('保留我');
    store.cards[local.id] = local;
    final client = server((request) async => {
          'requestId': request['requestId'],
          'cards': [],
          'conflicts': [local.id]
        });
    final report = await PeerSyncEngine(client).exchange(state, store);
    expect(report.conflicts, [local.id]);
    expect(store.cards[local.id], same(local));
    expect(store.writes, 0);
  });

  test('a locally removed known card is not resurrected', () async {
    final remote = card('旧的');
    state.baselines[remote.id] =
        PeerSyncBaseline(remote.revision, remote.revision);
    final client = server((request) async => {
          'requestId': request['requestId'],
          'cards': [remote.toJson()],
          'conflicts': []
        });
    expect((await PeerSyncEngine(client).exchange(state, store)).conflicts,
        [remote.id]);
    expect(store.cards, isEmpty);
  });

  test('replayed response or malformed later card causes zero writes',
      () async {
    final remote = card('安全');
    for (final bad in [
      {
        'requestId': 'previous',
        'cards': [remote.toJson()],
        'conflicts': []
      },
      {
        'cards': [
          remote.toJson(),
          {'id': '../bad'}
        ],
        'conflicts': []
      },
    ]) {
      final client = server(
          (request) async => {'requestId': request['requestId'], ...bad});
      await expectLater(
          PeerSyncEngine(client).exchange(state, store), throwsA(anything));
      expect(store.writes, 0);
    }
  });
}
