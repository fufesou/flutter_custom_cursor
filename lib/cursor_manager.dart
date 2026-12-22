import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/services.dart';

import 'src/cursor_activation.dart';
import 'src/cursor_image.dart';

class CursorData {
  late String name;
  late Uint8List buffer;
  late double hotX;
  late double hotY;
  late int width;
  late int height;

  Map<String, dynamic> toJson() {
    return <String, dynamic>{
      'name': name,
      'buffer': buffer,
      'hotX': hotX,
      'hotY': hotY,
      'width': width,
      'height': height
    };
  }
}

// A failed activation changes Flutter's equality token, but cached cursors
// still belong to the same registration until it is deleted.
class _ActivationToken {
  final _Registration registration;
  _ActivationToken(this.registration);
}

class _Registration {
  _Registration({required bool image}) {
    if (image) token = _ActivationToken(this);
  }

  _ActivationToken? token;
  Future<String>? pending;
}

/// The cursor manager
class CursorManager {
  static const channel = SystemChannels.mouseCursor;
  static const createCursorKey = "createCustomCursor";
  static const setCursorMethod = "setCustomCursor";
  static const deleteCursorMethod = "deleteCustomCursor";

  CursorManager._();
  static CursorManager instance = CursorManager._();
  final _registrations = <String, _Registration>{};
  final _pendingDeletions = <String, Future<void>>{};
  final _activations = CursorActivationOrder();

  Object? registrationTokenFor(String name) => _registrations[name]?.token;

  /// A `null` [token] matches only an existing buffer registration for [name].
  bool isCurrentRegistration(String name, Object? token) {
    final registration = _registrations[name];
    if (registration == null) return false;
    if (token == null) return registration.token == null;
    return token is _ActivationToken &&
        identical(token.registration, registration);
  }

  Future<String>? pendingRegistrationFor(String name) =>
      _registrations[name]?.pending;

  /// Registers [image] at [scale] logical pixels per source pixel.
  /// [hotSpot] is in source pixels. Registration fails with an [ArgumentError]
  /// unless `0 <= dx < image.width` and `0 <= dy < image.height`.
  ///
  /// Both registration APIs reserve [name]. While an image is pending, repeated
  /// [registerCursorImage] calls share the first call's [Future] and arguments.
  /// After success, registering [name] again fails with a [StateError] until
  /// you call [deleteCursor]. Use a new [name] when the image, hotspot,
  /// scale or DPR changes.
  Future<String> registerCursorImage({
    required String name,
    required ui.Image image,
    required ui.Offset hotSpot,
    double scale = 1,
    double devicePixelRatio = 1,
  }) {
    Future<Map<String, dynamic>> encode() => encodeCursorImage(
          name: name,
          image: image,
          hotSpot: hotSpot,
          scale: scale,
          devicePixelRatio: devicePixelRatio,
        );
    return _register(name, encode, image: true);
  }

  Future<String> _register(
      String name, Future<Map<String, dynamic>> Function() encode,
      {required bool image}) {
    if (name.isEmpty) {
      return Future.error(
          ArgumentError.value(name, 'name', 'Must not be empty.'));
    }
    final existing = _registrations[name];
    if (existing != null) {
      final pending = existing.pending;
      if (image && existing.token != null && pending != null) {
        return pending;
      }
      return Future.error(StateError('Cursor "$name" is already registered.'));
    }

    final registration = _Registration(image: image);
    _registrations[name] = registration;
    return registration.pending = _create(name, registration, encode());
  }

  Future<String> _create(String name, _Registration registration,
      Future<Map<String, dynamic>> encoded) async {
    // Capture the previous deletion before a new one can be queued.
    final deletion = _pendingDeletions[name];
    try {
      final arguments = await encoded;
      if (deletion != null) await deletion;
      final result = await _getMethodChannel()
          .invokeMethod<String>(_getMethod(createCursorKey), arguments);
      if (result != name) {
        throw PlatformException(
            code: 'cursor_creation_failed',
            message: 'The native backend did not register cursor $name.');
      }
      registration.pending = null;
      return name;
    } catch (_) {
      if (identical(_registrations[name], registration)) {
        _removeRegistration(name);
      }
      rethrow;
    }
  }

  Future<void> ensureCursorRegistered(String name) async {
    await pendingRegistrationFor(name);
  }

  /// [Note]
  /// The documentation from `engine/shell/platform/cursor_handler.cc`.
  ///
  /// // This method allows creating a custom cursor with rawBGRA buffer, returns a
  /// string to identify the cursor.
  ///
  /// static constexpr char kCreateCustomCursorMethod[] =
  ///     "createCustomCursor/windows";
  ///
  /// // A string, the custom cursor's name.
  ///
  /// static constexpr char kCustomCursorNameKey[] = "name";
  ///
  /// // A list of bytes, the custom cursor's rawBGRA buffer.
  ///
  /// static constexpr char kCustomCursorBufferKey[] = "buffer";
  ///
  /// // A double, the x coordinate of the custom cursor's hotspot, starting from
  /// left.
  ///
  /// static constexpr char kCustomCursorHotXKey[] = "hotX";
  ///
  /// // A double, the y coordinate of the custom cursor's hotspot, starting from top.
  ///
  /// static constexpr char kCustomCursorHotYKey[] = "hotY";
  ///
  /// // An int value for the width of the custom cursor.
  ///
  /// static constexpr char kCustomCursorWidthKey[] = "width";
  ///
  /// // An int value for the height of the custom cursor.
  ///
  /// static constexpr char kCustomCursorHeightKey[] = "height";
  ///
  /// // This method allows setting a custom cursor with a unique int64_t key of the
  /// custom cursor.
  ///
  /// static constexpr char kSetCustomCursorMethod[] = "setCustomCursor/windows";
  ///
  /// This method allows deleting a custom cursor with a string key.
  ///
  /// static constexpr char kDeleteCustomCursorMethod[] =
  ///     "deleteCustomCursor/windows";
  Future<String> registerCursor(CursorData data) =>
      _register(data.name, () async {
        // The caller may reuse the buffer before the channel encodes it.
        return data.toJson()..['buffer'] = Uint8List.fromList(data.buffer);
      }, image: false);

  _Registration? _removeRegistration(String name) {
    final registration = _registrations.remove(name);
    if (registration != null) _activations.invalidate(registration);
    return registration;
  }

  Future<void> deleteCursor(String name) {
    final registration = _removeRegistration(name);
    if (registration == null) {
      return _pendingDeletions[name] ?? _deleteNativeCursor(name);
    }

    final deletion = _deleteNativeCursor(name, registration.pending);
    _pendingDeletions[name] = deletion;
    return deletion.whenComplete(() {
      if (identical(_pendingDeletions[name], deletion)) {
        _pendingDeletions.remove(name);
      }
    });
  }

  Future<void> _deleteNativeCursor(String name,
      [Future<String>? pending]) async {
    // Ready cursors must reach the platform channel before a same-name create.
    if (pending != null) {
      final previous = _pendingDeletions[name];
      await Future.wait([
        // The registration caller receives creation errors. Still run cleanup.
        pending.then<void>((_) {}, onError: (Object _) {}),
        if (previous != null) previous,
      ]);
    }
    await _getMethodChannel()
        .invokeMethod(_getMethod(deleteCursorMethod), {"name": name});
  }

  void releasePointer(int device, {bool removed = false}) =>
      _activations.releasePointer(device, removed: removed);

  /// A later direct call or a newer pointer still present takes precedence.
  Future<void> setSystemCursor(String name,
      {int? device, bool Function()? canActivate}) {
    final registration = _registrations[name];
    return _activations.run(
      device: device,
      registration: registration,
      pending: registration?.pending,
      isRegistrationCurrent: () =>
          identical(registration, _registrations[name]),
      canActivate: canActivate,
      activate: () => _setNativeCursor(name, registration),
    );
  }

  Future<void> _setNativeCursor(
      String name, _Registration? registration) async {
    try {
      await _getMethodChannel()
          .invokeMethod(_getMethod(setCursorMethod), {"name": name});
    } catch (_) {
      // Let Flutter retry on rebuild without recreating the native cursor.
      if (registration != null && registration.token != null) {
        registration.token = _ActivationToken(registration);
      }
      rethrow;
    }
  }

  MethodChannel _getMethodChannel() {
    if (Platform.isWindows) {
      return SystemChannels.mouseCursor;
    } else {
      return const MethodChannel('flutter_custom_cursor');
    }
  }

  String _getMethod(String method) {
    if (Platform.isWindows) {
      return "$method/windows";
    } else {
      return method;
    }
  }
}
