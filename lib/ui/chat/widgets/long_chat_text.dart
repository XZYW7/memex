import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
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
  });

  final String text;
  final TextStyle style;
  final bool streaming;

  @override
  Widget build(BuildContext context) {
    final zh = UserStorage.l10n.localeName.startsWith('zh');
    if (streaming) {
      final start = _safeOffset(text, text.length - _previewSize);
      return Text('…${text.substring(start)}', style: style);
    }
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          '${text.substring(0, _safeOffset(text, _previewSize))}…',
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
              MaterialPageRoute(builder: (_) => _MessageReader(text: text)),
            );
          },
        ),
      ],
    );
  }
}

int _safeOffset(String text, int offset) {
  if (offset <= 0) return 0;
  if (offset >= text.length) return text.length;
  // Never split a UTF-16 surrogate pair.
  return text.codeUnitAt(offset) & 0xfc00 == 0xdc00 ? offset - 1 : offset;
}

/// Each boundary depends only on the nearby characters. The list can jump
/// directly to a distant segment without scanning or parsing preceding text.
class _MessageReader extends StatelessWidget {
  const _MessageReader({required this.text});

  final String text;
  static const _chunkSize = 1200;

  int _boundary(int index) {
    final end = index * _chunkSize;
    if (end == 0 || end >= text.length) return _safeOffset(text, end);
    final window = text.substring(end - 240, end);
    var separator = window.lastIndexOf('\n');
    if (separator == -1) separator = window.lastIndexOf(' ');
    return separator == -1
        ? _safeOffset(text, end)
        : end - window.length + separator + 1;
  }

  @override
  Widget build(BuildContext context) {
    final zh = UserStorage.l10n.localeName.startsWith('zh');
    return Scaffold(
      appBar: AppBar(
        title: Text(zh ? '消息原文' : 'Original message'),
        actions: [
          IconButton(
            key: const ValueKey('chat_copy_full_text'),
            icon: const Icon(Icons.copy_outlined),
            tooltip: zh ? '复制全文' : 'Copy full text',
            onPressed: () async {
              await Clipboard.setData(ClipboardData(text: text));
              if (!context.mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(UserStorage.l10n.copiedToClipboard)),
              );
            },
          ),
        ],
      ),
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: SelectionArea(
              child: ListView.builder(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                itemCount: (text.length / _chunkSize).ceil(),
                itemBuilder: (_, index) => Text(
                  text.substring(_boundary(index), _boundary(index + 1)),
                  style: const TextStyle(fontSize: 16, height: 1.65),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}
