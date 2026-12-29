import 'dart:async';
import 'dart:ffi';
import 'dart:io';
import 'dart:ui' show KeyData, KeyEventType, PlatformDispatcher;

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Windows gamepad support via XInput polling with a DirectInput8 fallback.
///
/// Flutter's Windows embedder has no gamepad support: on Android a
/// controller shows up as synthetic `LogicalKeyboardKey.gameButton*` /
/// arrow key events, on Windows nothing arrives. This poller reads
/// `XInputGetState` for up to 4 players and re-synthesizes the exact key
/// events the Android engine would have produced, so every existing gamepad
/// path â€” [GamepadController] detection, the app-level A/B/select
/// shortcuts, D-pad navigation, the player overlay â€” works unchanged on
/// Windows.
///
/// D-pad buttons, face buttons (A/B/X/Y), shoulders, triggers and the left
/// thumb stick (as D-pad, like Android TV) are mapped. XInput covers Xbox
/// and most wired USB controllers. When XInput reports no controller at all
/// (e.g. a PS4/PS5 pad over Bluetooth with no driver such as DS4Windows
/// running), the poller falls back to DirectInput8 which sees the raw HID
/// pad â€” so the gamepad works without any third-party driver.
class WindowsGamepadInput {
  WindowsGamepadInput._();

  static final WindowsGamepadInput instance = WindowsGamepadInput._();

  static const _pollInterval = Duration(milliseconds: 30);
  static const _players = 4;

  /// XINPUT_GAMEPAD_LEFT_THUMB_DEADZONE: stick deflection below this is
  /// ignored.
  static const _stickDeadzone = 7849;

  /// Trigger deflection above this counts as a button press (0-255 range).
  static const _triggerThreshold = 64;

  /// ERROR_DEVICE_NOT_CONNECTED.
  static const _errorDeviceNotConnected = 1167;

  Timer? _timer;
  int Function(int, Pointer<_XInputGamepadState>)? _xinputGetState;
  bool _started = false;

  // Per-player last pressed mask (XInput buttons + synthesized trigger /
  // stick bits), used for edge detection.
  final Map<int, int> _masks = {};

  // DirectInput fallback session (created lazily while no XInput gamepad).
  _DirectInputSession? _di;
  DateTime? _diRetryAt;

  /// Whether polling is active.
  bool get running => _started;

  /// Starts polling. No-op on non-Windows platforms or if already running.
  void start() {
    if (_started) return;
    if (!Platform.isWindows) return;
    try {
      final xinput = DynamicLibrary.open('xinput1_4.dll');
      _xinputGetState = xinput
          .lookupFunction<
            Int32 Function(Int32, Pointer<_XInputGamepadState>),
            int Function(int, Pointer<_XInputGamepadState>)
          >('XInputGetState');
    } catch (e) {
      debugPrint('Kaori: XInput init failed: $e');
    }
    _started = true;
    _timer = Timer.periodic(_pollInterval, (_) => _poll());
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _started = false;
    _diReleaseAll();
    _disposeDirectInput();
  }

  // ---------------------------------------------------------------------------
  // Composite pressed mask â†’ key events
  // ---------------------------------------------------------------------------

  /// Composite mask bits above the 16 XInput button bits: triggers and the
  /// four left-stick directions.
  static const int _kTriggerL = 1 << 16;
  static const int _kTriggerR = 1 << 17;
  static const int _kStickRight = 1 << 18;
  static const int _kStickLeft = 1 << 19;
  static const int _kStickDown = 1 << 20;
  static const int _kStickUp = 1 << 21;

  static const Map<
    int,
    ({LogicalKeyboardKey logical, PhysicalKeyboardKey physical})
  >
  _maskToKey = {
    // D-pad â†’ arrows (Android sends KEYCODE_DPAD_* the same way).
    0x0001: (
      logical: LogicalKeyboardKey.arrowUp,
      physical: PhysicalKeyboardKey.gameButton1,
    ),
    0x0002: (
      logical: LogicalKeyboardKey.arrowDown,
      physical: PhysicalKeyboardKey.gameButton2,
    ),
    0x0004: (
      logical: LogicalKeyboardKey.arrowLeft,
      physical: PhysicalKeyboardKey.gameButton3,
    ),
    0x0008: (
      logical: LogicalKeyboardKey.arrowRight,
      physical: PhysicalKeyboardKey.gameButton4,
    ),
    // START/BACK â†’ start/select (Android: BUTTON_START/BUTTON_SELECT).
    0x0010: (
      logical: LogicalKeyboardKey.gameButtonStart,
      physical: PhysicalKeyboardKey.gameButton10,
    ),
    0x0020: (
      logical: LogicalKeyboardKey.gameButtonSelect,
      physical: PhysicalKeyboardKey.gameButton9,
    ),
    // Thumb clicks.
    0x0040: (
      logical: LogicalKeyboardKey.gameButtonThumbLeft,
      physical: PhysicalKeyboardKey.gameButton11,
    ),
    0x0080: (
      logical: LogicalKeyboardKey.gameButtonThumbRight,
      physical: PhysicalKeyboardKey.gameButton12,
    ),
    // Shoulders.
    0x0100: (
      logical: LogicalKeyboardKey.gameButtonLeft1,
      physical: PhysicalKeyboardKey.gameButton5,
    ),
    0x0200: (
      logical: LogicalKeyboardKey.gameButtonRight1,
      physical: PhysicalKeyboardKey.gameButton6,
    ),
    // Face buttons (PS âœ•/â—‹/â–¡/â–³, Xbox A/B/X/Y).
    0x1000: (
      logical: LogicalKeyboardKey.gameButtonA,
      physical: PhysicalKeyboardKey.gameButtonA,
    ),
    0x2000: (
      logical: LogicalKeyboardKey.gameButtonB,
      physical: PhysicalKeyboardKey.gameButtonB,
    ),
    0x4000: (
      logical: LogicalKeyboardKey.gameButtonX,
      physical: PhysicalKeyboardKey.gameButtonX,
    ),
    0x8000: (
      logical: LogicalKeyboardKey.gameButtonY,
      physical: PhysicalKeyboardKey.gameButtonY,
    ),
    // Analog triggers as buttons.
    _kTriggerL: (
      logical: LogicalKeyboardKey.gameButtonLeft2,
      physical: PhysicalKeyboardKey.gameButton7,
    ),
    _kTriggerR: (
      logical: LogicalKeyboardKey.gameButtonRight2,
      physical: PhysicalKeyboardKey.gameButton8,
    ),
    // Left stick as D-pad (Android TV navigation behavior).
    _kStickRight: (
      logical: LogicalKeyboardKey.arrowRight,
      physical: PhysicalKeyboardKey.gameButton4,
    ),
    _kStickLeft: (
      logical: LogicalKeyboardKey.arrowLeft,
      physical: PhysicalKeyboardKey.gameButton3,
    ),
    _kStickDown: (
      logical: LogicalKeyboardKey.arrowDown,
      physical: PhysicalKeyboardKey.gameButton2,
    ),
    _kStickUp: (
      logical: LogicalKeyboardKey.arrowUp,
      physical: PhysicalKeyboardKey.gameButton1,
    ),
  };

  /// Full pressed state of one gamepad as a bitmask.
  int _pressedMask(_XInputGamepad g) {
    var mask = g.wButtons;
    if (g.bLeftTrigger >= _triggerThreshold) mask |= _kTriggerL;
    if (g.bRightTrigger >= _triggerThreshold) mask |= _kTriggerR;
    final dz = _stickDeadzone;
    if (g.sThumbLX > dz) mask |= _kStickRight;
    if (g.sThumbLX < -dz) mask |= _kStickLeft;
    if (g.sThumbLY > dz) mask |= _kStickDown;
    if (g.sThumbLY < -dz) mask |= _kStickUp;
    return mask;
  }

  void _poll() {
    final getState = _xinputGetState;
    if (getState == null) {
      // XInput itself is unavailable: rely on DirectInput only.
      _pollDirectInput();
      return;
    }
    var xinputAlive = false;
    for (var player = 0; player < _players; player++) {
      final state = calloc<_XInputGamepadState>();
      try {
        final rc = getState(player, state);
        if (rc == _errorDeviceNotConnected) {
          _releaseAll(player);
          continue;
        }
        if (rc != 0) continue;
        xinputAlive = true;
        final g = state.ref.gamepad;
        final mask = _pressedMask(g);
        final prev = _masks[player] ?? 0;
        if (mask == prev) continue;
        _masks[player] = mask;
        final changed = mask ^ prev;
        for (final entry in _maskToKey.entries) {
          if (changed & entry.key != 0) {
            final down = mask & entry.key != 0;
            _sendKey(entry.value.logical, entry.value.physical, down);
          }
        }
      } finally {
        calloc.free(state);
      }
    }
    // XInput handles this machine (driver-based pad): stop DirectInput so the
    // same physical pad never produces double input.
    if (xinputAlive) {
      _diReleaseAll();
      _disposeDirectInput();
      _diRetryAt = null;
    } else {
      _pollDirectInput();
    }
  }

  /// The controller was unplugged (or never connected): release whatever
  /// it was holding so no key stays stuck down.
  void _releaseAll(int player) {
    final mask = _masks.remove(player) ?? 0;
    if (mask == 0) return;
    for (final entry in _maskToKey.entries) {
      if (mask & entry.key != 0) {
        _sendKey(entry.value.logical, entry.value.physical, false);
      }
    }
  }

  // ---------------------------------------------------------------------------
  // DirectInput8 fallback (raw HID pads XInput cannot see)
  // ---------------------------------------------------------------------------

  // GUID bytes (little-endian). CLSID_DirectInput8, IID_IDirectInput8W and
  // GUID_SysJoystick.
  static const _clsidDirectInput8 = <int>[
    0xE0, 0x09, 0xE6, 0x25, 0x59, 0xB2, 0xCF, 0x11, //
    0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0x00, 0x00,
  ];
  static const _iidDirectInput8W = <int>[
    0x31, 0x80, 0x79, 0xBF, 0x3A, 0x48, 0xA2, 0x4D, //
    0xAA, 0x5D, 0x8E, 0xFD, 0x64, 0xCC, 0x50, 0xF5,
  ];
  static const _guidSysJoystick = <int>[
    0x60, 0x2B, 0x1D, 0x6F, 0xA0, 0xD5, 0xCF, 0x11, //
    0xBF, 0xC7, 0x44, 0x45, 0x53, 0x54, 0x00, 0x00,
  ];

  /// DirectInput button index â†’ the same composite mask bits XInput uses, so
  /// [_maskToKey] emits the identical key events. Covers the standard HID
  /// gamepad layout (PS pads included: âœ•/â—‹/â–¡/â–³ = 0-3, L1/R1 = 4/5,
  /// L2/R2 = 6/7, Share/Options = 8/9, L3/R3 = 10/11).
  static const Map<int, int> _diButtonToMask = {
    0: 0x1000, // A
    1: 0x2000, // B
    2: 0x4000, // X
    3: 0x8000, // Y
    4: 0x0100, // LB
    5: 0x0200, // RB
    6: _kTriggerL,
    7: _kTriggerR,
    8: 0x0020, // select
    9: 0x0010, // start
    10: 0x0040, // L3
    11: 0x0080, // R3
  };

  /// Last DirectInput pressed mask (edge detection across polls).
  int _diMask = 0;

  void _pollDirectInput() {
    if (_diRetryAt != null && DateTime.now().isBefore(_diRetryAt!)) return;
    final session = _di ?? _buildDirectInputSession();
    if (session == null) {
      // DirectInput unavailable right now (rare): back off briefly.
      _diRetryAt = DateTime.now().add(const Duration(seconds: 3));
      return;
    }
    _di = session;
    session.pollOnce();
  }

  void _diReleaseAll() {
    final mask = _diMask;
    if (mask == 0) return;
    _diMask = 0;
    for (final entry in _maskToKey.entries) {
      if (mask & entry.key != 0) {
        _sendKey(entry.value.logical, entry.value.physical, false);
      }
    }
  }

  void _disposeDirectInput() {
    final session = _di;
    _di = null;
    session?.dispose();
  }

  void _applyDiState(_DiJoystate s) {
    var mask = 0;
    for (final e in _diButtonToMask.entries) {
      if (s.rgbButtons[e.key] != 0) mask |= e.value;
    }
    // POV hat switch (D-pad): 0 = up, 9000 = right, ... 0xFFFFFFFF centered.
    final pov = s.pov0;
    if (pov != 0xFFFFFFFF) {
      final deg = pov ~/ 100;
      if (deg >= 315 || deg < 45) {
        mask |= _kStickUp;
      } else if (deg < 135) {
        mask |= _kStickRight;
      } else if (deg < 225) {
        mask |= _kStickDown;
      } else {
        mask |= _kStickLeft;
      }
    }
    // Left stick as D-pad (axes normalized to 0-65535, center 32768).
    final dz = 8000;
    if (s.lX - 32768 > dz) mask |= _kStickRight;
    if (s.lX - 32768 < -dz) mask |= _kStickLeft;
    if (s.lY - 32768 > dz) mask |= _kStickDown;
    if (s.lY - 32768 < -dz) mask |= _kStickUp;

    if (mask == _diMask) return;
    final changed = mask ^ _diMask;
    _diMask = mask;
    for (final entry in _maskToKey.entries) {
      if (changed & entry.key != 0) {
        final down = mask & entry.key != 0;
        _sendKey(entry.value.logical, entry.value.physical, down);
      }
    }
  }

  /// Reads the IDirectInputDevice8/IDirectInput8 method at [slot] from the
  /// COM vtable.
  static Pointer<T> _comMethod<T extends NativeType>(
    Pointer<Void> object,
    int slot,
  ) => (object.cast<Uint8>() + slot * sizeOf<Pointer<Void>>())
      .cast<Pointer<T>>()
      .value;

  static void _comRelease(Pointer<Void> object) {
    try {
      _comMethod<NativeFunction<Int32 Function(Pointer<Void>)>>(
        object,
        2,
      ).asFunction<int Function(Pointer<Void>)>()(object);
    } catch (_) {}
  }

  /// Creates the DirectInput8 session (COM objects + data format). Returns
  /// null when DirectInput is unavailable or the device cannot be created.
  _DirectInputSession? _buildDirectInputSession() {
    try {
      final ole32 = DynamicLibrary.open('ole32.dll');
      final coCreateInstance = ole32
          .lookupFunction<
            Int32 Function(
              Pointer<Uint8>,
              Pointer<Void>,
              Uint32,
              Pointer<Uint8>,
              Pointer<Pointer<Void>>,
            ),
            int Function(
              Pointer<Uint8>,
              Pointer<Void>,
              int,
              Pointer<Uint8>,
              Pointer<Pointer<Void>>,
            )
          >('CoCreateInstance');
      final coInitializeEx = ole32
          .lookupFunction<
            Int32 Function(Pointer<Void>, Uint32),
            int Function(Pointer<Void>, int)
          >('CoInitializeEx');
      // Apartment-threaded; "already initialized" (RPC_E_CHANGED_MODE) is
      // fine â€” DirectInput works in either mode.
      coInitializeEx(nullptr, 2 /* COINIT_APARTMENTTHREADED */);

      final clsid = calloc<Uint8>(16);
      final iid = calloc<Uint8>(16);
      final joystickGuid = calloc<Uint8>(16);
      final out = calloc<Pointer<Void>>();
      clsid.asTypedList(16).setAll(0, _clsidDirectInput8);
      iid.asTypedList(16).setAll(0, _iidDirectInput8W);
      joystickGuid.asTypedList(16).setAll(0, _guidSysJoystick);

      void freeGuidBuffers() {
        calloc.free(clsid);
        calloc.free(iid);
        calloc.free(joystickGuid);
        calloc.free(out);
      }

      // CoCreateInstance(CLSID_DirectInput8, NULL, CLSCTX_INPROC_SERVER,
      //                 IID_IDirectInput8W, &ppv)
      var rc = coCreateInstance(
        clsid,
        nullptr,
        1 /* CLSCTX_INPROC_SERVER */,
        iid,
        out,
      );
      if (rc != 0) {
        freeGuidBuffers();
        return null;
      }
      final dinput = out.value;

      // IDirectInput8W::CreateDevice(GUID_SysJoystick, &device) â€” vtable 3.
      final createDevice =
          _comMethod<
                NativeFunction<
                  Int32 Function(
                    Pointer<Void>,
                    Pointer<Uint8>,
                    Pointer<Pointer<Void>>,
                  )
                >
              >(dinput, 3)
              .asFunction<
                int Function(
                  Pointer<Void>,
                  Pointer<Uint8>,
                  Pointer<Pointer<Void>>,
                )
              >();
      rc = createDevice(dinput, joystickGuid, out);
      if (rc != 0) {
        _comRelease(dinput);
        freeGuidBuffers();
        return null;
      }
      final device = out.value;
      freeGuidBuffers();

      // DIDATAFORMAT describing DIJOYSTATE: 6 axes, 4 POV hats, 32 buttons.
      final fmt = calloc<_DiDataFormat>();
      final objs = calloc<_DiObjectDataFormat>(42);
      fmt.ref.dwSize = sizeOf<_DiDataFormat>();
      fmt.ref.dwObjSize = sizeOf<_DiObjectDataFormat>();
      fmt.ref.dwFlags = 1; // DIDF_ABSAXIS
      fmt.ref.dwDataSize = sizeOf<_DiJoystate>();
      fmt.ref.dwNumObjs = 42;
      fmt.ref.rgodf = objs;
      for (var i = 0; i < 6; i++) {
        final o = (objs + i).ref;
        o.pguid = nullptr;
        o.dwOfs = i * 4; // lX..lRz
        o.dwType = 0x3 | (i << 8); // DIDFT_AXIS | MAKEINSTANCE(i)
        o.dwFlags = 0;
      }
      for (var i = 0; i < 4; i++) {
        final o = (objs + (6 + i)).ref;
        o.pguid = nullptr;
        o.dwOfs = 24 + i * 4; // rgfPOV
        o.dwType = 0xB | (i << 8); // DIDFT_POV | MAKEINSTANCE(i)
        o.dwFlags = 0;
      }
      for (var i = 0; i < 32; i++) {
        final o = (objs + (10 + i)).ref;
        o.pguid = nullptr;
        o.dwOfs = 40 + i; // rgbButtons
        o.dwType = 0xC | (i << 8); // DIDFT_BUTTON | MAKEINSTANCE(i);
        o.dwFlags = 0;
      }

      // IDirectInputDevice8W::SetDataFormat â€” vtable 11.
      final setDataFormat =
          _comMethod<
                NativeFunction<
                  Int32 Function(Pointer<Void>, Pointer<_DiDataFormat>)
                >
              >(device, 11)
              .asFunction<
                int Function(Pointer<Void>, Pointer<_DiDataFormat>)
              >();
      rc = setDataFormat(device, fmt);
      if (rc != 0) {
        _comRelease(device);
        _comRelease(dinput);
        calloc.free(objs);
        calloc.free(fmt);
        return null;
      }

      // Cooperative level: non-exclusive + background. If the window lookup
      // failed (no titled top-level window of our process), skip it â€” the
      // device is still usable without it.
      final hwnd = _mainWindowHandle;
      if (hwnd != null) {
        final setCoop =
            _comMethod<
                  NativeFunction<
                    Int32 Function(Pointer<Void>, Pointer<Void>, Uint32)
                  >
                >(device, 13)
                .asFunction<int Function(Pointer<Void>, Pointer<Void>, int)>();
        setCoop(
          device,
          hwnd,
          0x0002 /* DISCL_NONEXCLUSIVE */ | 0x0004 /* DISCL_BACKGROUND */,
        );
      }

      // Acquire eagerly so the first poll already has the device owned.
      _comMethod<NativeFunction<Int32 Function(Pointer<Void>)>>(
        device,
        7,
      ).asFunction<int Function(Pointer<Void>)>()(device);

      return _DirectInputSession(
        dinput: dinput,
        device: device,
        format: fmt,
        poll: _comMethod<NativeFunction<Int32 Function(Pointer<Void>)>>(
          device,
          25,
        ).asFunction<int Function(Pointer<Void>)>(),
        acquire: _comMethod<NativeFunction<Int32 Function(Pointer<Void>)>>(
          device,
          7,
        ).asFunction<int Function(Pointer<Void>)>(),
        getDeviceState:
            _comMethod<
                  NativeFunction<
                    Int32 Function(Pointer<Void>, Uint32, Pointer<Void>)
                  >
                >(device, 9)
                .asFunction<int Function(Pointer<Void>, int, Pointer<Void>)>(),
        onState: _applyDiState,
      );
    } catch (e) {
      debugPrint('Kaori: DirectInput init failed: $e');
      return null;
    }
  }

  // -- Main window handle (for SetCooperativeLevel) -------------------------

  static Pointer<Void>? _windowFound;
  static bool _windowSearched = false;
  static int _processPid = -1;
  static Pointer<Void> _enumWindowsCallback = nullptr;

  static int Function(Pointer<Void>, Pointer<Uint32>) _getWindowPid = (_, _) =>
      0;
  static int Function(Pointer<Void>, Pointer<Utf16>, int) _getWindowText =
      (_, _, _) => 0;

  static Pointer<Void>? get _mainWindowHandle {
    if (_windowSearched) return _windowFound;
    _windowSearched = true;
    try {
      final user32 = DynamicLibrary.open('user32.dll');
      final kernel32 = DynamicLibrary.open('kernel32.dll');
      _getWindowPid = user32
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Uint32>),
            int Function(Pointer<Void>, Pointer<Uint32>)
          >('GetWindowThreadProcessId');
      _getWindowText = user32
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Utf16>, Int32),
            int Function(Pointer<Void>, Pointer<Utf16>, int)
          >('GetWindowTextW');
      _processPid = kernel32.lookupFunction<Uint32 Function(), int Function()>(
        'GetCurrentProcessId',
      )();
      _enumWindowsCallback =
          Pointer.fromFunction<Int32 Function(Pointer<Void>, Pointer<Void>)>(
            _enumWindowsProc,
            0,
          ).cast();
      final enumWindows = user32
          .lookupFunction<
            Int32 Function(Pointer<Void>, Pointer<Void>),
            int Function(Pointer<Void>, Pointer<Void>)
          >('EnumWindows');
      _windowFound = null;
      enumWindows(_enumWindowsCallback, nullptr);
    } catch (e) {
      debugPrint('Kaori: gamepad window handle lookup failed: $e');
    }
    return _windowFound;
  }

  /// EnumWindows callback: first titled top-level window of this process.
  static int _enumWindowsProc(Pointer<Void> hwnd, Pointer<Void> _) {
    final pid = calloc<Uint32>();
    try {
      if (_processPid <= 0 ||
          _getWindowPid(hwnd, pid) == 0 ||
          pid.value != _processPid) {
        return 1;
      }
    } finally {
      calloc.free(pid);
    }
    final title = calloc<Uint16>(96).cast<Utf16>();
    try {
      if (_getWindowText(hwnd, title, 96) <= 0) return 1;
      _windowFound = hwnd;
      return 0;
    } finally {
      calloc.free(title);
    }
  }

  void _sendKey(
    LogicalKeyboardKey logical,
    PhysicalKeyboardKey physical,
    bool down,
  ) {
    // Feed the platform dispatcher with the same KeyData the engine would
    // have produced on Android: this runs the full pipeline (HardwareKeyboard
    // handlers â†’ FocusManager â†’ Shortcuts), so GamepadController detection,
    // the app-level shortcuts and D-pad navigation all work unchanged.
    final onKeyData = PlatformDispatcher.instance.onKeyData;
    if (onKeyData == null) return;
    onKeyData(
      KeyData(
        timeStamp: Duration(
          milliseconds: DateTime.now().millisecondsSinceEpoch,
        ),
        type: down ? KeyEventType.down : KeyEventType.up,
        physical: physical.usbHidUsage,
        logical: logical.keyId,
        character: null,
        synthesized: true,
      ),
    );
  }
}

/// One DirectInput8 session: the COM objects plus the cached method
/// pointers, released together in [dispose].
class _DirectInputSession {
  _DirectInputSession({
    required this.dinput,
    required this.device,
    required this.format,
    required this.poll,
    required this.acquire,
    required this.getDeviceState,
    required this.onState,
  });

  final Pointer<Void> dinput;
  final Pointer<Void> device;
  final Pointer<_DiDataFormat> format;
  final int Function(Pointer<Void>) poll;
  final int Function(Pointer<Void>) acquire;
  final int Function(Pointer<Void>, int, Pointer<Void>) getDeviceState;
  final void Function(_DiJoystate) onState;

  void pollOnce() {
    var rc = poll(device);
    if (rc != 0) {
      // DIERR_INPUTLOST / DIERR_NOTACQUIRED: acquire and try again.
      rc = acquire(device);
      if (rc != 0) return;
      rc = poll(device);
      if (rc != 0) return;
    }
    final state = calloc<_DiJoystate>();
    try {
      if (getDeviceState(device, sizeOf<_DiJoystate>(), state.cast()) == 0) {
        onState(state.ref);
      }
    } finally {
      calloc.free(state);
    }
  }

  void dispose() {
    try {
      calloc.free(format.ref.rgodf);
      calloc.free(format);
      WindowsGamepadInput._comRelease(device);
      WindowsGamepadInput._comRelease(dinput);
    } catch (_) {}
  }
}

// ---------------------------------------------------------------------------
// XInput native structs (xinput.h)
// ---------------------------------------------------------------------------

final class _XInputGamepad extends Struct {
  @Uint16()
  external int wButtons;

  @Uint8()
  external int bLeftTrigger;

  @Uint8()
  external int bRightTrigger;

  @Int16()
  external int sThumbLX;

  @Int16()
  external int sThumbLY;

  @Int16()
  external int sThumbRX;

  @Int16()
  external int sThumbRY;
}

final class _XInputGamepadState extends Struct {
  @Uint32()
  external int dwPacketNumber;

  external _XInputGamepad gamepad;
}

// ---------------------------------------------------------------------------
// DirectInput8 structs (dinput.h)
// ---------------------------------------------------------------------------

/// DIJOYSTATE (axes 24B + POVs 16B + buttons 32B = 72 bytes).
final class _DiJoystate extends Struct {
  @Int32()
  external int lX;
  @Int32()
  external int lY;
  @Int32()
  external int lZ;
  @Int32()
  external int lRx;
  @Int32()
  external int lRy;
  @Int32()
  external int lRz;

  @Uint32()
  external int pov0;
  @Uint32()
  external int pov1;
  @Uint32()
  external int pov2;
  @Uint32()
  external int pov3;

  @Array(32)
  external Array<Uint8> rgbButtons;
}

/// DIOBJECTDATAFORMAT (Win32: pguid pointer + 3 DWORDs).
final class _DiObjectDataFormat extends Struct {
  external Pointer<Uint8> pguid;

  @Uint32()
  external int dwOfs;

  @Uint32()
  external int dwType;

  @Uint32()
  external int dwFlags;
}

/// DIDATAFORMAT.
final class _DiDataFormat extends Struct {
  @Uint32()
  external int dwSize;

  @Uint32()
  external int dwObjSize;

  @Uint32()
  external int dwFlags;

  @Uint32()
  external int dwDataSize;

  @Uint32()
  external int dwNumObjs;

  external Pointer<_DiObjectDataFormat> rgodf;
}
