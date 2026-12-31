import 'dart:convert';

import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/main_9rt.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('9RT initial settings survive a preferences round trip', () {
    final config = mobileDefaults(42);
    final loaded = Config.realFromJson(jsonDecode(jsonEncode(config)));
    expect(loaded == config, isTrue);
    expect(loaded.currentProfileId, 42);
    expect(loaded.appSettingProps.disclaimerAccepted, isFalse);
    expect(loaded.appSettingProps.autoLaunch, isFalse);
    expect(loaded.appSettingProps.autoRun, isFalse);
    expect(loaded.appSettingProps.autoCheckUpdate, isFalse);
    expect(loaded.appSettingProps.crashlytics, isFalse);
  });

  test('9RT uses Android VPN with profile DNS and no application filter', () {
    final config = mobileDefaults(42);
    final vpn = config.vpnProps;
    expect(vpn.enable, isTrue);
    expect(vpn.accessControlProps.enable, isFalse);
    expect(vpn.dnsHijacking, isTrue);
    expect(vpn.allowBypass || vpn.ipv6 || vpn.systemProxy, isFalse);
    expect(config.networkProps.routeMode, RouteMode.config);
    expect(config.networkProps.appendSystemDns || config.overrideDns, isFalse);
    final patch = config.patchClashConfig;
    expect(patch.mode, Mode.rule);
    expect(patch.allowLan || patch.ipv6 || patch.tun.enable, isFalse);
    expect(patch.tun.routeAddress, isEmpty);
    expect(patch.mixedPort, 0);
    expect(patch.externalController, ExternalControllerStatus.close);
    expect(patch.findProcessMode, FindProcessMode.off);
  });
}
