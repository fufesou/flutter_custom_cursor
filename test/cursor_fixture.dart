import 'dart:async';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_custom_cursor/cursor_manager.dart';
import 'package:flutter_custom_cursor/flutter_custom_cursor.dart';
import 'package:flutter_test/flutter_test.dart';

const cursorName = 'cursor';
const device = 1;
const create = 'createCustomCursor';
const activate = 'setCustomCursor';
const delete = 'deleteCustomCursor';
final manager = CursorManager.instance;

class CursorFixture {
  final ui.Image image;
  final calls = <MethodCall>[];
  final names = <String>{};
  final mouse = MouseCursorManager(SystemMouseCursors.basic);
  final started = Completer<void>();
  Completer<String>? _response;

  CursorFixture(this.image);

  Iterable<String> get methods =>
      calls.map((call) => call.method.split('/').first);
  Object? get token => manager.registrationTokenFor(cursorName);

  Future<String> register(
          {String name = cursorName, ui.Offset hotSpot = ui.Offset.zero}) =>
      manager.registerCursorImage(name: name, image: image, hotSpot: hotSpot);

  FlutterCustomMemoryImageCursor cursor([String name = cursorName]) =>
      FlutterCustomMemoryImageCursor(
          key: name, registrationToken: manager.registrationTokenFor(name));

  void show(MouseCursor cursor) =>
      mouse.handleDeviceCursorUpdate(device, null, [cursor]);

  Completer<String> pauseCreation([String name = cursorName]) {
    final response = Completer<String>();
    _response = response;
    addTearDown(() async {
      if (response.isCompleted) return;
      response.complete(name);
      await manager.deleteCursor(name);
    });
    return response;
  }

  Future<Object?> handle(MethodCall call) async {
    calls.add(call);
    final name = call.arguments['name'] as String;
    switch (call.method.split('/').first) {
      case create:
        if (!started.isCompleted) started.complete();
        final pending = _response;
        _response = null;
        final result = pending == null ? name : await pending.future;
        if (result == name) names.add(name);
        return result;
      case delete:
        return names.remove(name);
      case activate:
        expect(names, contains(name));
        return true;
    }
    throw UnsupportedError(call.method);
  }
}

void cursorTest(String name, Future<void> Function(CursorFixture) run) =>
    test(name, () async => run(await setupCursors()));

Future<CursorFixture> setupCursors({bool recordSystem = false}) async {
  final binding = TestWidgetsFlutterBinding.instance;
  // testWidgets installs its own handler for tester.takeException().
  if (!binding.inTest) {
    final previous = FlutterError.onError;
    final reports = <FlutterErrorDetails>[];
    FlutterError.onError = reports.add;
    addTearDown(() {
      FlutterError.onError = previous;
      expect(reports, isEmpty);
    });
  }
  final routes = binding.pointerRouter.debugGlobalRouteCount;
  final messenger = binding.defaultBinaryMessenger;
  final fixture = CursorFixture(await createTestImage(width: 4, height: 4));
  final channels = [
    if (!Platform.isWindows) const MethodChannel('flutter_custom_cursor'),
    if (Platform.isWindows || recordSystem) SystemChannels.mouseCursor,
  ];
  for (final channel in channels) {
    messenger.setMockMethodCallHandler(channel, (call) async {
      if (recordSystem && call.method == 'activateSystemCursor') {
        fixture.calls.add(call);
        return null;
      }
      if (call.method == 'activateSystemCursor') {
        expect(call.arguments, {'device': 1, 'kind': 'basic'});
        return null;
      }
      return fixture.handle(call);
    });
  }
  addTearDown(() async {
    for (final name in fixture.names.toList()) {
      await manager.deleteCursor(name);
    }
    for (final channel in channels) {
      messenger.setMockMethodCallHandler(channel, null);
    }
    fixture.image.dispose();
    expect(binding.pointerRouter.debugGlobalRouteCount, routes);
  });
  return fixture;
}
