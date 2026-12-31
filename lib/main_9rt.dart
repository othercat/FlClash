import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';

import 'common/common.dart';
import 'database/database.dart';
import 'enum/enum.dart';
import 'main.dart' as client;
import 'models/models.dart';

// The APK contains only a digest. No source profile, network fetch, public
// Downloads file, controller, new Android permission or exported import API.
const _expected = String.fromEnvironment('NINERT_SEED_SHA256');

Config mobileDefaults(int id) => Config(
  currentProfileId: id,
  themeProps: defaultThemeProps,
  appSettingProps: const AppSettingProps(
    autoCheckUpdate: false,
    crashlyticsTip: true,
  ),
  vpnProps: const VpnProps(
    systemProxy: false,
    allowBypass: false,
    dnsHijacking: true,
  ),
  networkProps: const NetworkProps(
    systemProxy: false,
    autoSetSystemDns: false,
    hotspotGateway: false,
    bypassRouter: false,
  ),
  patchClashConfig: const PatchClashConfig(
    mixedPort: 0,
    findProcessMode: FindProcessMode.off,
  ),
);

void _require(bool ok) {
  if (!ok) throw const FormatException('9RT preflight');
}

Future<void> _provision(File input) async {
  _require(await input.length() <= 8 * 1024 * 1024);
  final bytes = await input.readAsBytes();
  _require(sha256.convert(bytes).toString() == _expected);
  final seed = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
  final profile = Profile.normal(label: '9RT · 日常').copyWith(
    autoUpdate: false,
    selectedMap: Map<String, String>.from(seed['choices']),
    lastUpdateDate: DateTime.now(),
  );
  final raw = utf8.encode(jsonEncode(seed['profile']));
  final prefs = await preferences.sharedPreferencesCompleter.future;
  _require(prefs != null && !prefs.containsKey(configKey));
  _require(await preferences.getVersion() == 0);
  _require((await database.profilesDao.query().get()).isEmpty);
  final destination = File(await appPath.getProfilePath(profile.id.toString()));
  await destination.create(recursive: true, exclusive: true);
  await destination.writeAsBytes(raw, flush: true);
  _require(
    sha256.convert(await destination.readAsBytes()) == sha256.convert(raw),
  );
  await database.profilesDao.putAll([profile.toCompanion(0)]);
  await preferences.setVersion(migration.currentVersion);
  _require(await preferences.saveConfig(mobileDefaults(profile.id)));
}

// Read back via the same DAO and preferences used at normal startup. A second
// cold launch can repeat this check without restarting or connecting the core.
Future<void> _verify() async {
  final profile = (await database.profilesDao.query().get()).single;
  _require(profile.url.isEmpty && !profile.autoUpdate);
  _require(await preferences.getVersion() == migration.currentVersion);
  final prefs = await preferences.sharedPreferencesCompleter.future;
  await prefs!.reload();
  _require(await preferences.getConfig() == mobileDefaults(profile.id));
  final file = File(await appPath.getProfilePath(profile.id.toString()));
  final restored = utf8.encode(
    jsonEncode({
      'profile': jsonDecode(await file.readAsString()),
      'choices': profile.selectedMap,
    }),
  );
  _require(sha256.convert(restored).toString() == _expected);
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid || _expected.isEmpty) return client.main();
  final folder = await getExternalStorageDirectory();
  if (folder == null) return _notice('暂时无法访问应用目录');
  final input = File('${folder.path}/9rt.seed');
  final verify = File('${folder.path}/9rt.verify');
  final status = File('${folder.path}/9rt.status');
  final imported = File('${await appPath.homeDirPath}/9rt.ready');
  if (await imported.exists() && !await verify.exists()) return client.main();
  String stage = 'check';
  try {
    if (await verify.exists()) {
      await _verify();
      await verify.delete();
      await status.writeAsString('verified', flush: true);
    } else {
      if (!await input.exists()) {
        await status.writeAsString('waiting', flush: true);
        return _notice('请先通过 USB 送入本机专用配置');
      }
      stage = 'import';
      await _provision(input);
      stage = 'readback';
      await _verify();
      await input.delete();
      await imported.create(exclusive: true);
      await status.writeAsString('ready', flush: true);
    }
    await SystemNavigator.pop();
  } catch (_) {
    await status.writeAsString('blocked-$stage', flush: true);
    _notice('离线配置未完成，未启动 VPN');
  }
}

void _notice(String text) {
  runApp(
    MaterialApp(
      home: Scaffold(
        appBar: AppBar(title: const Text('FlClash 9RT')),
        body: Center(child: Text(text)),
      ),
    ),
  );
}
