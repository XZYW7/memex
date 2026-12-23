import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:memex/data/services/notion_diary/notion_diary_service.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/settings/view_models/notion_diary_viewmodel.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:url_launcher/url_launcher.dart';

class NotionDiaryScreen extends StatefulWidget {
  const NotionDiaryScreen(
      {super.key, required this.viewModel, this.onWrite, this.onAudit});

  final NotionDiaryViewModel viewModel;
  final Future<void> Function(BuildContext context)? onWrite;
  final Future<void> Function(BuildContext context)? onAudit;

  @override
  State<NotionDiaryScreen> createState() => _NotionDiaryScreenState();
}

class _NotionDiaryScreenState extends State<NotionDiaryScreen> {
  NotionDiaryViewModel get _vm => widget.viewModel;
  bool _editing = false;

  @override
  void initState() {
    super.initState();
    _vm.load();
  }

  void _closeForm() {
    if (!mounted) return;
    _vm.clearIssue();
    setState(() => _editing = false);
  }

  Future<void> _disconnect() async {
    final l = UserStorage.l10n;
    final source = _vm.status;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(l.diaryDisconnect),
        content: Text(l.diaryConfirmDisconnect),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(l.cancel),
          ),
          FilledButton(
            key: const Key('diary-confirm-disconnect'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(l.diaryDisconnect),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true || source == null) return;
    if (_vm.status?.personal != source.personal ||
        _vm.status?.shared != source.shared) {
      return;
    }
    await _vm.disconnect();
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l.diaryTitle)),
      body: SafeArea(
        child: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 640),
            child: ListenableBuilder(
              listenable: _vm,
              builder: (context, _) {
                final status = _vm.status;
                final editing =
                    status != null && (_editing || !status.connected);
                return SingleChildScrollView(
                  key: ValueKey(editing),
                  keyboardDismissBehavior:
                      ScrollViewKeyboardDismissBehavior.onDrag,
                  padding: const EdgeInsets.fromLTRB(20, 16, 20, 32),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (widget.onAudit != null && !_editing) ...[
                        Card(
                          margin: EdgeInsets.zero,
                          child: ListTile(
                            key: const Key('diary-audit'),
                            leading: const Icon(Icons.fact_check_outlined),
                            title: Text(l.diaryAudit),
                            subtitle: Text(l.diaryAuditHint),
                            trailing: const Icon(Icons.chevron_right),
                            onTap: _vm.pending
                                ? null
                                : () => widget.onAudit!(context),
                          ),
                        ),
                        const SizedBox(height: 16),
                      ],
                      if (_vm.pending) const LinearProgressIndicator(),
                      if (status == null) ...[
                        if (_vm.error != null) ...[
                          _DiaryError(code: _vm.error!),
                          OutlinedButton(
                              onPressed: _vm.pending ? null : _vm.load,
                              child: Text(l.retry)),
                        ],
                      ] else if (editing)
                        _ConnectionForm(
                          key: ValueKey((status.personal, status.shared)),
                          viewModel: _vm,
                          status: status,
                          onClose: _closeForm,
                        )
                      else
                        _connected(context, status),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      ),
    );
  }

  Widget _connected(BuildContext context, DiaryStatus status) {
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final last = status.lastUpdated?.toLocal();
    final dates = MaterialLocalizations.of(context);
    final error = _vm.error;
    final busy = _vm.pending || status.busy;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  status.busy
                      ? l.diaryUpdating
                      : error != null
                          ? l.diaryNeedsAttention
                          : l.diaryAuto,
                  style: theme.textTheme.titleMedium,
                ),
                const SizedBox(height: 12),
                if (status.busy || status.total > 0)
                  Text(l.diaryReady(status.ready, status.total)),
                if (status.busy) ...[
                  const SizedBox(height: 10),
                  LinearProgressIndicator(
                    value: status.total > 0 && status.ready < status.total
                        ? status.ready / status.total
                        : null,
                  ),
                ] else if (status.total == 0 && error == null)
                  Text(l.diaryEmpty),
                if (status.skipped > 0) Text(l.diarySkipped(status.skipped)),
                if (last != null) ...[
                  const SizedBox(height: 8),
                  Text(
                      l.diaryLastUpdated(
                        '${dates.formatMediumDate(last)} ${dates.formatTimeOfDay(TimeOfDay.fromDateTime(last))}',
                      ),
                      style: theme.textTheme.bodySmall),
                ],
                if (error != null) _DiaryError(code: error),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(l.diaryWhen),
        if (widget.onWrite != null) ...[
          const SizedBox(height: 16),
          FilledButton.icon(
            key: const Key('diary-write'),
            icon: const Icon(Icons.edit_note_outlined),
            label: Text(l.diaryWriteTitle),
            onPressed: _vm.pending ? null : () => widget.onWrite!(context),
          ),
        ],
        const SizedBox(height: 22),
        Text(l.diarySources, style: theme.textTheme.titleMedium),
        if (status.personal.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.person_outline),
            title: Text(l.diaryPersonal),
            subtitle: Text(l.diaryPersonalHint),
          ),
        if (status.shared.isNotEmpty)
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: const Icon(Icons.people_outline),
            title: Text(l.diaryShared),
            subtitle: Text(l.diarySharedHint),
          ),
        const SizedBox(height: 12),
        Text(l.diaryPrivacy, style: theme.textTheme.bodySmall),
        const SizedBox(height: 24),
        Wrap(
          spacing: 12,
          runSpacing: 8,
          children: [
            OutlinedButton.icon(
              key: const Key('diary-refresh'),
              icon: const Icon(Icons.refresh),
              label: Text(l.refresh),
              onPressed: busy ? null : _vm.refresh,
            ),
            TextButton(
              key: const Key('diary-edit'),
              onPressed: busy ? null : () => setState(() => _editing = true),
              child: Text(l.diaryReconnect),
            ),
            TextButton(
              key: const Key('diary-disconnect'),
              style: TextButton.styleFrom(
                  foregroundColor: theme.colorScheme.error),
              onPressed: _vm.pending ? null : _disconnect,
              child: Text(l.diaryDisconnect),
            ),
          ],
        ),
      ],
    );
  }
}

class _ConnectionForm extends StatefulWidget {
  const _ConnectionForm({
    super.key,
    required this.viewModel,
    required this.status,
    required this.onClose,
  });
  final NotionDiaryViewModel viewModel;
  final DiaryStatus status;
  final VoidCallback onClose;

  @override
  State<_ConnectionForm> createState() => _ConnectionFormState();
}

class _ConnectionFormState extends State<_ConnectionForm> {
  static final _portal = Uri.https('app.notion.com', '/developers/connections');
  final _secret = TextEditingController();
  late final _personal = TextEditingController(text: widget.status.personal);
  late final _shared = TextEditingController(text: widget.status.shared);
  bool _showLink = false;

  @override
  void dispose() {
    _secret.dispose();
    _personal.dispose();
    _shared.dispose();
    super.dispose();
  }

  Future<void> _openPortal() async {
    try {
      if (await launchUrl(_portal, mode: LaunchMode.externalApplication)) {
        return;
      }
    } catch (_) {
      // A system browser may not be available. Offer a copyable URL instead.
    }
    if (mounted) setState(() => _showLink = true);
  }

  Future<void> _paste() async {
    try {
      final data = await Clipboard.getData(Clipboard.kTextPlain);
      if (!mounted || widget.viewModel.pending || data?.text == null) return;
      _secret.text = data!.text!.trim();
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(UserStorage.l10n.diaryError('failed'))),
        );
      }
    }
  }

  Future<void> _save() async {
    FocusScope.of(context).unfocus();
    // A reconnect can replace this form with a new source while saving.
    final close = widget.onClose;
    final saved = await widget.viewModel.connect(
      token: _secret.text,
      personal: _personal.text,
      shared: _shared.text,
    );
    if (!saved) return;
    if (mounted) _secret.clear();
    close();
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final pending = widget.viewModel.pending;
    final connected = widget.status.connected;
    final error = widget.viewModel.error;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(connected ? l.diaryReplace : l.diaryIntro),
        const SizedBox(height: 16),
        Card(
          margin: EdgeInsets.zero,
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.diarySetup, style: theme.textTheme.titleMedium),
                const SizedBox(height: 10),
                Text(l.diaryGuide),
                TextButton.icon(
                  onPressed: _openPortal,
                  icon: const Icon(Icons.open_in_new, size: 17),
                  label: Text(l.diaryOpen),
                ),
                if (_showLink) SelectableText(_portal.toString()),
              ],
            ),
          ),
        ),
        const SizedBox(height: 20),
        TextField(
          key: const Key('diary-token'),
          controller: _secret,
          obscureText: true,
          enabled: !pending,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          autofillHints: null,
          keyboardType: TextInputType.visiblePassword,
          textInputAction: TextInputAction.next,
          decoration: InputDecoration(
            border: const OutlineInputBorder(),
            labelText: l.diarySecret,
            suffixIcon: IconButton(
              tooltip: l.diaryPaste,
              onPressed: pending ? null : _paste,
              icon: const Icon(Icons.content_paste, size: 20),
            ),
          ),
        ),
        const SizedBox(height: 22),
        Text(l.diarySources, style: theme.textTheme.titleMedium),
        const SizedBox(height: 6),
        Text(l.diaryOneSource),
        for (final own in [true, false]) ...[
          const SizedBox(height: 18),
          TextField(
            key: Key(own ? 'diary-personal' : 'diary-shared'),
            controller: own ? _personal : _shared,
            enabled: !pending,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            textInputAction: own ? TextInputAction.next : TextInputAction.done,
            decoration: InputDecoration(
              border: const OutlineInputBorder(),
              labelText: own ? l.diaryPersonal : l.diaryShared,
              helperText: own ? l.diaryPersonalHint : l.diarySharedHint,
              helperMaxLines: 3,
            ),
          ),
        ],
        const SizedBox(height: 16),
        Text(l.diaryPrivacy, style: theme.textTheme.bodySmall),
        if (error != null) _DiaryError(code: error),
        const SizedBox(height: 16),
        FilledButton(
          key: const Key('diary-connect'),
          onPressed: pending ? null : _save,
          child: Text(connected ? l.diaryReconnect : l.diaryConnect),
        ),
        if (connected)
          TextButton(
              onPressed: pending ? null : widget.onClose,
              child: Text(l.cancel)),
      ],
    );
  }
}

class _DiaryError extends StatelessWidget {
  const _DiaryError({required this.code});
  final String code;

  @override
  Widget build(BuildContext context) => Semantics(
        liveRegion: true,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Text(
            UserStorage.l10n.diaryError(code),
            key: const Key('diary-error'),
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
        ),
      );
}
