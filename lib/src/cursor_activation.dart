import 'dart:async';

import 'package:flutter/gestures.dart';

/// Orders competing activations while a cursor is waiting for registration.
class CursorActivationOrder {
  int _lastRequest = 0;
  final _waiting = <int>{};
  // Direct calls replace each other at the null key.
  final _requests = <int?, ({int id, Object? registration})>{};
  final _routedPointers = <int>{};
  Completer<void>? _priorityChanged;

  void _handlePointerEvent(PointerEvent event) {
    final device = event.device;
    // Flutter drops removed pointers without disposing their cursor sessions.
    if (event is PointerRemovedEvent) {
      releasePointer(device, removed: true);
      return;
    }
    // Entering a system cursor region directly creates no plugin session.
    if (event is PointerAddedEvent &&
        (event.kind == PointerDeviceKind.mouse ||
            event.kind == PointerDeviceKind.stylus) &&
        !_requests.containsKey(device)) {
      _recordSystemCursor(device);
    }
    trackPointer(device);
  }

  void trackPointer(int device) {
    if (_requests.containsKey(device)) _routedPointers.add(device);
  }

  void _recordSystemCursor(int device) {
    _requests[device] = (id: ++_lastRequest, registration: null);
  }

  void invalidate(Object registration) {
    if (_waiting.isEmpty) return;
    // Only drop a device's request if it still refers to this registration.
    _requests.removeWhere((device, request) =>
        device != null && identical(request.registration, registration));
    _wakeWaiters();
  }

  void releasePointer(int device, {required bool removed}) {
    if (_waiting.isEmpty) return;
    if (removed) _routedPointers.remove(device);
    // Flutter can replace a session on rebuild without routing a pointer event.
    // A pending direct call must still respect the new system cursor.
    final directPending = _waiting.contains(_requests[null]?.id);
    if (!removed &&
        (directPending ||
            _routedPointers.contains(device) ||
            !_requests.containsKey(device))) {
      _recordSystemCursor(device);
    } else {
      _requests.remove(device);
    }
    _wakeWaiters();
  }

  void _wakeWaiters() {
    _priorityChanged?.complete();
    _priorityChanged = null;
  }

  bool _blocked(int? device, int request) {
    if (_requests[device]?.id != request) return false;
    final direct = _requests[null];
    if (direct != null && direct.id > request) return false;
    return _requests.values
        .any((other) => other.id > request && _waiting.contains(other.id));
  }

  bool _isCurrent(int? device, int request) {
    return _requests[device]?.id == request &&
        _requests.values.every((other) => other.id <= request);
  }

  void _finish(int? device, int request, {required bool activated}) {
    if (!activated && device != null && _requests[device]?.id == request) {
      _requests.remove(device);
    }
    _waiting.remove(request);
    _wakeWaiters();
    if (_waiting.isEmpty) {
      GestureBinding.instance.pointerRouter
          .removeGlobalRoute(_handlePointerEvent);
      _requests.clear();
      _routedPointers.clear();
    }
  }

  Future<void> run({
    required int? device,
    required Object? registration,
    required Future<String>? pending,
    required bool Function() isRegistrationCurrent,
    required Future<void> Function() activate,
    bool Function()? canActivate,
  }) async {
    bool canSetCursor() =>
        isRegistrationCurrent() && (canActivate?.call() ?? true);

    final request = ++_lastRequest;
    // Declining a cached device request preserves the device's active cursor.
    // A declined direct call still supersedes the previous direct request.
    final checkBeforeRecording =
        pending == null && (device != null || _waiting.isEmpty);
    if (checkBeforeRecording) {
      if (!canSetCursor()) return;
      // Ready cursors must reach the channel before a subsequent delete.
      if (_waiting.isEmpty) return activate();
    }

    // A direct call can be the only pending request during a region change.
    if (_waiting.isEmpty) {
      GestureBinding.instance.pointerRouter.addGlobalRoute(_handlePointerEvent);
    }
    _requests[device] = (id: request, registration: registration);
    _waiting.add(request);
    _wakeWaiters();
    var activated = false;
    try {
      if (pending != null) {
        await pending;
        while (_blocked(device, request)) {
          // A deleted direct request still supersedes older requests.
          if (!isRegistrationCurrent()) return;
          await (_priorityChanged ??= Completer<void>()).future;
        }
        if (!_isCurrent(device, request)) return;
      }
      if (!checkBeforeRecording && !canSetCursor()) return;
      // Keep older pointers eligible until the platform confirms activation.
      await activate();
      activated = true;
    } finally {
      _finish(device, request, activated: activated);
    }
  }
}
