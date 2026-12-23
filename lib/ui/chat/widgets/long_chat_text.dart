import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/core/widgets/markdown_blocks.dart';
import 'package:memex/ui/core/themes/app_colors.dart';
import 'package:memex/utils/user_storage.dart';

/// A bounded transcript preview. Keep the original message intact for reading
/// and copying, including unfinished Markdown and very long single paragraphs.
class LongChatText extends StatelessWidget {
  static const threshold = 4096;
  static const _previewSize = 480;

  const LongChatText({
    super.key,
    required this.text,
    required this.style,
    this.streaming = false,
    this.markdown = false,
    this.onTapLink,
  });

  final String text;
  final TextStyle style;
  final bool streaming;
  final bool markdown;
  final MarkdownTapLinkCallback? onTapLink;

  @override
  Widget build(BuildContext context) {
    final zh = UserStorage.l10n.localeName.startsWith('zh');
    if (streaming) {
      final start = safeTextBoundary(text, text.length - _previewSize);
      return Text('…${text.substring(start)}', style: style);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${text.substring(0, safeTextBoundary(text, _previewSize))}…',
          maxLines: 7,
          overflow: TextOverflow.ellipsis,
          style: style,
        ),
        TextButton.icon(
          key: const ValueKey('chat_read_full_text'),
          style: TextButton.styleFrom(
            foregroundColor:
                style.color == Colors.white ? Colors.white : AppColors.primary,
            padding: EdgeInsets.zero,
          ),
          icon: const Icon(Icons.menu_book_outlined, size: 18),
          label: Text(zh ? '阅读完整原文' : 'Read full text'),
          onPressed: () {
            Navigator.of(context).push<void>(
              MaterialPageRoute(
                  builder: (_) => MarkdownReaderPage(
                        data: text,
                        initialSource: !markdown ||
                            !RegExp(r'[\n\r*_~#>\[\x60|]').hasMatch(text),
                        copyKey: const ValueKey('chat_copy_full_text'),
                        softLineBreak: true,
                        onTapLink: onTapLink,
                      )),
            );
          },
        ),
      ],
    );
  }
}
