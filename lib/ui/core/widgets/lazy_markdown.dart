import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:markdown/markdown.dart' as md;
import 'package:memex/ui/core/widgets/markdown_blocks.dart';
import 'package:memex/utils/user_storage.dart';

/// Document pages use this sliver directly in their primary scroll view. In
/// particular, never wrap the pieces in a shrink-wrapped nested ListView.
class MarkdownSliver extends StatefulWidget {
  const MarkdownSliver({
    super.key,
    required this.data,
    this.styleSheet,
    this.selectable = false,
    this.softLineBreak = false,
    this.onTapLink,
    this.sizedImageBuilder,
    this.source = false,
    this.renderBreakTags = false,
  });

  final String data;
  final MarkdownStyleSheet? styleSheet;
  final bool selectable, softLineBreak, source;
  final bool renderBreakTags;
  final MarkdownTapLinkCallback? onTapLink;
  final MarkdownSizedImageBuilder? sizedImageBuilder;

  @override
  State<MarkdownSliver> createState() => _MarkdownSliverState();
}

class _MarkdownSliverState extends State<MarkdownSliver> {
  List<md.Node>? _blocks;
  bool _long = false;
  bool _failed = false;
  Future<List<md.Node>>? _work;

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void didUpdateWidget(MarkdownSliver oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data ||
        oldWidget.renderBreakTags != widget.renderBreakTags) {
      _prepare();
    } else if (oldWidget.source && !widget.source) {
      _startParsing();
    }
  }

  void _prepare() {
    _work = null;
    _blocks = null;
    _failed = false;
    _long = needsLazyMarkdown(widget.data);
    _startParsing();
  }

  void _startParsing() {
    if (!_long || widget.source || _work != null) return;
    final work = _work = compute(
      widget.renderBreakTags ? parseMarkdownWithBreakTags : parseMarkdownBlocks,
      widget.data,
      debugLabel: 'Memex Markdown',
    );
    work.then((blocks) {
      if (mounted && _work == work) setState(() => _blocks = blocks);
    }, onError: (Object error) {
      // A malformed document must remain readable. Do not log its contents.
      if (mounted && _work == work) setState(() => _failed = true);
    });
  }

  @override
  Widget build(BuildContext context) {
    if (widget.source || _failed) {
      final text = widget.data;
      return SliverList.builder(
        itemCount: (text.length / rawPageSize).ceil(),
        itemBuilder: (_, index) => Text(
          text.substring(
              rawPageBoundary(text, index), rawPageBoundary(text, index + 1)),
          style: const TextStyle(fontSize: 16, height: 1.65),
        ),
      );
    }
    if (!_long) {
      return SliverToBoxAdapter(
        child: MarkdownBody(
          key: ValueKey(widget.renderBreakTags),
          data: widget.data,
          extensionSet: widget.renderBreakTags ? markdownWithBreakTags : null,
          styleSheet: widget.styleSheet,
          selectable: widget.selectable,
          softLineBreak: widget.softLineBreak,
          onTapLink: widget.onTapLink,
          sizedImageBuilder: widget.sizedImageBuilder,
        ),
      );
    }
    final blocks = _blocks;
    if (blocks == null) {
      return const SliverFillRemaining(
        hasScrollBody: false,
        child: Center(child: CircularProgressIndicator()),
      );
    }
    final style = MarkdownStyleSheet.fromTheme(Theme.of(context))
        .merge(widget.styleSheet);
    return SliverList.builder(
      itemCount: blocks.length,
      itemBuilder: (_, index) => Padding(
        padding: EdgeInsets.only(top: index == 0 ? 0 : style.blockSpacing ?? 8),
        child: _VisibleBlock(
          node: blocks[index],
          style: style,
          selectable: widget.selectable,
          softLineBreak: widget.softLineBreak,
          onTapLink: widget.onTapLink,
          sizedImageBuilder: widget.sizedImageBuilder,
        ),
      ),
    );
  }
}

/// Render a bounded portion of an existing AST with the same flutter_markdown
/// builder as MarkdownBody. Only mounted blocks own link gesture recognizers.
class _VisibleBlock extends StatefulWidget {
  const _VisibleBlock({
    required this.node,
    required this.style,
    required this.selectable,
    required this.softLineBreak,
    required this.onTapLink,
    required this.sizedImageBuilder,
  });

  final md.Node node;
  final MarkdownStyleSheet style;
  final bool selectable, softLineBreak;
  final MarkdownTapLinkCallback? onTapLink;
  final MarkdownSizedImageBuilder? sizedImageBuilder;

  @override
  State<_VisibleBlock> createState() => _VisibleBlockState();
}

class _VisibleBlockState extends State<_VisibleBlock>
    implements MarkdownBuilderDelegate {
  final List<GestureRecognizer> _links = [];
  Widget? _content;

  @override
  GestureRecognizer createLink(String text, String? href, String title) {
    final tap = TapGestureRecognizer()
      ..onTap = () => widget.onTapLink?.call(text, href, title);
    _links.add(tap);
    return tap;
  }

  @override
  TextSpan formatText(MarkdownStyleSheet styleSheet, String code) => TextSpan(
      style: styleSheet.code,
      text: code.endsWith('\n') ? code.substring(0, code.length - 1) : code);

  void _clear() {
    for (final link in _links) {
      link.dispose();
    }
    _links.clear();
    _content = null;
  }

  @override
  void didUpdateWidget(_VisibleBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.node != widget.node ||
        oldWidget.style != widget.style ||
        oldWidget.selectable != widget.selectable ||
        oldWidget.sizedImageBuilder != widget.sizedImageBuilder ||
        oldWidget.softLineBreak != widget.softLineBreak) {
      _clear();
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _clear();
  }

  @override
  void dispose() {
    _clear();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _content ??= _render();

  Widget _render() {
    final parts = MarkdownBuilder(
      delegate: this,
      styleSheet: widget.style,
      selectable: widget.selectable,
      softLineBreak: widget.softLineBreak,
      imageDirectory: null,
      sizedImageBuilder: widget.sizedImageBuilder,
      checkboxBuilder: null,
      bulletBuilder: null,
      builders: const {},
      paddingBuilders: const {},
      listItemCrossAxisAlignment: MarkdownListItemCrossAxisAlignment.baseline,
      fitContent: true,
    ).build([widget.node]);
    if (parts.length == 1) return parts.single;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: parts,
    );
  }
}

/// Inline surfaces share their parent's scrollable. An unbounded preview
/// would force a full document layout just to measure a card's height.
class AdaptiveMarkdownBody extends StatelessWidget {
  const AdaptiveMarkdownBody({
    super.key,
    required this.data,
    this.styleSheet,
    this.selectable = false,
    this.softLineBreak = false,
    this.onTapLink,
    this.streaming = false,
    this.plainText = false,
    this.useReaderTheme = false,
  });

  static bool needsPreview(String data) => needsLazyMarkdown(data);

  final String data;
  final MarkdownStyleSheet? styleSheet;
  final bool selectable, softLineBreak, streaming, plainText, useReaderTheme;
  final MarkdownTapLinkCallback? onTapLink;

  @override
  Widget build(BuildContext context) {
    final style = styleSheet?.p;
    if (!needsPreview(data)) {
      if (streaming) return Text(data, style: style);
      if (plainText) {
        return selectable
            ? SelectableText(data, style: style)
            : Text(data, style: style);
      }
      return MarkdownBody(
        data: data,
        styleSheet: styleSheet,
        selectable: selectable,
        onTapLink: onTapLink,
        softLineBreak: softLineBreak,
      );
    }
    if (streaming) {
      final start = safeTextBoundary(data, data.length - 480);
      return Text(data.substring(start), style: style);
    }
    final end = safeTextBoundary(data, 480);
    final preview = data.substring(0, end);
    final zh = UserStorage.l10n.localeName.startsWith('zh');
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(end == data.length ? preview : '$preview…',
            style: style, maxLines: 7, overflow: TextOverflow.ellipsis),
        TextButton.icon(
          key: const ValueKey('markdown_open_full'),
          style: TextButton.styleFrom(
            padding: EdgeInsets.zero,
            foregroundColor: useReaderTheme ? style?.color : null,
          ),
          onPressed: () => Navigator.of(context).push<void>(MaterialPageRoute(
            builder: (_) => MarkdownReaderPage(
              data: data,
              styleSheet: useReaderTheme ? null : styleSheet,
              softLineBreak: softLineBreak,
              onTapLink: onTapLink,
              initialSource: plainText,
            ),
          )),
          icon: const Icon(Icons.menu_book_outlined, size: 18),
          label: Text(zh ? '阅读全文' : 'Read full text'),
        ),
      ],
    );
  }
}

/// A reader for embedded long documents. Copy always uses the exact input,
/// including any whitespace, source links and Markdown delimiters.
class MarkdownReaderPage extends StatefulWidget {
  const MarkdownReaderPage({
    super.key,
    required this.data,
    this.styleSheet,
    this.softLineBreak = false,
    this.onTapLink,
    this.initialSource = false,
    this.copyKey = const ValueKey('markdown_copy_full'),
  });

  final String data;
  final MarkdownStyleSheet? styleSheet;
  final bool softLineBreak, initialSource;
  final MarkdownTapLinkCallback? onTapLink;
  final Key copyKey;

  @override
  State<MarkdownReaderPage> createState() => _MarkdownReaderPageState();
}

class _MarkdownReaderPageState extends State<MarkdownReaderPage> {
  late bool _source = widget.initialSource;
  final _scroll = ScrollController();
  final _positions = <bool, double>{};

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _toggle() {
    if (_scroll.hasClients) _positions[_source] = _scroll.offset;
    setState(() => _source = !_source);
    if (_scroll.hasClients) _scroll.jumpTo(_positions[_source] ?? 0);
  }

  @override
  Widget build(BuildContext context) {
    final zh = UserStorage.l10n.localeName.startsWith('zh');
    return Scaffold(
      appBar: AppBar(
        title:
            Text(_source ? (zh ? '原文' : 'Source') : (zh ? '全文' : 'Full text')),
        actions: [
          IconButton(
            key: const ValueKey('markdown_toggle_source'),
            icon: Icon(_source ? Icons.menu_book_outlined : Icons.code),
            tooltip: _source
                ? (zh ? '查看排版' : 'Show formatted text')
                : (zh ? '查看原文' : 'Show source'),
            onPressed: _toggle,
          ),
          IconButton(
            key: widget.copyKey,
            tooltip: zh ? '复制全文' : 'Copy full text',
            icon: const Icon(Icons.copy_outlined),
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: widget.data));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                  SnackBar(content: Text(UserStorage.l10n.copiedToClipboard)));
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SelectionArea(
              child: CustomScrollView(
                controller: _scroll,
                slivers: [
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    sliver: MarkdownSliver(
                      data: widget.data,
                      styleSheet: widget.styleSheet,
                      softLineBreak: widget.softLineBreak,
                      onTapLink: widget.onTapLink,
                      source: _source,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
