import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cursor_fixture.dart';

const _penDevice = 2;
const _pen = 'pen';
const _replacement = 'replacement';

enum _Outcome { rejected, removedBeforeReply, replaced, accepted }

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  for (final cached in [false, true]) {
    for (final outcome in _Outcome.values) {
      cursorTest('overlapping pen activation: ${outcome.name}, cached=$cached',
          (f) => _overlap(f, outcome, cached: cached));
    }
  }
}

Completer<bool> _pausePenActivation(CursorFixture f) {
  final reply = Completer<bool>();
  final channel = Platform.isWindows
      ? SystemChannels.mouseCursor
      : const MethodChannel('flutter_custom_cursor');
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  messenger.setMockMethodCallHandler(channel, (call) async {
    final result = await f.handle(call);
    if (call.method.startsWith(activate) &&
        call.arguments['name'] == _pen &&
        !await reply.future) {
      throw PlatformException(code: 'set_failed');
    }
    return result;
  });
  return reply;
}

List<Object?> _sets(CursorFixture f) => f.calls
    .where((call) => call.method.startsWith(activate))
    .map((call) => call.arguments['name'])
    .toList();

Future<void> _overlap(CursorFixture f, _Outcome outcome,
    {required bool cached}) async {
  final reply = _pausePenActivation(f);
  final mouseCreation = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  final replaced = outcome == _Outcome.replaced;
  if (replaced) await f.register(name: _replacement);
  final penCreation = cached ? null : f.pauseCreation();
  final penReady = f.register(name: _pen);
  if (cached) await penReady;

  final mouse = manager.setSystemCursor(cursorName, device: device);
  final pen = manager.setSystemCursor(_pen, device: _penDevice);
  if (!replaced) {
    mouseCreation.complete(cursorName);
    await mouseReady;
  }
  penCreation?.complete(_pen);
  await penReady;
  await Future<void>.delayed(Duration.zero);
  final beforeReply = _sets(f);

  if (outcome == _Outcome.removedBeforeReply) {
    manager.releasePointer(_penDevice, removed: true);
  }
  if (replaced) {
    await manager.setSystemCursor(_replacement, device: _penDevice);
  }
  final accepted = outcome == _Outcome.accepted;
  reply.complete(accepted);
  if (accepted) {
    await pen;
  } else {
    await expectLater(pen, throwsA(isA<PlatformException>()));
  }
  if (replaced) mouseCreation.complete(cursorName);
  await Future.wait([mouseReady, mouse]);
  expect(beforeReply, [_pen]);
  expect(_sets(f),
      [_pen, if (replaced) _replacement else if (!accepted) cursorName]);
}
