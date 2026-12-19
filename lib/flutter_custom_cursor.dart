import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter_custom_cursor/cursor_manager.dart';

class FlutterCustomMemoryImageCursor extends MouseCursor {
  final String? key;

  /// Use [CursorManager.registrationTokenFor] for image cursors.
  final Object? registrationToken;
  const FlutterCustomMemoryImageCursor({this.key, this.registrationToken})
      : assert((key != null && key != ""));

  // Buffer cursors keep identity equality, even when a name is reused.
  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      (registrationToken != null &&
          other.runtimeType == runtimeType &&
          other is FlutterCustomMemoryImageCursor &&
          other.key == key &&
          identical(other.registrationToken, registrationToken));

  @override
  int get hashCode => identityHashCode(registrationToken ?? this);

  @override
  MouseCursorSession createSession(int device) =>
      _FlutterCustomMemoryImageCursorSession(this, device);

  @override
  String get debugDescription =>
      objectRuntimeType(this, 'FlutterCustomMemoryImageCursor');
}

class _FlutterCustomMemoryImageCursorSession extends MouseCursorSession {
  bool _disposed = false;

  _FlutterCustomMemoryImageCursorSession(
      FlutterCustomMemoryImageCursor super.cursor, super.device);

  @override
  FlutterCustomMemoryImageCursor get cursor =>
      super.cursor as FlutterCustomMemoryImageCursor;

  @override
  Future<void> activate() async {
    if (_disposed) return;
    final manager = CursorManager.instance;
    final name = cursor.key.toString();
    final token =
        cursor.registrationToken ?? manager.registrationTokenFor(name);
    if (!manager.isCurrentRegistration(name, token)) return;
    final pending = manager.pendingRegistrationFor(name);
    var action = 'registering';
    try {
      // Ready cursors must reach the channel before a subsequent delete.
      if (pending != null) {
        await _waitForRegistration(pending);
        if (_disposed || !manager.isCurrentRegistration(name, token)) return;
      }
      action = 'activating';
      await manager.setSystemCursor(name);
    } catch (error, stackTrace) {
      // Flutter does not await activation, so report this error explicitly.
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'flutter_custom_cursor',
        context: ErrorDescription('while $action cursor "$name"'),
      ));
    }
  }

  Future<void> _waitForRegistration(Future<void> pending) {
    final router = GestureBinding.instance.pointerRouter;
    // Flutter drops removed-pointer sessions without calling dispose().
    void onPointerEvent(PointerEvent event) {
      if (event is PointerRemovedEvent && event.device == device) dispose();
    }

    router.addGlobalRoute(onPointerEvent);
    return pending.whenComplete(() => router.removeGlobalRoute(onPointerEvent));
  }

  @override
  void dispose() => _disposed = true;
}
