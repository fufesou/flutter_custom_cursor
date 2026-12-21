import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_custom_cursor/cursor_manager.dart';

import 'cursor_fixture.dart';

const _bytesPerPixel = 4;
final _data = _bufferCursor();

CursorData _bufferCursor() => CursorData()
  ..name = 'legacy'
  ..buffer = Uint8List(_bytesPerPixel)
  ..width = 1
  ..height = 1
  ..hotX = 0
  ..hotY = 0;

enum _Target { outside, text, remote, otherDevice }

const _remote = Offset(100, 100);
const _text = Offset(600, 100);
const _otherDevice = 2;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  _readyTests();
  _legacyTests();
  _pendingBufferTests();
  _pendingActivationTests();
  _nameTests();
  for (final target in _Target.values) {
    testWidgets('pending cursor registration after pointer exit: $target',
        (tester) => tester.runAsync(() => _checkExit(tester, target)));
  }
}

void _readyTests() {
  for (final image in [false, true]) {
    cursorTest('ready cursor activates before immediate deletion, image=$image',
        (f) async {
      final name = image
          ? await f.register(name: 'ready')
          : await manager.registerCursor(_data);
      f.show(f.cursor(name));
      await manager.deleteCursor(name);
      expect(f.methods, [create, activate, delete]);
    });
  }
  cursorTest('image registration rejects an empty name before any native call',
      (f) async {
    await expectLater(f.register(name: ''), throwsArgumentError);
    expect(manager.registrationTokenFor(''), isNull);
    expect(f.calls, isEmpty);
  });

  cursorTest(
      'unchanged image registrations retain the active mouse cursor session',
      (f) async {
    for (final key in ['first', 'second']) {
      await f.register(name: key);
    }
    const movements = ['first', 'first', 'first', 'second', 'second', 'first'];
    for (final key in movements) {
      f.show(f.cursor(key));
    }
    final activated = f.calls.where((call) => call.method.startsWith(activate));
    expect(activated.map((call) => call.arguments['name']),
        ['first', 'second', 'first']);
  });

  cursorTest('an old region cannot activate a replacement with the same name',
      (f) async {
    final name = await f.register(name: 'recreated');
    final old = f.cursor(name);
    await manager.deleteCursor(name);
    await f.register(name: name);
    f.show(old);
    expect(f.methods, [create, delete, create]);
    f.show(f.cursor(name));
    expect(f.methods.last, activate);
  });
}

void _nameTests() {
  final name = _data.name;
  Future<String> buffer() => manager.registerCursor(_data);
  for (final bufferFirst in [true, false]) {
    cursorTest(
        'both APIs reserve a name until deletion, bufferFirst=$bufferFirst',
        (f) async {
      Future<String> image() => f.register(name: name);
      final first = bufferFirst ? buffer : image;
      final other = bufferFirst ? image : buffer;
      final pending = first();
      await expectLater(other(), throwsStateError);
      await pending;
      expect(manager.isCurrentRegistration(name, null), bufferFirst);
      await expectLater(other(), throwsStateError);
      expect(f.methods, [create]);
      await manager.deleteCursor(name);
      expect(manager.isCurrentRegistration(name, null), isFalse);
      await other();
      expect(f.methods, [create, delete, create]);
    });
  }
  cursorTest('failed buffer creation releases its name', (f) async {
    f.pauseCreation(name).complete('');
    await expectLater(buffer(), throwsA(isA<PlatformException>()));
    expect(manager.isCurrentRegistration(name, null), isFalse);
    await f.register(name: name);
    expect(f.methods, [create, create]);
  });
}

void _legacyTests() {
  final name = _data.name;
  cursorTest(
      'same-name legacy replacement reactivates under a stationary pointer',
      (f) async {
    await manager.registerCursor(_data);
    f.show(f.cursor(name));
    await manager.deleteCursor(name);
    await manager.registerCursor(_data);
    f.show(f.cursor(name));
    expect(f.methods, [create, activate, delete, create, activate]);
  });

  cursorTest(
      'legacy deletion precedes immediate same-name registration and activation',
      (f) async {
    await manager.registerCursor(_data);
    await Future.wait([
      manager.deleteCursor(name),
      manager.registerCursor(_data),
      manager.setSystemCursor(name)
    ]);
    expect(f.methods, [create, delete, create, activate]);
  });

  cursorTest('legacy buffer calls keep the native OS channel and units',
      (f) async {
    debugDefaultTargetPlatformOverride =
        Platform.isWindows ? TargetPlatform.macOS : TargetPlatform.windows;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    expect(await manager.registerCursor(_data), name);
    await manager.setSystemCursor(name);
    await manager.deleteCursor(name);
    final suffix = Platform.isWindows ? '/windows' : '';
    expect(f.calls.map((call) => call.method),
        ['$create$suffix', '$activate$suffix', '$delete$suffix']);
    expect(f.calls.first.arguments, _data.toJson());
  });
}

void _pendingBufferTests() {
  final name = _data.name;
  for (final replace in [false, true]) {
    test('delete a pending buffer cursor, replace=$replace', () async {
      final f = await setupCursors(recordSystem: true);
      final reply = f.pauseCreation(name);
      final first = manager.registerCursor(_data);
      await f.started.future;
      f.show(f.cursor(name));
      final deletion = manager.deleteCursor(name);
      final next = replace ? f.pauseCreation(name) : null;
      final second = replace ? manager.registerCursor(_data) : null;
      reply.complete(name);
      await Future.wait([first, deletion]);
      if (next != null) {
        // Leave the region while the replacement is still being created.
        await Future<void>.delayed(Duration.zero);
        f.show(SystemMouseCursors.basic);
        next.complete(name);
        await second;
      }
      await Future<void>.delayed(Duration.zero);
      expect(f.methods, [
        create,
        delete,
        if (replace) ...[create, 'activateSystemCursor']
      ]);
    });
  }

  cursorTest('registration snapshots the buffer before it can be reused',
      (f) async {
    final data = _bufferCursor();
    final first = manager.registerCursor(data);
    data.buffer[0] = 1;
    await first;
    expect(f.calls.single.arguments['buffer'][0], 0);
  });
}

void _pendingActivationTests() {
  cursorTest('deletion cancels a pending direct activation', (f) async {
    final reply = f.pauseCreation();
    final creation = f.register();
    await f.started.future;
    final activation = manager.setSystemCursor(cursorName);
    final deletion = manager.deleteCursor(cursorName);
    reply.complete(cursorName);
    await Future.wait([creation, activation, deletion]);
    expect(f.methods, [create, delete]);
  });

  for (final session in [false, true]) {
    cursorTest('a later direct set wins, pending session=$session', (f) async {
      await f.register(name: 'ready');
      final reply = f.pauseCreation();
      final creation = f.register();
      Future<void>? activation;
      if (session) {
        f.show(f.cursor());
      } else {
        activation = manager.setSystemCursor(cursorName);
      }
      await manager.setSystemCursor('ready');
      reply.complete(cursorName);
      await creation;
      await activation;
      await Future<void>.delayed(Duration.zero);
      final sets = f.calls.where((call) => call.method.startsWith(activate));
      expect(sets.map((call) => call.arguments['name']), ['ready']);
    });
  }
}

Future<void> _checkExit(WidgetTester tester, _Target target) async {
  final f = await setupCursors(recordSystem: true);
  final pointer = TestPointer(device, ui.PointerDeviceKind.mouse, device);
  final pause = f.pauseCreation();
  final registration = f.register();
  try {
    await tester.pumpWidget(_regions(f.cursor()));
    await tester.sendEventToBinding(pointer.addPointer(location: _remote));
    await tester.pump();
    await f.started.future;
    await _exit(tester, pointer, target);
    pause.complete(cursorName);
    await registration;
    await tester.pump();
    final active = target == _Target.remote || target == _Target.otherDevice;
    expect(f.methods.where((method) => method == activate),
        hasLength(active ? 1 : 0));
    if (target != _Target.text && target != _Target.remote) return;

    final position = target == _Target.text ? _text : _remote;
    final before = List.of(f.calls);
    for (final dx in [1.0, 2.0, 3.0]) {
      await tester.sendEventToBinding(pointer.hover(position + Offset(dx, 0)));
      await tester.pump();
    }
    expect(f.calls, before);
    if (target == _Target.text) {
      expect(f.calls.last.arguments['kind'], 'text');
    } else {
      expect(f.methods.last, activate);
    }
  } finally {
    if (!pause.isCompleted) pause.complete(cursorName);
    await tester.pumpWidget(const SizedBox());
    await manager.deleteCursor(cursorName);
  }
}

Widget _regions(MouseCursor remote) {
  Widget region(MouseCursor cursor) => Expanded(
      child: MouseRegion(cursor: cursor, child: const SizedBox.expand()));
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Row(children: [
      region(remote),
      region(SystemMouseCursors.text),
    ]),
  );
}

Future<void> _exit(
    WidgetTester tester, TestPointer pointer, _Target target) async {
  if (target == _Target.otherDevice) {
    final other =
        TestPointer(_otherDevice, ui.PointerDeviceKind.mouse, _otherDevice);
    await tester.sendEventToBinding(other.addPointer(location: _text));
    await tester.sendEventToBinding(other.removePointer());
  } else {
    await tester.sendEventToBinding(pointer.removePointer());
    expect(tester.binding.mouseTracker.debugDeviceActiveCursor(device), isNull);
    if (target != _Target.outside) {
      await tester.sendEventToBinding(pointer.addPointer(
          location: target == _Target.text ? _text : _remote));
    }
  }
  await tester.pump();
}
