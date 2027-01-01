import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:flutter/material.dart';

const hasVpnProtection = bool.hasEnvironment('NINERT_SEED_SHA256');

Future<bool> keepManagedVpn(BuildContext context) async {
  final policy = await App().vpnProtection();
  if (!context.mounted) return true;
  if (policy['always'] == false) return false;
  await _details(context, stopping: true);
  return true;
}

Future<void> _details(BuildContext context, {bool stopping = false}) {
  return showDialog<void>(
    context: context,
    builder: (_) => VpnProtection(details: true, stopping: stopping),
  );
}

class VpnProtection extends StatefulWidget {
  const VpnProtection({super.key, this.details = false, this.stopping = false});

  final bool details;
  final bool stopping;

  @override
  State<VpnProtection> createState() => _VpnProtectionState();
}

class _VpnProtectionState extends State<VpnProtection> {
  late final AppLifecycleListener _lifecycle;
  Map<String, bool?> _policy = const {};
  bool _manual = false;
  bool _manualRestore = false;
  int _generation = 0;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh);
    _refresh();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _refresh() async {
    final generation = ++_generation;
    final policy = await App().vpnProtection();
    if (mounted && generation == _generation) {
      setState(() => _policy = policy);
    }
  }

  Future<void> _open(bool sharing) async {
    final opened = await App().openVpnSettings(sharing: sharing);
    if (mounted) setState(() => _manual = !opened);
  }

  Widget _row(String label, bool? enabled) {
    final l = context.appLocalizations;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 5),
      child: Row(
        children: [
          Expanded(flex: 3, child: Text(label)),
          const SizedBox(width: 8),
          Flexible(
            flex: 2,
            child: Text(
              switch (enabled) {
                true => l.vpnOn,
                false => l.vpnOff,
                null => l.vpnCheckSystem,
              },
              textAlign: TextAlign.end,
              style: TextStyle(
                color: enabled == true
                    ? context.colorScheme.primary
                    : context.colorScheme.onSurfaceVariant,
              ),
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final l = context.appLocalizations;
    final always = _policy['always'];
    final block = _policy['block'];
    final share = _policy['sharing'];
    final ready = always == true && block == true && share == true;
    if (!widget.details) {
      return Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Material(
          color: context.colorScheme.surfaceContainer,
          borderRadius: BorderRadius.circular(18),
          clipBehavior: Clip.antiAlias,
          child: ListTile(
            dense: true,
            leading: Icon(
              ready ? Icons.verified_user_outlined : Icons.shield_outlined,
            ),
            title: Text(l.vpnProtection),
            subtitle: Text(ready ? l.vpnConfigured : l.vpnReview),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _details(context),
          ),
        ),
      );
    }
    return AlertDialog(
      scrollable: true,
      title: Text(l.vpnProtection),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.stopping && always != false
                ? l.vpnManagedStop
                : l.vpnProtectionGuide,
          ),
          const SizedBox(height: 14),
          _row(l.vpnAlways, always),
          _row(l.vpnBlock, block),
          FilledButton.tonal(
            onPressed: () => _open(false),
            child: Text(l.vpnOpenSystem),
          ),
          const Divider(height: 24),
          _row(l.vpnShare, share),
          OutlinedButton(
            onPressed: () => _open(true),
            child: Text(l.vpnOpenSharing),
          ),
          if (_manual) Text(l.vpnManualPath),
          if (_policy['restore'] != null) ...[
            const Divider(height: 24),
            _row(l.vpnRestore, _policy['restore']),
            Text(
              l.vpnRestoreGuide,
              style: Theme.of(context).textTheme.bodySmall,
            ),
            OutlinedButton(
              onPressed: () async {
                final opened = await App().openSharingRestore();
                if (mounted) setState(() => _manualRestore = !opened);
              },
              child: Text(l.vpnRestoreManage),
            ),
            if (_manualRestore) Text(l.vpnRestoreManual),
          ],
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l.confirm),
        ),
      ],
    );
  }
}
