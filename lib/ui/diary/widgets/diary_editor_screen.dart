import 'dart:async';

import 'package:flutter/material.dart';
import 'package:memex/data/repositories/memex_router.dart';
import 'package:memex/l10n/notion_diary_labels.dart';
import 'package:memex/ui/diary/view_models/diary_editor_viewmodel.dart';
import 'package:memex/ui/settings/view_models/notion_diary_viewmodel.dart';
import 'package:memex/ui/settings/widgets/notion_diary_screen.dart';
import 'package:memex/utils/user_storage.dart';
import 'package:url_launcher/url_launcher.dart';

Future<void> openDiaryEditor(BuildContext context,
    {required MemexRouter router}) async {
  final vm = DiaryEditorViewModel(router: router);
  try {
    await Navigator.of(context).push<void>(MaterialPageRoute(
      builder: (_) => DiaryEditorScreen(viewModel: vm, router: router),
    ));
  } finally {
    vm.dispose();
  }
}

class DiaryEditorScreen extends StatefulWidget {
  const DiaryEditorScreen({
    super.key,
    required this.viewModel,
    required this.router,
  });

  final DiaryEditorViewModel viewModel;
  final MemexRouter router;

  @override
  State<DiaryEditorScreen> createState() => _DiaryEditorScreenState();
}

class _DiaryEditorScreenState extends State<DiaryEditorScreen>
    with WidgetsBindingObserver {
  DiaryEditorViewModel get _vm => widget.viewModel;
  final _body = TextEditingController();
  bool _reviewing = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_reload());
  }

  Future<void> _reload() async {
    await _vm.load();
    if (!mounted) return;
    _body.value = TextEditingValue(
      text: _vm.text,
      selection: TextSelection.collapsed(offset: _vm.text.length),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && _vm.dirty) {
      unawaited(_vm.flush());
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _body.dispose();
    super.dispose();
  }

  // Keep the reviewed text, date and destination fixed until the modal or
  // save completes. In particular, a second tap must not open a second modal.
  Future<void> _run(Future<void> Function() task) async {
    if (_reviewing || _vm.blocked) return;
    FocusScope.of(context).unfocus();
    setState(() => _reviewing = true);
    try {
      await task();
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<bool> _confirm(String title, String detail, String action) async {
    final approved = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        scrollable: true,
        title: Text(title),
        content: Text(detail),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(UserStorage.l10n.cancel),
          ),
          FilledButton(
            key: const Key('editor-confirm'),
            onPressed: () => Navigator.pop(dialog, true),
            child: Text(action),
          ),
        ],
      ),
    );
    return mounted && approved == true;
  }

  Future<void> _leave() async {
    final saved = await _vm.flush();
    if (!mounted) return;
    if (!saved) {
      final l = UserStorage.l10n;
      if (!await _confirm(l.diaryWriteTitle,
          l.diaryWriteError(_vm.error ?? 'storage'), l.diaryLeave)) {
        return;
      }
    }
    if (mounted) Navigator.pop(context);
  }

  Future<void> _settings() async {
    if (!await _vm.flush() || !mounted) return;
    final settings = NotionDiaryViewModel(router: widget.router);
    try {
      await Navigator.of(context).push<void>(MaterialPageRoute(
        builder: (_) => NotionDiaryScreen(viewModel: settings),
      ));
    } finally {
      settings.dispose();
    }
    if (mounted) await _reload();
  }

  Future<void> _pickDay() async {
    final first = DateTime(2000);
    final last = DateTime.now();
    final current = DateTime.tryParse(_vm.date);
    final day = await showDatePicker(
      context: context,
      initialDate:
          current == null || current.isBefore(first) || current.isAfter(last)
              ? last
              : current,
      firstDate: first,
      lastDate: last,
    );
    if (mounted && day != null) _vm.update(date: day);
  }

  Future<void> _save() async {
    if (!_vm.canSubmit) return;
    final l = UserStorage.l10n;
    final review = _vm.needsConfirmation;
    if (review) {
      final approved = await _confirm(
        _vm.uncertain ? l.diaryVerify : l.diaryConfirmShare,
        [
          if (_vm.uncertain) l.diaryUncertain,
          if (_vm.shared) l.diaryShareNotice(_vm.date),
        ].join('\n\n'),
        _vm.uncertain ? l.diaryResend : l.diarySave,
      );
      if (!approved || !mounted) return;
    }
    if (await _vm.submit(confirmed: review) && mounted) _body.clear();
  }

  Future<void> _discard() async {
    final l = UserStorage.l10n;
    if (await _confirm(l.diaryDiscard, l.diaryDiscardNotice, l.diaryDiscard) &&
        mounted &&
        await _vm.clearCheckedDraft() &&
        mounted) {
      _body.clear();
    }
  }

  Future<void> _openEntry(String url) async {
    final uri = Uri.tryParse(url);
    if (uri == null || uri.scheme != 'https' || uri.host != 'www.notion.so') {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (_) {
      // The user can still copy the URL on devices without a URL handler.
    }
    if (!mounted) return;
    await showDialog<void>(
      context: context,
      builder: (_) => AlertDialog(
        title: Text(UserStorage.l10n.diaryOpenEntry),
        content: SelectableText(url),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = UserStorage.l10n;
    return ListenableBuilder(
      listenable: _vm,
      builder: (context, _) {
        final connected = _vm.state?.connected == true;
        final locked = _vm.blocked || _reviewing;
        return PopScope<void>(
          canPop: !_vm.dirty && !_vm.submitting && !_reviewing,
          onPopInvokedWithResult: (popped, _) {
            if (!popped) unawaited(_run(_leave));
          },
          child: Scaffold(
            appBar: AppBar(
              title: Text(l.diaryWriteTitle),
              actions: [
                if (connected)
                  IconButton(
                    tooltip: l.diarySettings,
                    onPressed: locked ? null : () => _run(_settings),
                    icon: const Icon(Icons.settings_outlined),
                  ),
              ],
            ),
            body: SafeArea(
              child: Align(
                alignment: Alignment.topCenter,
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 700),
                  child: SingleChildScrollView(
                    keyboardDismissBehavior:
                        ScrollViewKeyboardDismissBehavior.onDrag,
                    padding: const EdgeInsets.fromLTRB(20, 12, 20, 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        if (_vm.loading)
                          const LinearProgressIndicator()
                        else if (_vm.state == null) ...[
                          Text(l.diaryWriteError(_vm.error ?? 'storage')),
                          OutlinedButton(
                              onPressed: _reload, child: Text(l.retry)),
                        ] else
                          ..._editor(context, locked),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  List<Widget> _editor(BuildContext context, bool locked) {
    final l = UserStorage.l10n;
    final theme = Theme.of(context);
    final state = _vm.state!;
    final receipt = _vm.receipt;
    final error = _vm.error;
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    final warning = theme.textTheme.bodyMedium?.copyWith(
      color: theme.colorScheme.error,
    );
    return [
      if (receipt != null)
        Semantics(
          liveRegion: true,
          child: Card(
            color: theme.colorScheme.primaryContainer,
            margin: const EdgeInsets.only(bottom: 16),
            child: ListTile(
              leading: const Icon(Icons.check_circle_outline),
              textColor: theme.colorScheme.onPrimaryContainer,
              iconColor: theme.colorScheme.onPrimaryContainer,
              title: Text(receipt.created ? l.diaryCreated : l.diaryAppended),
              subtitle: Text(l.diaryOpenEntry),
              trailing: const Icon(Icons.open_in_new),
              onTap: () => _openEntry(receipt.url),
            ),
          ),
        ),
      Wrap(
        spacing: 8,
        runSpacing: 4,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          OutlinedButton.icon(
            key: const Key('editor-day'),
            onPressed: locked ? null : () => _run(_pickDay),
            icon: const Icon(Icons.calendar_today_outlined, size: 18),
            label: Text(_vm.date),
          ),
          if (state.personal)
            ChoiceChip(
              label: Text(l.diaryPersonal),
              selected: !_vm.shared,
              onSelected: locked ? null : (_) => _vm.update(shared: false),
            ),
          if (state.shared)
            ChoiceChip(
              label: Text(l.diarySharedTarget),
              selected: _vm.shared,
              onSelected: locked ? null : (_) => _vm.update(shared: true),
            ),
        ],
      ),
      if (state.connected && !_vm.validTarget)
        Text(l.diaryTargetRequired, style: warning),
      const SizedBox(height: 12),
      TextField(
        key: const Key('editor-body'),
        controller: _body,
        keyboardType: TextInputType.multiline,
        textInputAction: TextInputAction.newline,
        // Disabling suggestions makes Flutter Android mark even multiline
        // text as a visible password. Request privacy separately from the IME.
        enableSuggestions: true,
        enableIMEPersonalizedLearning: false,
        minLines: 7,
        maxLines: 14,
        style: theme.textTheme.bodyLarge?.copyWith(height: 1.6),
        decoration: InputDecoration(
          hintText: l.diaryWriteHint,
          border: const OutlineInputBorder(),
        ),
        readOnly: locked,
        onChanged: (text) => _vm.update(text: text),
      ),
      const SizedBox(height: 8),
      Text(state.connected ? l.diaryWriteRule : l.diaryConnectFirst,
          style: caption),
      if (_vm.text.isNotEmpty && (!_vm.dirty || error == null))
        Text(_vm.dirty ? l.diaryDraftPending : l.diaryLocalDraft,
            style: caption),
      const SizedBox(height: 16),
      if (_vm.uncertain) ...[
        Text(l.diaryUncertain, style: warning),
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            onPressed: locked ? null : () => _run(_discard),
            child: Text(l.diaryDiscard),
          ),
        ),
      ],
      if (error != null && error != 'uncertain')
        Padding(
          padding: const EdgeInsets.only(bottom: 12),
          child: Semantics(
            liveRegion: true,
            child: Text(l.diaryWriteError(error), style: warning),
          ),
        ),
      if (state.connected)
        FilledButton(
          key: const Key('editor-submit'),
          onPressed: _vm.canSubmit && !locked ? () => _run(_save) : null,
          child: Text(_vm.submitting ? l.diarySavePending : l.diarySave),
        )
      else
        FilledButton(
          onPressed: locked ? null : () => _run(_settings),
          child: Text(l.diarySettings),
        ),
    ];
  }
}
