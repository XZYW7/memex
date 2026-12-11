import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:memex/ui/settings/view_models/peer_sync_viewmodel.dart';
import 'package:memex/utils/user_storage.dart';

class PeerSyncScreen extends StatefulWidget {
  final PeerSyncViewModel viewModel;
  const PeerSyncScreen({super.key, required this.viewModel});

  @override
  State<PeerSyncScreen> createState() => _PeerSyncScreenState();
}

class _PeerSyncScreenState extends State<PeerSyncScreen> {
  final _pairingCode = TextEditingController();

  @override
  void initState() {
    super.initState();
    widget.viewModel.load();
  }

  @override
  void dispose() {
    _pairingCode.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: widget.viewModel,
        builder: (context, _) {
          final vm = widget.viewModel;
          final l10n = UserStorage.l10n;
          return Scaffold(
            appBar: AppBar(title: Text(l10n.peerSyncTitle)),
            body: ListView(padding: const EdgeInsets.all(20), children: [
              Text(l10n.peerSyncDescription),
              const SizedBox(height: 20),
              if (vm.state == null) ...[
                TextField(
                  key: const Key('peer-pairing-code'),
                  controller: _pairingCode,
                  enabled: !vm.busy,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                      labelText: l10n.peerSyncPairingCode,
                      errorText:
                          vm.pairingInvalid ? l10n.peerSyncInvalidCode : null),
                ),
                TextButton.icon(
                  onPressed: vm.busy
                      ? null
                      : () async {
                          final clipboard =
                              await Clipboard.getData(Clipboard.kTextPlain);
                          if (mounted && clipboard?.text != null) {
                            _pairingCode.text = clipboard!.text!;
                          }
                        },
                  icon: const Icon(Icons.content_paste),
                  label: Text(l10n.peerSyncPaste),
                ),
                const SizedBox(height: 12),
                FilledButton(
                    onPressed: vm.busy
                        ? null
                        : () async {
                            await vm.pair(_pairingCode.text);
                            if (mounted && vm.state != null) {
                              _pairingCode.clear();
                            }
                          },
                    child: Text(l10n.peerSyncPair)),
              ] else ...[
                ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: const Icon(Icons.computer),
                    title: Text(l10n.peerSyncPaired),
                    subtitle: Text(vm.state!.pairing.endpoint.toString())),
                Text(l10n.peerSyncAutomatic),
                const SizedBox(height: 12),
                FilledButton.icon(
                    onPressed: vm.busy ? null : vm.sync,
                    icon: const Icon(Icons.sync),
                    label: Text(l10n.peerSyncNow)),
                TextButton(
                    onPressed: vm.busy ? null : vm.forget,
                    child: Text(l10n.peerSyncForget)),
              ],
              if (vm.busy)
                const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(child: CircularProgressIndicator())),
              if (vm.failed)
                Text(l10n.peerSyncFailed,
                    key: const Key('peer-sync-error'),
                    style:
                        TextStyle(color: Theme.of(context).colorScheme.error)),
              if (vm.report != null)
                Text(l10n.peerSyncResult(vm.report!.uploaded,
                    vm.report!.downloaded, vm.report!.conflicts.length)),
              if ((vm.report?.conflicts.length ??
                      vm.state?.lastConflicts ??
                      0) >
                  0)
                Padding(
                    padding: const EdgeInsets.only(top: 12),
                    child: Text(l10n.peerSyncConflicts)),
              const SizedBox(height: 24),
              Text(l10n.peerSyncScope,
                  style: Theme.of(context).textTheme.bodySmall),
            ]),
          );
        },
      );
}
