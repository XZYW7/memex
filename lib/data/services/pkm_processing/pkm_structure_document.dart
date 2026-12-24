import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:path/path.dart' as p;

import 'pkm_outline_input.dart';
import 'pkm_sources.dart';
import 'pkm_store.dart';

typedef StructureEdit = ({String main, Map<String, String> children});

/// A generated preamble is the only replaceable part. Its fingerprint covers
/// both the body revision and the exact markup, including navigation links.
class StructureDocument {
  static final _first =
      RegExp(r'^<!-- memex-outline:v1 ([0-9a-f]{64}) ([0-9a-f]{64}) -->\n');
  static const _end = '<!-- /memex-outline:v1 -->\n\n';
  static const _generated = 'memex-outline:';
  static final _link = RegExp(r'^- \[.*?\]\(([^()\r\n]+)\)$', multiLine: true);

  final String body;
  final String? header, revision;
  const StructureDocument._(this.body, this.header, this.revision);

  bool get current => revision != null && pkmHash(body) == revision;
  bool get outlined => revision != null;

  factory StructureDocument.read(String text) {
    if (!text.contains(_generated)) {
      return StructureDocument._(text, null, null);
    }
    final match = _first.firstMatch(text);
    final end = text.indexOf(_end);
    if (match == null || end < match.end) throw const PkmConflictException();
    final body = text.substring(end + _end.length);
    final header = text.substring(match.end, end);
    if (pkmHash('${match[1]}\n$header') != match[2] ||
        body.contains(_generated) ||
        header.contains(_generated)) {
      throw const PkmConflictException();
    }
    return StructureDocument._(body, header, match[1]);
  }

  static String _format(String body, String header) {
    final revision = pkmHash(body);
    final seal = pkmHash('$revision\n$header');
    return '<!-- memex-outline:v1 $revision $seal -->\n$header$_end$body';
  }

  static String _caption(String path) => p.posix
      .basenameWithoutExtension(path)
      .replaceAll(RegExp(r'[\[\]\\\r\n<>]'), ' ');
  static String _href(String from, String target) => p.posix
      .relative(target, from: p.posix.dirname(from))
      .split('/')
      .map(Uri.encodeComponent)
      .join('/')
      .replaceAll('(', '%28')
      .replaceAll(')', '%29');
  static String _item(String from, String target, [String? title]) =>
      '- [${title ?? _caption(target)}](${_href(from, target)})';

  static String _summary(String text) =>
      '> **AI 归纳**　${text.trim().replaceAll('\n', '\n> ')}\n\n';

  List<String> get childLinks =>
      _link.allMatches(header ?? '').map((m) => m[0]!).toList();

  String get _backlink {
    final old = header ?? '';
    if (!old.startsWith('[返回')) return '';
    return '${old.split('\n').first}\n\n';
  }

  static bool _valid(String text, int max) =>
      text.isNotEmpty &&
      text.length <= max &&
      PkmStore.validContent(text) &&
      !text.contains(_generated);

  /// Reuse every span once, in original order within each topic. Even a
  /// misleading model response cannot write or excise any source text.
  StructureEdit render(String path, OutlineMaterial material,
      PkmOutline outline, Set<String> existing) {
    final children = <String, String>{};
    final links = childLinks;
    final groups = outline.groups;
    if (!_valid(outline.summary, 600) ||
        (material.input.split
            ? groups.length < 2 || groups.length > 6
            : groups.isNotEmpty) ||
        material.preface + material.parts.join() != body) {
      throw const PkmConflictException();
    }
    final used = <int>{};
    final reserved = existing.map((s) => s.toLowerCase()).toSet();
    for (final group in groups) {
      final indices = group.indices.toList()..sort();
      final title = group.title.trim();
      if (!_valid(group.summary, 300) ||
          !_valid(title, 40) ||
          RegExp(r'[/\\#\r\n]').hasMatch(title) ||
          indices.isEmpty ||
          indices.any(
              (i) => i < 0 || i >= material.parts.length || !used.add(i))) {
        throw const PkmConflictException();
      }
      final base = OutlineMaterial.clip(_caption(path), 26);
      final stem = '$base · ${OutlineMaterial.clip(title, 36)}';
      var name = '$stem.md';
      var target = p.posix.join(p.posix.dirname(path), name);
      var n = 1;
      while (!reserved.add(target.toLowerCase())) {
        name = '$stem (${++n}).md';
        target = p.posix.join(p.posix.dirname(path), name);
      }
      if (!PkmStore.validPath(target, existing: true)) {
        throw const PkmConflictException();
      }
      // Two spans not adjacent in the input need a Markdown block boundary.
      final content = StringBuffer();
      var separated = true;
      for (final i in indices) {
        final raw = material.parts[i];
        if (!separated) content.write('\n\n');
        content.write(raw);
        separated = raw.endsWith('\n\n');
      }
      final backlink = '[返回 · ${_caption(path)}](${_href(target, path)})\n\n';
      children[target] =
          _format(content.toString(), '$backlink${_summary(group.summary)}');
      links.add(_item(path, target,
          p.posix.basenameWithoutExtension(name).substring(base.length + 3)));
    }
    if (groups.isNotEmpty && used.length != material.parts.length) {
      throw const PkmConflictException();
    }
    final header = StringBuffer(_backlink)..write(_summary(outline.summary));
    if (links.isNotEmpty) header.write('## 分主题阅读\n\n${links.join('\n')}\n\n');
    final raw = groups.isEmpty ? body : material.preface;
    return (main: _format(raw, header.toString()), children: children);
  }

  static final _indexStart =
      RegExp(r'^<!-- memex-navigation:v1 ([0-9a-f]{64}) -->\n');
  static bool validIndex(String text) {
    final tag = _indexStart.firstMatch(text);
    return tag != null && pkmHash(text.substring(tag.end)) == tag[1];
  }

  /// Recreate the directory from the current catalog without a model call.
  /// An index edited by its owner is protected, including appended notes.
  static String index(Map<String, String> notes) {
    final doc = StringBuffer('# Memex 知识导航\n\n');
    final paths = notes.keys.where((k) => k != pkmNavigationPath).toList()
      ..sort();
    doc.writeln('共 ${paths.length} 篇笔记。点击标题查看归纳、原文和来源。\n');
    var directory = '';
    for (final path in paths) {
      final dir = p.posix.dirname(path);
      if (dir != directory) {
        directory = dir;
        doc.writeln('\n## ${directory.replaceAll(RegExp(r'[\[\]<>]'), ' ')}\n');
      }
      doc.writeln(_item(pkmNavigationPath, path));
    }
    final contents = doc.toString();
    return '<!-- memex-navigation:v1 ${pkmHash(contents)} -->\n$contents';
  }
}
