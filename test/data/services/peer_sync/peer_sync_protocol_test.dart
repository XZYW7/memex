import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:memex/data/services/peer_sync/peer_sync_protocol.dart';

void main() {
  final key = List.generate(32, (index) => index);
  final pairing =
      'memex-sync://pair?endpoint=http%3A%2F%2F192.168.1.9%3A37641&key=${base64Url.encode(key).replaceAll('=', '')}';

  test('pairing round trips unpadded secret without exposing it in HTTP URL',
      () {
    final value = PeerSyncPairing.parse(pairing);
    expect(value.key, key);
    expect(value.exchangeUri.toString(),
        'http://192.168.1.9:37641/api/peer-sync/v1/exchange');
    expect(PeerSyncPairing.parse(value.encode()).key, key);
  });

  test('pairing rejects public addresses, path injection and short keys', () {
    for (final address in [
      'https://example.com',
      'http://8.8.8.8',
      'http://192.168.1.9/other',
      'http://user:secret@192.168.1.9',
      'http://192.168.1.9?token=secret'
    ]) {
      expect(
          () => PeerSyncPairing.parse(Uri(
                  scheme: 'memex-sync',
                  host: 'pair',
                  queryParameters: {
                    'endpoint': address,
                    'key': base64Url.encode(key)
                  }).toString()),
          throwsFormatException);
    }
    expect(
        () => PeerSyncPairing.parse(
            pairing.replaceFirst(RegExp(r'key=.*'), 'key=YQ')),
        throwsFormatException);
  });

  test('encrypted roundtrip authenticates direction, ciphertext and key',
      () async {
    final cipher = PeerSyncCipher(key);
    final data = {'requestId': 'fresh', 'fact': '私人日记，不能明文传输'};
    final envelope = await cipher.encrypt(data, response: false);
    expect(envelope, isNot(contains('私人')));
    expect(await cipher.decrypt(envelope, response: false), data);
    await expectLater(
        cipher.decrypt(envelope, response: true), throwsA(anything));
    await expectLater(
        PeerSyncCipher(List.filled(32, 9)).decrypt(envelope, response: false),
        throwsA(anything));
    final broken = jsonDecode(envelope) as Map<String, dynamic>;
    final bytes = base64Url.decode(broken['ciphertext'] as String)..[0] ^= 1;
    broken['ciphertext'] = base64Url.encode(bytes);
    await expectLater(
        cipher.decrypt(jsonEncode(broken), response: false), throwsA(anything));
    expect(await cipher.encrypt(data, response: false), isNot(envelope));
  });

  test(
      'payload bytes bind the revision while object key order normalizes locally',
      () {
    final a = peerSyncCanonicalJson({
      'b': [
        2,
        {'z': 1, 'a': 3}
      ],
      'a': '日记'
    });
    final b = peerSyncCanonicalJson({
      'a': '日记',
      'b': [
        2,
        {'a': 3, 'z': 1}
      ]
    });
    expect(peerSyncRevision(a), peerSyncRevision(b));
    const payload =
        '{"fact_id":"2026/12/06.md#ts_1","timestamp":1,"status":"completed"}';
    final card = PeerSyncCard(id: '2026/12/06.md#ts_1', payload: payload);
    expect(PeerSyncCard.fromJson(card.toJson()).payload, payload);
    expect(
        () => PeerSyncCard.fromJson({...card.toJson(), 'revision': '0' * 64}),
        throwsFormatException);
    expect(() => PeerSyncCard(id: '../2026/12/06.md#ts_1', payload: payload),
        throwsFormatException);
    expect(() => PeerSyncCard(id: card.id, payload: '{"fact_id":"other"}'),
        throwsFormatException);
  });
}
