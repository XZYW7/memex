import 'dart:convert';

import 'package:markdown/markdown.dart' as md;

/// Keep short documents on the existing synchronous path. Many short rows
/// (lists or tables) can still mean hundreds of render objects.
bool needsLazyMarkdown(String text) {
  if (text.length > 4096) return true;
  var pos = -1;
  for (var i = 0; i < 80; i++) {
    pos = text.indexOf('\n', pos + 1);
    if (pos == -1) return false;
  }
  return true;
}

// Notion encodes paragraph-internal newlines as <br />. Parse just the bare
// tag, never HTML in general. Unlike replacing text before parsing, this
// preserves code, escapes, table cells, and literal list markers after a break.
const _breakTag = r'<br[ \t]*/?>';

class _BreakTagSyntax extends md.InlineSyntax {
  _BreakTagSyntax()
      : super(_breakTag, startCharacter: 0x3c, caseSensitive: false);

  @override
  bool onMatch(md.InlineParser parser, Match match) {
    parser.addNode(md.Element.empty('br'));
    return true;
  }
}

// At the start of a block, a line containing only the tag would otherwise
// start a raw HTML block and suppress inline parsing of the following lines.
class _BreakParagraphSyntax extends md.ParagraphSyntax {
  static final _line =
      RegExp('^ {0,3}$_breakTag' r'[ \t]*$', caseSensitive: false);

  @override
  bool canParse(md.BlockParser parser) =>
      _line.hasMatch(parser.current.content);
}

final markdownWithBreakTags = md.ExtensionSet(
  [...md.ExtensionSet.gitHubFlavored.blockSyntaxes, _BreakParagraphSyntax()],
  [_BreakTagSyntax(), ...md.ExtensionSet.gitHubFlavored.inlineSyntaxes],
);

List<md.Node> parseMarkdownWithBreakTags(String source) =>
    parseMarkdownBlocks(source, extensionSet: markdownWithBreakTags);

/// Parse the complete document in the worker before any visual partitioning.
/// Reference links, fences, inline emphasis and nested lists can span lines.
/// Only parsed nodes cross the isolate boundary, never widgets or callbacks.
List<md.Node> parseMarkdownBlocks(String source,
    {md.ExtensionSet? extensionSet}) {
  final document = md.Document(
    extensionSet: extensionSet ?? md.ExtensionSet.gitHubFlavored,
    encodeHtml: false,
  );
  final nodes = document.parseLines(const LineSplitter().convert(source));
  return [
    for (final node in nodes)
      if (node is md.Element)
        for (final slice in _slice(node)) slice.node
      else
        for (final part in _textSlices(node.textContent, code: false))
          md.Element('p', [part.node]),
  ];
}

// The budget includes a fixed cost per inline span, so rich paragraphs with
// thousands of tiny links are bounded too. It never truncates the source.
const _budget = 1800;
typedef _Piece = ({md.Node node, int cost});

md.Element _wrap(md.Element base, List<md.Node> children) =>
    md.Element(base.tag, children)
      ..attributes.addAll(base.attributes)
      ..generatedId = base.generatedId
      ..footnoteLabel = base.footnoteLabel;

Iterable<_Piece> _slice(md.Node node, {bool code = false}) sync* {
  if (node is! md.Element) {
    yield* _textSlices(node.textContent, code: code);
    return;
  }
  final children = node.children;
  if (children == null || children.isEmpty || node.tag == 'img') {
    yield (node: node, cost: 40);
    return;
  }
  if (node.tag == 'table') {
    yield* _tableSlices(node);
    return;
  }
  // Ordinary headings, list items and paragraphs already have the shape
  // expected by the renderer. Reuse their nodes instead of copying the tree.
  if (children.length == 1 && children.first is md.Text) {
    final text = children.first.textContent;
    if (text.length <= _budget && !text.contains('\n')) {
      yield (node: node, cost: text.length + 56);
      return;
    }
  }

  final ordered = node.tag == 'ol';
  final list = ordered || node.tag == 'ul';
  final start = int.tryParse(node.attributes['start'] ?? '') ?? 1;
  var group = <md.Node>[];
  var offset = 0;
  var cost = 0;
  _Piece finish() {
    final block = _wrap(node, group);
    if (ordered && offset != 0) {
      block.attributes['start'] = (start + offset).toString();
    }
    return (node: block, cost: cost + 32);
  }

  for (var index = 0; index < children.length; index++) {
    for (final part
        in _slice(children[index], code: code || node.tag == 'pre')) {
      if (group.isNotEmpty &&
          (cost + part.cost > _budget || (list && group.length >= 16))) {
        yield finish();
        group = [];
        cost = 0;
      }
      if (group.isEmpty) offset = index;
      group.add(part.node);
      cost += part.cost;
    }
  }
  if (group.isNotEmpty) yield finish();
}

/// Group complete rows, retaining the headings and column alignment on each
/// screenful. A single body may otherwise contain every row in the file.
Iterable<_Piece> _tableSlices(md.Element table) sync* {
  final nodes = table.children!;
  final bodyIndex =
      nodes.indexWhere((e) => e is md.Element && e.tag == 'tbody');
  if (bodyIndex == -1) {
    yield (node: table, cost: _budget);
    return;
  }
  final body = nodes[bodyIndex] as md.Element;
  final rows = body.children ?? const <md.Node>[];
  if (rows.isEmpty) {
    yield (node: table, cost: _budget);
    return;
  }
  for (var first = 0; first < rows.length;) {
    var end = first;
    var cost = 0;
    while (end < rows.length && end - first < 16 && cost < _budget) {
      final row = rows[end++];
      final cells = row is md.Element ? row.children?.length ?? 1 : 1;
      cost += row.textContent.length + 32 * cells;
    }
    final children = List<md.Node>.of(nodes);
    children[bodyIndex] = _wrap(body, rows.sublist(first, end));
    yield (node: _wrap(table, children), cost: _budget);
    first = end;
  }
}

Iterable<_Piece> _textSlices(String text, {required bool code}) sync* {
  if (text.isEmpty) {
    yield (node: md.Text(''), cost: 24);
    return;
  }
  var start = 0;
  while (start < text.length) {
    final limit = (start + _budget).clamp(0, text.length);
    var end = limit;
    var lines = 0;
    var lastBreak = -1;
    for (var i = start; i < limit; i++) {
      if (text.codeUnitAt(i) == 10) {
        lastBreak = i + 1;
        if (++lines == 48) {
          end = lastBreak;
          break;
        }
      }
    }
    if (end == limit && end < text.length) {
      if (lastBreak > start && (code || lastBreak > end - 400)) {
        end = lastBreak;
      } else {
        final near = text.substring(end - 240, end).lastIndexOf(' ');
        if (!code && near >= 0) end = end - 240 + near + 1;
        end = safeTextBoundary(text, end);
      }
    }
    yield (node: md.Text(text.substring(start, end)), cost: end - start + 24);
    start = end;
  }
}

int safeTextBoundary(String text, int offset) {
  if (offset <= 0) return 0;
  if (offset >= text.length) return text.length;
  // A UTF-16 surrogate pair is one Unicode scalar.
  return text.codeUnitAt(offset) & 0xfc00 == 0xdc00 ? offset - 1 : offset;
}

/// Direct access without scanning the prefix is useful for plain-text fallback
/// and for copying the exact source independently of the rendered selection.
const rawPageSize = 1200;
int rawPageBoundary(String text, int index) {
  final end = index * rawPageSize;
  if (end == 0 || end >= text.length) return safeTextBoundary(text, end);
  final window = text.substring(end - 240, end);
  var separator = window.lastIndexOf('\n');
  if (separator == -1) separator = window.lastIndexOf(' ');
  return separator == -1
      ? safeTextBoundary(text, end)
      : end - window.length + separator + 1;
}
