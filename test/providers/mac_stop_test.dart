import 'package:fl_clash/common/mac_run_stop.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:riverpod/riverpod.dart';

void main() {
  test(
    'run off releases proxy and TUN DNS without changing preferences',
    () async {
      final container = ProviderContainer();
      addTearDown(container.dispose);
      container
          .read(networkSettingProvider.notifier)
          .update(
            (state) =>
                state.copyWith(systemProxy: true, autoSetSystemDns: true),
          );
      container
          .read(patchClashConfigProvider.notifier)
          .update((state) => state.copyWith.tun(enable: true));
      container.read(realTunEnableProvider.notifier).value = true;
      container.read(runTimeProvider.notifier).value = 100;
      expect(container.read(proxyStateProvider).isStart, isTrue);
      expect(container.read(autoSetSystemDnsStateProvider).a, isTrue);
      final events = <String>[];
      await MacRunStop().stop(
        markStopped: () =>
            container.read(runTimeProvider.notifier).value = null,
        restoreProxy: () async {
          if (!container.read(proxyStateProvider).isStart) events.add('proxy');
          return true;
        },
        restoreDns: () async {
          if (!container.read(autoSetSystemDnsStateProvider).a) {
            events.add('dns');
          }
          return true;
        },
        closeListener: () async {
          events.add('close');
          return true;
        },
        report: (_, _, _) {},
      );
      expect(events, ['proxy', 'dns', 'close']);
      expect(container.read(networkSettingProvider).systemProxy, isTrue);
      expect(container.read(patchClashConfigProvider).tun.enable, isTrue);
      container.read(runTimeProvider.notifier).value = 0;
      expect(container.read(proxyStateProvider).isStart, isTrue);
      expect(container.read(autoSetSystemDnsStateProvider).a, isTrue);
    },
  );
}
