import 'dart:async';
import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/core/diagnostics_mcp.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/app.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/providers/state.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class CoreManager extends ConsumerStatefulWidget {
  final Widget child;

  const CoreManager({super.key, required this.child});

  @override
  ConsumerState<CoreManager> createState() => _CoreContainerState();
}

class _CoreContainerState extends ConsumerState<CoreManager>
    with CoreEventListener {
  static const _directory = String.fromEnvironment('FLCLASH_MCP_DIR');
  DiagnosticTools? _tools;
  DiagnosticsServer? _server;

  bool get _logging => ref.read(appSettingProvider).openLogs;

  void _syncCapture() {
    if (_logging || (_tools?.capturing ?? false)) {
      coreController.startLog(wakeDiagnostics: _tools?.capturing ?? false);
    } else {
      coreController.stopLog();
    }
  }

  Future<void> _startDiagnostics() async {
    final home = Platform.environment['HOME'];
    if (home == null ||
        _directory.startsWith('/') ||
        _directory.split('/').contains('..')) {
      return;
    }
    final directory = Directory('$home/$_directory');
    if (!await File('${directory.path}/listen.json').exists() || !mounted) {
      return;
    }
    final tools = DiagnosticTools(
      macDns: true,
      status: () => {
        'core': ref.read(coreStatusProvider).name,
        'started': ref.read(isStartProvider),
        'tun': ref.read(realTunEnableProvider),
        'systemProxyConfigured': ref.read(networkSettingProvider).systemProxy,
        'logLevel': ref.read(patchClashConfigProvider).logLevel.name,
        'userLogging': _logging,
      },
      captureChanged: (_) => _syncCapture(),
    );
    _tools = tools;
    final server = _server = DiagnosticsServer(tools);
    try {
      await server.start(directory);
    } on Object {
      // A missing or invalid diagnostics setup must never break proxy startup.
      await server.close();
      tools.dispose();
      _tools = null;
      _server = null;
    }
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }

  @override
  void initState() {
    super.initState();
    coreEventManager.addListener(this);
    ref.listenManual(
      networkSettingProvider.select(
        (settings) => (
          settings.hotspotGateway,
          settings.bypassRouter,
          settings.bypassRouterAddress,
        ),
      ),
      (_, _) {
        unawaited(
          coreController.configureGateways(ref.read(networkSettingProvider)),
        );
      },
      fireImmediately: true,
    );
    ref.listenManual(currentProfileIdProvider, (prev, next) {
      if (prev != next) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          ref.read(setupActionProvider.notifier).fullSetup();
        });
      }
    });
    ref.listenManual(updateParamsProvider, (prev, next) {
      if (prev != next) {
        ref.read(setupActionProvider.notifier).updateConfigDebounce();
      }
    });
    ref.listenManual(appSettingProvider.select((state) => state.openLogs), (
      prev,
      next,
    ) {
      _syncCapture();
    }, fireImmediately: true);
    if (Platform.isMacOS && _directory.isNotEmpty) {
      unawaited(_startDiagnostics());
    }
  }

  @override
  Future<void> dispose() async {
    _tools?.dispose();
    unawaited(_server?.close());
    coreEventManager.removeListener(this);
    super.dispose();
  }

  @override
  Future<void> onDelay(Delay delay) async {
    super.onDelay(delay);
    final proxiesAction = ref.read(proxiesActionProvider.notifier);
    proxiesAction.setDelay(delay);
    debouncer.call(FunctionTag.updateDelay, () async {
      proxiesAction.updateGroupsDebounce();
    }, duration: const Duration(milliseconds: 5000));
  }

  @override
  void onLog(Log log) {
    _tools?.record(log.payload);
    if (log.payload.startsWith('[Wake DNS] ') ||
        log.payload.startsWith('[Wake timing] ') ||
        log.payload.startsWith('[Wake TCP] ')) {
      return;
    }
    if (_tools != null && !_logging) return;
    ref.read(logsProvider.notifier).add(log);
    // Timings stay searchable at error level without a popup per slow socket.
    if (log.logLevel == LogLevel.error &&
        !log.payload.startsWith('[TCP timing] ')) {
      globalState.showNotifier(log.payload);
    }
    super.onLog(log);
  }

  @override
  void onRequest(TrackerInfo trackerInfo) async {
    ref.read(requestsProvider.notifier).addRequest(trackerInfo);
    super.onRequest(trackerInfo);
  }

  @override
  Future<void> onLoaded(String providerName) async {
    final ref = globalState.container;
    ref
        .read(providersProvider.notifier)
        .setProvider(await coreController.getExternalProvider(providerName));
    debouncer.call(FunctionTag.loadedProvider, () async {
      ref.read(proxiesActionProvider.notifier).updateGroupsDebounce();
    }, duration: const Duration(milliseconds: 5000));
    super.onLoaded(providerName);
  }

  @override
  Future<void> onCrash(String message) async {
    if (ref.read(coreStatusProvider) != CoreStatus.connected) {
      return;
    }
    ref.read(coreStatusProvider.notifier).value = CoreStatus.disconnected;
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      context.showNotifier(message);
    }
    await coreController.shutdown(false);
    super.onCrash(message);
  }

  @override
  void onGeoUpdate(String geoType, bool updating, bool skipped, String? error) {
    final geoResource = GeoResource.fromJson(geoType.toLowerCase());
    final key = geoResource.updatingKey;
    final l10n = currentAppLocalizations;
    if (updating) {
      globalState.showNotifier(l10n.geoUpdating(geoResource.name));
    } else if (skipped) {
      globalState.showNotifier(l10n.geoSkipped(geoResource.name));
    } else {
      globalState.showNotifier(l10n.geoUpdated(geoResource.name));
    }
    ref.read(isUpdatingProvider(key).notifier).value = updating;
    if (!updating && error != null && error.isNotEmpty) {
      globalState.showNotifier(error);
    }
    super.onGeoUpdate(geoType, updating, skipped, error);
  }
}
