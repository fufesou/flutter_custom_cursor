import 'dart:ui' as ui;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

import 'cursor_fixture.dart';

const _penDevice = 2;
const _hoverDelta = Offset(1, 0);

enum _PenStart { target, shared, cached }

enum _Override { mouseRemoved, replaced, direct }

void main() {
  _transitionTests(penFirst: false);
  _transitionTests(penFirst: true);
  for (final removed in [false, true]) {
    testWidgets(
        'pen enters text directly, removed = $removed',
        (tester) => tester.runAsync(() => _checkTransition(tester,
            start: _PenStart.target,
            custom: false,
            removed: removed,
            penFirst: false)));
  }
  for (final text in [false, true]) {
    testWidgets('delete a ready pen cursor, switched to text = $text',
        (tester) => tester.runAsync(() => _deleteReadyPen(tester, text: text)));
  }
  for (final deleted in [false, true]) {
    for (final replaced in [false, true]) {
      testWidgets(
        'pen registration ${deleted ? "deleted" : "failed"}, '
        'new pen cursor = $replaced',
        (tester) => tester.runAsync(
            () => _invalidPen(tester, deleted: deleted, replaced: replaced)),
      );
    }
  }
  for (final start in _PenStart.values) {
    testWidgets('mouse ready before a pending pen leaves from ${start.name}',
        (tester) => tester.runAsync(() => _mouseFirst(tester, start)));
  }
  for (final action in _Override.values) {
    testWidgets(
        'a blocked mouse stays cancelled after ${action.name}',
        (tester) => tester.runAsync(
            () => _mouseFirst(tester, _PenStart.target, action: action)));
  }
}

void _transitionTests({required bool penFirst}) {
  for (final start in [_PenStart.shared, _PenStart.cached]) {
    for (final custom in [false, true]) {
      for (final removed in [false, true]) {
        testWidgets(
          '${penFirst ? "pen" : "mouse"} enters first, '
          'pen moves from ${start.name} '
          'to ${custom ? "pending" : "text"} and ${removed ? "leaves" : "stays"}',
          (tester) => tester.runAsync(() => _checkTransition(tester,
              start: start,
              custom: custom,
              removed: removed,
              penFirst: penFirst)),
        );
      }
    }
  }
}

Future<void> _send(WidgetTester tester, PointerEvent event) async {
  await tester.sendEventToBinding(event);
  await tester.pump();
}

Widget _regions(MouseCursor mouse, MouseCursor pen, MouseCursor target) {
  Widget region(MouseCursor cursor) => Expanded(
      child: MouseRegion(cursor: cursor, child: const SizedBox.expand()));
  return Directionality(
    textDirection: TextDirection.ltr,
    child: Row(children: [
      region(mouse),
      if (mouse != pen) region(pen),
      region(target),
    ]),
  );
}

Iterable<Object?> _activations(CursorFixture fixture) => fixture.calls
    .where((call) =>
        call.method.startsWith(activate) ||
        call.method == 'activateSystemCursor')
    .map((call) => call.arguments['name'] ?? call.arguments['kind']);

Future<
        ({
          TestPointer mouse,
          TestPointer pen,
          Offset origin,
          Offset destination
        })>
    _enterRegions(WidgetTester tester, CursorFixture f, _PenStart start,
        {required MouseCursor target, bool penFirst = false}) async {
  final mouse = TestPointer(device, ui.PointerDeviceKind.mouse, device);
  final pen = TestPointer(_penDevice, ui.PointerDeviceKind.stylus, _penDevice);
  final initial = start == _PenStart.cached ? f.cursor('pen') : f.cursor();
  await tester.pumpWidget(_regions(f.cursor(), initial, target));
  final regions = find.byType(MouseRegion);
  final origin = tester.getCenter(regions.first);
  final destination = tester.getCenter(regions.last);
  final entry = switch (start) {
    _PenStart.target => destination,
    _PenStart.shared => origin,
    _PenStart.cached => tester.getCenter(regions.at(1)),
  };
  if (penFirst) await _send(tester, pen.addPointer(location: entry));
  await _send(tester, mouse.addPointer(location: origin));
  if (!penFirst) await _send(tester, pen.addPointer(location: entry));
  final tracker = tester.binding.mouseTracker;
  expect(tracker.debugDeviceActiveCursor(device), f.cursor());
  if (entry != destination) {
    expect(tracker.debugDeviceActiveCursor(_penDevice), initial);
    await _send(tester, pen.hover(destination));
  }
  expect(tracker.debugDeviceActiveCursor(_penDevice), target);
  return (mouse: mouse, pen: pen, origin: origin, destination: destination);
}

Future<void> _deleteReadyPen(WidgetTester tester, {required bool text}) async {
  final f = await setupCursors(recordSystem: true);
  final reply = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  await f.register(name: 'pen');
  final pointers =
      await _enterRegions(tester, f, _PenStart.target, target: f.cursor('pen'));
  if (text) {
    await tester
        .pumpWidget(_regions(f.cursor(), f.cursor(), SystemMouseCursors.text));
  }
  await manager.deleteCursor('pen');
  reply.complete(cursorName);
  await mouseReady;
  await tester.pump();
  await _send(tester, pointers.pen.removePointer());
  await _send(tester, pointers.mouse.hover(pointers.origin + _hoverDelta));
  await _send(tester, pointers.mouse.removePointer());
  expect(_activations(f), ['pen', text ? 'text' : cursorName]);
}

Future<void> _invalidPen(WidgetTester tester,
    {required bool deleted, required bool replaced}) async {
  final f = await setupCursors(recordSystem: true);
  final mouseReply = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  if (replaced) await f.register(name: 'replacement');
  final penReply = f.pauseCreation('pen');
  final penReady = f.register(name: 'pen');
  final pointers =
      await _enterRegions(tester, f, _PenStart.target, target: f.cursor('pen'));
  mouseReply.complete(cursorName);
  await mouseReady;
  await tester.pump();
  final blocked = _activations(f).toList();
  if (replaced) {
    await tester
        .pumpWidget(_regions(f.cursor(), f.cursor(), f.cursor('replacement')));
  }
  if (deleted) {
    final deletion = manager.deleteCursor('pen');
    await tester.pump();
    final beforeReply = _activations(f).toList();
    penReply.complete('pen');
    await Future.wait([deletion, penReady]);
    expect(beforeReply, [replaced ? 'replacement' : cursorName]);
  } else {
    final failed = expectLater(penReady, throwsA(isA<PlatformException>()));
    penReply.complete('');
    await failed;
    await tester.pump();
    expect(tester.takeException(), isA<PlatformException>());
  }
  await tester.pump();
  await _send(tester, pointers.pen.removePointer());
  await _send(tester, pointers.mouse.hover(pointers.origin + _hoverDelta));
  await _send(tester, pointers.mouse.removePointer());
  expect(blocked, isEmpty);
  expect(_activations(f), [replaced ? 'replacement' : cursorName]);
}

Future<void> _mouseFirst(WidgetTester tester, _PenStart start,
    {_Override? action}) async {
  final f = await setupCursors(recordSystem: true);
  final mouseReply = f.pauseCreation();
  final mouseReady = f.register();
  await f.started.future;
  final cached = start == _PenStart.cached;
  if (cached) await f.register(name: 'pen');
  if (action == _Override.direct) await f.register(name: 'direct');
  final penReply = f.pauseCreation('next');
  final penReady = f.register(name: 'next');
  final pointers =
      await _enterRegions(tester, f, start, target: f.cursor('next'));

  mouseReply.complete(cursorName);
  await mouseReady;
  await tester.pump();
  final beforeRemoval = _activations(f).toList();
  if (action != null) {
    await _cancelMouse(tester, f, pointers.mouse, action: action);
  }
  await _send(tester, pointers.pen.removePointer());
  final afterRemoval = _activations(f).toList();
  penReply.complete('next');
  await penReady;
  await tester.pump();
  if (action != _Override.mouseRemoved) {
    await _send(tester, pointers.mouse.hover(pointers.origin + _hoverDelta));
    await _send(tester, pointers.mouse.removePointer());
  }

  // The mouse must recover without waiting for the cancelled pen registration.
  expect(beforeRemoval, [if (cached) 'pen']);
  expect(afterRemoval, [
    ...beforeRemoval,
    if (action == null) cursorName,
    if (action == _Override.direct) 'direct',
  ]);
  expect(_activations(f), afterRemoval);
}

Future<void> _cancelMouse(
    WidgetTester tester, CursorFixture f, TestPointer mouse,
    {required _Override action}) async {
  switch (action) {
    case _Override.mouseRemoved:
      await _send(tester, mouse.removePointer());
    case _Override.replaced:
      await manager.deleteCursor(cursorName);
      await f.register();
    case _Override.direct:
      await manager.setSystemCursor('direct');
  }
}

Future<void> _checkTransition(WidgetTester tester,
    {required _PenStart start,
    required bool custom,
    required bool removed,
    required bool penFirst}) async {
  final f = await setupCursors(recordSystem: true);
  final reply = f.pauseCreation();
  final pending = f.register();
  await f.started.future;
  if (start == _PenStart.cached) await f.register(name: 'pen');
  final nextReply = custom ? f.pauseCreation('next') : null;
  final nextRegistration = custom ? f.register(name: 'next') : null;
  final target = custom ? f.cursor('next') : SystemMouseCursors.text;

  final pointers =
      await _enterRegions(tester, f, start, target: target, penFirst: penFirst);
  final tracker = tester.binding.mouseTracker;
  if (removed) {
    await _send(tester, pointers.pen.removePointer());
    expect(tracker.debugDeviceActiveCursor(_penDevice), isNull);
  }
  reply.complete(cursorName);
  await pending;
  await tester.pump();
  if (!removed) {
    await _send(tester, pointers.pen.hover(pointers.destination + _hoverDelta));
    expect(tracker.debugDeviceActiveCursor(_penDevice), target);
  }
  nextReply?.complete('next');
  await nextRegistration;
  await tester.pump();
  if (!removed) await _send(tester, pointers.pen.removePointer());
  await _send(tester, pointers.mouse.removePointer());

  expect(_activations(f), [
    if (start == _PenStart.cached) 'pen',
    if (!custom) 'text',
    if (removed) cursorName,
    if (custom && !removed) 'next',
  ]);
}
