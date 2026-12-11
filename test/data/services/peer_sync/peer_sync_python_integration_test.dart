import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:memex/data/services/peer_sync/peer_sync_engine.dart';
import 'package:memex/data/services/peer_sync/peer_sync_protocol.dart';
import 'test_support.dart';

void main() {
  final python = Platform.environment['MEMEX_SYNC_TEST_PYTHON'];
  test(
      'live Python AES-GCM server and Dart client exchange both directions safely',
      () async {
    final process = await Process.start(python!, [
      '-B',
      '-X',
      'utf8',
      '-u',
      'test/data/services/peer_sync/python_peer_fixture.py'
    ]);
    process.stdin.encoding = utf8;
    final errors = StringBuffer();
    final errorSub =
        process.stderr.transform(utf8.decoder).listen(errors.write);
    final lines = StreamIterator(
        process.stdout.transform(utf8.decoder).transform(const LineSplitter()));
    addTearDown(() async {
      await process.stdin.close();
      await process.exitCode.timeout(const Duration(seconds: 5), onTimeout: () {
        process.kill();
        return -1;
      });
      await lines.cancel();
      await errorSub.cancel();
    });
    expect(await lines.moveNext().timeout(const Duration(seconds: 10)), isTrue,
        reason: 'Python fixture failed: $errors');
    final state = PeerSyncState(
        pairing: PeerSyncPairing.parse(lines.current),
        deviceId: 'real-dart-client');
    final store = MemoryCardStore(state);
    final client = http.Client();
    addTearDown(client.close);
    final engine = PeerSyncEngine(client);
    final phone = card('手机中文日记 📚');
    store.cards[phone.id] = phone;
    expect((await engine.exchange(store.state, store)).uploaded, 1);
    expect((await engine.exchange(store.state, store)).uploaded, 0);

    Future<void> pcEdit(PeerSyncCard next) async {
      process.stdin.writeln(jsonEncode({'action': 'put', 'data': next.data}));
      await process.stdin.flush();
      expect(
          await lines.moveNext().timeout(const Duration(seconds: 10)), isTrue,
          reason: 'Python peer exited during PC edit: $errors');
      expect(lines.current, 'ok');
    }

    const notionBody = 'Notion 电脑端导入';
    Future<Map<String, dynamic>> importNotion() async {
      process.stdin.writeln(jsonEncode({
        'action': 'import_notion',
        'body': notionBody,
      }));
      await process.stdin.flush();
      expect(
          await lines.moveNext().timeout(const Duration(seconds: 10)), isTrue,
          reason: 'Python peer exited during Notion import: $errors');
      return jsonDecode(lines.current) as Map<String, dynamic>;
    }

    expect((await importNotion())['added'], 1);
    expect((await engine.exchange(store.state, store)).downloaded, 1);
    final diary =
        store.cards.values.singleWhere((entry) => entry.id != phone.id);
    expect(diary.id, startsWith('2026/12/05.md#ts_'));
    expect(diary.data['fact'], notionBody);
    expect(diary.data['tags'], contains('Notion'));
    expect((await importNotion())['unchanged'], 1);
    final repeated = await engine.exchange(store.state, store);
    expect(repeated.uploaded, 0);
    expect(repeated.downloaded, 0);
    expect(store.cards.length, 2);

    await pcEdit(card('PC 同时修改'));
    store.cards[phone.id] = card('手机同时修改');
    final conflict = await engine.exchange(store.state, store);
    expect(conflict.conflicts, [phone.id]);
    expect(store.cards[phone.id]!.data['fact'], '手机同时修改');
  },
      skip: python == null
          ? 'Set MEMEX_SYNC_TEST_PYTHON to a Python executable with cryptography installed'
          : false);
}
