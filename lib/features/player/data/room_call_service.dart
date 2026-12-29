import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

/// Minimal WebRTC mesh for room voice/video calls (1-to-many).
///
/// Robustness rules (learned from production crashes — native SIGABRT in
/// libjingle's network thread when turning mic/cam on):
/// - NEVER mutate an established peer connection. Adding a track to a
///   live PC (or calling replaceTrack on a stopped track) triggers a
///   mid-stream renegotiation that aborts libjingle on some Android
///   builds. When the local track set changes (mic/cam first enabled),
///   every PC is torn down and rebuilt FRESH with the current tracks;
///   the initiator re-offers, the peer answers. A 'restart' signal tells
///   the other side to rebuild its PC the same way.
/// - No onRenegotiationNeeded handler at all: negotiation is driven only
///   by the explicit rebuild path, so offers can never collide with an
///   automatic one (the old glare source). Perfect-negotiation-lite
///   (polite guest rollback) is kept as a safety net for crossing offers.
/// - Signaling operations per peer are serialized through a Future chain,
///   and ICE candidates are buffered until a remote description exists.
/// - Remote renderers are owned by this service (one per peer, created
///   once when its stream arrives) instead of by widgets, so panel
///   rebuilds never churn native video surfaces.
/// - Every native call is guarded: a signaling failure drops that peer,
///   it never takes the app down.
class RoomCallService extends ChangeNotifier {
  final RTCVideoRenderer localRenderer = RTCVideoRenderer();
  bool _localRendererReady = false;
  Future<void>? _startingLocal;

  MediaStream? _localStream;
  final Map<String, RTCPeerConnection> _pcs = {};
  final Map<String, bool> _initiator = {};
  final Map<String, bool> _polite = {};
  final Map<String, Future<void> Function(String, Map<String, dynamic>)>
  _senders = {};
  final Map<String, MediaStream> _remoteStreams = {};
  final Map<String, RTCVideoRenderer> _remoteRenderers = {};
  final Map<String, Future<void>> _rendererInits = {};
  final Map<String, bool> _makingOffer = {};
  final Map<String, bool> _remoteSet = {};
  final Map<String, List<RTCIceCandidate>> _pendingIce = {};
  final Map<String, Future<void>> _signalChains = {};

  /// Per-PC generation tokens: every fresh PC gets a new gen stamped
  /// into its offer/ICE. Answers/ICE from a superseded PC (crossed
  /// rebuilds) are dropped instead of failing with "order of m-lines
  /// doesn't match" on the new PC.
  final Map<String, String> _pcGen = {};
  final Map<String, String> _offerGen = {};
  final Map<String, String> _acceptedGen = {};
  int _genCounter = 0;

  /// Rebuild coalescing: rapid track changes (accept + camera refresh)
  /// must not spawn competing PC generations.
  final Map<String, bool> _rebuilding = {};
  final Map<String, bool> _rebuildQueued = {};
  final Map<String, bool> _rebuildQueuedRestart = {};

  bool _disposed = false;

  /// Last peer-connection state for the UI status chip:
  /// idle | connecting | connected | failed.
  String callStatus = 'idle';

  String get callStatusText => switch (callStatus) {
    'connected' => 'en llamada ✓',
    'connecting' => 'conectando…',
    'failed' => 'sin conexión',
    _ => 'llamada lista',
  };

  void _setCallStatus(String s) {
    if (callStatus == s) return;
    callStatus = s;
    notifyListeners();
  }

  /// Per-peer connection states; the aggregate status is 'connected'
  /// if ANY peer is connected (one stuck peer must not mask a working
  /// call, which previously left the chip on "conectando…" forever).
  final Map<String, String> _pcStates = {};

  void _recomputeCallStatus() {
    if (_pcs.isEmpty) {
      _setCallStatus(_localStream != null ? 'connecting' : 'idle');
      return;
    }
    if (_pcStates.values.contains('connected')) {
      _setCallStatus('connected');
    } else if (_pcStates.values.contains('connecting')) {
      _setCallStatus('connecting');
    } else if (_pcStates.values.every((s) => s == 'failed')) {
      _setCallStatus('failed');
    } else {
      _setCallStatus('connecting');
    }
  }

  Map<String, MediaStream> get remoteStreams =>
      Map.unmodifiable(_remoteStreams);
  MediaStream? get localStream => _localStream;

  /// Renderer for a peer's remote stream, or null until its first frame
  /// source exists. Owned here so widgets never create/dispose surfaces.
  RTCVideoRenderer? remoteRendererFor(String peerId) =>
      _remoteRenderers[peerId];

  bool hasPeer(String peerId) => _pcs.containsKey(peerId);

  bool isPeerConnected(String peerId) => _pcStates[peerId] == 'connected';

  Future<void> _ensureRenderer() async {
    if (_localRendererReady) return;
    await localRenderer.initialize();
    _localRendererReady = true;
  }

  bool get _hasAudio => (_localStream?.getAudioTracks().isNotEmpty ?? false);
  bool get _hasVideo => (_localStream?.getVideoTracks().isNotEmpty ?? false);

  /// Captures any missing device (audio and/or video) once per kind.
  /// Concurrent callers join the same in-flight capture.
  ///
  /// If this adds a NEW KIND of track while peer connections exist, the
  /// PCs are rebuilt from scratch (see class doc) instead of being
  /// mutated mid-stream.
  Future<void> startLocal({required bool audio, required bool video}) {
    return _startingLocal ??= _startLocalNow(
      audio: audio,
      video: video,
    ).whenComplete(() => _startingLocal = null);
  }

  Future<void> _startLocalNow({
    required bool audio,
    required bool video,
  }) async {
    if (_disposed) return;
    final needAudio = audio && !_hasAudio;
    final needVideo = video && !_hasVideo;
    if (!needAudio && !needVideo) return;
    await _ensureRenderer();
    // Modest video (360p/15fps) and processed audio: the call must stay
    // stable even while both devices stream the episode on poor links.
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': needAudio
          ? {
              'echoCancellation': true,
              'noiseSuppression': true,
              'autoGainControl': true,
            }
          : false,
      'video': needVideo
          ? {
              'facingMode': 'user',
              'width': {'ideal': 640},
              'height': {'ideal': 360},
              'frameRate': {'ideal': 15},
            }
          : false,
    });
    // Route call audio to the loudspeaker (the default can be the
    // quiet earpiece, which reads as "the mic makes no sound"). Done
    // for ANY capture: starting the camera also initializes the audio
    // route some devices need before the mic is audible.
    unawaited(() async {
      try {
        await Helper.setSpeakerphoneOn(true);
      } catch (_) {}
    }());
    final newTracks = <MediaStreamTrack>[
      if (needAudio) ...stream.getAudioTracks(),
      if (needVideo) ...stream.getVideoTracks(),
    ];
    if (newTracks.isEmpty) return;

    if (_localStream == null) {
      // First capture: adopt the getUserMedia stream directly.
      _localStream = stream;
    } else {
      final merged = _localStream!;
      for (final track in newTracks) {
        merged.addTrack(track);
      }
    }
    localRenderer.srcObject = _localStream;
    notifyListeners();

    if (_pcs.isNotEmpty) {
      // Track set changed under live PCs: rebuild, never renegotiate.
      debugPrint(
        'Kaori: call track set changed (+${newTracks.length}), '
        'rebuilding ${_pcs.length} peer(s)',
      );
      await _rebuildAllPeers(sendRestart: true);
    }
  }

  Future<void> setMicEnabled(bool enabled) async {
    for (final t in _localStream?.getAudioTracks() ?? []) {
      t.enabled = enabled;
    }
    notifyListeners();
  }

  Future<void> setCamEnabled(bool enabled) async {
    for (final t in _localStream?.getVideoTracks() ?? []) {
      t.enabled = enabled;
    }
    notifyListeners();
  }

  /// Truly turns the camera OFF: stops the video tracks and removes
  /// them from the local stream (enabled=false alone kept the device
  /// reserved and peers still negotiated a dead video m-line — users
  /// reported "the camera won't turn off"). Peers are rebuilt without
  /// video via the usual restart path.
  Future<void> stopVideoTracks({bool rebuild = true}) async {
    final local = _localStream;
    if (local == null) return;
    var changed = false;
    for (final t in List<MediaStreamTrack>.from(local.getVideoTracks())) {
      try {
        local.removeTrack(t);
      } catch (_) {}
      try {
        unawaited(t.stop());
      } catch (_) {}
      changed = true;
    }
    if (!changed) return;
    localRenderer.srcObject = local;
    notifyListeners();
    if (rebuild && _pcs.isNotEmpty) {
      await _rebuildAllPeers(sendRestart: true);
    }
  }

  /// Restarts the camera track in ONE step (stop old, capture new,
  /// single rebuild). Used by the remote /reset command and by the
  /// accept-call camera refresh: the old stop-then-start sequence
  /// rebuilt every PC twice and the two offers crossed.
  Future<void> refreshVideoTrack({required bool withAudio}) async {
    if (_disposed) return;
    await stopVideoTracks(rebuild: false);
    final needAudio = withAudio && !_hasAudio;
    final stream = await navigator.mediaDevices.getUserMedia({
      'audio': needAudio
          ? {
              'echoCancellation': true,
              'noiseSuppression': true,
              'autoGainControl': true,
            }
          : false,
      'video': {
        'facingMode': 'user',
        'width': {'ideal': 640},
        'height': {'ideal': 360},
        'frameRate': {'ideal': 15},
      },
    });
    unawaited(() async {
      try {
        await Helper.setSpeakerphoneOn(true);
      } catch (_) {}
    }());
    if (_localStream == null) {
      _localStream = stream;
    } else {
      final merged = _localStream!;
      for (final t in stream.getTracks()) {
        try {
          merged.addTrack(t);
        } catch (_) {}
      }
    }
    localRenderer.srcObject = _localStream;
    notifyListeners();
    if (_pcs.isNotEmpty) {
      await _rebuildAllPeers(sendRestart: true);
    }
  }

  // --- Peer lifecycle -------------------------------------------------------

  Future<void> addPeer(
    String peerId, {
    required bool initiator,
    required bool polite,
    required Future<void> Function(String to, Map<String, dynamic> data) send,
  }) async {
    if (_pcs.containsKey(peerId) || _disposed) return;
    // Stamp outgoing signals with the current PC generation (unless
    // the caller already echoed a remote gen, e.g. an answer).
    _senders[peerId] = (to, data) async {
      final payload = Map<String, dynamic>.from(data);
      payload.putIfAbsent('gen', () => _pcGen[peerId] ?? '');
      await send(to, payload);
    };
    _polite[peerId] = polite;
    _initiator[peerId] = initiator;
    await _createPc(peerId);
    if (initiator) {
      await _negotiate(peerId);
    }
  }

  /// Creates a FRESH peer connection for [peerId] with the CURRENT local
  /// tracks. Caller must have removed/closed any previous PC first.
  Future<void> _createPc(String peerId) async {
    _remoteSet[peerId] = false;
    _acceptedGen.remove(peerId);
    final myGen = '${++_genCounter}-${DateTime.now().microsecondsSinceEpoch}';
    _pcGen[peerId] = myGen;
    // Preserve ICE buffered before this PC existed (early candidates).
    _pendingIce[peerId] ??= [];
    RTCPeerConnection pc;
    try {
      pc = await createPeerConnection({
        'iceServers': [
          {'urls': 'stun:stun.l.google.com:19302'},
        ],
      });
    } catch (e) {
      debugPrint('Kaori: createPeerConnection failed -> $e');
      return;
    }
    if (_disposed) {
      unawaited(pc.close());
      return;
    }
    _pcs[peerId] = pc;

    pc.onIceCandidate = (candidate) {
      final send = _senders[peerId];
      if (send == null) return;
      unawaited(
        send(peerId, {
          'type': 'ice',
          'gen': myGen,
          'candidate': candidate.candidate,
          'sdpMid': candidate.sdpMid,
          'sdpMLineIndex': candidate.sdpMLineIndex,
        }),
      );
    };
    pc.onTrack = (event) {
      if (event.streams.isEmpty) return;
      final stream = event.streams.first;
      debugPrint(
        'Kaori: remote TRACK from $peerId '
        'audio=${stream.getAudioTracks().length} '
        'video=${stream.getVideoTracks().length}',
      );
      _remoteStreams[peerId] = stream;
      unawaited(_bindRemoteRenderer(peerId, stream));
      if (stream.getAudioTracks().isNotEmpty) {
        // First remote audio often needs the audio route re-asserted
        // (phones otherwise keep it in the earpiece / muted route
        // until the peer also enables their mic).
        unawaited(() async {
          try {
            await Helper.setSpeakerphoneOn(true);
          } catch (_) {}
        }());
      }
      notifyListeners();
    };
    _pcStates[peerId] = 'connecting';
    _recomputeCallStatus();
    // Stuck-connection watchdog: a PC still not connected after 20s
    // (crossed offers, dead ICE) is rebuilt fresh once.
    unawaited(() async {
      await Future<void>.delayed(const Duration(seconds: 20));
      if (_disposed || !identical(_pcs[peerId], pc)) return;
      if (_pcStates[peerId] != 'connected') {
        debugPrint('Kaori: call peer $peerId stuck, rebuilding');
        await _rebuildPeer(peerId, sendRestart: true);
      }
    }());
    pc.onConnectionState = (state) {
      debugPrint('Kaori: pc[$peerId] -> $state');
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        _pcStates[peerId] = 'connected';
        _recomputeCallStatus();
        unawaited(() async {
          try {
            await Helper.setSpeakerphoneOn(true);
          } catch (_) {}
        }());
      } else if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed) {
        _pcStates[peerId] = 'failed';
        _recomputeCallStatus();
        // ICE restart: rebuild this peer fresh shortly (once).
        unawaited(() async {
          await Future<void>.delayed(const Duration(seconds: 2));
          if (_disposed || !identical(_pcs[peerId], pc)) return;
          if (_pcStates[peerId] == 'failed') {
            debugPrint('Kaori: call peer $peerId ICE failed, rebuilding');
            await _rebuildPeer(peerId, sendRestart: true);
          }
        }());
      } else if (state ==
          RTCPeerConnectionState.RTCPeerConnectionStateConnecting) {
        _pcStates[peerId] = 'connecting';
        _recomputeCallStatus();
      }
      // Failed/disconnected do NOT drop the peer entry: a rebuild
      // (restart signal) may be about to replace this PC. Only a fully
      // closed PC is removed, and even then hasPeer() callers re-add.
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        _pcs.remove(peerId);
        notifyListeners();
      }
    };
    // Deliberately NO onRenegotiationNeeded: see class doc.

    final local = _localStream;
    if (local != null) {
      for (final track in local.getTracks()) {
        try {
          pc.addTrack(track, local);
        } catch (e) {
          debugPrint('Kaori: addTrack on connect failed -> $e');
        }
      }
    }
  }

  Future<void> _bindRemoteRenderer(String peerId, MediaStream stream) async {
    var renderer = _remoteRenderers[peerId];
    var init = _rendererInits[peerId];
    if (renderer == null) {
      renderer = RTCVideoRenderer();
      _remoteRenderers[peerId] = renderer;
      init = _rendererInits[peerId] = renderer.initialize();
    }
    try {
      // Never assign srcObject before initialize() finished: assigning
      // early silently drops the stream and the remote camera stays
      // black forever ("guest can't load host's camera").
      await init;
    } catch (e) {
      debugPrint('Kaori: remote renderer init failed -> $e');
      return;
    }
    if (_disposed || !identical(_remoteRenderers[peerId], renderer)) return;
    try {
      // flutter_webrtc does not pick up a track ADDED to an already-bound
      // stream (the answerer enabling camera mid-call): force a rebind
      // by clearing and reassigning so the view rebuilds its surface.
      if (identical(renderer.srcObject, stream)) {
        renderer.srcObject = null;
        await Future<void>.delayed(const Duration(milliseconds: 60));
        if (_disposed || !identical(_remoteRenderers[peerId], renderer)) {
          return;
        }
      }
      renderer.srcObject = stream;
    } catch (e) {
      debugPrint('Kaori: remote renderer bind failed -> $e');
      return;
    }
    notifyListeners();
  }

  /// Tears down every PC and recreates it fresh. The initiator side
  /// re-offers; the other side waits for the offer. When [sendRestart]
  /// is set, peers are told to rebuild their side too.
  Future<void> _rebuildAllPeers({required bool sendRestart}) async {
    final peerIds = _pcs.keys.toList();
    for (final peerId in peerIds) {
      await _rebuildPeer(peerId, sendRestart: sendRestart);
    }
  }

  /// Serialized/coalesced rebuild: a second request while one is in
  /// flight just marks the peer dirty, and the loop runs one more
  /// pass — never two PC generations competing at once.
  Future<void> _rebuildPeer(String peerId, {required bool sendRestart}) async {
    if (_rebuilding[peerId] == true) {
      _rebuildQueued[peerId] = true;
      _rebuildQueuedRestart[peerId] =
          sendRestart || (_rebuildQueuedRestart[peerId] ?? false);
      return;
    }
    _rebuilding[peerId] = true;
    var restart = sendRestart;
    try {
      do {
        _rebuildQueued[peerId] = false;
        _rebuildQueuedRestart[peerId] = false;
        await _rebuildPeerNow(peerId, sendRestart: restart);
        restart = _rebuildQueuedRestart[peerId] ?? false;
      } while (_rebuildQueued[peerId] == true);
    } finally {
      _rebuilding[peerId] = false;
    }
  }

  Future<void> _rebuildPeerNow(
    String peerId, {
    required bool sendRestart,
  }) async {
    final send = _senders[peerId];
    if (send == null || _disposed) return;
    final old = _pcs.remove(peerId);
    _makingOffer.remove(peerId);
    _offerGen.remove(peerId);
    _acceptedGen.remove(peerId);
    _remoteSet[peerId] = false;
    _pendingIce[peerId] = [];
    if (old != null) {
      try {
        await old.close();
      } catch (_) {}
    }
    await _createPc(peerId);
    if (sendRestart) {
      try {
        await send(peerId, {'type': 'restart'});
      } catch (e) {
        debugPrint('Kaori: restart signal failed -> $e');
      }
    }
    if (_initiator[peerId] == true) {
      await _negotiate(peerId);
    }
  }

  Future<void> _negotiate(String peerId) async {
    final pc = _pcs[peerId];
    final send = _senders[peerId];
    if (pc == null || send == null || _disposed) return;
    if (_makingOffer[peerId] == true) return;
    _makingOffer[peerId] = true;
    final myGen = _pcGen[peerId] ?? '';
    try {
      final offer = await pc.createOffer();
      await pc.setLocalDescription(offer);
      // Superseded by a rebuild while creating: don't send a stale offer.
      if (!identical(_pcs[peerId], pc) || _pcGen[peerId] != myGen) return;
      _offerGen[peerId] = myGen;
      debugPrint(
        'Kaori: signal OFFER -> $peerId '
        'tracks=${_localStream?.getTracks().length ?? 0} '
        'sdpLen=${offer.sdp?.length ?? 0}',
      );
      await send(peerId, {
        'type': 'offer',
        'sdp': offer.sdp,
        'sdpType': offer.type,
      });
    } catch (e) {
      debugPrint('Kaori: negotiate($peerId) failed -> $e');
    } finally {
      _makingOffer[peerId] = false;
    }
  }

  // --- Signaling ------------------------------------------------------------

  Future<void> handleSignal(String from, Map<String, dynamic> data) {
    // Serialize every operation for this peer: interleaved
    // setRemoteDescription/addCandidate calls are what abort libjingle.
    final previous = _signalChains[from] ?? Future<void>.value();
    final next = previous.then((_) => _handleSignalNow(from, data));
    _signalChains[from] = next.catchError((Object e) {
      debugPrint('Kaori: signal handling failed ($from) -> $e');
    });
    return _signalChains[from]!;
  }

  Future<void> _handleSignalNow(String from, Map<String, dynamic> data) async {
    if (_disposed) return;
    final type = data['type'] as String? ?? '';
    if (type == 'restart') {
      // Peer changed its track set: rebuild our side fresh. If we are
      // the initiator we re-offer; otherwise we wait for theirs.
      if (_senders.containsKey(from)) {
        await _rebuildPeer(from, sendRestart: false);
      }
      return;
    }
    final pc = _pcs[from];
    debugPrint('Kaori: signal[$type] <- $from hasPc=${pc != null}');
    if (pc == null) {
      // ICE can beat the offer (signal chain order): buffer it instead
      // of dropping — those early candidates are often the LAN ones
      // that actually connect.
      if (type == 'ice') {
        final candidate = RTCIceCandidate(
          data['candidate'] as String?,
          data['sdpMid'] as String?,
          (data['sdpMLineIndex'] as num?)?.toInt(),
        );
        (_pendingIce[from] ??= []).add(candidate);
        debugPrint('Kaori: buffered early ICE from $from');
      }
      return;
    }
    final send = _senders[from];
    try {
      switch (type) {
        case 'offer':
          final state = await pc.getSignalingState();
          if (state == RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
            if (!(_polite[from] ?? false)) {
              // Impolite peer keeps its own offer; drop the colliding one.
              return;
            }
            try {
              await pc.setLocalDescription(
                RTCSessionDescription('', 'rollback'),
              );
            } catch (_) {}
          }
          await pc.setRemoteDescription(
            RTCSessionDescription(data['sdp'] as String?, 'offer'),
          );
          _remoteSet[from] = true;
          if (data['gen'] is String) _acceptedGen[from] = data['gen'] as String;
          await _flushPendingIce(from, pc);
          final answer = await pc.createAnswer();
          await pc.setLocalDescription(answer);
          if (send != null) {
            await send(from, {
              'type': 'answer',
              // Echo the offer's gen so the offerer can drop stale answers.
              if (data['gen'] != null) 'gen': data['gen'],
              'sdp': answer.sdp,
              'sdpType': answer.type,
            });
          }
        case 'answer':
          // Drop answers to a superseded offer (crossed rebuilds):
          // applying one fails with an m-line order error and can
          // poison the live PC.
          final ansGen = data['gen'] as String?;
          final liveGen = _offerGen[from];
          if (ansGen != null && liveGen != null && ansGen != liveGen) {
            debugPrint(
              'Kaori: dropping stale answer from $from (gen mismatch)',
            );
            return;
          }
          if (await pc.getSignalingState() !=
              RTCSignalingState.RTCSignalingStateHaveLocalOffer) {
            return;
          }
          await pc.setRemoteDescription(
            RTCSessionDescription(data['sdp'] as String?, 'answer'),
          );
          _remoteSet[from] = true;
          await _flushPendingIce(from, pc);
        case 'ice':
          final iceGen = data['gen'] as String?;
          final acceptedGen = _acceptedGen[from];
          if (iceGen != null && acceptedGen != null && iceGen != acceptedGen) {
            // Candidate from a dead PC generation of the peer: its
            // ufrag/pwd no longer match the live negotiation.
            return;
          }
          final candidate = RTCIceCandidate(
            data['candidate'] as String?,
            data['sdpMid'] as String?,
            (data['sdpMLineIndex'] as num?)?.toInt(),
          );
          if (_remoteSet[from] != true) {
            (_pendingIce[from] ??= []).add(candidate);
            return;
          }
          await pc.addCandidate(candidate);
      }
    } catch (e) {
      debugPrint('Kaori: handleSignal($from/$type) failed -> $e');
    }
  }

  Future<void> _flushPendingIce(String peerId, RTCPeerConnection pc) async {
    final buffered = _pendingIce.remove(peerId) ?? [];
    for (final candidate in buffered) {
      try {
        await pc.addCandidate(candidate);
      } catch (_) {}
    }
  }

  /// Round-trip time (ms) of the first live candidate pair, from
  /// WebRTC stats. Null when no peer is connected yet. Used by the UI
  /// latency chip (polled every couple of seconds while in a call).
  Future<int?> getCallLatencyMs() async {
    for (final pc in _pcs.values) {
      try {
        // flutter_webrtc getStats(): List<StatsReport>, each report's
        // .values IS that stat's map (type/state/currentRoundTripTime
        // as direct keys).
        final reports = await pc.getStats();
        int? fallback;
        for (final report in reports) {
          try {
            final v = report.values;
            final type = v['type'] as String?;
            if (type == 'candidate-pair' &&
                v['state'] == 'succeeded' &&
                v['currentRoundTripTime'] is num) {
              final ms = ((v['currentRoundTripTime'] as num) * 1000).round();
              if (v['nominated'] == true) return ms;
              fallback ??= ms;
            } else if (type == 'remote-inbound-rtp' &&
                v['roundTripTime'] is num) {
              fallback ??= ((v['roundTripTime'] as num) * 1000).round();
            }
          } catch (_) {
            // Skip malformed entries; one bad stat must not kill the rest.
          }
        }
        if (fallback != null) return fallback;
      } catch (e) {
        debugPrint('Kaori: getStats failed -> $e');
      }
    }
    return null;
  }

  void removePeer(String peerId) {
    final pc = _pcs.remove(peerId);
    _senders.remove(peerId);
    _polite.remove(peerId);
    _initiator.remove(peerId);
    _remoteSet.remove(peerId);
    _pcGen.remove(peerId);
    _offerGen.remove(peerId);
    _acceptedGen.remove(peerId);
    _rebuilding.remove(peerId);
    _rebuildQueued.remove(peerId);
    _rebuildQueuedRestart.remove(peerId);
    _pendingIce.remove(peerId);
    _remoteStreams.remove(peerId);
    _rendererInits.remove(peerId);
    _pcStates.remove(peerId);
    final renderer = _remoteRenderers.remove(peerId);
    if (renderer != null) unawaited(renderer.dispose());
    if (pc != null) unawaited(pc.close());
    notifyListeners();
  }

  Future<void> stopAll() async {
    for (final pc in _pcs.values) {
      try {
        await pc.close();
      } catch (_) {}
    }
    _pcs.clear();
    _senders.clear();
    _polite.clear();
    _initiator.clear();
    _makingOffer.clear();
    _remoteSet.clear();
    _pendingIce.clear();
    _signalChains.clear();
    _remoteStreams.clear();
    _rendererInits.clear();
    _pcStates.clear();
    callStatus = 'idle';
    for (final renderer in _remoteRenderers.values) {
      unawaited(renderer.dispose());
    }
    _remoteRenderers.clear();
    final local = _localStream;
    _localStream = null;
    if (local != null) {
      for (final t in local.getTracks()) {
        unawaited(t.stop());
      }
      localRenderer.srcObject = null;
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    unawaited(stopAll());
    if (_localRendererReady) {
      unawaited(localRenderer.dispose());
    }
    super.dispose();
  }
}
