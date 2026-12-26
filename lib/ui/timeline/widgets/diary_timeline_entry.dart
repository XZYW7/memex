import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:memex/domain/models/diary_feed.dart';
import 'package:memex/l10n/diary_feed_labels.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/core/cards/ui/timeline_card_container.dart';
import 'package:memex/ui/core/themes/design_system.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/timeline/view_models/diary_feed_viewmodel.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:url_launcher/url_launcher.dart';

/// A read-only reference to an entry in the connected diary. Only the reader
/// requests the full text. The timeline never lays out Markdown for previews.
class DiaryTimelineEntry extends StatelessWidget {
  const DiaryTimelineEntry({
    super.key,
    required this.item,
    required this.viewModel,
    this.onOpenImportedCard,
  });

  final DiaryFeedItem item;
  final DiaryFeedViewModel viewModel;
  final VoidCallback? onOpenImportedCard;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final current = viewModel.current(item);
        if (current == null) return const SizedBox.shrink();
        return Padding(
          padding: const EdgeInsets.only(bottom: 20),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Text(current.date, style: AppTextStyles.timestampHeader),
              ),
              TimelineCard(
                key: ValueKey('timeline-diary-${current.id}'),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => _DiaryReader(
                      item: current,
                      viewModel: viewModel,
                    ),
                  ),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    _DiaryHeader(item: current),
                    const SizedBox(height: 12),
                    Text(
                      current.preview.isEmpty || current.preview == '…'
                          ? UserStorage.l10n.diaryReadEntry
                          : current.preview,
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        fontSize: 15,
                        height: 1.6,
                        color: AppColors.textSecondary,
                      ),
                    ),
                    if (onOpenImportedCard != null)
                      TextButton.icon(
                        style: TextButton.styleFrom(
                          padding: EdgeInsets.zero,
                          visualDensity: VisualDensity.compact,
                        ),
                        onPressed: onOpenImportedCard,
                        icon: const Icon(Icons.history, size: 16),
                        label: Text(UserStorage.l10n.diaryImportedCard),
                      ),
                  ],
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

class _DiaryHeader extends StatelessWidget {
  const _DiaryHeader({required this.item});
  final DiaryFeedItem item;

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    final status = l.diaryLinkLabel(item.link);
    final color = switch (item.link) {
      DiaryLinkState.linked => AppColors.success,
      DiaryLinkState.changed => AppColors.warning,
      DiaryLinkState.conflict => AppColors.danger,
      _ => AppColors.textTertiary,
    };
    return Row(
      children: [
        const Icon(Icons.menu_book_rounded, size: 20, color: AppColors.primary),
        const SizedBox(width: 8),
        Expanded(
          child: Wrap(
            crossAxisAlignment: WrapCrossAlignment.center,
            spacing: 8,
            runSpacing: 6,
            children: [
              const Text('Notion', style: AppTextStyles.commentName),
              Text(item.shared ? l.diarySharedTarget : l.diaryPersonal,
                  style: AppTextStyles.commentContent),
              if (status != null)
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: color.withValues(alpha: .12),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Padding(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 2),
                    child: Text(status,
                        style: AppTextStyles.timestampHeader.copyWith(
                          color: AppColors.textSecondary,
                        )),
                  ),
                ),
            ],
          ),
        ),
      ],
    );
  }
}

class _DiaryReader extends StatelessWidget {
  const _DiaryReader({required this.item, required this.viewModel});

  final DiaryFeedItem item;
  final DiaryFeedViewModel viewModel;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: viewModel,
      builder: (context, _) {
        final current = viewModel.current(item);
        return Scaffold(
          backgroundColor: AppColors.cardBackground,
          appBar: AppBar(
            title: Text(current?.date ?? UserStorage.l10n.diaryTitle),
            backgroundColor: AppColors.cardBackground,
          ),
          body: SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 760),
                // Drop in-flight reads on revocation. A PKM-only refresh
                // retains the text token and therefore the reader position.
                child: current == null
                    ? const _Unavailable()
                    : _DiaryDocument(
                        key: ObjectKey(current.session),
                        item: current,
                        viewModel: viewModel,
                      ),
              ),
            ),
          ),
        );
      },
    );
  }
}

class _Unavailable extends StatelessWidget {
  const _Unavailable();

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.all(24),
      child: Text(UserStorage.l10n.diaryEntryUnavailable),
    );
  }
}

class _DiaryDocument extends StatefulWidget {
  const _DiaryDocument({
    super.key,
    required this.item,
    required this.viewModel,
  });

  final DiaryFeedItem item;
  final DiaryFeedViewModel viewModel;

  @override
  State<_DiaryDocument> createState() => _DiaryDocumentState();
}

class _DiaryDocumentState extends State<_DiaryDocument> {
  late final _body = widget.viewModel.body(widget.item);
  static final _pageId = RegExp(r'^[0-9a-f]{32}$');

  bool get _isCurrent =>
      identical(widget.viewModel.current(widget.item), widget.item);

  Future<void> _openNotion() async {
    if (!_isCurrent || !_pageId.hasMatch(widget.item.id)) return;
    final uri = Uri.https('www.notion.so', '/${widget.item.id}');
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // No URL handler. Do not log the page ID or platform exception.
    }
    if (mounted && _isCurrent) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(UserStorage.l10n.diaryOpenFailed)),
      );
    }
  }

  static Widget _imagePlaceholder(MarkdownImageConfig _) => Text(
        UserStorage.l10n.diaryImagePlaceholder,
        style: AppTextStyles.commentContent,
      );

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final l = UserStorage.l10n;
    final path = switch (item.link) {
      DiaryLinkState.linked || DiaryLinkState.changed => item.pkmPath,
      _ => null,
    };
    return FutureBuilder<String?>(
      future: _body,
      builder: (context, snapshot) {
        if (snapshot.connectionState != ConnectionState.done) {
          return const CircularProgressIndicator();
        }
        final text = snapshot.data;
        if (text == null || !_isCurrent) return const _Unavailable();
        return SelectionArea(
          child: CustomScrollView(
            slivers: [
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      _DiaryHeader(item: item),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        children: [
                          if (_pageId.hasMatch(item.id))
                            TextButton.icon(
                              icon: const Icon(Icons.open_in_new, size: 18),
                              label: Text(l.diaryOpenEntry),
                              onPressed: _openNotion,
                            ),
                          if (path != null && path.isNotEmpty)
                            TextButton.icon(
                              icon: const Icon(Icons.library_books_outlined,
                                  size: 18),
                              label: Text(l.diaryLinkedNote),
                              onPressed: () {
                                if (!_isCurrent) return;
                                Navigator.of(context).push<void>(
                                  MaterialPageRoute(
                                    builder: (_) =>
                                        KnowledgeFilePage(filePath: path),
                                  ),
                                );
                              },
                            ),
                        ],
                      ),
                      const Divider(),
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                // Diary Markdown is untrusted. Never follow links from the
                // body or let the renderer fetch remote or local images.
                sliver: MarkdownSliver(
                  data: text,
                  softLineBreak: true,
                  renderBreakTags: true,
                  sizedImageBuilder: _imagePlaceholder,
                  styleSheet: MarkdownStyleSheet(
                    p: const TextStyle(
                      fontSize: 16,
                      height: 1.75,
                      color: AppColors.textSecondary,
                    ),
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}
