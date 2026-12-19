import 'dart:async';

/// Orders competing activations while a cursor is waiting for registration.
class CursorActivationOrder {
  int _lastRequest = 0;
  final _waiting = <int>{};
  // The null key represents a direct setSystemCursor call.
  final _requests = <int?, ({int id, Object? registration})>{};
  final _routedPointers = <int>{};
  Completer<void>? _priorityChanged;

  void trackPointer(int device) {
    if (_requests.containsKey(device)) _routedPointers.add(device);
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
    // Flutter disposes the previous session before activating a system cursor.
    // A cached session that predates the wait has no entry in _requests.
    if (!removed &&
        (_routedPointers.contains(device) || !_requests.containsKey(device))) {
      _requests[device] = (id: ++_lastRequest, registration: null);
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
    if (device == null || _requests[device]?.id != request) return false;
    final direct = _requests[null];
    if (direct != null && direct.id > request) return false;
    return _requests.values
        .any((other) => other.id > request && _waiting.contains(other.id));
  }

  bool _isCurrent(int? device, int request) {
    if (device == null) return request == _lastRequest;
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
      _requests.clear();
      _routedPointers.clear();
    }
  }

  Future<void> run({
    required int? device,
    required Object? registration,
    required Future<String>? pending,
    required bool Function() canActivate,
    required Future<void> Function() activate,
  }) async {
    final request = ++_lastRequest;
    if (pending == null) {
      if (!canActivate()) return;
      // Ready cursors must reach the channel before a subsequent delete.
      if (_waiting.isEmpty) return activate();
    }

    _requests[device] = (id: request, registration: registration);
    _waiting.add(request);
    _wakeWaiters();
    var activated = false;
    try {
      if (pending != null) {
        await pending;
        while (_blocked(device, request)) {
          await (_priorityChanged ??= Completer<void>()).future;
        }
        if (!_isCurrent(device, request) || !canActivate()) return;
      }
      // Keep older pointers eligible until the platform confirms activation.
      await activate();
      activated = true;
    } finally {
      _finish(device, request, activated: activated);
    }
  }
}
