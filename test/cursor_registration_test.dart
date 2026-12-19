// These tests drive the lifecycle normally owned by MouseTracker.
// ignore_for_file: invalid_use_of_protected_member

import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';

import 'cursor_fixture.dart';

const _byName = FlutterCustomMemoryImageCursor(key: cursorName);

MouseCursorSession _session([MouseCursor cursor = _byName, int id = device]) {
  final session = cursor.createSession(id);
  addTearDown(session.dispose);
  return session;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _activationTests();
  _overlappingPointerTests();
  _failureTests();
  for (final pending in [false, true]) {
    cursorTest('retry failed activation after rebuild, pending=$pending',
        (f) => _retryActivation(f, pending: pending));
  }
  cursorTest('re-entering with the same cursor retries a failed activation',
      (f) => _retryActivation(f, pending: false, reenter: true));
  cursorTest('a duplicate registration leaves the ready cursor usable',
      (f) async {
    await f.register();
    final cursor = f.cursor();
    await expectLater(f.register(), throwsStateError);
    await _session(cursor).activate();
    expect(f.methods, [create, activate]);
  });
  for (final (wait, count) in [(false, 1), (true, 1), (true, 2)]) {
    cursorTest('recreate after $count deletions, native pending=$wait',
        (f) => _recreate(f, count, wait: wait));
  }
  cursorTest('failed pending creation does not block same-key recreation',
      _failedCreation);
  for (final (failures, disposed) in [(1, false), (2, false), (1, true)]) {
    cursorTest('same-key retry after $failures failures, disposed=$disposed',
        (f) => _retry(f, failures, disposed: disposed));
  }
}

void _activationTests() {
  void check(String description, Future<void> Function(CursorFixture) action,
      List<String> expected) {
    cursorTest(description, (f) async {
      final response = f.pauseCreation();
      final registered = f.register();
      final pending = action(f);
      await f.started.future;
      expect(f.methods, [create]);
      response.complete(cursorName);
      await Future.wait([registered, pending]);
      expect(f.methods, expected);
    });
  }

  check('activation waits for native creation', (_) => _session().activate(),
      [create, activate]);
  check('a disposed session never activates a late cursor', (_) {
    final session = _session();
    final pending = session.activate();
    session.dispose();
    return pending;
  }, [create]);
  check('deletion waits for an in-flight creation',
      (_) => manager.deleteCursor(cursorName), [create, delete]);

  for (final withToken in [true, false]) {
    check('deletion cancels pending activation, withToken=$withToken',
        (f) async {
      final activated = _session(withToken ? f.cursor() : _byName).activate();
      await f.started.future;
      await Future.wait([activated, manager.deleteCursor(cursorName)]);
    }, [create, delete]);
  }
}

enum _Stylus { shared, cancelled, active, removed, cached, disposed }

void _overlappingPointerTests() {
  const stylusDevice = 2;
  for (final state in _Stylus.values) {
    cursorTest('pending mouse activation with $state', (f) async {
      final reply = f.pauseCreation();
      final first = f.register();
      await f.started.future;
      final mouse = _session(f.cursor()).activate();
      final shared = state == _Stylus.shared;
      final name = shared ? cursorName : 'stylus';
      final second = shared ? null : f.register(name: name);
      if (state == _Stylus.cached) await second;
      final stylus = _session(f.cursor(name), stylusDevice);
      final pen = stylus.activate();
      final cancelled = shared || state == _Stylus.cancelled;
      if (!cancelled) await pen;
      if (cancelled || state == _Stylus.disposed) stylus.dispose();
      if (state == _Stylus.removed || state == _Stylus.cached) {
        GestureBinding.instance.pointerRouter
            .route(const PointerRemovedEvent(device: stylusDevice));
      }
      reply.complete(cursorName);
      await Future.wait([first, mouse, pen, if (second != null) second]);
      final sets = f.calls.where((call) => call.method.startsWith(activate));
      expect(sets.map((call) => call.arguments['name']),
          [if (!cancelled) name, if (state != _Stylus.active) cursorName]);
    });
  }
}

List<FlutterErrorDetails> _captureErrors() {
  final reports = <FlutterErrorDetails>[];
  final previous = FlutterError.onError;
  FlutterError.onError = reports.add;
  addTearDown(() => FlutterError.onError = previous);
  return reports;
}

void _failureTests() {
  cursorTest('native creation failure is an explicit error', (f) async {
    f.pauseCreation().complete('');
    await expectLater(f.register(), throwsA(isA<PlatformException>()));
  });

  cursorTest(
      'entering a region after registration failed never sets a missing cursor',
      (f) async {
    final response = f.pauseCreation();
    final failed = expectLater(f.register(), throwsA(isA<PlatformException>()));
    final cursor = f.cursor();
    await f.started.future;
    response.completeError(PlatformException(code: 'create_failed'));
    await failed;
    await _session(cursor).activate();
    expect(f.methods, [create]);
  });

  for (final (description, dispose, invalid) in [
    ('unawaited activation reports native creation failure', false, false),
    ('disposed activation reports native creation failure', true, false),
    ('unawaited activation reports invalid image geometry', false, true),
  ]) {
    cursorTest(description, (f) async {
      final reports = _captureErrors();
      f.pauseCreation().complete('');
      final registered = f.register(
          hotSpot: invalid ? const ui.Offset(-1, 0) : ui.Offset.zero);
      final session = _session();
      unawaited(session.activate());
      if (dispose) session.dispose();
      final (error, stack) = await registered.then<(Object, StackTrace)>(
          (_) => fail('Registration must fail.'),
          onError: (Object error, StackTrace stack) => (error, stack));
      final report = reports.single;
      expect(report.exception,
          invalid ? isA<ArgumentError>() : isA<PlatformException>());
      expect(report.stack.toString(), isNotEmpty);
      expect(report.library, 'flutter_custom_cursor');
      expect(report.context?.toDescription(), contains(cursorName));
      expect(report.silent, isFalse);
      expect(error, same(report.exception));
      expect(stack, same(report.stack));
      expect(f.methods, invalid ? isEmpty : [create]);
    });
  }
}

Future<void> _retryActivation(CursorFixture f,
    {required bool pending, bool reenter = false}) async {
  final reports = _captureErrors();
  final channel = Platform.isWindows
      ? SystemChannels.mouseCursor
      : const MethodChannel('flutter_custom_cursor');
  final messenger = TestWidgetsFlutterBinding.instance.defaultBinaryMessenger;
  var failNextSet = true;
  messenger.setMockMethodCallHandler(channel, (call) async {
    if (call.method == 'activateSystemCursor') return null;
    final result = await f.handle(call);
    if (failNextSet && call.method.startsWith(activate)) {
      failNextSet = false;
      throw PlatformException(code: 'set_failed');
    }
    return result;
  });

  final registered = f.register();
  if (!pending) await registered;
  final original = f.cursor();
  f.show(original);
  await registered;
  await Future<void>.delayed(Duration.zero);
  expect(reports.single.exception, isA<PlatformException>());
  expect(reports.single.context?.toDescription(), contains('activating'));
  if (reenter) f.show(SystemMouseCursors.basic);
  f.show(reenter ? original : f.cursor());
  f.show(reenter ? original : f.cursor());
  expect(f.methods, [create, activate, activate]);
}

Future<void> _retry(CursorFixture f, int failures,
    {required bool disposed}) async {
  final reports = _captureErrors();
  for (var attempt = 0; attempt <= failures; attempt++) {
    final retry = attempt == failures;
    f.pauseCreation().complete(retry ? cursorName : '');
    final pending = f.register();
    final cursor = f.cursor();
    final hash = cursor.hashCode;
    expect(cursor, isNot(f.mouse.debugDeviceActiveCursor(device)));
    f.show(cursor);
    expect(f.register(), same(pending));
    expect(f.cursor(), cursor);
    if (retry && disposed) f.show(SystemMouseCursors.basic);
    await expectLater(
        pending, retry ? completes : throwsA(isA<PlatformException>()));
    await Future<void>.delayed(Duration.zero);
    if (retry) {
      expect(f.cursor(), cursor);
      expect(f.cursor().hashCode, hash);
    } else {
      expect(f.token, isNull);
    }
  }
  if (!disposed) f.show(f.cursor());
  f.show(SystemMouseCursors.basic);
  await manager.deleteCursor(cursorName);
  expect(f.token, isNull);
  expect(reports, hasLength(failures));
  expect(reports.map((e) => e.library), everyElement('flutter_custom_cursor'));
  expect(f.methods,
      [...List.filled(failures + 1, create), if (!disposed) activate, delete]);
}

Future<void> _failedCreation(CursorFixture f) async {
  const code = 'create_failed';
  final response = f.pauseCreation();
  final failed = expectLater(f.register(),
      throwsA(isA<PlatformException>().having((e) => e.code, 'code', code)));
  await f.started.future;
  final deleted = manager.deleteCursor(cursorName);
  final replacement = f.register();
  final token = f.token;
  response.completeError(PlatformException(code: code));
  f.pauseCreation().complete(cursorName);
  await Future.wait([failed, deleted, replacement]);
  expect(f.token, same(token));
  expect(f.names, contains(cursorName));
  expect(f.methods, [create, delete, create]);
}

Future<void> _recreate(CursorFixture f, int count, {required bool wait}) async {
  final response = f.pauseCreation();
  final first = f.register();
  final firstToken = f.token;
  if (wait) await f.started.future;
  final deletions = <Future<void>>[];
  var replacement = first;
  for (var i = 0; i < count; i++) {
    deletions.add(manager.deleteCursor(cursorName));
    replacement = f.register();
  }
  final token = f.token;
  final activated = _session(f.cursor()).activate();
  await f.started.future;
  response.complete(cursorName);
  final next = f.pauseCreation();
  await first;
  await deletions.first;
  expect(replacement, isNot(same(first)));
  expect(f.register(), same(replacement));
  expect(token, isNotNull);
  expect(token, isNot(same(firstToken)));
  expect(f.token, same(token));
  var ready = false;
  final registered =
      manager.ensureCursorRegistered(cursorName).then((_) => ready = true);
  await Future<void>.delayed(Duration.zero);
  expect(ready, isFalse);
  next.complete(cursorName);
  await Future.wait([...deletions, replacement, registered, activated]);
  expect(f.token, same(token));
  expect(f.names, contains(cursorName));
  expect(f.methods, [
    create,
    for (var i = 0; i < count; i++) ...[delete, create],
    activate,
  ]);
}
