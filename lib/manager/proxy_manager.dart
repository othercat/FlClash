import 'package:fl_clash/common/proxy.dart';
import 'package:fl_clash/common/system.dart';
import 'package:fl_clash/core/service.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/common/print.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ProxyManager extends ConsumerStatefulWidget {
  final Widget child;

  const ProxyManager({super.key, required this.child});

  @override
  ConsumerState createState() => _ProxyManagerState();
}

class _ProxyManagerState extends ConsumerState<ProxyManager> {
  Future<void> _pendingUpdate = Future.value();

  Future<void> _updateProxy(ProxyState proxyState) async {
    if (system.isMacOS &&
        (!mounted ||
            ref.read(setupActionProvider.notifier).stopping ||
            ref.read(systemActionProvider.notifier).exiting ||
            ref.read(proxyStateProvider) != proxyState)) {
      return;
    }
    final isStart = proxyState.isStart;
    final systemProxy = proxyState.systemProxy;
    final port = proxyState.port;
    bool? result;
    if (isStart && systemProxy) {
      result = await proxy?.startProxy(port, proxyState.bassDomain);
    } else {
      result = await proxy?.stopProxy();
    }
    if (system.isMacOS) {
      final operation = isStart && systemProxy ? 'apply' : 'restore';
      await startupLog.record(
        '[Startup] proxy $operation ${result == true ? "ok" : "incomplete"}',
      );
    }
    if (result == false) {
      commonPrint.log('update system proxy failed', logLevel: LogLevel.warning);
    }
  }

  void _scheduleUpdateProxy(ProxyState proxyState) {
    _pendingUpdate = _pendingUpdate
        .then((_) => _updateProxy(proxyState))
        .catchError((Object error) {
          commonPrint.log(
            'update system proxy failed: $error',
            logLevel: LogLevel.warning,
          );
        });
  }

  @override
  void initState() {
    super.initState();
    if (system.isMacOS) {
      // ConnectivityManager refreshes localIp after a network change.
      // A newly enumerated service may need settings even with the same port.
      ref.listenManual(localIpProvider, (_, next) {
        if (next == null || ref.read(systemActionProvider.notifier).exiting) {
          return;
        }
        final state = ref.read(proxyStateProvider);
        if (ref.read(setupActionProvider.notifier).stopping) return;
        if (!state.isStart) {
          // Retry snapshots for a previously disconnected service.
          _scheduleUpdateProxy(state);
          macOS?.updateDns(true);
          return;
        }
        if (state.systemProxy) _scheduleUpdateProxy(state);
        final dns = ref.read(autoSetSystemDnsStateProvider);
        if (state.isStart && dns.a && dns.b) macOS?.updateDns(false);
      });
    }
    ref.listenManual(proxyStateProvider, (prev, next) {
      if (prev != next) {
        _scheduleUpdateProxy(next);
      }
    }, fireImmediately: true);
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
