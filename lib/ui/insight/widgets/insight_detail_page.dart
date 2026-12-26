import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:flutter_svg/flutter_svg.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:memex/data/repositories/get_knowledge_insight_detail.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/insight_detail_model.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/core/cards/native_card_factory.dart';
import 'package:memex/ui/core/cards/native_widget_factory.dart';
import 'package:memex/ui/chat/widgets/open_super_agent_dialog.dart';
import 'package:memex/ui/chat/widgets/reference_asset_formatter.dart';
import 'package:memex/ui/timeline/widgets/timeline_card_detail_screen.dart';
import 'package:memex/utils/toast_helper.dart';
import 'package:memex/ui/core/widgets/detail_page_layout.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:memex/utils/share_service.dart';
import 'package:memex/ui/core/widgets/agent_logo_loading.dart';
import 'package:memex/ui/core/widgets/back_button.dart';

/// Unified AI Insight detail page
class InsightDetailPage extends StatefulWidget {
  final String id;
  final Future<InsightDetailModel> Function(String id)? detailLoader;

  const InsightDetailPage({
    super.key,
    required this.id,
    this.detailLoader,
  });

  /// Factory constructor for insight
  factory InsightDetailPage.insight({required String insightId}) {
    return InsightDetailPage(
      id: insightId,
    );
  }

  @override
  State<InsightDetailPage> createState() => _InsightDetailPageState();
}

class _InsightDetailPageState extends State<InsightDetailPage> {
  InsightDetailModel? _insightDetail;
  bool _isLoading = true;
  String? _errorMessage;
  late final MemexRouter _memexRouter;

  @override
  void initState() {
    super.initState();
    _memexRouter = MemexRouter();
    _fetchDetail();
  }

  Future<void> _fetchDetail() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });

    try {
      final detailLoader =
          widget.detailLoader ?? _memexRouter.fetchInsightDetail;
      final detail = await detailLoader(widget.id);
      if (!mounted) return;
      setState(() {
        _insightDetail = detail;
      });
    } catch (e) {
      if (!mounted) return;
      final message = e is KnowledgeInsightNotFoundException
          ? UserStorage.l10n.insightUnavailableMessage
          : UserStorage.l10n.loadDetailFailedRetry;
      setState(() {
        _errorMessage = message;
      });
      ToastHelper.showError(context, message);
    } finally {
      if (mounted) {
        setState(() {
          _isLoading = false;
        });
      }
    }
  }

  // Get metadata
  InsightMetadataModel? get _metadata {
    return _insightDetail?.insight;
  }

  // Get content
  String get _content {
    return _insightDetail?.content ?? '';
  }

  Widget _buildInsightMarkdown(String content, TextStyle style) {
    return MarkdownSliver(
      data: content,
      softLineBreak: true,
      styleSheet: MarkdownStyleSheet(
        p: style,
        strong: style.copyWith(
          fontWeight: FontWeight.w700,
          color: const Color(0xFF1E293B),
        ),
        em: style.copyWith(fontStyle: FontStyle.italic),
        listBullet: style.copyWith(color: const Color(0xFF5B6CFF)),
        code: TextStyle(
          fontSize: (style.fontSize ?? 14) - 1,
          color: const Color(0xFF334155),
          backgroundColor: const Color(0xFFF7F8FA),
          fontFamily: 'monospace',
        ),
        codeblockDecoration: BoxDecoration(
          color: const Color(0xFFF7F8FA),
          borderRadius: BorderRadius.circular(8),
        ),
      ),
    );
  }

  Widget _buildInsightComment() {
    return SliverPadding(
      padding: const EdgeInsets.only(top: 16),
      sliver: DecoratedSliver(
        decoration: BoxDecoration(
          color: const Color(0xFFF7F8FA),
          borderRadius: BorderRadius.circular(16),
        ),
        sliver: SliverPadding(
          padding: const EdgeInsets.all(16),
          sliver: SliverCrossAxisGroup(
            slivers: [
              const SliverConstrainedCrossAxis(
                maxExtent: 26,
                sliver: SliverToBoxAdapter(
                  child: Padding(
                    padding: EdgeInsets.only(top: 1, right: 10),
                    child: Icon(
                      Icons.auto_awesome,
                      size: 16,
                      color: Color(0xFF5B6CFF),
                    ),
                  ),
                ),
              ),
              _buildInsightMarkdown(
                _content,
                GoogleFonts.inter(
                  fontSize: 14,
                  fontWeight: FontWeight.w400,
                  color: const Color(0xFF4A5565),
                  height: 1.6,
                  letterSpacing: 0,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Get related cards
  List<RelatedCardModel> get _relatedCards {
    return _insightDetail?.relatedCards ?? [];
  }

  Future<void> _shareInsight() async {
    if (_metadata == null) return;
    ToastHelper.showInfo(context, UserStorage.l10n.processingEllipsis);

    final shareWidget = Container(
      width: 400,
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 16),
      child: Center(
        child: FittedBox(
          fit: BoxFit.scaleDown,
          child: SizedBox(
            width: 390, // Standard mobile width to ensure matching layout
            child: _insightDetail?.widgetType == 'native' &&
                    _insightDetail?.widgetTemplate != null
                ? NativeWidgetFactory.build(
                    _insightDetail!.widgetTemplate!,
                    Map<String, dynamic>.from(_insightDetail!.widgetData ?? {})
                      ..addAll({
                        'title': _metadata?.title,
                        'insight': _content,
                        if (_relatedCards.isNotEmpty)
                          'related_fact_ids':
                              _relatedCards.map((c) => c.id).toList(),
                      }),
                  )
                : const SizedBox.shrink(),
          ),
        ),
      ),
    );

    // Build detail-style widget mirroring the insight detail page layout
    final detailWidget = _buildShareDetailWidget();

    await ShareService.shareWidgetAsPoster(
      context,
      shareWidget,
      detailContent: detailWidget,
    );
  }

  void _showChatDialog() {
    if (_metadata == null || _insightDetail == null) return;

    final metadata = _metadata!;

    openSuperAgentDialog(
      context,
      sceneId: widget.id,
      initialRefs: [
        {
          'title': metadata.title,
          'content': _buildInsightReferenceContent(_insightDetail!),
          'type': 'knowledge_insight_card',
        }
      ],
    );
  }

  String _buildInsightReferenceContent(InsightDetailModel detail) {
    final metadata = detail.insight;
    final buffer = StringBuffer()
      ..writeln('Reference Type: knowledge_insight_card')
      ..writeln(
          'Target Insight ID: ${metadata.id.isNotEmpty ? metadata.id : widget.id}')
      ..writeln('Title: ${metadata.title}')
      ..writeln('Insight Type: ${metadata.type}');

    if (detail.content.isNotEmpty) {
      buffer.writeln('Insight Content:\n${detail.content}');
    }
    if (detail.widgetTemplate != null) {
      buffer.writeln('Widget Template ID: ${detail.widgetTemplate}');
    }
    if (detail.widgetData != null) {
      buffer.writeln('Widget Data: ${detail.widgetData}');
    }
    if (detail.relatedCards.isNotEmpty) {
      buffer.writeln('Related Timeline Cards:');
      for (final card in detail.relatedCards) {
        buffer.writeln(_buildRelatedCardReference(card));
      }
    }

    return buffer.toString();
  }

  String _buildRelatedCardReference(RelatedCardModel card) {
    final buffer = StringBuffer()
      ..writeln('- Card ID: ${card.id}')
      ..writeln('  Title: ${card.title ?? ''}');

    if (card.rawText != null && card.rawText!.isNotEmpty) {
      buffer.writeln('  Record Content: ${card.rawText}');
    }
    if (card.tags.isNotEmpty) {
      buffer.writeln('  Tags: ${card.tags.join(', ')}');
    }
    if (card.assets != null && card.assets!.isNotEmpty) {
      buffer.writeln('  Assets:');
      for (final asset in card.assets!) {
        buffer.writeln(
          '    - ${asset.type}: ${formatAssetReferenceForAgent(asset)}',
        );
      }
    }

    return buffer.toString().trimRight();
  }

  /// Builds a long-form detail widget for the "detail style" share image.
  /// Mirrors the insight detail page layout: native widget card → insight
  /// comment → related cards.
  Widget _buildShareDetailWidget() {
    return Container(
      width: 400,
      padding: const EdgeInsets.fromLTRB(24, 24, 24, 20),
      color: const Color(0xFFF7F8FA),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          // 1. Native widget card (detail view)
          if (_insightDetail?.widgetType == 'native' &&
              _insightDetail?.widgetTemplate != null &&
              _insightDetail?.widgetData != null) ...[
            NativeWidgetFactory.buildDetail(
                  _insightDetail!.widgetTemplate!,
                  _insightDetail!.widgetData!,
                ) ??
                const SizedBox.shrink(),

            // 2. Insight comment below card (same as detail page)
            if (_content.isNotEmpty) ...[
              const SizedBox(height: 16),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: const Color(0xFFF7F8FA),
                  borderRadius: BorderRadius.circular(16),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    const Padding(
                      padding: EdgeInsets.only(top: 1),
                      child: Icon(
                        Icons.auto_awesome,
                        size: 16,
                        color: Color(0xFF5B6CFF),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        _content,
                        style: GoogleFonts.inter(
                          fontSize: 14,
                          fontWeight: FontWeight.w400,
                          color: const Color(0xFF4A5565),
                          height: 1.6,
                          letterSpacing: 0,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ],

            const SizedBox(height: 32),
          ] else if (_content.isNotEmpty) ...[
            // Fallback: plain text content
            Text(
              _content,
              style: const TextStyle(
                fontSize: 17,
                color: Color(0xFF334155),
                height: 1.7,
                letterSpacing: 0,
              ),
            ),
            const SizedBox(height: 32),
          ],

          // 3. Related cards section (same as detail page)
          if (_relatedCards.isNotEmpty) ...[
            Text(
              UserStorage.l10n.relatedRecordsCount(_relatedCards.length),
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0A0A0A),
              ),
            ),
            const SizedBox(height: 16),
            ..._relatedCards.map((card) {
              final displayConfigs = card.uiConfigs;
              if (displayConfigs.isEmpty) {
                return const SizedBox.shrink();
              }
              return Padding(
                padding: const EdgeInsets.only(bottom: 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: displayConfigs.map((config) {
                    if (config.templateId == 'legacy_html') {
                      return const SizedBox.shrink();
                    }
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 8.0),
                      child: NativeCardFactory.build(
                        status: card.status,
                        templateId: config.templateId,
                        data: config.data,
                        title: card.title ?? '',
                        tags: card.tags,
                      ),
                    );
                  }).toList(),
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(
        backgroundColor: Colors.white,
        body: Center(child: AgentLogoLoading()),
      );
    }

    if (_errorMessage != null || _metadata == null) {
      return Scaffold(
        backgroundColor: Colors.white,
        appBar: AppBar(
          backgroundColor: Colors.white,
          elevation: 0,
          leading: const AppBackButton(),
        ),
        body: Center(
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.error_outline,
                  size: 48, color: Color(0xFF99A1AF)),
              const SizedBox(height: 12),
              Text(
                _errorMessage ?? UserStorage.l10n.loadFailed,
                style: const TextStyle(
                  fontSize: 14,
                  color: Color(0xFF99A1AF),
                ),
              ),
              const SizedBox(height: 16),
              ElevatedButton(
                onPressed: _fetchDetail,
                child: Text(UserStorage.l10n.reload),
              ),
            ],
          ),
        ),
      );
    }

    final detail = _insightDetail!;
    final metadata = detail.insight;
    final hasNativeCard = detail.widgetType == 'native' &&
        detail.widgetTemplate != null &&
        detail.widgetData != null;
    return DetailPageLayout(
      title: metadata.title,
      icon: metadata.icon,
      type: metadata.type,
      subTitle: UserStorage.l10n.aiInsightDetail,
      actions: [
        GestureDetector(
          onTap: _shareInsight,
          child: SvgPicture.asset(
            'assets/icons/btn_share.svg',
            width: 36,
            height: 36,
          ),
        ),
        const SizedBox(width: 4),
        GestureDetector(
          onTap: _showChatDialog,
          child: SizedBox(
            width: 36,
            height: 36,
            child: Center(
              child: SvgPicture.asset(
                'assets/icons/chat_add.svg',
                width: 22,
                height: 20,
              ),
            ),
          ),
        ),
      ],
      slivers: [
        if (hasNativeCard) ...[
          SliverToBoxAdapter(
            child: NativeWidgetFactory.buildDetail(
              detail.widgetTemplate!,
              detail.widgetData!,
            ),
          ),
          if (_content.isNotEmpty) _buildInsightComment(),
        ] else if (_content.isNotEmpty)
          _buildInsightMarkdown(
            _content,
            const TextStyle(
              fontSize: 17,
              color: Color(0xFF334155),
              height: 1.7,
              letterSpacing: 0,
            ),
          ),
        if (hasNativeCard || _content.isNotEmpty)
          const SliverToBoxAdapter(child: SizedBox(height: 32)),
        if (detail.relatedPkm.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Text(
              UserStorage.l10n.insightSourceNotes,
              style: const TextStyle(
                fontSize: 16,
                fontWeight: FontWeight.bold,
                color: Color(0xFF0A0A0A),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: detail.relatedPkm.length,
            itemBuilder: (context, index) {
              final path = detail.relatedPkm[index];
              final slash = path.lastIndexOf('/');
              final name = path
                  .substring(slash + 1)
                  .replaceFirst(RegExp(r'\.md$', caseSensitive: false), '');
              return ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.article_outlined,
                    color: Color(0xFF5B6CFF)),
                title: Text(name, maxLines: 2, overflow: TextOverflow.ellipsis),
                subtitle: slash < 0
                    ? null
                    : Text(path.substring(0, slash),
                        maxLines: 1, overflow: TextOverflow.ellipsis),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.of(context).push<void>(
                  MaterialPageRoute(
                    builder: (_) => KnowledgeFilePage(filePath: path),
                  ),
                ),
              );
            },
          ),
          const SliverToBoxAdapter(child: SizedBox(height: 16)),
        ],
        if (_relatedCards.isNotEmpty) ...[
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: Text(
                UserStorage.l10n.relatedRecordsCount(_relatedCards.length),
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFF0A0A0A),
                ),
              ),
            ),
          ),
          SliverList.builder(
            itemCount: _relatedCards.length,
            itemBuilder: (context, index) {
              final card = _relatedCards[index];
              void onTap() {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (_) => TimelineCardDetailScreen(
                      cardId: card.id,
                    ),
                  ),
                );
              }

              return _RelatedCardItem(
                card: card,
                onTap: onTap,
              );
            },
          ),
        ] else if (detail.relatedPkm.isEmpty)
          SliverToBoxAdapter(
            child: Center(
              child: Padding(
                padding: const EdgeInsets.all(32.0),
                child: Text(
                  UserStorage.l10n.noRelatedRecords,
                  style: const TextStyle(
                    fontSize: 14,
                    color: Color(0xFF99A1AF),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _RelatedCardItem extends StatelessWidget {
  final RelatedCardModel card;
  final VoidCallback onTap;

  const _RelatedCardItem({
    required this.card,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    // Only show native cards
    final displayConfigs = card.uiConfigs;

    if (displayConfigs.isEmpty) {
      return const SizedBox.shrink();
    }

    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: displayConfigs.map((config) {
          if (config.templateId == 'legacy_html') {
            return const SizedBox.shrink();
          }

          return Padding(
            padding: const EdgeInsets.only(bottom: 8.0),
            child: NativeCardFactory.build(
              status: card.status,
              templateId: config.templateId,
              data: config.data,
              title: card.title ?? '',
              tags: card.tags,
              onTap: onTap,
            ),
          );
        }).toList(),
      ),
    );
  }
}
