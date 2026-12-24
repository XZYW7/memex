import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:synchronized/synchronized.dart';

part 'notion_writer.dart';

abstract interface class DiaryReader {
  Future<List<DiaryPage>> list(String rootId, {required bool shared});
  Future<String?> read(DiaryPage page);
  void close();
}

abstract interface class DiaryWriter {
  static const maxLength = 100000;

  Future<DiaryWriteResult> write({
    required String rootId,
    required bool shared,
    required String date,
    required String text,
  });
  void close();
}

class DiaryWriteResult {
  const DiaryWriteResult({required this.page, required this.created});

  final DiaryPage page;
  final bool created;
}

class DiaryPage {
  const DiaryPage({
    required this.id,
    required this.title,
    required this.date,
    required this.edited,
    required this.shared,
    required this.parentId,
  });

  final String id;
  final String title;
  final String date;
  final String edited;
  final bool shared;
  final String parentId;

  factory DiaryPage.fromJson(Map<String, dynamic> json) => DiaryPage(
        id: json['id'] as String,
        title: json['title'] as String,
        date: json['date'] as String,
        edited: json['edited'] as String,
        shared: json['shared'] as bool,
        parentId: json['parentId'] as String,
      );

  Map<String, dynamic> toJson() => {
        'id': id,
        'title': title,
        'date': date,
        'edited': edited,
        'shared': shared,
        'parentId': parentId,
      };
}

/// Never expose credentials, API error bodies or private page text in errors.
class DiaryReadException implements Exception {
  const DiaryReadException(this.code);
  final String code;

  @override
  String toString() => 'DiaryReadException($code)';
}

class _Folder {
  const _Folder(this.id,
      {this.parent, this.title, this.blockType, this.year, this.month});
  final String id;
  final _Folder? parent;
  final String? title;
  final String? blockType;
  final int? year;
  final int? month;

  String get pageId => blockType == null ? id : parent!.pageId;
}

class NotionReader implements DiaryReader, DiaryWriter {
  NotionReader(
    String token, {
    http.Client? client,
    this.interval = const Duration(milliseconds: 350),
    this.timeout = const Duration(seconds: 15),
  })  : _token = token.trim(),
        _client = client ?? http.Client() {
    if (!RegExp(r'^[!-~]+$').hasMatch(_token)) {
      _client.close();
      throw const DiaryReadException('auth');
    }
  }

  final String _token;
  final http.Client _client;
  final Duration interval;
  final Duration timeout;
  final _lock = Lock();
  final _writeLock = Lock();
  final _sinceRequest = Stopwatch();
  final _containerOwners = <String, String>{};
  bool _closed = false;

  static const _uuid =
      r'(?:[a-f0-9]{32}|[a-f0-9]{8}-(?:[a-f0-9]{4}-){3}[a-f0-9]{12})';
  static final _id = RegExp('^$_uuid\$', caseSensitive: false);
  static final _slug = RegExp('(?:^|-)($_uuid)\$', caseSensitive: false);

  static String pageId(String raw) {
    final value = raw.trim();
    if (_id.hasMatch(value)) return value.replaceAll('-', '').toLowerCase();
    final link = Uri.tryParse(value);
    if (link != null &&
        link.scheme == 'https' &&
        link.userInfo.isEmpty &&
        link.port == 443 &&
        const ['notion.so', 'notion.com', 'notion.site']
            .any((host) => link.host == host || link.host.endsWith('.$host'))) {
      final slug =
          link.pathSegments.lastWhere((s) => s.isNotEmpty, orElse: () => '');
      final match = _slug.firstMatch(slug);
      if (match != null) return match[1]!.replaceAll('-', '').toLowerCase();
    }
    throw const FormatException('Invalid Notion page ID');
  }

  static String _apiId(Object? id) {
    if (id is! String || !_id.hasMatch(id)) {
      throw const DiaryReadException('invalid');
    }
    return id.replaceAll('-', '').toLowerCase();
  }

  @override
  void close() {
    _closed = true;
    _client.close();
  }

  static const _containers = {
    'bulleted_list_item',
    'numbered_list_item',
    'toggle',
    'column',
    'column_list',
    'heading_1',
    'heading_2',
    'heading_3',
  };

  @override
  Future<DiaryWriteResult> write({
    required String rootId,
    required bool shared,
    required String date,
    required String text,
  }) =>
      _writeLock.synchronized(() => _write(rootId, shared, date, text));

  @override
  Future<List<DiaryPage>> list(String rootId, {required bool shared}) async =>
      (await _catalog(pageId(rootId), shared)).pages;

  Future<({List<DiaryPage> pages, Map<String, _Folder> folders})> _catalog(
    String root,
    bool shared, {
    DateTime? writeDay,
  }) async {
    final pending = Queue<_Folder>()..add(_Folder(root));
    final folders = <String, _Folder>{};
    final pages = <String, DiaryPage>{};
    final targetMonth = writeDay?.toIso8601String().substring(0, 7);
    while (pending.isNotEmpty) {
      final folder = pending.removeFirst();
      if (folders.containsKey(folder.id)) continue;
      folders[folder.id] = folder;
      await for (final block in _children(folder.id)) {
        if (_removed(block)) continue;
        final type = block['type'];
        if (block['has_children'] == true &&
            type is String &&
            _containers.contains(type)) {
          if (writeDay != null && !shared) continue;
          // A nested child page can identify either the immediate block or
          // the enclosing page as its parent. Accept only the observed path.
          final blockId = _apiId(block['id']);
          _containerOwners[blockId] = folder.pageId;
          pending.add(_Folder(blockId,
              parent: folder,
              blockType: type,
              year: folder.year,
              month: folder.month));
          continue;
        }
        if (type != 'child_page') continue;
        final id = _apiId(block['id']);
        final child = block['child_page'];
        if (child is! Map || child['title'] is! String) {
          throw const DiaryReadException('invalid');
        }
        final title = (child['title'] as String).trim();
        final subfolder = _subfolder(id, title, folder);
        if (subfolder != null) {
          // A personal save is always in the configured root. In a shared
          // tree, only visit the requested year and month on save.
          if (writeDay != null &&
              (!shared ||
                  subfolder.year != writeDay.year ||
                  (subfolder.month != null &&
                      subfolder.month != writeDay.month))) {
            continue;
          }
          pending.add(subfolder);
          continue;
        }
        final date = _diaryDate(title, shared, folder.year, folder.month);
        if (date == null) continue;
        if (targetMonth != null && !date.startsWith(targetMonth)) continue;
        final edited = block['last_edited_time'];
        if (edited is! String || DateTime.tryParse(edited)?.isUtc != true) {
          throw const DiaryReadException('invalid');
        }
        pages[id] = DiaryPage(
          id: id,
          title: title,
          date: date,
          edited: edited,
          shared: shared,
          parentId: folder.id,
        );
      }
    }
    final result = pages.values.toList()
      ..sort((a, b) => b.date.compareTo(a.date));
    return (pages: result, folders: folders);
  }

  static bool _removed(Map block) =>
      block['archived'] == true || block['in_trash'] == true;

  Stream<Map<String, dynamic>> _children(String id) async* {
    final cursors = <String>{};
    final query = {'page_size': '100'};
    while (true) {
      final data = await _get('blocks/$id/children', query);
      final results = data['results'];
      if (results is! List) throw const DiaryReadException('invalid');
      for (final block in results) {
        if (block is! Map<String, dynamic>) {
          throw const DiaryReadException('invalid');
        }
        yield block;
      }
      if (data['has_more'] != true) return;
      final next = data['next_cursor'];
      if (next is! String || next.isEmpty || !cursors.add(next)) {
        throw const DiaryReadException('invalid');
      }
      query['start_cursor'] = next;
    }
  }

  @override
  Future<String?> read(DiaryPage page) async {
    final id = _apiId(page.id);
    // The listing can be stale. Recheck authorship, identity and location
    // before fetching any content, including when resuming an old download.
    final day = DateTime.tryParse(page.date);
    if (day == null ||
        _diaryDate(page.title, page.shared, day.year, day.month) != page.date) {
      return null;
    }
    try {
      final metadata = await _get('pages/$id');
      if (_removed(metadata) ||
          _apiId(metadata['id']) != id ||
          _title(metadata) != page.title) {
        return null;
      }
      final parent = metadata['parent'];
      if (parent is! Map ||
          !const {'page_id', 'block_id'}.contains(parent['type'])) {
        return null;
      }
      final expected = _apiId(page.parentId);
      final actual = _apiId(parent[parent['type']]);
      if (actual != expected &&
          !(parent['type'] == 'page_id' &&
              actual == _containerOwners[expected])) {
        return null;
      }

      final data = await _get('pages/$id/markdown');
      if (data['id'] != null && _apiId(data['id']) != id) return null;
      final unknown = data['unknown_block_ids'];
      if (data['truncated'] == true ||
          (unknown != null && (unknown is! List || unknown.isNotEmpty))) {
        throw const DiaryReadException('large');
      }
      final markdown = data['markdown'];
      if (markdown is! String) throw const DiaryReadException('invalid');
      var text = markdown.trim();
      final firstLine = text.indexOf('\n');
      if ((firstLine < 0 ? text : text.substring(0, firstLine)).trim() ==
          '# ${page.title}') {
        text = firstLine < 0 ? '' : text.substring(firstLine + 1).trim();
      }
      return text.isEmpty ? null : text;
    } on DiaryReadException catch (e) {
      if (e.code == 'missing' || e.code == 'permission') return null;
      rethrow;
    }
  }

  static String? _title(Map<String, dynamic> page) {
    final properties = page['properties'];
    if (properties is! Map) return null;
    for (final property in properties.values) {
      if (property is! Map || property['type'] != 'title') continue;
      final parts = property['title'];
      if (parts is! List) return null;
      final buffer = StringBuffer();
      for (final part in parts) {
        if (part is! Map || part['plain_text'] is! String) return null;
        buffer.write(part['plain_text']);
      }
      return buffer.toString().trim();
    }
    return null;
  }

  static final _yearFolder = RegExp(r'^(20\d{2})年?$');
  static final _monthFolder = RegExp(r'^(?:(20\d{2})[-./年])?(\d{1,2})月?$');
  static final _fullDate =
      RegExp(r'(?<!\d)(20\d{2})[-./年](\d{1,2})[-./月](\d{1,2})(?!\d)');
  static final _compactDate = RegExp(r'^(20\d{2})(\d{2})(\d{2})(?!\d)');
  static final _shortDate = RegExp(r'^(?:(\d{2}))?(\d{2})(\d{2})(?!\d)');
  static final _monthDay = RegExp(
      r'^(\d{1,2}|[一二三四五六七八九十]{1,2})[-./月](\d{1,2}|[一二三四五六七八九十]{1,3})(?![\d一二三四五六七八九十])');
  static final _day = RegExp(r'^(\d{1,2})(?:日|号)?$');
  static final _prefix = RegExp(r'^七(?:的|[\s:：·\-–—]|(?=\d))\s*');
  static final _suffix = RegExp(r'(?:[\s:：·\-–—]|(?<=[\d日号]))七$');

  static _Folder? _subfolder(String id, String title, _Folder parent) {
    final y = _yearFolder.firstMatch(title);
    if (y != null) {
      return _Folder(id, year: int.parse(y[1]!), parent: parent, title: title);
    }
    final m = _monthFolder.firstMatch(title);
    if (m == null || (m[1] == null && parent.month != null)) return null;
    final month = int.parse(m[2]!);
    final folderYear = m[1] == null ? parent.year : int.parse(m[1]!);
    if (folderYear == null || month < 1 || month > 12) return null;
    return _Folder(id,
        year: folderYear, month: month, parent: parent, title: title);
  }

  static int _number(String text) {
    const digits = '零一二三四五六七八九';
    final decimal = int.tryParse(text);
    if (decimal != null) return decimal;
    final parts = text.split('十');
    if (parts.length == 1) return text.length == 1 ? digits.indexOf(text) : 0;
    if (parts.length != 2 || parts.any((part) => part.length > 1)) return 0;
    return (parts.first.isEmpty ? 1 : digits.indexOf(parts.first)) * 10 +
        (parts.last.isEmpty ? 0 : digits.indexOf(parts.last));
  }

  static bool acceptsPage(DiaryPage page) {
    final day = DateTime.tryParse(page.date);
    return day != null &&
        RegExp(r'^[0-9a-f]{32}$').hasMatch(page.id) &&
        _diaryDate(page.title, page.shared, day.year, day.month) == page.date;
  }

  static String? _diaryDate(String title, bool shared, int? year, int? month) {
    if (title.contains('檬')) return null;
    if (shared && !_prefix.hasMatch(title) && !_suffix.hasMatch(title)) {
      return null;
    }
    final raw =
        title.replaceFirst(_prefix, '').replaceFirst(_suffix, '').trim();
    int y, m, d;
    final full = _compactDate.firstMatch(raw) ?? _fullDate.firstMatch(raw);
    if (full != null) {
      y = int.parse(full[1]!);
      m = int.parse(full[2]!);
      d = int.parse(full[3]!);
    } else if (year != null) {
      y = year;
      final short = _shortDate.firstMatch(raw);
      final pair = _monthDay.firstMatch(raw);
      final single = _day.firstMatch(raw);
      if (short != null) {
        if (short[1] != null) y = 2000 + int.parse(short[1]!);
        m = int.parse(short[2]!);
        d = int.parse(short[3]!);
      } else if (pair != null) {
        m = _number(pair[1]!);
        d = _number(pair[2]!);
      } else if (single != null && month != null) {
        m = month;
        d = int.parse(single[1]!);
      } else {
        return null;
      }
    } else {
      return null;
    }
    final date = DateTime.utc(y, m, d);
    if (date.year != y || date.month != m || date.day != d) return null;
    return date.toIso8601String().substring(0, 10);
  }

  Future<Map<String, dynamic>> _get(String path,
          [Map<String, String>? query]) =>
      _request('GET', path, query: query);

  Future<Map<String, dynamic>> _request(
    String method,
    String path, {
    Map<String, String>? query,
    List<int>? body,
  }) =>
      _lock.synchronized(() async {
        final uri = Uri.https('api.notion.com', '/v1/$path', query);
        final writing = method != 'GET';
        final failure = writing ? 'uncertain' : 'network';
        for (var attempt = 0;; attempt++) {
          if (_sinceRequest.isRunning) {
            final wait = interval - _sinceRequest.elapsed;
            if (wait > Duration.zero) await Future<void>.delayed(wait);
          }
          if (_closed) throw const DiaryReadException('network');
          _sinceRequest
            ..reset()
            ..start();
          final abort = Completer<void>();
          try {
            return await _send(method, uri, abort.future, body).timeout(timeout,
                onTimeout: () {
              abort.complete();
              throw DiaryReadException(failure);
            });
          } on _Retry catch (retry) {
            // A timed-out append or create may already have committed.
            if (writing || attempt >= 2 || retry.seconds > 30) {
              throw DiaryReadException(retry.code);
            }
            await Future<void>.delayed(Duration(seconds: retry.seconds));
          } on DiaryReadException {
            rethrow;
          } on FormatException {
            throw DiaryReadException(writing ? 'uncertain' : 'invalid');
          } on Exception {
            throw DiaryReadException(failure);
          }
        }
      });

  Future<Map<String, dynamic>> _send(
      String method, Uri uri, Future<void> abort, List<int>? body) async {
    final writing = method != 'GET';
    final request = http.AbortableRequest(method, uri, abortTrigger: abort)
      ..followRedirects = false
      ..headers.addAll({
        'Accept': 'application/json',
        'Authorization': 'Bearer $_token',
        'Notion-Version': '2026-12-01',
      });
    if (body != null) {
      request.headers['Content-Type'] = 'application/json; charset=utf-8';
      request.bodyBytes = body;
    }
    final response = await _client.send(request);
    final status = response.statusCode;
    if (status != 200 && !(writing && status == 201)) {
      await response.stream.listen(null).cancel();
      if (writing && (status < 400 || status == 408 || status >= 500)) {
        throw const DiaryReadException('uncertain');
      }
      if (status == 429 || const {500, 502, 503, 504, 529}.contains(status)) {
        final seconds = int.tryParse(response.headers['retry-after'] ?? '');
        throw _Retry(status == 429 ? 'rate' : 'network',
            seconds != null && seconds >= 0 ? seconds : 1);
      }
      throw DiaryReadException(switch (status) {
        401 => 'auth',
        403 => 'permission',
        404 => 'missing',
        409 when writing => 'changed',
        413 => 'large',
        _ => 'invalid',
      });
    }
    final bytes = BytesBuilder(copy: false);
    await for (final part in response.stream) {
      if (bytes.length + part.length > 8 * 1024 * 1024) {
        throw DiaryReadException(writing ? 'uncertain' : 'large');
      }
      bytes.add(part);
    }
    final data = jsonDecode(utf8.decode(bytes.takeBytes()));
    if (data is! Map<String, dynamic>) {
      throw DiaryReadException(writing ? 'uncertain' : 'invalid');
    }
    return data;
  }
}

class _Retry implements Exception {
  const _Retry(this.code, this.seconds);
  final String code;
  final int seconds;
}
