import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:memex/data/services/notion_diary/notion_reader.dart';
import 'package:test/test.dart';

const _root = 'aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa';
const _month = 'bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb';
const _day = 'cccccccccccccccccccccccccccccccc';
const _other = 'dddddddddddddddddddddddddddddddd';
const _year = 'eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee';
const _date = '2026-01-02';
const _signed = '20260102-七';
const _edited = '2026-01-02T09:00:00.000Z';
const _privateText = 'mock-private-note';

Map<String, dynamic> _child(String id, String title) => {
      'id': id,
      'type': 'child_page',
      'child_page': {'title': title},
      'last_edited_time': _edited,
    };

Map<String, dynamic> _page(String id, String title, [String? parent]) => {
      'object': 'page',
      'id': id,
      'last_edited_time': _edited,
      if (parent != null) 'parent': {'type': 'page_id', 'page_id': parent},
      'properties': {
        'title': {
          'type': 'title',
          'title': [
            {'plain_text': title}
          ],
        }
      },
    };

http.Response _json(Object value, [int status = 200]) =>
    http.Response.bytes(utf8.encode(jsonEncode(value)), status);

http.Response _appended() => _json({
      'results': [
        {
          'id': _other,
          'type': 'paragraph',
          'parent': {'type': 'page_id', 'page_id': _day},
          'last_edited_time': _edited,
        }
      ]
    });

Matcher _error(String code) => throwsA(isA<DiaryReadException>()
    .having((e) => e.code, 'code', code)
    .having((e) => e.toString(), 'message', 'DiaryReadException($code)'));

class _MockApi {
  final gets = <String, Map<String, dynamic>>{
    'blocks/$_root/children': {'results': []},
    'pages/$_root': _page(_root, 'Diary'),
  };
  final writes = <http.Request>[];
  Future<http.Response> Function()? respond;
  late final DiaryWriter writer;

  _MockApi({Duration timeout = const Duration(seconds: 2)}) {
    writer = NotionReader('mock-token',
        interval: Duration.zero,
        timeout: timeout, client: MockClient((req) async {
      expect(req.url.origin, 'https://api.notion.com');
      expect(req.followRedirects, isFalse);
      expect(req.headers['Authorization'], 'Bearer mock-token');
      expect(req.headers['Notion-Version'], '2026-12-01');
      if (req.method == 'GET') {
        expect(req.bodyBytes, isEmpty);
        final key = req.url.path.substring('/v1/'.length);
        final cursor = req.url.queryParameters['start_cursor'];
        final item = gets[cursor == null ? key : '$key?$cursor'];
        if (item == null) fail('Unexpected read of $key');
        return _json(item);
      }
      writes.add(req);
      expect(req.headers['Content-Type'], startsWith('application/json'));
      if (respond == null) fail('Unexpected write');
      return respond!();
    }));
    addTearDown(writer.close);
  }

  void month([List<Map<String, dynamic>> children = const []]) {
    gets['blocks/$_root/children'] = {
      'results': [
        _child(_month, '2026年1月'),
        _child(_other, '2025年12月'),
      ],
    };
    gets['blocks/$_month/children'] = {'results': children};
    gets['pages/$_month'] = _page(_month, '2026年1月', _root);
  }

  Future<DiaryWriteResult> save({
    bool shared = false,
    String date = _date,
    String text = _privateText,
    String root = _root,
  }) =>
      writer.write(rootId: root, shared: shared, date: date, text: text);

  Map<String, dynamic> get body =>
      jsonDecode(utf8.decode(writes.single.bodyBytes)) as Map<String, dynamic>;

  void expectCreate(String title, String parent) {
    expect(writes.single.method, 'POST');
    expect(writes.single.url.path, '/v1/pages');
    expect(
        body['properties']['title']['title'].single['text']['content'], title);
    expect(body['parent'], {'type': 'page_id', 'page_id': parent});
    expect(body['children'].single['type'], 'paragraph');
  }
}

void main() {
  test('cannot privately post to a misconfigured shared root', () async {
    final api = _MockApi();
    api.gets['pages/$_root'] = _page(_root, '鹅卵石堆成的小屋');
    await expectLater(api.save(), _error('shared_root'));
    expect(api.writes, isEmpty);
  });

  test('one personal create with original text, emoji and line endings',
      () async {
    final api = _MockApi()
      ..respond = () async => _json(_page(_day, _date, _root), 201);
    final text = ' ${'文' * 1998}🌻${'z' * 1997}\r\n\n第三行✨  \n';
    final result =
        await api.save(text: text, root: 'https://www.notion.so/Diary-$_root');
    expect(result.created, isTrue);
    expect(result.page.id, _day);
    expect(result.page.date, _date);
    expect(result.page.shared, isFalse);
    api.expectCreate(_date, _root);
    final parts =
        (api.body['children'].single['paragraph']['rich_text'] as List)
            .map((part) => part['text']['content'] as String)
            .toList();
    expect(parts.join(), text);
    expect(parts, hasLength(3));
    expect(parts[1], startsWith('🌻'));
    expect(parts[2], startsWith('\r\n'));
    expect(parts.every((part) => part.length <= 2000), isTrue);
  });

  test('a fresh paginated lookup appends once and leaves previous blocks alone',
      () async {
    final api = _MockApi();
    api.gets['blocks/$_root/children'] = {
      'results': [_child(_month, '2026-01')],
      'has_more': true,
      'next_cursor': 'more',
    };
    api.gets['blocks/$_root/children?more'] = {
      'results': [_child(_day, _date)]
    };
    api.gets['pages/$_day'] = _page(_day, _date, _root);
    api.respond = () async => _appended();
    final result = await api.save();
    expect(result.created, isFalse);
    expect(result.page.edited, _edited);
    expect(api.writes.single.method, 'PATCH');
    expect(api.writes.single.url.path, '/v1/blocks/$_day/children');
    expect(api.body.keys, ['children']);
    expect(
        api.body['children'].single['paragraph']['rich_text'].single['text']
            ['content'],
        _privateText);
    // No stale destination is reused even on the same instance.
    api.gets['blocks/$_root/children?more'] = {'results': []};
    api.respond = () async => _json(_page(_other, _date, _root));
    expect((await api.save()).created, isTrue);
    expect(api.writes.map((req) => req.method), ['PATCH', 'POST']);
  });

  test('shared create never uses unsigned, 檬 or mixed-author entries',
      () async {
    final api = _MockApi()
      ..month([
        _child('1' * 32, '20260102-檬'),
        _child('2' * 32, '20260102-檬-七'),
        _child('3' * 32, '20260102'),
        _child('4' * 32, '七的20260102檬'),
      ])
      ..respond = () async => _json(_page(_day, _signed, _month));
    final result = await api.save(shared: true);
    api.expectCreate(_signed, _month);
    expect(result.page.shared, isTrue);
    expect(result.page.parentId, _month);
  });

  test('signed short date in a year/month tree selects only the existing page',
      () async {
    final api = _MockApi()..month([_child(_day, '七的0102')]);
    api.gets['blocks/$_root/children'] = {
      'results': [_child(_year, '2026年')]
    };
    api.gets['blocks/$_year/children'] = {
      'results': [_child(_month, '1月')]
    };
    api.gets['pages/$_year'] = _page(_year, '2026年', _root);
    api.gets['pages/$_month'] = _page(_month, '1月', _year);
    api.gets['pages/$_day'] = _page(_day, '七的0102', _month);
    api.respond = () async => _appended();
    final result = await api.save(shared: true);
    expect(result.created, isFalse);
    expect(result.page.title, '七的0102');
    expect(api.writes.single.method, 'PATCH');
    expect(api.writes.single.url.path, '/v1/blocks/$_day/children');
  });

  test('missing shared month requires a signed peer from this month', () async {
    final api = _MockApi();
    api.gets['blocks/$_root/children'] = {
      'results': [
        _child(_month, '2025-12'),
        _child(_other, '20260104-檬'),
        _child(_year, '20251231-七'),
      ]
    };
    await expectLater(api.save(shared: true), _error('missing_month'));
    expect(api.writes, isEmpty);
    api.gets['blocks/$_root/children'] = {
      'results': [_child(_other, '20260103-七')]
    };
    api.respond = () async => _json(_page(_day, _signed, _root));
    await api.save(shared: true);
    api.expectCreate(_signed, _root);
  });

  test('ambiguous pages or months abort before dispatch', () async {
    final api = _MockApi()
      ..month([_child(_day, _signed), _child(_other, '七的0102')]);
    await expectLater(api.save(shared: true), _error('ambiguous'));
    api.gets['blocks/$_root/children'] = {
      'results': [_child(_month, '2026-01'), _child(_year, '2026年1月')]
    };
    api.gets['blocks/$_month/children'] = {'results': []};
    api.gets['blocks/$_year/children'] = {'results': []};
    await expectLater(api.save(shared: true), _error('ambiguous'));
    api.gets['blocks/$_root/children'] = {
      'results': [_child(_day, _date), _child(_other, _date)]
    };
    await expectLater(api.save(), _error('ambiguous'));
    expect(api.writes, isEmpty);
  });

  test('rechecks the author, page identity, parent and full destination path',
      () async {
    final api = _MockApi()..month([_child(_day, _signed)]);
    for (final changed in [
      _page(_day, '20260102-檬', _month),
      _page(_day, '20260102', _month),
      _page(_other, _signed, _month),
      _page(_day, _signed, _other),
      _page(_day, _signed, _month)..['in_trash'] = true,
    ]) {
      api.gets['pages/$_day'] = changed;
      await expectLater(api.save(shared: true), _error('changed'));
    }
    api.month();
    for (final changed in [
      _page(_month, '2026年1月', _other),
      _page(_month, '2026年2月', _root),
      _page(_month, '2026年1月', _root)..['archived'] = true,
    ]) {
      api.gets['pages/$_month'] = changed;
      await expectLater(api.save(shared: true), _error('changed'));
    }
    api.gets['pages/$_root'] = _page(_other, 'Diary');
    await expectLater(api.save(), _error('changed'));
    expect(api.writes, isEmpty);
  });

  test('invalid inputs and oversize JSON cannot dispatch a write', () async {
    final api = _MockApi();
    await expectLater(api.save(root: 'invalid-url'), _error('invalid'));
    await expectLater(api.save(text: ' \n\t'), _error('invalid'));
    await expectLater(api.save(date: '2026-02-29'), _error('invalid'));
    await expectLater(api.save(date: '2026-1-2'), _error('invalid'));
    await expectLater(
        api.save(text: 'a' * (DiaryWriter.maxLength + 1)), _error('large'));
    await expectLater(
        api.save(text: '\u0001' * DiaryWriter.maxLength), _error('large'));
    expect(api.writes, isEmpty);
    api.respond = () async => _json(_page(_day, _date, _root));
    await api.save(text: '文' * DiaryWriter.maxLength);
    api.expectCreate(_date, _root);
  });

  test('no status triggers a mutation retry, even rate limits and redirects',
      () async {
    for (final error in {
      302: 'uncertain',
      401: 'auth',
      403: 'permission',
      404: 'missing',
      408: 'uncertain',
      409: 'changed',
      413: 'large',
      429: 'rate',
      500: 'uncertain',
      503: 'uncertain',
    }.entries) {
      final api = _MockApi()
        ..respond = () async => http.Response(
                'mock-token $_privateText', error.key, headers: {
              'retry-after': '0',
              'location': 'https://example.invalid/redirect'
            });
      await expectLater(api.save(), _error(error.value));
      expect(api.writes, hasLength(1));
    }
  });

  test('disconnect, timeout or malformed success after dispatch is uncertain',
      () async {
    for (final response in <Future<http.Response> Function()>[
      () async => throw http.ClientException('mock-token $_privateText'),
      () => Completer<http.Response>().future,
      () async => http.Response('mock-token $_privateText', 200),
      () async => _json({'results': []}),
      () async => _json(_page(_day, _date, _other)),
    ]) {
      final api = _MockApi(timeout: const Duration(milliseconds: 50))
        ..respond = response;
      await expectLater(api.save(), _error('uncertain'));
      expect(api.writes, hasLength(1));
    }
    final api = _MockApi()..month([_child(_day, _signed)]);
    api.gets['pages/$_day'] = _page(_day, _signed, _month);
    api.respond = () async => http.Response('unavailable', 502);
    await expectLater(api.save(shared: true), _error('uncertain'));
    expect(api.writes.single.method, 'PATCH');
  });
}
