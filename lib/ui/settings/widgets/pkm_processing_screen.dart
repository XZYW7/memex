import 'package:flutter/material.dart';
import 'package:memex/domain/models/pkm_processing.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/knowledge/widgets/knowledge_file_page.dart';
import 'package:memex/ui/settings/view_models/pkm_processing_viewmodel.dart';
import 'package:memex/ui/settings/widgets/pkm_structure_card.dart';
import 'package:memex/utils/user_storage.dart';

class PkmProcessingSettingsTile extends StatelessWidget {
  const PkmProcessingSettingsTile({super.key, required this.createViewModel});

  final PkmProcessingViewModel Function() createViewModel;

  Future<void> _open(BuildContext context) async {
    final vm = createViewModel();
    final page = MaterialPageRoute<void>(
      builder: (_) => PkmProcessingScreen(viewModel: vm),
    );
    try {
      await Navigator.of(context).push(page);
      await page.completed;
    } finally {
      vm.dispose();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return Card(
      child: ListTile(
        key: const Key('pkm-processing'),
        leading: const Icon(Icons.library_books_outlined),
        title: Text(l.pkmProcessingTitle),
        subtitle: Text(l.pkmProcessingSubtitle),
        trailing: const Icon(Icons.chevron_right),
        onTap: () => _open(context),
      ),
    );
  }
}

class PkmProcessingScreen extends StatefulWidget {
  const PkmProcessingScreen({super.key, required this.viewModel});

  final PkmProcessingViewModel viewModel;

  @override
  State<PkmProcessingScreen> createState() => _PkmProcessingScreenState();
}

class _PkmProcessingScreenState extends State<PkmProcessingScreen> {
  PkmProcessingViewModel get _vm => widget.viewModel;

  @override
  void initState() {
    super.initState();
    _vm.load();
  }

  Future<void> _enable() async {
    final revision = _vm.revision;
    final l = UserStorage.l10n;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l.pkmConfirmTitle),
        content: Text(l.pkmConsent),
        actions: [
          TextButton(
            key: const Key('pkm-cancel'),
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const Key('pkm-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.pkmConfirm),
          ),
        ],
      ),
    );
    if (mounted && confirmed == true) {
      await _vm.start(confirmedRevision: revision);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.pkmProcessingTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
              child: ListenableBuilder(
                listenable: _vm,
                builder: (context, _) => _content(context),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _content(BuildContext context) {
    final status = _vm.status;
    final l = UserStorage.l10n;
    if (status == null) {
      final issue = _vm.issue;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(issue == null ? l.pkmReading : l.pkmProblem(issue)),
          const SizedBox(height: 12),
          if (issue == null)
            const LinearProgressIndicator()
          else
            OutlinedButton(
              key: const Key('pkm-reload'),
              onPressed: _vm.pending ? null : _vm.load,
              child: Text(l.retry),
            ),
        ],
      );
    }

    final theme = Theme.of(context);
    final busy =
        _vm.pending || _vm.structurePending || _vm.structure?.running == true;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _ProgressCard(status: status),
        const SizedBox(height: 20),
        if (!status.enabled) ...[
          Text(l.pkmIntro, style: theme.textTheme.bodyLarge),
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('pkm-start'),
            icon: const Icon(Icons.play_arrow_rounded),
            onPressed: busy || status.running ? null : _enable,
            label: Text(status.total > 0 ? l.pkmResume : l.pkmEnable),
          ),
        ] else ...[
          if (!status.running) ...[
            FilledButton.icon(
              key: const Key('pkm-retry'),
              icon: const Icon(Icons.refresh),
              onPressed: busy ? null : () => _vm.start(),
              label: Text(_needsRetry(status) ? l.pkmRetry : l.pkmRunNow),
            ),
            const SizedBox(height: 8),
          ],
          OutlinedButton.icon(
            key: const Key('pkm-pause'),
            icon: const Icon(Icons.pause_rounded),
            onPressed: busy ? null : _vm.pause,
            label: Text(l.pkmPause),
          ),
        ],
        const SizedBox(height: 16),
        Text(
          status.enabled ? l.pkmForeground : l.pkmPreserve,
          style: theme.textTheme.bodyMedium?.copyWith(
            color: theme.colorScheme.onSurfaceVariant,
          ),
        ),
        const SizedBox(height: 24),
        PkmStructureCard(
          viewModel: _vm,
          openIndex: () => Navigator.push<void>(
            context,
            MaterialPageRoute(
              builder: (_) =>
                  const KnowledgeFilePage(filePath: pkmNavigationPath),
            ),
          ),
        ),
      ],
    );
  }
}

bool _needsRetry(PkmProgress status) =>
    status.failed > 0 ||
    (status.error != null &&
        !const {'empty', 'input', 'limit'}.contains(status.error));

class _ProgressCard extends StatelessWidget {
  const _ProgressCard({required this.status});
  final PkmProgress status;

  String get _title {
    final l = UserStorage.l10n;
    if (status.running) {
      return status.total == 0 ? l.pkmScanning : l.pkmOrganizing;
    }
    if (!status.enabled) return status.total > 0 ? l.pkmPaused : l.pkmOff;
    if (_needsRetry(status)) return l.pkmAttention;
    return l.pkmEnabled;
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    final date = status.currentDate;
    final error = status.error;
    final hasTotal = status.total > 0;

    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(
                status.running
                    ? Icons.auto_awesome_outlined
                    : status.enabled
                        ? Icons.library_books_outlined
                        : Icons.pause_circle_outline,
                color:
                    status.enabled ? colors.primary : colors.onSurfaceVariant,
              ),
              const SizedBox(width: 12),
              Expanded(child: Text(_title, style: theme.textTheme.titleMedium)),
            ]),
            if (hasTotal) ...[
              const SizedBox(height: 14),
              Text(l.pkmSources(status.cards, status.diaries)),
              const SizedBox(height: 12),
              Text(l.pkmProgress(status.done, status.total),
                  style: theme.textTheme.titleSmall),
            ],
            if (hasTotal || status.running) ...[
              const SizedBox(height: 10),
              LinearProgressIndicator(
                key: const Key('pkm-progress'),
                value: hasTotal
                    ? (status.done / status.total).clamp(0.0, 1.0)
                    : null,
              ),
            ],
            if (status.running && date != null && date.isNotEmpty) ...[
              const SizedBox(height: 10),
              Text(l.pkmDate(date)),
            ],
            if (hasTotal || status.failed > 0 || status.skipped > 0) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 16,
                runSpacing: 6,
                children: [
                  Text(l.pkmSaved(status.saved)),
                  Text(l.pkmSkipped(status.skipped)),
                  if (status.failed > 0)
                    Text(l.pkmFailed(status.failed),
                        style: TextStyle(color: colors.error)),
                ],
              ),
            ],
            if (error != null) ...[
              const SizedBox(height: 12),
              Semantics(
                liveRegion: true,
                child: Text(
                  l.pkmProblem(error),
                  key: const Key('pkm-issue'),
                  style: TextStyle(
                      color: _needsRetry(status)
                          ? colors.error
                          : colors.onSurfaceVariant),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
