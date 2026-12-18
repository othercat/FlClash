import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/core.dart';
import 'package:fl_clash/core/delay_batch.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

double get listHeaderHeight {
  final measure = globalState.measure;
  return 20 + measure.titleMediumHeight + 4 + measure.bodyMediumHeight + 2;
}

double getItemHeight(ProxyCardType proxyCardType) {
  final measure = globalState.measure;
  final baseHeight =
      16 + measure.bodyMediumHeight * 2 + measure.bodySmallHeight + 8 + 4;
  return switch (proxyCardType) {
    ProxyCardType.expand => baseHeight + measure.labelSmallHeight + 6,
    ProxyCardType.shrink => baseHeight,
    ProxyCardType.min => baseHeight - measure.bodyMediumHeight,
  };
}

List<Group> getCurrentGroups() {
  return globalState.container.read(currentGroupsStateProvider).value;
}

List<Group> getGroups() {
  return globalState.container.read(groupsProvider);
}

String? getCurrentGroupName() {
  return globalState.container.read(
    currentProfileProvider.select((state) => state?.currentGroupName),
  );
}

void updateCurrentGroupName(String groupName) {
  globalState.container
      .read(proxiesActionProvider.notifier)
      .updateCurrentGroupName(groupName);
}

void updateCurrentUnfoldSet(Set<String> value) {
  globalState.container
      .read(proxiesActionProvider.notifier)
      .updateCurrentUnfoldSet(value);
}

Future<void> proxyDelayTest(Proxy proxy, [String? testUrl]) =>
    _testTargets([proxy], testUrl);

Future<void> _testTargets(List<Proxy> proxies, String? testUrl) async {
  final ref = globalState.container;
  final groups = getGroups();
  final profile = ref.read(currentProfileProvider);
  final selectedMap = profile?.selectedMap ?? <String, String>{};
  final defaultUrl = ref.read(realTestUrlProvider(testUrl));
  final targets = <DelayTarget>[];
  for (final proxy in proxies) {
    final state = computeRealSelectedProxyState(
      proxy.name,
      groups: groups,
      selectedMap: selectedMap,
    );
    if (state.proxyName.isEmpty) continue;
    targets.add((
      name: state.proxyName,
      url: state.testUrl.takeFirstValid([defaultUrl]),
    ));
  }
  await runDelayBatch(
    targets,
    isFishport: (name) => coreController.fishport.isNode(profile?.id, name),
    test: (target) async {
      if (ref.read(currentProfileProvider)?.id != profile?.id) return;
      ref
          .read(proxiesActionProvider.notifier)
          .setDelay(Delay(url: target.url, name: target.name, value: 0));
      final result = await coreController.getDelay(
        target.url,
        target.name,
        profileId: profile?.id,
      );
      if (ref.read(currentProfileProvider)?.id == profile?.id) {
        ref.read(proxiesActionProvider.notifier).setDelay(result);
      }
    },
  );
}

Future<void> delayTest(List<Proxy> proxies, [String? testUrl]) async {
  await _testTargets(proxies, testUrl);
  globalState.container.read(sortNumProvider.notifier).add();
}

double getScrollToSelectedOffset({
  required String groupName,
  required List<Proxy> proxies,
}) {
  final ref = globalState.container;
  final columns = ref.read(proxiesColumnsProvider);
  final proxyCardType = ref.read(
    proxiesStyleSettingProvider.select((state) => state.cardType),
  );
  final selectedProxyName = ref.read(selectedProxyNameProvider(groupName));
  final findSelectedIndex = proxies.indexWhere(
    (proxy) => proxy.name == selectedProxyName,
  );
  final selectedIndex = findSelectedIndex != -1 ? findSelectedIndex : 0;
  final rows = (selectedIndex / columns).floor();
  return rows * getItemHeight(proxyCardType) + (rows - 1) * 8;
}
