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
      FlutterCustomMemoryImageCursor cursor, int device)
      : super(cursor, device);

  @override
  FlutterCustomMemoryImageCursor get cursor =>
      super.cursor as FlutterCustomMemoryImageCursor;

  @override
  Future<void> activate() async {
    if (_disposed) return;
    final manager = CursorManager.instance;
    final name = cursor.key.toString();
    final token = manager.registrationTokenFor(name);
    if (cursor.registrationToken != null &&
        !identical(cursor.registrationToken, token)) {
      return;
    }
    // Keep ready cursors in channel order with a subsequent delete.
    final pending = manager.pendingRegistrationFor(name);
    if (pending == null) return manager.setSystemCursor(name);

    final router = GestureBinding.instance.pointerRouter;
    // Flutter drops removed-pointer sessions without calling dispose().
    void onPointerEvent(PointerEvent event) {
      if (event is PointerRemovedEvent && event.device == device) dispose();
    }

    router.addGlobalRoute(onPointerEvent);
    try {
      await pending;
    } catch (error, stackTrace) {
      // Flutter does not await activation, so report this error explicitly.
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'flutter_custom_cursor',
        context: ErrorDescription(
            'while registering cursor "${cursor.key}" for activation'),
      ));
      return;
    } finally {
      router.removeGlobalRoute(onPointerEvent);
    }
    if (!_disposed && identical(token, manager.registrationTokenFor(name))) {
      await manager.setSystemCursor(name);
    }
  }

  @override
  void dispose() => _disposed = true;
}
