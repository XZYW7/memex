import 'package:flutter/material.dart';
import 'package:memex/domain/models/pkm_structure.dart';
import 'package:memex/l10n/pkm_processing_labels.dart';
import 'package:memex/ui/settings/view_models/pkm_processing_viewmodel.dart';
import 'package:memex/utils/user_storage.dart';

enum _Scope { automatic, one, all }

/// Independent consent for article maintenance. A manual pass never opts in
/// to future calls, and cancelling a picker cannot turn into a full scan.
class PkmStructureCard extends StatelessWidget {
  const PkmStructureCard(
      {super.key, required this.viewModel, required this.openIndex});

  final PkmProcessingViewModel viewModel;
  final VoidCallback openIndex;

  Future<void> _request(BuildContext context, _Scope scope) async {
    final vm = viewModel;
    if (!vm.canOrganize) return;
    final revision = vm.structureRevision;
    String? path;
    if (scope == _Scope.one) {
      final paths = vm.structurePaths();
      path = await Navigator.push<String>(
        context,
        MaterialPageRoute(
          builder: (_) => _NotePicker(
            viewModel: vm,
            paths: paths,
            revision: revision,
          ),
        ),
      );
      if (!context.mounted ||
          path == null ||
          revision != vm.structureRevision) {
        return;
      }
    }
    await _confirm(context, vm, scope, revision, path);
  }

  static Future<bool> _confirm(BuildContext context, PkmProcessingViewModel vm,
      _Scope scope, (int, int) revision, String? path) async {
    final l = UserStorage.l10n;
    final (title, content) = switch (scope) {
      _Scope.automatic => (l.structureEnable, l.structureAutoConsent),
      _Scope.one => (l.structureOne, '$path\n\n${l.structureOneConsent}'),
      _Scope.all => (l.structureAll, l.structureAllConsent),
    };
    final accepted = await showDialog<bool>(
      context: context,
      builder: (dialog) => ListenableBuilder(
        listenable: vm,
        builder: (_, __) {
          final valid = revision == vm.structureRevision && vm.canOrganize;
          return AlertDialog(
            scrollable: true,
            title: Text(title),
            content: Text(
                valid ? '$content\n\n${l.structureConsent}' : l.structureStale),
            actions: [
              TextButton(
                key: const Key('pkm-structure-cancel'),
                onPressed: () => Navigator.pop(dialog, false),
                child: Text(valid ? l.cancel : l.close),
              ),
              if (valid)
                FilledButton(
                  key: const Key('pkm-structure-confirm'),
                  onPressed: () => Navigator.pop(dialog, true),
                  child: Text(scope == _Scope.automatic
                      ? l.pkmConfirm
                      : l.structureStart),
                ),
            ],
          );
        },
      ),
    );
    if (!context.mounted ||
        accepted != true ||
        revision != vm.structureRevision ||
        !vm.canOrganize) {
      return false;
    }
    if (scope == _Scope.automatic) {
      await vm.setStructureEnabled(true, confirmedRevision: revision);
    } else {
      await vm.organizeStructure(confirmedRevision: revision, path: path);
    }
    return true;
  }

  /// A document shortcut uses the same consent, queue and live progress.
  /// Dismissing the status dialog does not pause the workspace.
  static Future<bool> forNote(
      BuildContext context, PkmProcessingViewModel vm, String path) async {
    final l = UserStorage.l10n;
    await vm.load();
    if (!context.mounted) return false;
    final available = vm.canOrganize;
    if (available) {
      final confirmed =
          await _confirm(context, vm, _Scope.one, vm.structureRevision, path);
      if (!confirmed || !context.mounted) return false;
    }
    await showDialog<void>(
      context: context,
      builder: (dialog) => ListenableBuilder(
        listenable: vm,
        builder: (_, __) {
          final status = vm.structure;
          return AlertDialog(
            scrollable: true,
            title: Text(l.structureThis),
            content: status == null || vm.status == null
                ? Text(l.pkmProblem('unavailable'))
                : !available
                    ? Text(l.pkmProblem('busy'))
                    : _MaintenanceProgress(status: status, inDialog: true),
            actions: [
              if (available && status?.running == true)
                TextButton(
                  onPressed: vm.structurePending ? null : vm.stopStructure,
                  child: Text(l.structureStop),
                ),
              TextButton(
                key: const Key('pkm-structure-close'),
                onPressed: () => Navigator.pop(dialog),
                child: Text(l.close),
              ),
            ],
          );
        },
      ),
    );
    return available && (vm.structure?.saved ?? 0) > 0;
  }

  @override
  Widget build(BuildContext context) {
    final vm = viewModel;
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final status = vm.structure;
    final active = vm.status?.enabled == true;
    final canToggle = vm.canOrganize && (active || status?.enabled == true);
    return Card(
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(18),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(children: [
              Icon(Icons.account_tree_outlined,
                  color: theme.colorScheme.primary),
              const SizedBox(width: 12),
              Expanded(
                  child: Text(l.structureTitle,
                      style: theme.textTheme.titleMedium)),
            ]),
            const SizedBox(height: 12),
            if (status == null) ...[
              if (vm.structurePending)
                const LinearProgressIndicator()
              else ...[
                Text(l.pkmProblem('unavailable')),
                OutlinedButton(
                  key: const Key('pkm-structure-reload'),
                  onPressed: vm.loadStructure,
                  child: Text(l.retry),
                ),
              ],
            ] else ...[
              Text(vm.status?.running == true
                  ? l.structureWait
                  : l.structureIntro),
              SwitchListTile(
                key: const Key('pkm-structure-auto'),
                contentPadding: EdgeInsets.zero,
                value: status.enabled,
                title: Text(l.structureAuto),
                subtitle: Text(active
                    ? l.structureAutoHint
                    : status.enabled
                        ? l.structurePaused
                        : l.structureRequiresAuto),
                onChanged: !canToggle
                    ? null
                    : (enabled) {
                        if (enabled) {
                          _request(context, _Scope.automatic);
                        } else {
                          vm.setStructureEnabled(false,
                              confirmedRevision: vm.structureRevision);
                        }
                      },
              ),
              const Divider(),
              if (status.running ||
                  status.total > 0 ||
                  status.error != null ||
                  status.failed > 0 ||
                  status.protected > 0)
                _MaintenanceProgress(status: status),
              if (status.running)
                OutlinedButton.icon(
                  key: const Key('pkm-structure-stop'),
                  onPressed: vm.structurePending ? null : vm.stopStructure,
                  icon: const Icon(Icons.stop_circle_outlined),
                  label: Text(l.structureStop),
                )
              else ...[
                OutlinedButton.icon(
                  key: const Key('pkm-structure-one'),
                  onPressed: vm.canOrganize
                      ? () => _request(context, _Scope.one)
                      : null,
                  icon: const Icon(Icons.description_outlined),
                  label: Text(l.structureOne),
                ),
                TextButton.icon(
                  key: const Key('pkm-structure-all'),
                  onPressed: vm.canOrganize
                      ? () => _request(context, _Scope.all)
                      : null,
                  icon: const Icon(Icons.library_books_outlined),
                  label: Text(l.structureAll),
                ),
              ],
              if (vm.hasIndex)
                FilledButton.tonalIcon(
                  key: const Key('pkm-structure-index'),
                  onPressed: openIndex,
                  icon: const Icon(Icons.map_outlined),
                  label: Text(l.structureOpenIndex),
                )
              else
                Text(l.structureIndexHint, style: theme.textTheme.bodySmall),
            ],
          ],
        ),
      ),
    );
  }
}

class _MaintenanceProgress extends StatelessWidget {
  const _MaintenanceProgress({required this.status, this.inDialog = false});
  final PkmStructureProgress status;
  final bool inDialog;

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final path = status.currentPath;
    final error = status.error;
    final hasTotal = status.total > 0;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 10),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (status.running) ...[
            Text(l.structureWorking, style: theme.textTheme.titleSmall),
            if (path != null && path.isNotEmpty)
              Text(path, maxLines: 2, overflow: TextOverflow.ellipsis),
            const SizedBox(height: 8),
            LinearProgressIndicator(
              key: const Key('pkm-structure-progress'),
              value: hasTotal
                  ? (status.done / status.total).clamp(0.0, 1.0)
                  : null,
            ),
            const SizedBox(height: 10),
          ],
          if (hasTotal)
            Text(l.structureProgress(status.done, status.total),
                style: theme.textTheme.titleSmall),
          if (hasTotal || status.failed > 0 || status.protected > 0)
            Wrap(
              spacing: 12,
              runSpacing: 4,
              children: [
                Text(l.structureSaved(status.saved)),
                Text(l.structureCreated(status.created)),
                Text(l.structureSkipped(status.skipped)),
                Text(l.structureProtected(status.protected)),
                Text(l.structureFailed(status.failed),
                    style: status.failed == 0
                        ? null
                        : TextStyle(color: theme.colorScheme.error)),
              ],
            ),
          if (error != null) ...[
            const SizedBox(height: 6),
            Semantics(liveRegion: true, child: Text(l.structureProblem(error))),
          ],
          if (inDialog && status.running) ...[
            const SizedBox(height: 10),
            Text(l.structureBackground, style: theme.textTheme.bodySmall),
          ],
        ],
      ),
    );
  }
}

class _NotePicker extends StatefulWidget {
  const _NotePicker({
    required this.viewModel,
    required this.paths,
    required this.revision,
  });
  final PkmProcessingViewModel viewModel;
  final Future<List<String>?> paths;
  final (int, int) revision;

  @override
  State<_NotePicker> createState() => _NotePickerState();
}

class _NotePickerState extends State<_NotePicker> {
  String _query = '';

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.structureOne)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListenableBuilder(
              listenable: widget.viewModel,
              builder: (_, __) {
                if (widget.revision != widget.viewModel.structureRevision) {
                  return Center(child: Text(l.structureStale));
                }
                return FutureBuilder<List<String>?>(
                  future: widget.paths,
                  builder: (_, data) {
                    if (data.connectionState != ConnectionState.done) {
                      return const Center(child: CircularProgressIndicator());
                    }
                    final paths = data.data;
                    if (paths == null) {
                      return Center(child: Text(l.pkmProblem('storage')));
                    }
                    if (paths.isEmpty) {
                      return Center(child: Text(l.structureEmpty));
                    }
                    final matches = paths
                        .where((p) => p.toLowerCase().contains(_query))
                        .toList();
                    return Column(
                      children: [
                        Padding(
                          padding: const EdgeInsets.all(16),
                          child: TextField(
                            key: const Key('pkm-structure-search'),
                            onChanged: (value) => setState(
                                () => _query = value.trim().toLowerCase()),
                            decoration: InputDecoration(
                              labelText: l.structureSearch,
                              prefixIcon: const Icon(Icons.search),
                              border: const OutlineInputBorder(),
                            ),
                          ),
                        ),
                        Expanded(
                            child: matches.isEmpty
                                ? Center(child: Text(l.structureNoMatch))
                                : ListView.builder(
                                    keyboardDismissBehavior:
                                        ScrollViewKeyboardDismissBehavior
                                            .onDrag,
                                    itemCount: matches.length,
                                    itemBuilder: (context, index) {
                                      final path = matches[index];
                                      return ListTile(
                                        title: Text(path),
                                        trailing:
                                            const Icon(Icons.chevron_right),
                                        onTap: () =>
                                            Navigator.pop(context, path),
                                      );
                                    },
                                  )),
                      ],
                    );
                  },
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}
