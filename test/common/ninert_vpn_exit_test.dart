import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:fl_clash/common/request.dart';
import 'package:fl_clash/models/models.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final request = Request();

  String sample({String host = 'speed.cloudflare.com', int age = 0}) {
    final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
    return 'h=$host\nip=192.0.2.11\nts=${now - age}.000\nloc=ZZ\nwarp=off\n';
  }

  test('reads the VPN-bound HTTPS trace without a local listener', () async {
    final result = await request.checkVpnExit(
      read: () async => sample(),
      cancelToken: CancelToken(),
    );
    expect(result.data?.countryCode, 'ZZ');
    expect(result.data?.ip, '192.0.2.11');
  });

  test('rejects partial, stale, mismatched and ambiguous replies', () async {
    for (final bad in [
      null,
      '',
      'ip=192.0.2.11',
      sample(host: 'other.invalid'),
      sample(age: 200),
      '${sample()}ip=192.0.2.12\n',
      sample().replaceFirst('192.0.2.11', 'localhost'),
      sample().replaceFirst('192.0.2.11', '127.0.0.1'),
      sample().replaceFirst('ZZ', 'Z'),
      sample() * 50,
    ]) {
      final result = await request.checkVpnExit(
        read: () async => bad,
        cancelToken: CancelToken(),
      );
      expect(result.data, isNull);
    }
  });

  test('no ordinary provider is tried on network failure', () async {
    var calls = 0;
    final result = await request.checkVpnExit(
      read: () async {
        calls++;
        throw const SocketException('disconnected');
      },
      cancelToken: CancelToken(),
    );
    expect(result.data, isNull);
    expect(calls, 1);
  });

  test('a cancelled or superseded read cannot publish an old exit', () async {
    final token = CancelToken();
    final reply = Completer<String?>();
    final response = request.checkVpnExit(
      read: () => reply.future,
      cancelToken: token,
    );
    token.cancel();
    reply.complete(sample());
    expect((await response).isError, isTrue);
    final skipped = await request.checkVpnExit(
      read: () => throw StateError('should not start'),
      cancelToken: token,
    );
    expect(skipped.isError, isTrue);
  });
}
