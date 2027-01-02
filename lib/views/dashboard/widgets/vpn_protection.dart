import 'dart:async';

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
  Timer? _retry;
  bool _notice = false;
  bool _dismissed = false;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _refresh, onHide: _cancelCheck);
    _refresh();
  }

  @override
  void dispose() {
    _cancelCheck();
    _lifecycle.dispose();
    super.dispose();
  }

  void _cancelCheck() {
    _generation++;
    _retry?.cancel();
  }

  void _refresh() {
    _cancelCheck();
    unawaited(_readPolicy(_generation, 0));
  }

  Future<void> _readPolicy(int generation, int attempt) async {
    final policy = await App().vpnProtection();
    if (!mounted || generation != _generation) return;
    final missing = policy['restoreUsed'] == true && policy['restore'] == false;
    setState(() {
      _policy = policy;
      if (policy['restore'] == true) {
        _dismissed = false;
        _manualRestore = false;
      }
      _notice = missing && (attempt > 0 || _notice);
    });
    // A cold start can briefly precede Android's service binding. Recheck a
    // bounded number of times, without polling the app in the background.
    if (missing && attempt < 2) {
      _retry = Timer(
        Duration(seconds: attempt == 0 ? 1 : 3),
        () => unawaited(_readPolicy(generation, attempt + 1)),
      );
    }
  }

  Future<void> _manageRestore() async {
    final opened = await App().openSharingRestore();
    if (mounted) setState(() => _manualRestore = !opened);
  }

  Widget _restoreNotice() {
    final l = context.appLocalizations;
    final colors = context.colorScheme;
    return Padding(
      padding: const EdgeInsets.only(bottom: 12),
      child: Material(
        color: colors.errorContainer,
        borderRadius: BorderRadius.circular(18),
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 8, 8, 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      l.vpnRestoreDisconnected,
                      style: Theme.of(context).textTheme.titleMedium?.copyWith(
                        color: colors.onErrorContainer,
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: MaterialLocalizations.of(
                      context,
                    ).closeButtonTooltip,
                    color: colors.onErrorContainer,
                    onPressed: () => setState(() => _dismissed = true),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Text(
                _manualRestore ? l.vpnRestoreManual : l.vpnRestoreReconnect,
                style: TextStyle(color: colors.onErrorContainer),
              ),
              const SizedBox(height: 8),
              FilledButton.tonal(
                onPressed: _manageRestore,
                child: Text(l.vpnRestoreOpenAccess),
              ),
            ],
          ),
        ),
      ),
    );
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
      final protection = Padding(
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
      if (!_notice || _dismissed) return protection;
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [_restoreNotice(), protection],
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
              onPressed: _manageRestore,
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
