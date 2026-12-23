import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:test/test.dart';

const _root = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _month = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _day = 'cccccccccccccccccccccccccccccccc';
const _toggle = 'dddddddddddddddddddddddddddddddd';
const _edited = '2026-01-01T08:09:00.000Z';
const _page = DiaryPage(
    id: _day,
    title: '20260102–七',
    date: '2026-01-02',
    edited: _edited,
    shared: true,
    parentId: _month);

Map<String, dynamic> _child(String id, String title) => {
      'type': 'child_page',
      'id': id,
      'child_page': {'title': title},
      'last_edited_time': _edited,
    };

Map<String, dynamic> _metadata({String title = '20260102–七'}) => {
      'id': _day,
      'parent': {'type': 'page_id', 'page_id': _month},
      'properties': {
        'Name': {
          'type': 'title',
          'title': [
            {'plain_text': title.substring(0, 4)},
            {'plain_text': title.substring(4)},
          ]
        }
      }
    };

http.Response _json(Object value) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), 200);

NotionReader _reader(MockClientHandler handler,
    {Duration timeout = const Duration(seconds: 2)}) {
  final reader = NotionReader('mock-token',
      client: MockClient(handler), interval: Duration.zero, timeout: timeout);
  addTearDown(reader.close);
  return reader;
}

Matcher _error(String code) => throwsA(isA<DiaryReadException>()
    .having((e) => e.code, 'code', code)
    .having((e) => e.toString(), 'message', isNot(contains('mock-token'))));

void main() {
  test('Notion URLs and bare UUIDs resolve to compact lowercase IDs', () {
    const dashed = 'AAAAAAAA-AAAA-AAAA-AAAA-AAAAAAAAAAAA';
    for (final link in [
      dashed,
      _root,
      'https://www.notion.so/Diary-$_root?pvs=4',
      'https://app.notion.com/p/$dashed',
      'https://example.notion.site/$_root/'
    ]) {
      expect(NotionReader.pageId(link), _root);
    }
    for (final link in [
      'http://notion.so/$_root',
      'https://notion.so.example.org/$_root',
      'https://user@notion.so/$_root',
      'https://notion.so:8001/$_root',
      'invalid'
    ]) {
      expect(() => NotionReader.pageId(link), throwsFormatException);
    }
    expect(
        () => NotionReader('bad\ntoken',
            client: MockClient((_) async => fail('No requests'))),
        _error('auth'));
  });

  test('shared diary is paginated, signed, read-only and scoped to its folders',
      () async {
    final paths = <String>[];
    final reader = _reader((request) async {
      expect(request.method, 'GET');
      expect(request.url.origin, 'https://api.notion.com');
      expect(request.followRedirects, isFalse);
      expect(request.headers['Authorization'], 'Bearer mock-token');
      expect(request.headers['Notion-Version'], '2026-12-01');
      expect(request.url.queryParameters['page_size'], '100');
      final path = request.url.path;
      paths.add(path);
      switch (path) {
        case '/v1/blocks/$_root/children':
          if (!request.url.queryParameters.containsKey('start_cursor')) {
            return _json({
              'results': [
                _child(_month, '2026-01'),
                _child('1' * 32, 'Other directory')
              ],
              'has_more': true,
              'next_cursor': 'cursor / 2'
            });
          }
          expect(request.url.queryParameters['start_cursor'], 'cursor / 2');
          return _json({
            'results': [_child('2' * 32, '20260105七')]
          });
        case '/v1/blocks/$_month/children':
          return _json({
            'results': [
              _child(_day, '20260102–七'),
              _child('3' * 32, '20260102檬'),
              _child('4' * 32, '2026年1月2日'),
              _child('5' * 32, '檬的20260103-七'),
              _child('6' * 32, '2026-01-03-檬-七'),
              _child('7' * 32, '20260230-七'),
              _child('8' * 32, '20260104-七')..['in_trash'] = true,
              {'id': _toggle, 'type': 'toggle', 'has_children': true},
            ]
          });
        case '/v1/blocks/$_toggle/children':
          return _json({
            'results': [
              _child('9' * 32, '七的0101'),
              _child('0' * 32, '260103-七'),
              {'id': _toggle, 'type': 'toggle', 'has_children': true}
            ]
          });
        default:
          fail('Unexpected API call $path');
      }
    });
    final pages = await reader.list(_root, shared: true);
    expect(paths, hasLength(4));
    expect(pages.map((p) => p.date),
        ['2026-01-05', '2026-01-03', '2026-01-02', '2026-01-01']);
    expect(pages[2].toJson(), _page.toJson());
    expect(DiaryPage.fromJson(pages[2].toJson()).toJson(), _page.toJson());
  });

  test('personal diary supports a year/month tree and unsigned pages',
      () async {
    final reader = _reader((request) async {
      switch (request.url.path) {
        case '/v1/blocks/$_root/children':
          return _json({
            'results': [_child(_month, '2024年'), _child(_day, '2025年5月7日')]
          });
        case '/v1/blocks/$_month/children':
          return _json({
            'results': [_child(_toggle, '2月')]
          });
        default:
          expect(request.url.path, '/v1/blocks/$_toggle/children');
          return _json({
            'results': [
              _child('1' * 32, '29日'),
              _child('2' * 32, '2月27日'),
              _child('3' * 32, '12'),
              _child('4' * 32, '檬的0205'),
              _child('5' * 32, '31')
            ]
          });
      }
    });
    final pages = await reader.list(_root, shared: false);
    expect(pages.map((p) => p.date),
        ['2025-05-07', '2024-02-29', '2024-02-27', '2024-02-12']);
  });

  test('nested signed short dates keep their observed enclosing month',
      () async {
    final reader = _reader((request) async {
      switch (request.url.path) {
        case '/v1/blocks/$_root/children':
          return _json({
            'results': [_child(_month, '2026年10月')]
          });
        case '/v1/blocks/$_month/children':
          return _json({
            'results': [
              {'id': _toggle, 'type': 'toggle', 'has_children': true}
            ]
          });
        case '/v1/blocks/$_toggle/children':
          return _json({
            'results': [
              _child(_day, '十月十四号七'),
              _child('1' * 32, '十月十四号檬'),
              _child('2' * 32, '七月十七日'),
            ]
          });
        case '/v1/pages/$_day':
          return _json(_metadata(title: '十月十四号七'));
        default:
          expect(request.url.path, '/v1/pages/$_day/markdown');
          return _json({'markdown': '正文'});
      }
    });
    final page = (await reader.list(_root, shared: true)).single;
    expect(page.date, '2026-10-14');
    expect(await reader.read(page), '正文');
  });

  test('rechecks the title and parent before reading Markdown', () async {
    final paths = <String>[];
    final reader = _reader((req) async {
      paths.add(req.url.path);
      if (req.url.path.endsWith('/markdown')) {
        return _json({
          'id': _day,
          'markdown': '# 20260102–七\r\n\r\n日记 **正文**',
          'truncated': false,
          'unknown_block_ids': []
        });
      }
      return _json(_metadata());
    });
    expect(await reader.read(_page), '日记 **正文**');
    expect(paths, ['/v1/pages/$_day', '/v1/pages/$_day/markdown']);
  });

  test('never requests body after rename, move, archiving or lost access',
      () async {
    for (final response in [
      _json(_metadata(title: '20260102–檬')),
      _json(_metadata(title: '20260102')),
      _json(_metadata()..['parent'] = {'type': 'page_id', 'page_id': _root}),
      _json(_metadata()..['archived'] = true),
      http.Response('No access', 403),
      http.Response('Removed', 404)
    ]) {
      final reader = _reader((request) async {
        expect(request.url.path, '/v1/pages/$_day');
        return response;
      });
      expect(await reader.read(_page), isNull);
    }
  });

  test('truncated and incomplete bodies are never cached as complete',
      () async {
    for (final flag in [
      {'truncated': true},
      {
        'unknown_block_ids': [_toggle]
      }
    ]) {
      final reader = _reader((req) async => _json(
          req.url.path.endsWith('/markdown')
              ? {'markdown': 'partial', ...flag}
              : _metadata()));
      await expectLater(reader.read(_page), _error('large'));
    }
  });

  test('honors bounded retry-after and strips private API errors', () async {
    var requests = 0;
    final reader = _reader((req) async {
      requests++;
      return http.Response('mock-token', requests == 1 ? 429 : 401,
          headers: {'retry-after': '0'});
    });
    await expectLater(reader.list(_root, shared: true), _error('auth'));
    expect(requests, 2);
    for (final result in {
      302: 'invalid',
      403: 'permission',
      404: 'missing',
      429: 'rate'
    }.entries) {
      final client = _reader((req) async => http.Response(
              'mock-token', result.key, headers: {
            'retry-after': '3600',
            'location': 'https://untrusted.invalid/'
          }));
      await expectLater(client.list(_root, shared: true), _error(result.value));
    }
  });

  test('malformed pagination terminates and network calls time out', () async {
    final reader = _reader((req) async =>
        _json({'results': [], 'has_more': true, 'next_cursor': 'same'}));
    await expectLater(reader.list(_root, shared: true), _error('invalid'));
    final slow = _reader((req) => Completer<http.Response>().future,
        timeout: const Duration(milliseconds: 50));
    await expectLater(slow.list(_root, shared: false), _error('network'));
  });
}
