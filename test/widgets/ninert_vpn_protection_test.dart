import 'package:fl_clash/l10n/l10n.dart';
import 'package:fl_clash/plugins/app.dart';
import 'package:fl_clash/views/dashboard/widgets/vpn_protection.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  final channel = App().methodChannel;
  const host = MaterialApp(
    locale: Locale('en'),
    localizationsDelegates: [
      AppLocalizations.delegate,
      GlobalMaterialLocalizations.delegate,
      GlobalCupertinoLocalizations.delegate,
      GlobalWidgetsLocalizations.delegate,
    ],
    home: Scaffold(body: VpnProtection()),
  );
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  testWidgets('always-on keeps VPN up and only links to Android on demand', (
    tester,
  ) async {
    final calls = <bool>[];
    var enabled = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'vpnProtection') {
        return {'always': true, 'block': enabled, 'sharing': enabled};
      }
      expect(call.method, 'openVpnSettings');
      calls.add(call.arguments as bool);
      return true;
    });
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    expect(find.text('Review settings'), findsOneWidget);
    final stop = keepManagedVpn(tester.element(find.byType(VpnProtection)));
    await tester.pumpAndSettle();
    expect(find.textContaining('Connection kept'), findsOneWidget);
    expect(find.text('Off'), findsNWidgets(2));
    expect(calls, isEmpty);
    await tester.tap(find.text('Open VPN settings'));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Open hotspot & tethering'));
    await tester.tap(find.text('Open hotspot & tethering'));
    await tester.pumpAndSettle();
    expect(calls, [false, true]);
    enabled = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('On'), findsNWidgets(3));
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    expect(await stop, isTrue);
    expect(find.text('All three configured'), findsOneWidget);
  });

  testWidgets('normal stop is available with always-on off', (tester) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => {'always': false},
    );
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    expect(
      await keepManagedVpn(tester.element(find.byType(VpnProtection))),
      isFalse,
    );
    expect(find.byType(AlertDialog), findsNothing);
  });

  testWidgets('unavailable policy never claims protection or stops silently', (
    tester,
  ) async {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => throw PlatformException(code: 'denied'),
    );
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    final stop = keepManagedVpn(tester.element(find.byType(VpnProtection)));
    await tester.pumpAndSettle();
    expect(find.text('Check in Android'), findsNWidgets(3));
    await tester.tap(find.text('Open VPN settings'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Open Settings, then'), findsOneWidget);
    Navigator.of(tester.element(find.byType(AlertDialog))).pop();
    await tester.pumpAndSettle();
    expect(await stop, isTrue);
  });

  testWidgets('restore is opt-in, opens only on demand and refreshes', (
    tester,
  ) async {
    var enabled = false;
    var opens = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (call.method == 'vpnProtection') {
        return {
          'always': true,
          'block': true,
          'sharing': true,
          'restore': enabled,
        };
      }
      expect(call.method, 'openSharingRestore');
      opens++;
      return true;
    });
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    await tester.tap(find.text('All three configured'));
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    expect(opens, 0);
    final button = find.text('Manage sharing restore');
    await tester.ensureVisible(button);
    await tester.tap(button);
    await tester.pumpAndSettle();
    expect(opens, 1);
    enabled = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    expect(find.text('On'), findsNWidgets(4));
    expect(opens, 1);
  });

  testWidgets(
    'a lost binding is explained without opening settings on its own',
    (tester) async {
      var enabled = false;
      var opened = 0;
      messenger.setMockMethodCallHandler(channel, (call) async {
        if (call.method == 'vpnProtection') {
          return {
            'always': true,
            'block': true,
            'sharing': true,
            'restoreUsed': true,
            'restore': enabled,
          };
        }
        expect(call.method, 'openSharingRestore');
        opened++;
        return false;
      });
      await tester.pumpWidget(host);
      await tester.pump();
      final notice = find.text('Sharing restore is disconnected');
      expect(notice, findsNothing);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(notice, findsOneWidget);
      expect(find.text('All three configured'), findsOneWidget);
      expect(opened, 0);
      await tester.tap(find.text('Open Accessibility'));
      await tester.pumpAndSettle();
      expect(opened, 1);
      expect(
        find.textContaining('Open Android Settings, then'),
        findsOneWidget,
      );
      enabled = true;
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(notice, findsNothing);
      expect(find.text('Open Accessibility'), findsNothing);
      expect(opened, 1);
    },
  );

  testWidgets('first use and a transient bind delay stay quiet', (
    tester,
  ) async {
    var used = false;
    var bound = false;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'vpnProtection');
      return {'restoreUsed': used, 'restore': bound};
    });
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    expect(find.text('Open Accessibility'), findsNothing);
    used = true;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pumpAndSettle();
    bound = true;
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(find.text('Open Accessibility'), findsNothing);
  });

  testWidgets('a reminder can be dismissed and retries end', (tester) async {
    var reads = 0;
    messenger.setMockMethodCallHandler(channel, (call) async {
      expect(call.method, 'vpnProtection');
      reads++;
      return {'restoreUsed': true, 'restore': false};
    });
    await tester.pumpWidget(host);
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.close));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 3));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 20));
    expect(reads, 3);
    expect(find.text('Open Accessibility'), findsNothing);
  });
}
