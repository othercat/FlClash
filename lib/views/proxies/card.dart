import 'dart:io';

import 'package:fl_clash/common/common.dart';
import 'package:fl_clash/core/controller.dart';
import 'package:fl_clash/core/fishport.dart';
import 'package:fl_clash/enum/enum.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/providers.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/proxies/common.dart';
import 'package:fl_clash/widgets/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class ProxyCard extends StatelessWidget {
  final String groupName;
  final Proxy proxy;
  final GroupType groupType;
  final ProxyCardType type;
  final String? testUrl;

  const ProxyCard({
    super.key,
    required this.groupName,
    required this.testUrl,
    required this.proxy,
    required this.groupType,
    required this.type,
  });

  Measure get measure => globalState.measure;

  void _handleTestCurrentDelay() {
    proxyDelayTest(proxy, testUrl);
  }

  Widget _buildDelayText() {
    return SizedBox(
      height: measure.labelSmallHeight,
      child: Consumer(
        builder: (context, ref, _) {
          final delay = ref.watch(
            delayProvider(proxyName: proxy.name, testUrl: testUrl),
          );
          return FadeThroughBox(
            alignment: type == ProxyCardType.expand
                ? Alignment.centerLeft
                : Alignment.centerRight,
            child: delay == 0 || delay == null
                ? SizedBox(
                    height: measure.labelSmallHeight,
                    width: measure.labelSmallHeight,
                    child: delay == 0
                        ? const CircularProgressIndicator(strokeWidth: 2)
                        : IconButton(
                            icon: const Icon(Icons.bolt),
                            iconSize: globalState.measure.labelSmallHeight,
                            padding: EdgeInsets.zero,
                            onPressed: _handleTestCurrentDelay,
                          ),
                  )
                : GestureDetector(
                    onTap: _handleTestCurrentDelay,
                    child: ProxyDelayLabel(delay: delay),
                  ),
          );
        },
      ),
    );
  }

  Widget _buildProxyNameText(BuildContext context) {
    if (type == ProxyCardType.min) {
      return SizedBox(
        height: measure.bodyMediumHeight * 1,
        child: EmojiText(
          proxy.name,
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: context.textTheme.bodyMedium,
        ),
      );
    } else {
      return SizedBox(
        height: measure.bodyMediumHeight * 2,
        child: EmojiText(
          proxy.name,
          maxLines: 2,
          overflow: TextOverflow.ellipsis,
          style: context.textTheme.bodyMedium,
        ),
      );
    }
  }

  Widget _withFishportStatus(Widget child) {
    if (!Platform.isMacOS && !Platform.isWindows) return child;
    return Consumer(
      builder: (context, ref, child) => FishportNodeStatus(
        service: coreController.fishport,
        profileId: ref.watch(currentProfileProvider.select((p) => p?.id)),
        name: proxy.name,
        child: child!,
      ),
      child: child,
    );
  }

  Future<void> _changeProxy(WidgetRef ref) async {
    final isComputedSelected = groupType.isComputedSelected;
    final isSelector = groupType == GroupType.Selector;
    final ref = globalState.container;
    if (isComputedSelected || isSelector) {
      final currentProxyName = ref.read(proxyNameProvider(groupName));
      final nextProxyName = switch (isComputedSelected) {
        true => currentProxyName == proxy.name ? '' : proxy.name,
        false => proxy.name,
      };
      ref
          .read(profilesActionProvider.notifier)
          .updateCurrentSelectedMap(groupName, nextProxyName);
      ref
          .read(proxiesActionProvider.notifier)
          .changeProxyDebounce(groupName, nextProxyName);
      return;
    }
    globalState.showNotifier(currentAppLocalizations.notSelectedTip);
  }

  @override
  Widget build(BuildContext context) {
    final measure = globalState.measure;
    final delayText = _buildDelayText();
    final proxyNameText = _buildProxyNameText(context);
    return Stack(
      children: [
        Consumer(
          builder: (_, ref, child) {
            final selectedProxyName = ref.watch(
              selectedProxyNameProvider(groupName),
            );
            return CommonCard(
              key: key,
              onPressed: () {
                _changeProxy(ref);
              },
              isSelected: selectedProxyName == proxy.name,
              child: child!,
            );
          },
          child: Container(
            alignment: Alignment.centerLeft,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                proxyNameText,
                const SizedBox(height: 8),
                if (type == ProxyCardType.expand) ...[
                  SizedBox(
                    height: measure.bodySmallHeight,
                    child: _ProxyDesc(proxy: proxy),
                  ),
                  const SizedBox(height: 6),
                  SizedBox(
                    height: measure.labelSmallHeight,
                    child: _withFishportStatus(delayText),
                  ),
                ] else
                  SizedBox(
                    height: measure.bodySmallHeight,
                    child: _withFishportStatus(
                      Row(
                        mainAxisAlignment: MainAxisAlignment.spaceBetween,
                        crossAxisAlignment: CrossAxisAlignment.center,
                        children: [
                          Flexible(
                            flex: 1,
                            child: TooltipText(
                              text: Text(
                                proxy.type,
                                style: context.textTheme.bodySmall?.copyWith(
                                  overflow: TextOverflow.ellipsis,
                                  color: context
                                      .textTheme
                                      .bodySmall
                                      ?.color
                                      ?.opacity80,
                                ),
                              ),
                            ),
                          ),
                          Flexible(flex: 2, child: delayText),
                        ],
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        if (groupType.isComputedSelected)
          Positioned(
            top: 0,
            right: 0,
            child: _ProxyComputedMark(groupName: groupName, proxy: proxy),
          ),
      ],
    );
  }
}

/// Negative values below -1 are the desktop core's per-URL probe results.
/// Keep them on the same delay stream as successes and ordinary timeouts.
class ProxyDelayLabel extends StatelessWidget {
  const ProxyDelayLabel({super.key, required this.delay});

  final int delay;

  @override
  Widget build(BuildContext context) {
    final l10n = context.appLocalizations;
    final label = switch (delay) {
      -2 => l10n.fishportProbeTimeout,
      -3 => l10n.fishportSwitchFailed,
      -4 => l10n.fishportUpstreamFailed,
      -5 => l10n.fishportProbeFailed,
      -6 => l10n.fishportQueued,
      -7 => l10n.fishportQueueFull,
      _ => delay > 0 ? '$delay ms' : 'Timeout',
    };
    return Tooltip(
      message: delay < -1 ? label : '',
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: context.textTheme.labelSmall?.copyWith(
          color: delay == -6
              ? context.colorScheme.primary
              : utils.getDelayColor(delay),
        ),
      ),
    );
  }
}

class FishportNodeStatus extends StatelessWidget {
  const FishportNodeStatus({
    super.key,
    required this.service,
    required this.profileId,
    required this.name,
    required this.child,
  });

  final DesktopFishport service;
  final int? profileId;
  final String name;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: service,
      builder: (context, child) {
        final problem = service.problemFor(profileId, name);
        if (problem == null) return child!;
        final l10n = context.appLocalizations;
        final label = switch (problem) {
          FishportProblem.missing => l10n.fishportMissingLogin,
          FishportProblem.format => l10n.fishportInvalidLoginFile,
          FishportProblem.unreadable => l10n.fishportUnreadableLogin,
          FishportProblem.rejected => l10n.fishportLoginRejected,
          FishportProblem.rateLimited => l10n.fishportRateLimited,
          FishportProblem.unavailable => l10n.fishportUnavailable,
        };
        final path = Platform.isWindows
            ? r'%USERPROFILE%\fishport-pass.txt'
            : '~/fishport-pass.txt';
        final message = switch (problem) {
          FishportProblem.rateLimited || FishportProblem.unavailable => label,
          _ => '$label\n$path\n${l10n.fishportLoginFileHint}',
        };
        return Tooltip(
          triggerMode: TooltipTriggerMode.tap,
          message: message,
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: context.textTheme.labelSmall?.copyWith(
              color: Theme.of(context).colorScheme.error,
            ),
          ),
        );
      },
      child: child,
    );
  }
}

class _ProxyDesc extends ConsumerWidget {
  final Proxy proxy;

  const _ProxyDesc({required this.proxy});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final desc = ref.watch(proxyDescProvider(proxy));
    return EmojiText(
      desc,
      overflow: TextOverflow.ellipsis,
      style: context.textTheme.bodySmall?.copyWith(
        color: context.textTheme.bodySmall?.color?.opacity80,
      ),
    );
  }
}

class _ProxyComputedMark extends ConsumerWidget {
  final String groupName;
  final Proxy proxy;

  const _ProxyComputedMark({required this.groupName, required this.proxy});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final proxyName = ref.watch(proxyNameProvider(groupName));
    if (proxyName != proxy.name) {
      return const SizedBox();
    }
    return Container(
      alignment: Alignment.topRight,
      margin: const EdgeInsets.all(8),
      child: Container(
        padding: const EdgeInsets.all(4),
        decoration: BoxDecoration(
          shape: BoxShape.circle,
          color: Theme.of(context).colorScheme.secondaryContainer,
        ),
        child: const SelectIcon(),
      ),
    );
  }
}
