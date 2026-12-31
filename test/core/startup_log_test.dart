import 'dart:io';
import 'package:fl_clash/core/startup_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('startup log retains only safe fields and rotates', () async {
    final dir = await Directory.systemTemp.createTemp('startup-log-');
    addTearDown(() => dir.delete(recursive: true));
    final log = StartupLog(() async => dir.path);
    final file = File('${dir.path}/startup.log');
    await log.record('arbitrary private traffic');
    expect(await file.exists(), isFalse);
    await log.record(
      'info msg="[Uplink] cellular protection on for en28" private',
    );
    await log.record(
      '[Uplink] en28 TCP retransmissions 12/50 in 10s, pausing automatic probes for 1m0s',
    );
    await log.record('[Startup] proxy apply incomplete private');
    await log.record('[Startup] cpu core=77 private');
    await log.record('[Startup] cpu app=42 private');
    await log.record('[Startup] power sleep private');
    final text = await file.readAsString();
    expect(text, contains('cpu core=77'));
    expect(text, contains('cpu app=42'));
    expect(text, contains('power sleep'));
    expect(text, contains('proxy apply incomplete'));
    expect(text, contains('en28'));
    expect(text, contains('12/50'));
    expect(text, isNot(contains('private')));
    await file.writeAsString('x' * StartupLog.maxBytes);
    await log.record('[Startup] failed mixed');
    expect(await file.readAsString(), contains('failed mixed'));
    expect(await File('${file.path}.1').length(), StartupLog.maxBytes);
  });
}
