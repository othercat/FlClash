import 'dart:async';
import 'dart:convert';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';

import 'hotspot.dart';
import 'soft_router.dart';

mixin CoreInterface {
  Future<SoftRouterStatus> getSoftRouter();

  Future<SoftRouterStatus> setSoftRouter(bool enabled, String address);
  Future<HotspotGatewayStatus> getHotspotGateway();

  Future<HotspotGatewayStatus> setHotspotGateway(bool enabled);

  Future<bool> init(InitParams params);

  Future<String> preload();

  Future<bool> shutdown(bool isUser);

  Future<bool> get isInit;

  Future<bool> forceGc();

  Future<String> validateConfig(String path);

  Future<Result> getConfig(String path);

  Future<String> asyncTestDelay(
    String url,
    String proxyName, {
    bool fishport = false,
  });

  Future<String> updateConfig(UpdateParams updateParams);

  Future<String> setupConfig(SetupParams setupParams);

  Future<ProxiesData> getProxies();

  Future<String> changeProxy(ChangeProxyParams changeProxyParams);

  Future<bool> setProbeSleep(bool asleep, int sequence);

  Future<bool> startListener();

  Future<bool> stopListener();

  Future<String> getExternalProviders();

  Future<String>? getExternalProvider(String externalProviderName);

  Future<String> updateGeoData(String type);

  Future<String> sideLoadExternalProvider({
    required String providerName,
    required String data,
  });

  Future<String> updateExternalProvider(String providerName);

  FutureOr<String> getTraffic(bool onlyStatisticsProxy);

  FutureOr<String> getTotalTraffic(bool onlyStatisticsProxy);

  FutureOr<String> getCountryCode(String ip);

  FutureOr<String> getMemory();

  FutureOr<void> resetTraffic();

  FutureOr<void> startLog({bool wakeDiagnostics = false});

  FutureOr<void> stopLog();

  Future<bool> crash();

  FutureOr<String> getConnections();

  FutureOr<bool> closeConnection(String id);

  FutureOr<String> deleteFile(String path);

  FutureOr<bool> closeConnections();

  FutureOr<bool> resetConnections();
}

abstract class CoreHandlerInterface with CoreInterface {
  Completer get completer;

  FutureOr<bool> destroy();

  Future<T?> _invoke<T>({
    required ActionMethod method,
    dynamic data,
    Duration? timeout,
  }) async {
    try {
      await completer.future.timeout(const Duration(seconds: 10));
    } catch (e) {
      commonPrint.log(
        'Invoke pre ${method.name} timeout $e',
        logLevel: LogLevel.error,
      );
      return null;
    }
    return await utils.handleWatch(
      onStart: () {
        commonPrint.log('Invoke ${method.name} ${DateTime.now()} $data');
      },
      function: () async {
        return invoke<T>(method: method, data: data, timeout: timeout);
      },
      onEnd: (data, elapsedMilliseconds) {
        commonPrint.log('Invoke ${method.name} ${elapsedMilliseconds}ms');
      },
    );
  }

  Future<T?> invoke<T>({
    required ActionMethod method,
    dynamic data,
    Duration? timeout,
  });

  @override
  Future<HotspotGatewayStatus> getHotspotGateway() async {
    final data = await _invoke<Map<String, dynamic>>(
      method: ActionMethod.getHotspotGateway,
    );
    if (data == null || data['enabled'] is! bool) {
      throw StateError('Hotspot status unavailable');
    }
    return HotspotGatewayStatus.fromJson(data);
  }

  @override
  Future<SoftRouterStatus> getSoftRouter() async {
    final data = await _invoke<Map<String, dynamic>>(
      method: ActionMethod.getSoftRouter,
    );
    if (data == null || data['enabled'] is! bool) {
      throw StateError('Bypass router status unavailable');
    }
    return SoftRouterStatus.fromJson(data);
  }

  @override
  Future<SoftRouterStatus> setSoftRouter(bool enabled, String address) async {
    final data = await _invoke<Map<String, dynamic>>(
      method: ActionMethod.setSoftRouter,
      data: {'enabled': enabled, 'address': address},
      timeout: const Duration(seconds: 30),
    );
    return SoftRouterStatus.fromJson(data ?? {'error': 'unavailable'});
  }

  @override
  Future<HotspotGatewayStatus> setHotspotGateway(bool enabled) async {
    final data = await _invoke<Map<String, dynamic>>(
      method: ActionMethod.setHotspotGateway,
      data: enabled,
      timeout: const Duration(seconds: 30),
    );
    return HotspotGatewayStatus.fromJson(data ?? {'error': 'unavailable'});
  }

  Future<T> parasResult<T>(ActionResult result) async {
    return switch (result.method) {
      ActionMethod.getConfig => result.toResult as T,
      _ => result.data as T,
    };
  }

  @override
  Future<bool> init(InitParams params) async {
    return await _invoke<bool>(
          method: ActionMethod.initClash,
          data: json.encode(params),
        ) ??
        false;
  }

  @override
  Future<bool> shutdown(bool isUser);

  @override
  Future<bool> get isInit async {
    return await _invoke<bool>(method: ActionMethod.getIsInit) ?? false;
  }

  @override
  Future<bool> forceGc() async {
    return await _invoke<bool>(method: ActionMethod.forceGc) ?? false;
  }

  @override
  Future<String> validateConfig(String path) async {
    return await _invoke<String>(
          method: ActionMethod.validateConfig,
          data: path,
        ) ??
        '';
  }

  @override
  Future<String> updateConfig(UpdateParams updateParams) async {
    return await _invoke<String>(
          method: ActionMethod.updateConfig,
          data: json.encode(updateParams),
        ) ??
        '';
  }

  @override
  Future<Result> getConfig(String path) async {
    final res = await _invoke(method: ActionMethod.getConfig, data: path);
    return res ?? Result.success({});
  }

  @override
  Future<String> setupConfig(SetupParams setupParams) async {
    return await _invoke<String>(
          method: ActionMethod.setupConfig,
          data: json.encode(setupParams),
        ) ??
        '';
  }

  @override
  Future<bool> crash() async {
    return await _invoke<bool>(method: ActionMethod.crash) ?? false;
  }

  @override
  Future<ProxiesData> getProxies() async {
    final data = await _invoke<Map<String, dynamic>>(
      method: ActionMethod.getProxies,
    );
    return data != null
        ? ProxiesData.fromJson(data)
        : const ProxiesData(proxies: {}, all: []);
  }

  @override
  Future<String> changeProxy(ChangeProxyParams changeProxyParams) async {
    return await _invoke<String>(
          method: ActionMethod.changeProxy,
          data: json.encode(changeProxyParams),
        ) ??
        '';
  }

  @override
  Future<String> getExternalProviders() async {
    return await _invoke<String>(method: ActionMethod.getExternalProviders) ??
        '';
  }

  @override
  Future<String> getExternalProvider(String externalProviderName) async {
    return await _invoke<String>(
          method: ActionMethod.getExternalProvider,
          data: externalProviderName,
        ) ??
        '';
  }

  @override
  Future<String> updateGeoData(String type) async {
    return await _invoke<String>(
          method: ActionMethod.updateGeoData,
          data: type,
        ) ??
        '';
  }

  @override
  Future<String> sideLoadExternalProvider({
    required String providerName,
    required String data,
  }) async {
    return await _invoke<String>(
          method: ActionMethod.sideLoadExternalProvider,
          data: json.encode({'providerName': providerName, 'data': data}),
        ) ??
        '';
  }

  @override
  Future<String> updateExternalProvider(String providerName) async {
    return await _invoke<String>(
          method: ActionMethod.updateExternalProvider,
          data: providerName,
        ) ??
        '';
  }

  @override
  Future<String> getConnections() async {
    return await _invoke<String>(method: ActionMethod.getConnections) ?? '';
  }

  @override
  Future<bool> closeConnections() async {
    return await _invoke<bool>(method: ActionMethod.closeConnections) ?? false;
  }

  @override
  Future<bool> resetConnections() async {
    return await _invoke<bool>(method: ActionMethod.resetConnections) ?? false;
  }

  @override
  Future<bool> closeConnection(String id) async {
    return await _invoke<bool>(
          method: ActionMethod.closeConnection,
          data: id,
        ) ??
        false;
  }

  @override
  Future<String> getTotalTraffic(bool onlyStatisticsProxy) async {
    return await _invoke<String>(
          method: ActionMethod.getTotalTraffic,
          data: onlyStatisticsProxy,
        ) ??
        '';
  }

  @override
  Future<String> getTraffic(bool onlyStatisticsProxy) async {
    return await _invoke<String>(
          method: ActionMethod.getTraffic,
          data: onlyStatisticsProxy,
        ) ??
        '';
  }

  @override
  Future<String> deleteFile(String path) async {
    return await _invoke<String>(method: ActionMethod.deleteFile, data: path) ??
        '';
  }

  @override
  FutureOr<void> resetTraffic() {
    _invoke(method: ActionMethod.resetTraffic);
  }

  @override
  FutureOr<void> startLog({bool wakeDiagnostics = false}) {
    _invoke(method: ActionMethod.startLog, data: wakeDiagnostics);
  }

  @override
  FutureOr<void> stopLog() {
    _invoke<bool>(method: ActionMethod.stopLog);
  }

  @override
  Future<bool> setProbeSleep(bool asleep, int sequence) async {
    return await _invoke<bool>(
          method: ActionMethod.setProbeSleep,
          data: {'asleep': asleep, 'sequence': sequence},
          timeout: const Duration(seconds: 3),
        ) ??
        false;
  }

  @override
  Future<bool> startListener() async {
    return await _invoke<bool>(method: ActionMethod.startListener) ?? false;
  }

  @override
  Future<bool> stopListener() async {
    return await _invoke<bool>(method: ActionMethod.stopListener) ?? false;
  }

  @override
  Future<String> asyncTestDelay(
    String url,
    String proxyName, {
    bool fishport = false,
  }) async {
    final delayParams = {
      'proxy-name': proxyName,
      'timeout': httpTimeoutDuration.inMilliseconds,
      'test-url': url,
    };
    return await _invoke<String>(
          method: ActionMethod.asyncTestDelay,
          data: json.encode(delayParams),
          // Allow for queue admission separately from the network timeout.
          // A normal measurement still has a five-second network budget.
          timeout: fishport
              ? const Duration(minutes: 87)
              : const Duration(seconds: 40),
        ) ??
        json.encode(
          Delay(name: proxyName, value: fishport ? -5 : -1, url: url),
        );
  }

  @override
  Future<String> getCountryCode(String ip) async {
    return await _invoke<String>(
          method: ActionMethod.getCountryCode,
          data: ip,
        ) ??
        '';
  }

  @override
  Future<String> getMemory() async {
    return await _invoke<String>(method: ActionMethod.getMemory) ?? '';
  }
}
