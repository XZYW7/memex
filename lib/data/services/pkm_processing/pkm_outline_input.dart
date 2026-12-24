import 'package:memex/domain/models/pkm_structure.dart';
import 'package:path/path.dart' as p;

/// Source spans include their original whitespace, headings and citations.
/// Never slice in a managed block, a fenced example or an inline reference.
class OutlineMaterial {
  final String preface;
  final List<String> parts;
  final PkmOutlineInput input;
  final bool dense;

  const OutlineMaterial._(this.preface, this.parts, this.input, this.dense);

  static final _boundary = RegExp(
      r'^<!-- memex-pkm:v1 [^\r\n]+ -->$|^<!-- /memex-pkm:v1 -->$|^##[ \t]+',
      multiLine: true);
  static final _unsafe = RegExp(
      r'^[ \t]*(?:\x60{3}|~{3})|^\s*\[[^\]]+\]:|\]\(#|\[\[|<(?:details|pre|script)\b',
      caseSensitive: false,
      multiLine: true);
  static final _comments = RegExp(r'<!--[\s\S]*?-->');
  static final _secret = RegExp(
      r'https?://[^\s)<>]+|(?:ntn_|secret_|sk-|gh[pousr]_)[a-z0-9_-]{12,}|'
      r'\b(?:api[_ -]?key|password|token|bearer|密钥|密码)\s*[:= ]+\s*\S+|'
      r'\b[0-9a-f]{8}(?:-?[0-9a-f]{4}){3}-?[0-9a-f]{12}\b|'
      r'\b\d{4}/\d\d/\d\d(?:\.md(?:#|%23)ts_\d+|_ts_\d+\.yaml)',
      caseSensitive: false);
  static String clean(String s) => s
      .replaceAll(_comments, '')
      .replaceAll(RegExp(r'^> AI 推测（仅供参考）.*$', multiLine: true), '')
      .replaceAll(_secret, '…')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  static String clip(String value, int n) {
    if (value.length <= n) return value;
    return value.substring(
        0, (value.codeUnitAt(n - 1) & 0xfc00) == 0xd800 ? n - 1 : n);
  }

  static bool isDense(String text) =>
      text.length >= 8000 ||
      '\n'.allMatches(text).length >= 220 ||
      '<!-- memex-pkm:v1 '.allMatches(text).length >= 10;

  static OutlineMaterial? prepare(String path, String text,
      {bool allowSplit = true}) {
    if (text.trim().isEmpty ||
        text.length > 512000 ||
        RegExp(r'^\uFEFF?---\r?\n').hasMatch(text)) {
      return null;
    }
    final offsets = <int>[];
    var managed = false;
    for (final marker in _boundary.allMatches(text)) {
      if (marker[0] == '<!-- /memex-pkm:v1 -->') {
        if (!managed) return null;
        managed = false;
      } else if (marker[0]!.startsWith('<!--')) {
        if (managed) return null;
        managed = true;
        offsets.add(marker.start);
      } else if (!managed) {
        offsets.add(marker.start);
      }
    }
    if (managed) return null;
    final dense = isDense(text);
    // Unknown syntax remains a single document. A generated summary can be
    // refreshed without moving these sections to another file.
    final split = allowSplit &&
        dense &&
        offsets.length >= 4 &&
        offsets.length <= 160 &&
        !_unsafe.hasMatch(text) &&
        !_comments.allMatches(text).any((m) => m[0]!.contains('\n'));
    final preface = split ? text.substring(0, offsets.first) : '';
    final parts = split
        ? [
            for (var i = 0; i < offsets.length; i++)
              text.substring(offsets[i],
                  i + 1 < offsets.length ? offsets[i + 1] : text.length)
          ]
        : [text];
    final units = <String>[];
    // Keep both ends of a long section, including the most recent details.
    final size = 18000 ~/ parts.length;
    for (final part in parts) {
      final plain = clean(part);
      if (plain.isEmpty) return null;
      if (plain.length <= size) {
        units.add(plain);
      } else {
        final cutoff = size * 2 ~/ 3;
        final end = plain.length - (size - cutoff);
        final next = (plain.codeUnitAt(end) & 0xfc00) == 0xdc00 ? end + 1 : end;
        units.add('${clip(plain, cutoff)}…${plain.substring(next)}');
      }
    }
    final title = clip(clean(p.posix.basenameWithoutExtension(path)), 150);
    if (title.isEmpty) return null;
    return OutlineMaterial._(preface, parts,
        PkmOutlineInput(title: title, units: units, split: split), dense);
  }
}
