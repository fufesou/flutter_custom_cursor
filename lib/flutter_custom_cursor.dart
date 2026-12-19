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
    final token = cursor.registrationToken;
    if (token != null && !manager.isCurrentRegistration(name, token)) return;

    // Flutter drops removed pointers without calling dispose(). A newer
    // pointer may have finished activating and stopped listening already.
    void onPointerEvent(PointerEvent event) {
      if (event is PointerRemovedEvent) {
        if (event.device == device) _disposed = true;
        manager.releasePointer(event.device, removed: true);
      } else {
        manager.trackPointer(event.device);
      }
    }

    final router = manager.pendingRegistrationFor(name) == null
        ? null
        : GestureBinding.instance.pointerRouter;
    router?.addGlobalRoute(onPointerEvent);
    var action = 'registering';
    try {
      await manager.setSystemCursor(name, device: device, canActivate: () {
        action = 'activating';
        return !_disposed;
      });
    } catch (error, stackTrace) {
      // Flutter does not await activation, so report this error explicitly.
      FlutterError.reportError(FlutterErrorDetails(
        exception: error,
        stack: stackTrace,
        library: 'flutter_custom_cursor',
        context: ErrorDescription('while $action cursor "$name"'),
      ));
    } finally {
      router?.removeGlobalRoute(onPointerEvent);
    }
  }

  @override
  void dispose() {
    _disposed = true;
    CursorManager.instance.releasePointer(device);
  }
}
