import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/providers/action.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

class _SetupProbe extends SetupAction {
  final actions = <String>[];

  @override
  Future<void> updateStatus(bool isStart, {bool isInit = false}) async {
    actions.add('start=$isStart,init=$isInit');
  }

  @override
  Future<void> applyProfile({
    bool silence = false,
    bool force = false,
    VoidCallback? preloadInvoke,
  }) async {
    actions.add('apply=$force');
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channel = App().methodChannel;
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  test('only the explicit positive native answer requests recovery', () async {
    for (final result in [true, false, null]) {
      final calls = <MethodCall>[];
      messenger.setMockMethodCallHandler(channel, (call) async {
        calls.add(call);
        return result;
      });
      expect(await App().resumeProtectedVpn(), result == true);
      expect(calls.single.method, 'resumeProtectedVpn');
      expect(calls.single.arguments, isNull);
    }
  });

  test('no recovery on missing plugin or inaccessible policy', () async {
    expect(await App().resumeProtectedVpn(), isFalse);
    messenger.setMockMethodCallHandler(
      channel,
      (_) async => throw PlatformException(code: 'denied'),
    );
    expect(await App().resumeProtectedVpn(), isFalse);
  });

  for (final running in [true, false]) {
    for (final autoRun in [true, false]) {
      test(
        'ordinary startup preserves running=$running autoRun=$autoRun',
        () async {
          final setup = _SetupProbe();
          final container = ProviderContainer(
            overrides: [
              setupActionProvider.overrideWith(() => setup),
              appSettingProvider.overrideWithBuild(
                (_, _) => AppSettingProps(autoRun: autoRun),
              ),
            ],
          );
          addTearDown(container.dispose);
          final old = globalState.needInitStatus;
          addTearDown(() => globalState.needInitStatus = old);
          globalState.needInitStatus = true;
          var checks = 0;
          messenger.setMockMethodCallHandler(channel, (_) async {
            checks++;
            return true;
          });
          final action = container.read(setupActionProvider.notifier);
          if (running) {
            action.startTime = DateTime.fromMillisecondsSinceEpoch(1);
          }
          await action.initStatus();
          expect(setup.actions, [
            if (running || autoRun) 'start=true,init=true' else 'apply=true',
          ]);
          expect(checks, 0);
          globalState.needInitStatus = false;
          await action.initStatus();
          expect(setup.actions, hasLength(1));
        },
      );
    }
  }
}
