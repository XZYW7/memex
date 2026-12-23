part of 'notion_reader.dart';

/// Explicit saves only. A save rediscovers the destination from Notion, not
/// from the local search cache, and dispatches at most one mutation.
extension _DiaryWriting on NotionReader {
  Future<DiaryWriteResult> _write(
      String rootId, bool shared, String date, String text) async {
    if (text.length > DiaryWriter.maxLength) {
      throw const DiaryReadException('large');
    }
    final day = DateTime.tryParse('${date}T00:00:00Z');
    if (day == null ||
        day.year < 2000 ||
        day.year > 2099 ||
        day.toIso8601String().substring(0, 10) != date ||
        text.trim().isEmpty) {
      throw const DiaryReadException('invalid');
    }
    final String root;
    try {
      root = NotionReader.pageId(rootId);
    } on FormatException {
      throw const DiaryReadException('invalid');
    }

    final catalog = await _catalog(root, shared, writeDay: day);
    final matches = catalog.pages.where((p) => p.date == date).toList();
    final months = catalog.folders.values
        .where((f) => f.blockType == null && f.month == day.month)
        .toList();
    if (matches.length > 1 || months.length > 1) {
      throw const DiaryReadException('ambiguous');
    }
    final existing = matches.firstOrNull;
    final _Folder parent;
    if (existing != null) {
      if (!shared && existing.title != date) {
        // A personal page mentioning the date is not a safe append target.
        throw const DiaryReadException('ambiguous');
      }
      parent = catalog.folders[existing.parentId]!;
    } else if (!shared) {
      parent = catalog.folders[root]!;
    } else if (months.isNotEmpty) {
      parent = months.single;
    } else {
      // Some shared diaries keep signed entries directly under the root
      // or a year. Do not invent a new directory or infer it from 檬.
      final peers =
          catalog.pages.map((p) => catalog.folders[p.parentId]!.pageId).toSet();
      if (peers.isEmpty) throw const DiaryReadException('missing_month');
      if (peers.length > 1) throw const DiaryReadException('ambiguous');
      parent = catalog.folders[peers.single]!;
    }

    final compact = date.replaceAll('-', '');
    final title = existing?.title ?? (shared ? '$compact-七' : date);
    final body = utf8.encode(jsonEncode({
      if (existing == null) ...{
        'parent': {'type': 'page_id', 'page_id': parent.id},
        'properties': {
          'title': {
            'type': 'title',
            'title': [_richText(title)]
          }
        },
      },
      'children': [
        {
          'object': 'block',
          'type': 'paragraph',
          'paragraph': {'rich_text': _chunks(text)}
        }
      ]
    }));
    if (body.length > 490000) throw const DiaryReadException('large');

    await _checkPath(parent, shared: shared);
    if (existing != null) {
      final page = await _get('pages/${existing.id}');
      if (!_isPage(page, existing.id, parent, title)) {
        throw const DiaryReadException('changed');
      }
    }

    final result = existing == null
        ? await _request('POST', 'pages', body: body)
        : await _request('PATCH', 'blocks/${existing.id}/children', body: body);

    // Never report an ambiguous or malformed success as safe to retry.
    const uncertain = DiaryReadException('uncertain');
    final String id;
    final Object? edited;
    if (existing == null) {
      id = _normalizedId(result['id']) ?? (throw uncertain);
      if (!_isPage(result, id, parent, title)) throw uncertain;
      edited = result['last_edited_time'];
    } else {
      id = existing.id;
      final results = result['results'];
      if (results is! List || results.length != 1) throw uncertain;
      final block = results.single;
      if (block is! Map ||
          block['type'] != 'paragraph' ||
          !_isChild(block, _Folder(id))) {
        throw uncertain;
      }
      edited = block['last_edited_time'];
    }
    if (edited is! String || DateTime.tryParse(edited)?.isUtc != true) {
      throw uncertain;
    }
    return DiaryWriteResult(
      page: DiaryPage(
          id: id,
          title: title,
          date: date,
          edited: edited,
          shared: shared,
          parentId: parent.id),
      created: existing == null,
    );
  }

  Future<void> _checkPath(_Folder target, {required bool shared}) async {
    final path = <_Folder>[];
    for (_Folder? it = target; it != null; it = it.parent) {
      path.add(it);
    }
    for (final folder in path.reversed) {
      final type = folder.blockType;
      final resource = type == null ? 'pages' : 'blocks';
      final item = await _get('$resource/${folder.id}');
      // Refuse a private save if the known shared root was accidentally
      // pasted in the personal field, even when the connection allows it.
      if (!shared &&
          folder.parent == null &&
          (NotionReader._title(item)?.contains('鹅卵石') ?? false)) {
        throw const DiaryReadException('shared_root');
      }
      if (NotionReader._removed(item) ||
          _normalizedId(item['id']) != folder.id ||
          (folder.parent != null && !_isChild(item, folder.parent!)) ||
          (type != null && item['type'] != type) ||
          (folder.title != null && NotionReader._title(item) != folder.title)) {
        throw const DiaryReadException('changed');
      }
    }
  }

  static String? _normalizedId(Object? id) =>
      id is String && NotionReader._id.hasMatch(id)
          ? NotionReader._apiId(id)
          : null;

  static bool _isChild(Map item, _Folder parent) {
    final location = item['parent'];
    if (location is! Map) return false;
    return switch (location['type']) {
      'page_id' => _normalizedId(location['page_id']) == parent.pageId,
      'block_id' => _normalizedId(location['block_id']) == parent.id,
      _ => false,
    };
  }

  static bool _isPage(
          Map<String, dynamic> page, String id, _Folder parent, String title) =>
      !NotionReader._removed(page) &&
      _normalizedId(page['id']) == id &&
      NotionReader._title(page) == title &&
      _isChild(page, parent);

  static Map<String, dynamic> _richText(String text) => {
        'type': 'text',
        'text': {'content': text},
      };

  // One paragraph preserves exactly what the user typed. Its rich text
  // stays well below 100 objects, each at most 2000 UTF-16 code units.
  static List<Map<String, dynamic>> _chunks(String text) {
    final parts = <Map<String, dynamic>>[];
    var start = 0;
    while (start < text.length) {
      var end = start + 2000;
      if (end >= text.length) {
        end = text.length;
      } else {
        final last = text.codeUnitAt(end - 1);
        if ((last >= 0xd800 && last <= 0xdbff) ||
            (last == 13 && text.codeUnitAt(end) == 10)) {
          end--;
        }
      }
      parts.add(_richText(text.substring(start, end)));
      start = end;
    }
    return parts;
  }
}
