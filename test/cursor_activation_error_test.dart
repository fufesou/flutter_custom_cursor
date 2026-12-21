import 'dart:async';
import 'dart:io';
import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cursor_fixture.dart';

const _penDevice = 2;
const _pen = 'pen';
const _replacement = 'replacement';

enum _Outcome { rejected, removedBeforeReply, replaced, accepted }

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _declinedRequestTests();
  cursorTest('deleting a blocked direct request releases its caller',
      (f) async {
    final mouseReply = f.pauseCreation();
    final mouseReady = f.register();
    await f.started.future;
    var finished = false;
    final direct = manager.setSystemCursor(cursorName).whenComplete(() {
      finished = true;
    });
    final penReply = f.pauseCreation(_pen);
    final penReady = f.register(name: _pen);
    final pen = manager.setSystemCursor(_pen, device: _penDevice);

    mouseReply.complete(cursorName);
    await mouseReady;
    await Future<void>.delayed(Duration.zero);
    final beforeDeletion = finished;
    await manager.deleteCursor(cursorName);
    await Future<void>.delayed(Duration.zero);
    final afterDeletion = finished;

    // Settle both registrations before asserting, even on a failing revision.
    penReply.complete(_pen);
    await Future.wait([direct, penReady, pen]);
    expect(beforeDeletion, isFalse);
    expect(afterDeletion, isTrue);
    expect(_sets(f), [_pen]);
  });
  for (final removed in [false, true]) {
    final reason = removed ? 'pen removal' : 'pen registration failure';
    cursorTest('direct activation resumes after $reason',
        (f) => _resumeDirect(f, removed: removed));
    testWidgets(
        'cached cursor changes to text, mouse removed=$removed',
        (tester) =>
            tester.runAsync(() => _cachedToText(tester, removed: removed)));
  }
  for (final cached in [false, true]) {
    for (final outcome in _Outcome.values) {
      for (final direct in [false, true]) {
        cursorTest(
            'overlapping pen activation: ${outcome.name}, cached=$cached, direct=$direct',
            (f) => _overlap(f, outcome,
                cached: cached, mouseDevice: direct ? null : device));
      }
    }
  }
}

void _declinedRequestTests() {
  testWidgets(
      'declined cached device request preserves the text cursor',
      (tester) => tester.runAsync(
          () => _cachedToText(tester, removed: false, declineCached: true)));
  for (final pending in [false, true]) {
    cursorTest(
        'declined direct request supersedes the previous one, '
        'pending=$pending', (f) async {
      final firstReply = f.pauseCreation();
      final firstReady = f.register();
      await f.started.future;
      final first = manager.setSystemCursor(cursorName);
      final secondReply = pending ? f.pauseCreation('second') : null;
      final secondReady = f.register(name: 'second');
      if (!pending) await secondReady;
      var checks = 0;
      final second = manager.setSystemCursor('second', canActivate: () {
        checks++;
        return false;
      });
      secondReply?.complete('second');
      await Future.wait([second, secondReady]);
      firstReply.complete(cursorName);
      await Future.wait([firstReady, first]);
      expect(checks, 1);
      expect(_sets(f), isEmpty);
    });
  }
}

Future<void> _cachedToText(WidgetTester tester,
    {required bool removed, bool declineCached = false}) async {
  final f = await setupCursors(recordSystem: true);
  final reply = f.pauseCreation();
  final creation = f.register();
  await f.started.future;
  await f.register(name: 'ready');
  final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
  await tester.pumpWidget(const MouseRegion(cursor: SystemMouseCursors.basic));
  await mouse.addPointer();

  // A rebuild assigns the cached cursor without another pointer event.
  final direct = manager.setSystemCursor(cursorName);
  await tester.pumpWidget(Row(
    textDirection: TextDirection.ltr,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Expanded(child: MouseRegion(cursor: f.cursor('ready'))),
      const Expanded(child: MouseRegion(cursor: SystemMouseCursors.text)),
    ],
  ));
  await tester.pump();
  await mouse.moveTo(tester.getCenter(find.byType(MouseRegion).last));
  expect(f.calls.last.arguments['kind'], 'text');
  if (declineCached) {
    final mouseDevice = f.calls.last.arguments['device'] as int;
    await manager.setSystemCursor('ready',
        device: mouseDevice, canActivate: () => false);
  }
  if (removed) await mouse.removePointer();

  reply.complete(cursorName);
  await Future.wait([creation, direct]);
  if (!removed) await mouse.removePointer();
  expect(_sets(f), ['ready', if (removed) cursorName]);
}

Future<void> _resumeDirect(CursorFixture f, {required bool removed}) async {
  final mouseReply = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  final direct = manager.setSystemCursor(cursorName);
  final penReply = f.pauseCreation(_pen);
  final penReady = f.register(name: _pen);
  final pen = manager.setSystemCursor(_pen, device: _penDevice);
  if (removed) manager.releasePointer(_penDevice, removed: true);
  final result = removed ? completes : throwsA(isA<PlatformException>());
  penReply.complete(removed ? _pen : '');
  await Future.wait([expectLater(penReady, result), expectLater(pen, result)]);
  mouseReply.complete(cursorName);
  await Future.wait([mouseReady, direct]);
  expect(_sets(f), [cursorName]);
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
    {required bool cached, required int? mouseDevice}) async {
  final reply = _pausePenActivation(f);
  final mouseCreation = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  final replaced = outcome == _Outcome.replaced;
  if (replaced) await f.register(name: _replacement);
  final penCreation = cached ? null : f.pauseCreation(_pen);
  final penReady = f.register(name: _pen);
  if (cached) await penReady;

  final checks = <bool>[];
  final mouse =
      manager.setSystemCursor(cursorName, device: mouseDevice, canActivate: () {
    final ready = manager.pendingRegistrationFor(_pen) == null;
    checks.add(ready);
    return ready;
  });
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
  expect(checks, [if (!replaced && !accepted) true]);
  expect(_sets(f),
      [_pen, if (replaced) _replacement else if (!accepted) cursorName]);
}
