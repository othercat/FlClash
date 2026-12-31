import 'package:fl_clash/manager/mac_power.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('screen blanking only suspends presentation', (tester) async {
    final events = <bool>[];
    final power = MacPower(
      (_, _) => fail('unexpected IPC'),
      events.add,
      (_) async {},
    );
    power.event('dark');
    power.event('light');
    expect(events, [true, false]);
    power.dispose();
  });

  testWidgets('duplicate and interleaved events keep the display paused', (
    tester,
  ) async {
    final calls = <(bool, int)>[];
    final events = <bool>[];
    final power = MacPower(
      (asleep, seq) async {
        calls.add((asleep, seq));
        return true;
      },
      events.add,
      (_) async {},
    );
    for (final name in ['dark', 'sleep', 'sleep', 'wake', 'wake', 'light']) {
      power.event(name);
    }
    expect(calls, [(true, 1), (false, 2)]);
    expect(events, [true, true, true, false]);
    power.dispose();
  });

  testWidgets('wake cancels stale retries and retries are bounded', (
    tester,
  ) async {
    final calls = <int>[];
    final logs = <String>[];
    final power = MacPower(
      (_, seq) async {
        calls.add(seq);
        return false;
      },
      (_) {},
      (s) async => logs.add(s),
    );
    power.event('sleep');
    await tester.pump();
    power.event('wake');
    await tester.pump();
    for (final seconds in [2, 4, 8, 30]) {
      await tester.pump(Duration(seconds: seconds));
    }
    expect(calls, [1, 2, 2, 2, 2]);
    expect(logs.last, '[Startup] power unconfirmed');
    power.dispose();
  });
}
