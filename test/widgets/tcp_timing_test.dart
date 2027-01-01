import 'package:fl_clash/common/theme.dart';
import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/models/models.dart';
import 'package:fl_clash/providers/config.dart';
import 'package:fl_clash/state.dart';
import 'package:fl_clash/views/connection/item.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  for (final (network, capture) in [
    ('tcp', true),
    ('tcp', false),
    ('udp', true),
  ]) {
    testWidgets('timing ID for $network capture=$capture', (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final tracker = TrackerInfo(
        id: '0123abcd-1234-4567-89ab-0123456789ab',
        start: DateTime(2026, 12, 31, 10),
        metadata: Metadata(network: network),
        chains: const [],
        rule: 'Domain',
        rulePayload: 'example.test',
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appSettingProvider.overrideWithBuild(
              (_, _) => AppSettingProps(openLogs: capture),
            ),
          ],
          child: MaterialApp(
            locale: const Locale('en'),
            localizationsDelegates: const [
              AppLocalizations.delegate,
              GlobalMaterialLocalizations.delegate,
              GlobalCupertinoLocalizations.delegate,
              GlobalWidgetsLocalizations.delegate,
            ],
            supportedLocales: AppLocalizations.delegate.supportedLocales,
            builder: (context, child) {
              globalState.theme = CommonTheme.of(context, 1);
              return child!;
            },
            home: Scaffold(body: TrackerInfoDetailView(trackerInfo: tracker)),
          ),
        ),
      );
      // Resize the same detail view through all three layouts and back.
      for (final width in [380.0, 720.0, 1200.0, 380.0]) {
        tester.view.physicalSize = Size(width, 760);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(find.textContaining('2026-12-31 10:00:00'), findsOneWidget);
        expect(
          find.textContaining('#0123abcd'),
          network == 'tcp' && capture ? findsOneWidget : findsNothing,
        );
        expect(find.textContaining(tracker.id), findsNothing);
      }
    });
  }
}
