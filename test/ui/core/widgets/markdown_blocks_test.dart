import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:memex/ui/core/widgets/markdown_blocks.dart';

Iterable<md.Element> tags(Iterable<md.Node> nodes, String name) sync* {
  for (final node in nodes.whereType<md.Element>()) {
    if (node.tag == name) yield node;
    if (node.children != null) yield* tags(node.children!, name);
  }
}

String visibleText(Iterable<md.Node> nodes) =>
    nodes.map((n) => n.textContent).join();

String original(String data) => visibleText(md.Document(
      extensionSet: md.ExtensionSet.gitHubFlavored,
      encodeHtml: false,
    ).parseLines(const LineSplitter().convert(data)));

void main() {
  test('short text stays inline but dense lists take the lazy path', () {
    expect(needsLazyMarkdown('**hello**'), isFalse);
    expect(needsLazyMarkdown('a' * 4096), isFalse);
    expect(needsLazyMarkdown('a' * 4097), isTrue);
    expect(needsLazyMarkdown('- a\n' * 90), isTrue);
  });

  test('Notion breaks are opt-in and preserve Markdown syntax and code', () {
    const source = '段落<br />- 正文<br>**重点**<BR/># 文字\n\n'
        '<br />\n下文<br />接着写\n\n'
        r'`<br />` 和 \<br> 和 <br title="literal"> 和 <bravo>'
        '\n\n~~~html\n<br/>\n~~~\n\n'
        '| A | B |\n| --- | --- |\n| 上<br />下 | 内容 |';
    expect(tags(parseMarkdownBlocks(source), 'br'), isEmpty);
    final blocks = parseMarkdownWithBreakTags(source);
    expect(tags(blocks, 'br'), hasLength(6));
    expect(tags(blocks, 'strong').single.textContent, '重点');
    expect(tags(blocks, 'ul'), isEmpty);
    expect(tags(blocks, 'h1'), isEmpty);
    expect(tags(blocks, 'code').map((n) => n.textContent.trim()),
        ['<br />', '<br/>']);
    expect(visibleText(blocks),
        contains('<br /> 和 <br> 和 <br title="literal"> 和 <bravo>'));
    expect(tags(blocks, 'td'), hasLength(2));
    expect(tags(tags(blocks, 'td'), 'br'), hasLength(1));
  });

  test('long single-block entries retain every break across slices', () {
    final source = '一行🌿<br />' * 1500;
    final blocks = parseMarkdownWithBreakTags(source);
    expect(blocks.length, greaterThan(20));
    expect(tags(blocks, 'br'), hasLength(1500));
    expect(visibleText(blocks), '一行🌿' * 1500);
  });

  test('reference definitions, formatting and nested lists survive splitting',
      () {
    final bold = '小屋🌿' * 3000;
    final listText = '1. entry\n   - child\n' * 95;
    final source =
        '# Title\n\n[origin][trace]\n\n> **$bold**\n\n$listText\n[trace]: fact:123';
    final blocks = parseMarkdownBlocks(source);
    expect(visibleText(blocks), original(source));
    expect(tags(blocks, 'a').single.attributes['href'], 'fact:123');
    expect(tags(blocks, 'h1').single.textContent, 'Title');
    expect(tags(blocks, 'strong').length, greaterThan(1));
    expect(tags(blocks, 'blockquote').length, greaterThan(1));
    expect(tags(blocks, 'ul'), hasLength(95));
    var count = 0;
    for (final list in tags(blocks, 'ol')) {
      expect(list.children!.length, lessThanOrEqualTo(16));
      expect(int.parse(list.attributes['start'] ?? '1'), count + 1);
      count += list.children!.length;
    }
    expect(count, 95);
  });

  test('a long fence stays code even with blank lines and headings', () {
    final body = '// test\n\n# not a heading\n' * 1000;
    final source = '~~~dart\n$body~~~\n\n# End';
    final blocks = parseMarkdownBlocks(source);
    expect(tags(blocks, 'h1').single.textContent, 'End');
    expect(tags(blocks, 'pre').length, greaterThan(12));
    for (final code in tags(blocks, 'code')) {
      expect(code.attributes['class'], 'language-dart');
      expect(code.textContent.length, lessThanOrEqualTo(1800));
    }
    expect(visibleText(blocks), original(source));
  });

  test('tables retain heading, aligned columns and all body rows', () {
    final body = List.generate(678, (i) => '| $i | **row** |\n').join();
    final source = '| A | B |\n| --- | ---: |\n$body';
    final blocks = parseMarkdownBlocks(source);
    expect(blocks.length, greaterThan(30));
    final numbers = <String>[];
    for (final t in tags(blocks, 'table')) {
      expect(tags([t], 'thead').single.textContent, 'AB');
      final rows = tags([t], 'tbody').single.children!;
      expect(rows.length, lessThanOrEqualTo(16));
      for (final row in rows) {
        final cells = tags([row], 'td').toList();
        numbers.add(cells.first.textContent);
        expect(cells.last.attributes['align'], 'right');
      }
    }
    expect(numbers, List.generate(678, (i) => '$i'));
  });

  test('giant paragraphs and original text preserve surrogate pairs at seams',
      () {
    final data = 'a' + '🌻' * 80000 + '\n\n' + '字' * 12000 + ' END';
    final pieces = parseMarkdownBlocks(data);
    expect(pieces.length, greaterThan(80));
    for (final part in pieces) {
      expect(part.textContent.length, lessThanOrEqualTo(1800));
      expect(utf8.decode(utf8.encode(part.textContent)), part.textContent);
    }
    expect(visibleText(pieces), original(data));
    final raw = <String>[];
    for (var i = 0; i * rawPageSize < data.length; i++) {
      final part = data.substring(
          rawPageBoundary(data, i), rawPageBoundary(data, i + 1));
      expect(utf8.decode(utf8.encode(part)), part);
      raw.add(part);
    }
    expect(raw.join(), data);
  });
}
