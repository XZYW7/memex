import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_markdown/flutter_markdown.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/domain/models/timeline_card_model.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/chat/widgets/open_super_agent_dialog.dart';
import 'package:memex/ui/core/cards/templates/classic_card.dart';
import 'package:memex/ui/core/widgets/agent_logo_loading.dart';
import 'package:memex/ui/core/widgets/back_button.dart';
import 'package:memex/ui/core/widgets/lazy_markdown.dart';
import 'package:memex/ui/knowledge/view_models/knowledge_base_viewmodel.dart';
import 'package:memex/ui/knowledge/view_models/knowledge_file_viewmodel.dart';
import 'package:memex/ui/settings/view_models/pkm_processing_viewmodel.dart';
import 'package:memex/ui/settings/widgets/pkm_structure_card.dart';
import 'package:memex/ui/timeline/widgets/timeline_card_detail_screen.dart';
import 'package:memex/utils/logger.dart';
import 'package:memex/utils/result.dart';
import 'package:memex/utils/share_service.dart';
import 'package:memex/utils/toast_helper.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:path/path.dart' as path;
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

final _logger = getLogger('KnowledgeFilePage');

// Knowledge paths use forward slashes on every platform. Decode individual
// file names only once so an encoded separator cannot change the path depth.
String? _linkedNote(String current, String href) {
  if (href.isEmpty || href.contains(RegExp(r'[?#]'))) return null;
  final folder = current.split('/')..removeLast();
  final segments = href.split('/');
  if (!segments.last.toLowerCase().endsWith('.md')) return null;
  try {
    for (final segment in segments) {
      if (segment == '.') continue;
      if (segment == '..') {
        if (folder.isEmpty) return null;
        folder.removeLast();
        continue;
      }
      final name = Uri.decodeComponent(segment);
      if (name.isEmpty ||
          name.startsWith('.') ||
          name.endsWith('.') ||
          name.trim() != name ||
          name.contains(RegExp(r'[\x00-\x1f/\\:*?"<>|%]'))) {
        return null;
      }
      folder.add(name);
    }
  } on ArgumentError {
    return null;
  } on FormatException {
    return null;
  }
  final target = folder.join('/');
  return target == current ? null : target;
}

class KnowledgeFilePage extends StatefulWidget {
  final String filePath;
  final String? _from;

  const KnowledgeFilePage({super.key, required this.filePath}) : _from = null;
  const KnowledgeFilePage._linked(this.filePath, this._from);

  @override
  State<KnowledgeFilePage> createState() => _KnowledgeFilePageState();
}

class _KnowledgeFilePageState extends State<KnowledgeFilePage> {
  late final MemexRouter _memexRouter;
  late KnowledgeFileViewModel _file;
  late String _documentPath = widget.filePath;
  bool _isLoading = true;
  bool _loadFailed = false;
  bool _isDownloading = false;
  bool _organizing = false;

  @override
  void initState() {
    super.initState();
    _memexRouter = context.read<MemexRouter?>() ?? MemexRouter();
    _file = KnowledgeFileViewModel(router: _memexRouter);
    unawaited(_loadFile());
  }

  @override
  void dispose() {
    _file.dispose();
    super.dispose();
  }

  Future<void> _loadFile() async {
    final result = await _file.load(_documentPath);
    if (!mounted) return;
    if (result.isOk) {
      context.read<KnowledgeBaseViewModel?>()?.opened(_documentPath);
    }
    setState(() {
      _isLoading = false;
      _loadFailed = !result.isOk;
    });
  }

  Future<void> _downloadFile() async {
    if (_isLoading || _isDownloading) return;

    setState(() => _isDownloading = true);
    try {
      await ShareService.shareTextAsFile(
        context,
        fileName: path.basename(_documentPath),
        content: _file.original,
        mimeType: 'text/markdown',
        text: UserStorage.l10n.sharedFromMemex,
      );
    } catch (e, stackTrace) {
      _logger.severe('Failed to download knowledge file: $e', e, stackTrace);
      if (mounted) {
        ToastHelper.showError(
          context,
          UserStorage.l10n.downloadFailed(e.toString()),
        );
      }
    } finally {
      if (mounted) {
        setState(() => _isDownloading = false);
      }
    }
  }

  Future<void> _move() async {
    var proposed = _documentPath;
    final target = await showDialog<String>(
        context: context,
        builder: (ctx) => AlertDialog(
                title: Text(UserStorage.l10n.libraryMove),
                content: TextFormField(
                    initialValue: proposed,
                    autofocus: true,
                    decoration: const InputDecoration(prefixText: 'PKM/'),
                    onChanged: (value) => proposed = value,
                    onFieldSubmitted: (value) =>
                        Navigator.pop(ctx, value.trim())),
                actions: [
                  TextButton(
                      onPressed: () => Navigator.pop(ctx),
                      child: Text(UserStorage.l10n.cancel)),
                  TextButton(
                      onPressed: () => Navigator.pop(ctx, proposed.trim()),
                      child: Text(UserStorage.l10n.save))
                ]));
    if (target == null || target == _documentPath || !mounted) return;
    final result =
        await _memexRouter.moveLibraryDocument(_documentPath, target);
    if (!mounted) return;
    result.when(
        onOk: (_) {
          setState(() => _documentPath = target);
        },
        onError: (e, _) => ToastHelper.showError(
            context, UserStorage.l10n.operationFailed(e.toString())));
  }

  Future<void> _organize() async {
    if (_organizing || _isLoading || _loadFailed) return;
    final note = _documentPath;
    final vm = PkmProcessingViewModel(router: _memexRouter);
    _organizing = true;
    try {
      final changed = await PkmStructureCard.forNote(context, vm, note);
      if (!mounted || !changed || _documentPath != note) return;
      // A split may have moved some source cards into child documents.
      _file.dispose();
      _file = KnowledgeFileViewModel(router: _memexRouter);
      setState(() => _isLoading = true);
      await _loadFile();
    } finally {
      _organizing = false;
      vm.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final vm = context.watch<KnowledgeBaseViewModel?>();
    final canOrganize = !_isLoading &&
        !_loadFailed &&
        PkmProcessingViewModel.supportsStructure(_documentPath);
    return Scaffold(
      backgroundColor: Colors.white,
      appBar: AppBar(
        title: Text(path.basename(_documentPath),
            style: const TextStyle(
                color: Color(0xFF1E293B),
                fontSize: 16,
                fontWeight: FontWeight.bold)),
        backgroundColor: Colors.white,
        elevation: 0,
        leading: const AppBackButton(),
        iconTheme: const IconThemeData(color: Color(0xFF64748B)),
        actions: [
          if (vm != null || canOrganize)
            PopupMenuButton<String>(
                onSelected: (action) async {
                  if (action == 'structure') {
                    await _organize();
                    return;
                  }
                  if (vm == null) return;
                  if (action == "move") {
                    await _move();
                    return;
                  }
                  if (!await vm.toggle(_documentPath, pin: action == 'pin') &&
                      context.mounted) {
                    ToastHelper.showError(
                        context, UserStorage.l10n.dataLoadFailedRetry);
                  }
                },
                itemBuilder: (_) => [
                      if (canOrganize)
                        PopupMenuItem(
                          key: const Key('pkm-this-note'),
                          value: 'structure',
                          child: Text(UserStorage.l10n.structureThis),
                        ),
                      if (vm != null) ...[
                        PopupMenuItem(
                            value: "move",
                            child: Text(UserStorage.l10n.libraryMove)),
                        PopupMenuItem(
                            value: 'pin',
                            child: Text(vm.pinned.contains(_documentPath)
                                ? UserStorage.l10n.libraryUnpin
                                : UserStorage.l10n.libraryPin)),
                        PopupMenuItem(
                            value: 'hide',
                            child: Text(vm.hidden.contains(_documentPath)
                                ? UserStorage.l10n.libraryShow
                                : UserStorage.l10n.libraryHide))
                      ]
                    ]),
          IconButton(
              icon: const Icon(Icons.auto_fix_high_outlined),
              tooltip: UserStorage.l10n.libraryOrganize,
              onPressed: () => openSuperAgentDialog(context,
                  initialDraftText:
                      '${UserStorage.l10n.libraryOrganizeDraft}\n/PKM/$_documentPath')),
          IconButton(
            key: const ValueKey('knowledge_file_download_button'),
            tooltip: UserStorage.l10n.downloadFile,
            onPressed: (_isLoading || _loadFailed || _isDownloading)
                ? null
                : _downloadFile,
            icon: _isDownloading
                ? const SizedBox(
                    width: 20,
                    height: 20,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.download_rounded),
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: AgentLogoLoading())
          : CustomScrollView(
              slivers: [
                if (_loadFailed)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: TextButton(
                        onPressed: () {
                          setState(() => _isLoading = true);
                          unawaited(_loadFile());
                        },
                        child: Text(UserStorage.l10n.dataLoadFailedRetry),
                      ),
                    ),
                  ),
                SliverPadding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
                  sliver: MarkdownSliver(
                    data: _file.markdown,
                    softLineBreak: false,
                    selectable: true,
                    styleSheet: MarkdownStyleSheet(
                      h1: const TextStyle(
                          fontSize: 24,
                          fontWeight: FontWeight.w900,
                          height: 1.5,
                          letterSpacing: -0.5),
                      h2: const TextStyle(
                          fontSize: 20,
                          fontWeight: FontWeight.bold,
                          height: 1.5),
                      p: const TextStyle(
                          fontSize: 15, height: 1.8, color: Color(0xFF334155)),
                      blockquote: const TextStyle(
                          color: Color(0xFF6366F1),
                          fontStyle: FontStyle.italic),
                      blockquoteDecoration: BoxDecoration(
                        color: const Color(0xFFEEF2FF),
                        borderRadius: BorderRadius.circular(8),
                        border: const Border(
                            left:
                                BorderSide(color: Color(0xFF6366F1), width: 4)),
                      ),
                    ),
                    onTapLink: (text, href, title) {
                      if (href != null && href.startsWith('fact:')) {
                        final id = href.substring(5);
                        _scrollToCardOrOpen(id);
                      } else if (href != null &&
                          RegExp(r'^https://www\.notion\.so/[0-9a-f]{32}$')
                              .hasMatch(href)) {
                        unawaited(_openDiary(href));
                      } else if (href != null) {
                        final target = _linkedNote(_documentPath, href);
                        if (target == null) return;
                        if (target == widget._from) {
                          Navigator.pop(context);
                        } else {
                          Navigator.push<void>(
                            context,
                            MaterialPageRoute(
                              builder: (_) => KnowledgeFilePage._linked(
                                  target, _documentPath),
                            ),
                          );
                        }
                      }
                    },
                  ),
                ),
                if (_file.sourceCount > 0) ...[
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
                  _sourceTrace(),
                ],
              ],
            ),
    );
  }

  Widget _sourceTrace() {
    return DecoratedSliver(
      decoration: const BoxDecoration(
        color: Color(0xFFF8F9FA),
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      sliver: ListenableBuilder(
        listenable: _file,
        child: SliverToBoxAdapter(
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: 1,
                    color: const Color(0xFFE2E8F0), // Slate 200
                  ),
                ),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(Icons.link,
                          size: 12, color: Color(0xFF94A3B8)),
                      const SizedBox(width: 4),
                      Text(
                          UserStorage.l10n
                              .sourceTraceWithCount(_file.sourceCount),
                          style: const TextStyle(
                              fontSize: 10,
                              fontWeight: FontWeight.bold,
                              color: Color(0xFF94A3B8),
                              letterSpacing: 1.2)),
                    ],
                  ),
                ),
                Expanded(
                  child: Container(
                    height: 1,
                    color: const Color(0xFFE2E8F0), // Slate 200
                  ),
                ),
              ],
            ),
          ),
        ),
        builder: (context, header) => SliverMainAxisGroup(
          slivers: [
            header!,
            SliverPadding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              sliver: SliverList.builder(
                itemCount: _file.cardCount,
                itemBuilder: (context, index) => Padding(
                  padding: EdgeInsets.only(top: index == 0 ? 0 : 12),
                  child: _buildSourceCard(_file.cardAt(index)),
                ),
              ),
            ),
            if (_file.sourceFailed)
              SliverToBoxAdapter(
                child: Center(
                  child: TextButton(
                    onPressed: _file.loadMore,
                    child: Text(UserStorage.l10n.retry),
                  ),
                ),
              )
            else if (_file.hasMore)
              SliverLayoutBuilder(builder: (context, constraints) {
                // A SliverList may build its first child even far off screen.
                // Wait for the visible footer on first load. The Markdown
                // parsing placeholder can still leave some cache space below
                // the screen. Prefetch later batches in that cache window.
                final near = _file.cardCount == 0
                    ? constraints.remainingPaintExtent > 0
                    : constraints.remainingCacheExtent > 0;
                if (!near) {
                  return const SliverToBoxAdapter(child: SizedBox(height: 76));
                }
                if (!_file.loadingSources) {
                  WidgetsBinding.instance.addPostFrameCallback((_) {
                    if (mounted && !_file.sourceFailed) {
                      unawaited(_file.loadMore());
                    }
                  });
                }
                return const SliverToBoxAdapter(
                  child: Center(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: CircularProgressIndicator(),
                    ),
                  ),
                );
              }),
            const SliverToBoxAdapter(child: SizedBox(height: 30)),
          ],
        ),
      ),
    );
  }

  Widget _buildSourceCard(TimelineCardModel card) {
    // Map TimelineCardModel to ClassicCard data structure
    // Logic adapted from TimelinePage long-press Classic Mode
    final audioAssets = card.assets?.where((a) => a.isAudio).toList() ?? [];

    final classicData = <String, dynamic>{
      'content': card.rawText ?? '',
      'images':
          card.assets?.where((a) => a.isImage).map((a) => a.url).toList() ?? [],
      'audioUrl': audioAssets.isNotEmpty ? audioAssets.first.url : null,
      'tags': [], // Force text-only/clean look without tags for Source Trace
      'status': card.status,
    };

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // Header: Original Input • Time
        Padding(
          padding: const EdgeInsets.only(left: 4, bottom: 6),
          child: Row(
            children: [
              Text(
                UserStorage.l10n.originalInput,
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFCBD5E1), // Slate 300
                  letterSpacing: 1.5,
                ),
              ),
              const SizedBox(width: 8),
              const Icon(Icons.circle,
                  size: 4,
                  color: Color(
                      0xFFE2E8F0)), // Slate 200, slightly lighter separator
              const SizedBox(width: 8),
              Text(
                card.displayTime(UserStorage.l10n),
                style: const TextStyle(
                  fontSize: 10,
                  fontWeight: FontWeight.bold,
                  color: Color(0xFFCBD5E1), // Slate 300
                  letterSpacing: 1.5,
                ),
              ),
            ],
          ),
        ),
        // Card Content
        ClassicCard(
          data: classicData,
          onTap: () {
            Navigator.push(
              context,
              MaterialPageRoute(
                builder: (_) => TimelineCardDetailScreen(cardId: card.id),
              ),
            );
          },
        ),
      ],
    );
  }

  Future<void> _openDiary(String url) async {
    try {
      if (await launchUrl(Uri.parse(url),
          mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // A device without a URL handler can still copy the source link.
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: const Text('Notion'),
        content: SelectableText(url),
      ),
    );
  }

  void _scrollToCardOrOpen(String id) {
    // If card is already in the list at bottom, maybe highlight it?
    // Or just open detail page directly.
    Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => TimelineCardDetailScreen(cardId: id),
      ),
    );
  }
}
