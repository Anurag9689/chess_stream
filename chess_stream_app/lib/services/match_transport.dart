import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart' as rtc;
import 'package:http/http.dart' as http;
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:permission_handler/permission_handler.dart';
import 'package:web_socket_channel/web_socket_channel.dart';
import '../config/app_config.dart';
import 'auth_service.dart';

enum TransportMode {
  waitingForPeer,
  connectingP2P,
  p2pDirect,
  reconnectingP2P,
  switchingToLiveKit,
  livekitCloud,
}

/// Hybrid 1v1 WebRTC transport for Chess Stream Arena:
///   1. Always attempts Direct Peer-to-Peer WebRTC first (free 24-hour sessions,
///      zero server/relay media cost, explicit loudspeaker + Web audio mounting).
///   2. On transient network/NAT drops, pauses the match and runs ICE restart +
///      auto-reconnecting signaling to recover P2P without kicking either player.
///   3. Only when `forceP2P == false` and P2P truly cannot punch through a strict
///      firewall does it fall back to LiveKit Cloud — strictly capped at 10 minutes
///      (server-enforced + live client countdown) to protect free-tier quotas.
class MatchTransport {
  static const int defaultLiveKitMaxSeconds = 600; // 10 minutes
  static const int defaultDisconnectGraceSeconds = 50; // Max 50s pause wait

  final String roomId;
  bool isHost;
  final bool livekitAvailable;
  final VoidCallback onStateChanged;
  final ValueChanged<Map<String, dynamic>> onDataReceived;
  final ValueChanged<String> onNotice;
  final ValueChanged<String> onError;
  final VoidCallback onOpponentLeft;
  final ValueChanged<String>? onOpponentPaused;
  final VoidCallback? onOpponentResumed;
  final VoidCallback? onPeerReady;
  final VoidCallback? onLiveKitExpired;
  final ValueChanged<String?>? onPromotedToHost;
  final VoidCallback? onDisconnectTimeout;
  final ValueChanged<int>? onSpectatorCountChanged;
  final VoidCallback? onSpectatorSyncRequested;

  TransportMode mode = TransportMode.waitingForPeer;
  int spectatorCount = 0;
  int maxSpectators = 50;
  bool forceP2P;
  int livekitMaxSeconds;
  bool isReady = false;
  bool opponentConnected = false;
  bool opponentTemporarilyDisconnected = false;
  bool disconnectTimedOut = false;
  bool opponentEverJoined = false;
  bool livekitQuotaExhausted = false;
  bool cameraOn = true;
  bool micMuted = false;
  bool opponentAudioMuted = false;
  String? fatalError;
  String? pauseReason;

  // Bounded 50-second pause grace countdown
  int disconnectRemainingSeconds = 0;
  Timer? _disconnectGraceTimer;

  // LiveKit 10-minute cap state
  int? _livekitExpiresAtMs;
  Timer? _livekitLimitTimer;
  bool _livekitOneMinWarned = false;

  // Queues critical chess/action packets during brief reconnects or handovers.
  final List<String> _pendingOutbound = [];

  // Signaling WebSocket (auto-reconnecting!)
  WebSocketChannel? _signalChannel;
  StreamSubscription? _signalSub;
  Timer? _signalPingTimer;
  Timer? _signalReconnectTimer;
  int _signalReconnectAttempt = 0;
  bool _signalConnecting = false;

  // Direct P2P WebRTC state + recovery
  Timer? _p2pWatchdog;
  Timer? _p2pRetryTimer;
  int _iceRestartAttempts = 0;
  rtc.RTCPeerConnection? _pc;
  rtc.RTCDataChannel? _dc;
  rtc.MediaStream? _localStream;

  // Separate merged remote streams & renderers so audio NEVER gets dropped or
  // overwritten when video is off/hidden or tracks arrive separately on Web/Android!
  rtc.MediaStream? _remoteVideoStream;
  rtc.MediaStream? _remoteAudioStream;
  final List<rtc.MediaStreamTrack> _remoteAudioTracks = [];
  final List<rtc.MediaStreamTrack> _remoteVideoTracks = [];
  final rtc.RTCVideoRenderer _localRenderer = rtc.RTCVideoRenderer();
  final rtc.RTCVideoRenderer _remoteRenderer = rtc.RTCVideoRenderer();
  final rtc.RTCVideoRenderer _remoteAudioRenderer = rtc.RTCVideoRenderer();
  bool _renderersInitialized = false;
  bool _remoteDescSet = false;
  final List<rtc.RTCIceCandidate> _pendingIce = [];
  bool _p2pIceConnected = false;
  bool _p2pDataOpen = false;
  bool _p2pNegotiating = false;

  // LiveKit Cloud Fallback state
  lk.Room? _lkRoom;
  lk.EventsListener<lk.RoomEvent>? _lkListener;
  lk.VideoTrack? _lkLocalVideoTrack;
  lk.VideoTrack? _lkRemoteVideoTrack;

  bool _fallbackStarted = false;
  bool _disposed = false;

  MatchTransport({
    required this.roomId,
    required this.isHost,
    required this.livekitAvailable,
    this.forceP2P = false,
    this.livekitMaxSeconds = defaultLiveKitMaxSeconds,
    required bool startCameraOff,
    required bool startMuted,
    required this.onStateChanged,
    required this.onDataReceived,
    required this.onNotice,
    required this.onError,
    required this.onOpponentLeft,
    this.onOpponentPaused,
    this.onOpponentResumed,
    this.onPeerReady,
    this.onLiveKitExpired,
    this.onPromotedToHost,
    this.onDisconnectTimeout,
    this.onSpectatorCountChanged,
    this.onSpectatorSyncRequested,
  }) {
    cameraOn = !startCameraOff;
    micMuted = startMuted;
  }

  String get role => isHost ? 'host' : 'joiner';

  bool get canUseLiveKit =>
      livekitAvailable && !forceP2P && !livekitQuotaExhausted;

  int? get livekitRemainingSeconds {
    if (mode != TransportMode.livekitCloud || _livekitExpiresAtMs == null) {
      return null;
    }
    final remMs =
        _livekitExpiresAtMs! - DateTime.now().millisecondsSinceEpoch;
    return max(0, (remMs / 1000).ceil());
  }

  bool get hasLocalVideo {
    if (mode == TransportMode.livekitCloud) {
      return cameraOn && _lkLocalVideoTrack != null;
    }
    return cameraOn &&
        _localStream != null &&
        _localStream!.getVideoTracks().isNotEmpty;
  }

  bool get hasRemoteVideo {
    if (mode == TransportMode.livekitCloud) {
      return _lkRemoteVideoTrack != null;
    }
    return _remoteVideoTracks.isNotEmpty && _remoteRenderer.srcObject != null;
  }

  bool get hasRemoteAudio {
    if (mode == TransportMode.livekitCloud) {
      return (_lkRoom?.remoteParticipants.values.firstOrNull
                  ?.audioTrackPublications.isNotEmpty ??
              false) &&
          !opponentAudioMuted;
    }
    return _remoteAudioTracks.isNotEmpty && !opponentAudioMuted;
  }

  /// Always mount this 1x1 hidden widget in SessionScreen during Direct P2P mode
  /// so Web browsers always play remote WebRTC voice even when opponent's camera
  /// is off or the opponent video panel is hidden!
  Widget buildHiddenRemoteAudioWidget() {
    if (mode == TransportMode.livekitCloud ||
        !_renderersInitialized ||
        _remoteAudioRenderer.srcObject == null) {
      return const SizedBox.shrink();
    }
    return IgnorePointer(
      child: SizedBox(
        width: 1,
        height: 1,
        child: Opacity(
          opacity: 0.001,
          child: rtc.RTCVideoView(_remoteAudioRenderer),
        ),
      ),
    );
  }

  Widget? buildLocalVideoView() {
    if (!hasLocalVideo) return null;
    if (mode == TransportMode.livekitCloud && _lkLocalVideoTrack != null) {
      return SizedBox.expand(
        child: ColoredBox(
          color: Colors.black,
          child: lk.VideoTrackRenderer(
            _lkLocalVideoTrack!,
            fit: lk.VideoViewFit.contain,
          ),
        ),
      );
    }
    if (_renderersInitialized && _localRenderer.srcObject != null) {
      return SizedBox.expand(
        child: ColoredBox(
          color: Colors.black,
          child: rtc.RTCVideoView(
            _localRenderer,
            mirror: true,
            objectFit: rtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
          ),
        ),
      );
    }
    return null;
  }

  Widget? buildRemoteVideoView() {
    if (!hasRemoteVideo) return null;
    if (mode == TransportMode.livekitCloud && _lkRemoteVideoTrack != null) {
      return SizedBox.expand(
        child: ColoredBox(
          color: Colors.black,
          child: lk.VideoTrackRenderer(
            _lkRemoteVideoTrack!,
            fit: lk.VideoViewFit.contain,
          ),
        ),
      );
    }
    if (_renderersInitialized && _remoteRenderer.srcObject != null) {
      return SizedBox.expand(
        child: ColoredBox(
          color: Colors.black,
          child: rtc.RTCVideoView(
            _remoteRenderer,
            objectFit: rtc.RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
          ),
        ),
      );
    }
    return null;
  }

  String get badgeLabel {
    switch (mode) {
      case TransportMode.waitingForPeer:
        return forceP2P ? 'Waiting (P2P Only)' : 'Waiting...';
      case TransportMode.connectingP2P:
        return 'Connecting P2P...';
      case TransportMode.p2pDirect:
        return forceP2P ? 'P2P Locked (24h)' : 'Direct P2P (24h)';
      case TransportMode.reconnectingP2P:
        return 'Reconnecting P2P...';
      case TransportMode.switchingToLiveKit:
        return 'Switching to 10m Relay...';
      case TransportMode.livekitCloud:
        final rem = livekitRemainingSeconds;
        if (rem != null) {
          final m = (rem ~/ 60).toString().padLeft(2, '0');
          final s = (rem % 60).toString().padLeft(2, '0');
          return 'Relay $m:$s';
        }
        return 'LiveKit Relay (10m)';
    }
  }

  void setForceP2P(bool force) {
    forceP2P = force;
    if (force && mode == TransportMode.livekitCloud) {
      onNotice('Switching from LiveKit Relay back to Direct P2P (free 24h)...');
      unawaited(retryDirectP2P());
    } else {
      _notify();
    }
  }

  Future<void> start() async {
    try {
      await _localRenderer.initialize();
      await _remoteRenderer.initialize();
      await _remoteAudioRenderer.initialize();
      _renderersInitialized = true;

      await _initLocalP2PMedia();
      await _configureNativeAudioRoute();
      await _createPeerConnection();
      await _connectSignaling();

      isReady = true;
      _notify();
    } catch (e) {
      if (_disposed) return;
      if (canUseLiveKit) {
        await _switchToLiveKitFallback('p2p_init_failed', notifyPeer: false);
      } else {
        fatalError = 'Failed to initialize Direct P2P connection: $e';
        isReady = true;
        _notify();
      }
    }
  }

  /// Ensures Android/iOS routes WebRTC voice to the loudspeaker (or Bluetooth
  /// headset) instead of the quiet phone call earpiece!
  Future<void> _configureNativeAudioRoute() async {
    if (kIsWeb) return;
    try {
      await rtc.Helper.setSpeakerphoneOnButPreferBluetooth();
    } catch (_) {
      try {
        await rtc.Helper.setSpeakerphoneOn(true);
      } catch (_) {}
    }
  }

  Future<bool> _requestMobilePermissions() async {
    if (kIsWeb) return true;
    try {
      final statuses = await [
        Permission.camera,
        Permission.microphone,
      ].request();
      return statuses[Permission.camera] == PermissionStatus.granted ||
          statuses[Permission.microphone] == PermissionStatus.granted;
    } catch (_) {
      return true;
    }
  }

  Map<String, dynamic> _voiceAudioConstraints() {
    return <String, dynamic>{
      'echoCancellation': true,
      'noiseSuppression': true,
      'autoGainControl': true,
      'channelCount': 1,
    };
  }

  Map<String, dynamic> _videoConstraints() {
    return <String, dynamic>{
      'facingMode': 'user',
      'width': {'ideal': 640},
      'height': {'ideal': 480},
    };
  }

  Future<void> _initLocalP2PMedia() async {
    final bool wantVideo = cameraOn;
    final bool wantAudio = !micMuted;

    // Even if user starts muted/cam-off, request permission only when needed.
    if (!wantVideo && !wantAudio) return;

    final granted = await _requestMobilePermissions();
    if (!granted) {
      cameraOn = false;
      micMuted = true;
      onNotice('Camera/Mic unavailable — playing in chess & chat mode.');
      return;
    }

    final attempts = <Map<String, dynamic>>[];
    if (wantVideo && wantAudio) {
      attempts.add({
        'audio': _voiceAudioConstraints(),
        'video': _videoConstraints(),
      });
      attempts.add({
        'audio': true,
        'video': {'facingMode': 'user'},
      });
      attempts.add({'audio': _voiceAudioConstraints(), 'video': false});
      attempts.add({'audio': false, 'video': _videoConstraints()});
    } else if (wantVideo) {
      attempts.add({'audio': false, 'video': _videoConstraints()});
    } else if (wantAudio) {
      attempts.add({'audio': _voiceAudioConstraints(), 'video': false});
      attempts.add({'audio': true, 'video': false});
    }

    for (final constraints in attempts) {
      try {
        final stream =
            await rtc.navigator.mediaDevices.getUserMedia(constraints);
        _localStream = stream;
        cameraOn = stream.getVideoTracks().isNotEmpty && wantVideo;
        micMuted = stream.getAudioTracks().isEmpty || !wantAudio;
        for (final t in stream.getAudioTracks()) {
          t.enabled = !micMuted;
        }
        for (final t in stream.getVideoTracks()) {
          t.enabled = cameraOn;
        }
        if (_renderersInitialized && stream.getVideoTracks().isNotEmpty) {
          _localRenderer.srcObject = stream;
        }
        return;
      } catch (_) {}
    }

    cameraOn = false;
    micMuted = true;
    onNotice('Camera/Mic unavailable — playing in chess & chat mode.');
  }

  Future<void> _createPeerConnection() async {
    await _disposePeerConnectionOnly();

    final config = <String, dynamic>{
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
        {'urls': 'stun:stun2.l.google.com:19302'},
        {'urls': 'stun:stun3.l.google.com:19302'},
        {'urls': 'stun:stun.cloudflare.com:3478'},
      ],
      'sdpSemantics': 'unified-plan',
      'iceCandidatePoolSize': 4,
    };

    final pc = await rtc.createPeerConnection(config);
    _pc = pc;
    _remoteDescSet = false;
    _pendingIce.clear();
    _p2pIceConnected = false;
    _p2pDataOpen = false;

    bool addedVideo = false;
    bool addedAudio = false;
    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
        if (track.kind == 'video') addedVideo = true;
        if (track.kind == 'audio') addedAudio = true;
      }
    }
    // Always add sendrecv/recvonly transceivers so we receive opponent voice/video
    // even when our own local mic/camera started off.
    if (!addedVideo) {
      await pc.addTransceiver(
        kind: rtc.RTCRtpMediaType.RTCRtpMediaTypeVideo,
        init: rtc.RTCRtpTransceiverInit(
          direction: rtc.TransceiverDirection.RecvOnly,
        ),
      );
    }
    if (!addedAudio) {
      await pc.addTransceiver(
        kind: rtc.RTCRtpMediaType.RTCRtpMediaTypeAudio,
        init: rtc.RTCRtpTransceiverInit(
          direction: rtc.TransceiverDirection.RecvOnly,
        ),
      );
    }

    pc.onIceCandidate = (rtc.RTCIceCandidate candidate) {
      if (_disposed || _fallbackStarted || candidate.candidate == null) return;
      _sendSignal({
        'type': 'ice',
        'candidate': candidate.candidate,
        'sdpMid': candidate.sdpMid,
        'sdpMLineIndex': candidate.sdpMLineIndex,
      });
    };

    pc.onTrack = (rtc.RTCTrackEvent event) {
      if (_disposed || _fallbackStarted) return;
      unawaited(_handleRemoteTrack(event));
    };

    pc.onIceConnectionState = (rtc.RTCIceConnectionState state) {
      if (_disposed || _fallbackStarted) return;
      if (state == rtc.RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == rtc.RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _p2pIceConnected = true;
        _iceRestartAttempts = 0;
        _p2pRetryTimer?.cancel();
        _checkP2PReady();
      } else if (state ==
          rtc.RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        // Transient network hiccup: pause clocks & attempt P2P ICE restart first!
        if (opponentEverJoined) {
          _markTemporarilyPaused('Network hiccup — reconnecting Direct P2P...');
        }
        Timer(const Duration(seconds: 3), () {
          if (_disposed || _fallbackStarted) return;
          final st = _pc?.iceConnectionState;
          if (st == rtc.RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
              st == rtc.RTCIceConnectionState.RTCIceConnectionStateFailed) {
            unawaited(_attemptP2PRecovery('ice_disconnected'));
          }
        });
      } else if (state ==
          rtc.RTCIceConnectionState.RTCIceConnectionStateFailed) {
        if (opponentEverJoined) {
          _markTemporarilyPaused('Direct P2P interrupted — retrying...');
        }
        unawaited(_attemptP2PRecovery('ice_failed'));
      }
    };

    if (isHost) {
      final dcInit = rtc.RTCDataChannelInit()..ordered = true;
      final dc = await pc.createDataChannel('chess_data', dcInit);
      _attachDataChannel(dc);
    } else {
      pc.onDataChannel = (rtc.RTCDataChannel dc) {
        _attachDataChannel(dc);
      };
    }
  }

  /// Properly routes remote audio & video into separate merged streams so:
  ///  - Audio NEVER drops when opponent camera is off or video panel is hidden
  ///  - Audio & video tracks NEVER overwrite each other
  ///  - Native mobile loudspeaker & max volume (1.0) are enforced immediately
  Future<void> _handleRemoteTrack(rtc.RTCTrackEvent event) async {
    final track = event.track;
    if (track.kind == 'audio') {
      track.enabled = !opponentAudioMuted;
      if (!_remoteAudioTracks.any((t) => t.id == track.id)) {
        _remoteAudioTracks.add(track);
      }
      await _configureNativeAudioRoute();
      if (!kIsWeb) {
        try {
          await rtc.Helper.setVolume(opponentAudioMuted ? 0.0 : 1.0, track);
        } catch (_) {}
      }
      try {
        _remoteAudioStream ??= await rtc.createLocalMediaStream('remote_audio');
        final existingIds =
            _remoteAudioStream!.getAudioTracks().map((t) => t.id).toSet();
        if (!existingIds.contains(track.id)) {
          await _remoteAudioStream!.addTrack(track);
        }
        if (_renderersInitialized) {
          _remoteAudioRenderer.srcObject = _remoteAudioStream;
        }
      } catch (_) {
        if (event.streams.isNotEmpty && _renderersInitialized) {
          _remoteAudioRenderer.srcObject = event.streams.first;
        }
      }
      _notify();
    } else if (track.kind == 'video') {
      if (!_remoteVideoTracks.any((t) => t.id == track.id)) {
        _remoteVideoTracks.add(track);
      }
      try {
        _remoteVideoStream ??= await rtc.createLocalMediaStream('remote_video');
        final existingIds =
            _remoteVideoStream!.getVideoTracks().map((t) => t.id).toSet();
        if (!existingIds.contains(track.id)) {
          await _remoteVideoStream!.addTrack(track);
        }
        if (_renderersInitialized) {
          _remoteRenderer.srcObject = _remoteVideoStream;
        }
      } catch (_) {
        if (event.streams.isNotEmpty && _renderersInitialized) {
          _remoteRenderer.srcObject = event.streams.first;
        }
      }
      _notify();
    }
  }

  void _attachDataChannel(rtc.RTCDataChannel dc) {
    _dc = dc;
    dc.onDataChannelState = (rtc.RTCDataChannelState state) {
      if (_disposed || _fallbackStarted) return;
      if (state == rtc.RTCDataChannelState.RTCDataChannelOpen) {
        _p2pDataOpen = true;
        _checkP2PReady();
      } else if (state == rtc.RTCDataChannelState.RTCDataChannelClosed &&
          opponentEverJoined &&
          !_fallbackStarted) {
        _p2pDataOpen = false;
        _markTemporarilyPaused('Data link paused — reconnecting...');
        unawaited(_attemptP2PRecovery('dc_closed'));
      }
    };
    dc.onMessage = (rtc.RTCDataChannelMessage msg) {
      if (_disposed) return;
      try {
        final raw = msg.isBinary ? utf8.decode(msg.binary) : msg.text;
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
          if (decoded['type'] == 'leave') {
            _handleIntentionalOpponentLeave();
            return;
          }
          onDataReceived(decoded);
        }
      } catch (_) {}
    };
    if (dc.state == rtc.RTCDataChannelState.RTCDataChannelOpen) {
      _p2pDataOpen = true;
      _checkP2PReady();
    }
  }

  void _checkP2PReady() {
    if (_p2pIceConnected && _p2pDataOpen) {
      _p2pWatchdog?.cancel();
      _p2pRetryTimer?.cancel();
      _cancelDisconnectGraceTimer();
      final wasPaused = opponentTemporarilyDisconnected;
      final becameDirect = mode != TransportMode.p2pDirect;

      opponentConnected = true;
      opponentTemporarilyDisconnected = false;
      disconnectTimedOut = false;
      pauseReason = null;
      opponentEverJoined = true;
      mode = TransportMode.p2pDirect;

      if (wasPaused) {
        onNotice('Direct P2P reconnected! Game resumed.');
        onOpponentResumed?.call();
      } else if (becameDirect) {
        onNotice('Connected Direct P2P — free 24-hour session active!');
      }
      unawaited(_flushPendingOutbound());
      if (becameDirect || wasPaused) {
        onPeerReady?.call();
      }
      _notify();
    }
  }

  void _cancelDisconnectGraceTimer() {
    _disconnectGraceTimer?.cancel();
    _disconnectGraceTimer = null;
    disconnectRemainingSeconds = 0;
  }

  void _startDisconnectGraceTimer({int seconds = defaultDisconnectGraceSeconds}) {
    if (_disconnectGraceTimer != null) return;
    disconnectRemainingSeconds = seconds;
    _disconnectGraceTimer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (_disposed || !opponentTemporarilyDisconnected) {
        _cancelDisconnectGraceTimer();
        return;
      }
      disconnectRemainingSeconds = max(0, disconnectRemainingSeconds - 1);
      if (disconnectRemainingSeconds <= 0) {
        _cancelDisconnectGraceTimer();
        unawaited(_handleDisconnectGraceExpired());
        return;
      }
      _notify();
    });
  }

  Future<void> _handleDisconnectGraceExpired() async {
    if (_disposed || opponentConnected) return;
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();
    _livekitLimitTimer?.cancel();
    opponentTemporarilyDisconnected = false;
    disconnectTimedOut = true;
    pauseReason = null;
    if (_lkRoom != null) {
      await _teardownLiveKit();
    }
    await _disposePeerConnectionOnly();
    onDisconnectTimeout?.call();
    _notify();
  }

  void _markTemporarilyPaused(
    String reason, {
    int graceSeconds = defaultDisconnectGraceSeconds,
  }) {
    if (_disposed || disconnectTimedOut) return;
    final alreadyPaused = opponentTemporarilyDisconnected;
    opponentConnected = false;
    opponentTemporarilyDisconnected = true;
    pauseReason = reason;
    if (mode != TransportMode.livekitCloud &&
        mode != TransportMode.switchingToLiveKit) {
      mode = TransportMode.reconnectingP2P;
    }
    _startDisconnectGraceTimer(seconds: graceSeconds);
    if (!alreadyPaused) {
      onOpponentPaused?.call(reason);
    }
    _notify();
  }

  void _handleIntentionalOpponentLeave() {
    if (_disposed) return;
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();
    _cancelDisconnectGraceTimer();
    opponentConnected = false;
    opponentTemporarilyDisconnected = false;
    pauseReason = null;
    _clearRemoteMedia();
    onOpponentLeft();
    _notify();
  }

  /// Transitions this client into waiting Host mode (keeping local camera/mic
  /// and signaling WebSocket alive) so the next stranger can connect seamlessly!
  Future<void> _becomeWaitingHost({String? newHostColor}) async {
    if (_disposed) return;
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();
    _livekitLimitTimer?.cancel();
    _cancelDisconnectGraceTimer();
    _fallbackStarted = false;
    _iceRestartAttempts = 0;

    if (_lkRoom != null) {
      await _teardownLiveKit();
    }
    if (_localStream == null && (cameraOn || !micMuted)) {
      await _initLocalP2PMedia();
    }

    isHost = true;
    opponentConnected = false;
    opponentTemporarilyDisconnected = false;
    disconnectTimedOut = false;
    opponentEverJoined = false;
    pauseReason = null;
    mode = TransportMode.waitingForPeer;

    await _createPeerConnection();
    if (_signalChannel == null) {
      try {
        await _connectSignaling();
      } catch (_) {
        _scheduleSignalReconnect();
      }
    }
    onPromotedToHost?.call(newHostColor);
    _notify();
  }

  /// Explicitly asks the backend to promote us to Host and re-open the room on
  /// the public Dashboard / Find Session (used after an unexpected 50s disconnect timeout).
  Future<bool> reopenAsHost() async {
    if (_disposed) return false;
    try {
      final headers = await AuthService.authHeaders();
      final resp = await http
          .post(
            Uri.parse('${AppConfig.backendUrl}/api/session/reopen'),
            headers: headers,
            body: jsonEncode({'room_id': roomId}),
          )
          .timeout(const Duration(seconds: 10));
      if (resp.statusCode != 200) return false;
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      await _becomeWaitingHost(newHostColor: data['color'] as String?);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> _attemptP2PRecovery(String reason) async {
    if (_disposed || _fallbackStarted || _p2pNegotiating) return;
    _p2pNegotiating = true;
    try {
      // Ensure signaling WebSocket is alive before negotiating ICE restart.
      if (_signalChannel == null) {
        await _connectSignaling();
      }

      if (_iceRestartAttempts < 2) {
        _iceRestartAttempts++;
        mode = TransportMode.reconnectingP2P;
        _notify();
        if (isHost) {
          await _sendOffer(iceRestart: true);
        } else {
          _sendSignal({'type': 'ice_restart', 'reason': reason});
        }
        _startP2PWatchdog(seconds: 7);
        return;
      }

      // After 2 P2P ICE restart attempts:
      if (canUseLiveKit) {
        await _switchToLiveKitFallback(reason, notifyPeer: true);
      } else {
        // Force P2P mode (or 10m LiveKit quota already spent): rebuild PC & retry!
        _iceRestartAttempts = 0;
        _markTemporarilyPaused(
          livekitQuotaExhausted
              ? '10m Relay limit ended — retrying Direct P2P...'
              : 'Direct P2P locked — retrying connection automatically...',
        );
        _schedulePeriodicP2PRetry();
      }
    } finally {
      _p2pNegotiating = false;
    }
  }

  void _schedulePeriodicP2PRetry() {
    _p2pRetryTimer?.cancel();
    _p2pRetryTimer = Timer(const Duration(seconds: 6), () {
      if (_disposed || _fallbackStarted || mode == TransportMode.p2pDirect) {
        return;
      }
      unawaited(retryDirectP2P());
    });
  }

  /// Drops LiveKit (if active), rebuilds PeerConnection, and attempts fresh Direct P2P.
  Future<void> retryDirectP2P() async {
    if (_disposed) return;
    _livekitLimitTimer?.cancel();
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();

    // Teardown LiveKit if currently active
    if (_lkRoom != null) {
      await _teardownLiveKit();
    }

    _fallbackStarted = false;
    _iceRestartAttempts = 0;
    mode = TransportMode.reconnectingP2P;
    _notify();

    if (_localStream == null) {
      await _initLocalP2PMedia();
    }
    await _createPeerConnection();
    if (_signalChannel == null) {
      try {
        await _connectSignaling();
      } catch (_) {
        _scheduleSignalReconnect();
      }
    }
    if (isHost) {
      await _sendOffer(iceRestart: false);
    } else {
      _sendSignal({'type': 'p2p_retry'});
    }
    _startP2PWatchdog(seconds: 10);
  }

  String _buildSignalUrl(String token) {
    final base = AppConfig.backendUrl;
    final wsBase = base.startsWith('https://')
        ? base.replaceFirst('https://', 'wss://')
        : base.replaceFirst('http://', 'ws://');
    return '$wsBase/ws/signal?room_id=${Uri.encodeQueryComponent(roomId)}&role=$role&token=${Uri.encodeQueryComponent(token)}';
  }

  Future<void> _connectSignaling() async {
    if (_disposed || _signalConnecting) return;
    _signalConnecting = true;
    try {
      final token = await AuthService.getToken();
      if (token == null || token.isEmpty) {
        throw Exception('Session token missing. Please re-verify.');
      }

      await _signalSub?.cancel();
      try {
        await _signalChannel?.sink.close();
      } catch (_) {}

      final uri = Uri.parse(_buildSignalUrl(token));
      _signalChannel = WebSocketChannel.connect(uri);
      await _signalChannel!.ready;
      _signalReconnectAttempt = 0;

      _signalPingTimer?.cancel();
      _signalPingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
        _sendSignal({'type': 'ping'});
      });

      _signalSub = _signalChannel!.stream.listen(
        (raw) => _handleSignalMessage(raw),
        onError: (_) {
          _signalChannel = null;
          _scheduleSignalReconnect();
        },
        onDone: () {
          _signalChannel = null;
          // Auto-reconnect signaling silently in background so ICE restarts /
          // opponent reconnects ALWAYS work even after hours in a 24h P2P match!
          _scheduleSignalReconnect();
        },
      );
    } finally {
      _signalConnecting = false;
    }
  }

  void _scheduleSignalReconnect() {
    if (_disposed) return;
    _signalReconnectTimer?.cancel();
    final delaySec = min(10, 1 << min(_signalReconnectAttempt, 3));
    _signalReconnectAttempt++;
    _signalReconnectTimer = Timer(Duration(seconds: delaySec), () {
      if (_disposed) return;
      unawaited(_connectSignaling().catchError((_) {
        _scheduleSignalReconnect();
      }));
    });
  }

  void _sendSignal(Map<String, dynamic> msg) {
    try {
      _signalChannel?.sink.add(jsonEncode(msg));
    } catch (_) {}
  }

  Future<void> _handleSignalMessage(dynamic raw) async {
    if (_disposed) return;
    try {
      final decoded = jsonDecode(raw.toString());
      if (decoded is! Map<String, dynamic>) return;
      final type = decoded['type'];

      if (type == 'pong') return;

      if (type == 'peer_joined') {
        final bool reconnected = decoded['reconnected'] == true;
        opponentEverJoined = true;
        if (reconnected) {
          // Opponent's network came back! Rebuild clean P2P offer & resume match.
          if (mode != TransportMode.livekitCloud) {
            mode = TransportMode.reconnectingP2P;
            _notify();
            await _createPeerConnection();
            _startP2PWatchdog(seconds: 10);
            await _sendOffer(iceRestart: false);
          }
        } else {
          mode = TransportMode.connectingP2P;
          _notify();
          _startP2PWatchdog(seconds: 10);
          await _sendOffer(iceRestart: false);
        }
      } else if (type == 'peer_ready') {
        final bool reconnected = decoded['reconnected'] == true;
        opponentEverJoined = true;
        if (reconnected && mode != TransportMode.livekitCloud) {
          mode = TransportMode.reconnectingP2P;
          _notify();
          await _createPeerConnection();
          _startP2PWatchdog(seconds: 10);
        } else if (!reconnected) {
          mode = TransportMode.connectingP2P;
          _notify();
          _startP2PWatchdog(seconds: 10);
        }
      } else if (type == 'ice_restart' && !_fallbackStarted && isHost) {
        await _sendOffer(iceRestart: true);
      } else if (type == 'p2p_retry' && isHost) {
        await retryDirectP2P();
      } else if (type == 'offer' && !_fallbackStarted) {
        final sdp = decoded['sdp'] as String?;
        if (sdp == null) return;
        if (_pc == null) {
          await _createPeerConnection();
        }
        await _pc!.setRemoteDescription(rtc.RTCSessionDescription(sdp, 'offer'));
        _remoteDescSet = true;
        await _flushPendingIce();
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        _sendSignal({'type': 'answer', 'sdp': answer.sdp});
      } else if (type == 'answer' && !_fallbackStarted) {
        final sdp = decoded['sdp'] as String?;
        if (sdp == null || _pc == null) return;
        await _pc!
            .setRemoteDescription(rtc.RTCSessionDescription(sdp, 'answer'));
        _remoteDescSet = true;
        await _flushPendingIce();
      } else if (type == 'ice' && !_fallbackStarted) {
        final candStr = decoded['candidate'] as String?;
        if (candStr == null) return;
        final cand = rtc.RTCIceCandidate(
          candStr,
          decoded['sdpMid'] as String?,
          (decoded['sdpMLineIndex'] as num?)?.toInt(),
        );
        if (_remoteDescSet && _pc != null) {
          await _pc!.addCandidate(cand);
        } else {
          _pendingIce.add(cand);
        }
      } else if (type == 'fallback_livekit') {
        if (canUseLiveKit) {
          await _switchToLiveKitFallback('peer_requested', notifyPeer: false);
        } else {
          onNotice(
            'Opponent tried LiveKit fallback, but Direct P2P is locked — retrying P2P...',
          );
          unawaited(retryDirectP2P());
        }
      } else if (type == 'spectator_count') {
        final cnt = (decoded['count'] as num?)?.toInt() ?? 0;
        final maxS = (decoded['max_spectators'] as num?)?.toInt();
        spectatorCount = cnt;
        if (maxS != null && maxS > 0) {
          maxSpectators = maxS;
        }
        onSpectatorCountChanged?.call(cnt);
        _notify();
      } else if (type == 'spectator_sync_request') {
        onSpectatorSyncRequested?.call();
      } else if (type == 'promoted_to_host') {
        await _becomeWaitingHost(newHostColor: decoded['color'] as String?);
      } else if (type == 'peer_disconnected') {
        final grace = (decoded['grace_seconds'] as num?)?.toInt() ??
            defaultDisconnectGraceSeconds;
        // Recoverable drop: ONLY pause if our direct P2P data/media channel
        // is also disconnected! (If P2P is still alive, ignore WS hiccup!)
        if (mode != TransportMode.livekitCloud &&
            !(_p2pIceConnected && _p2pDataOpen)) {
          _markTemporarilyPaused(
            'Opponent disconnected — waiting for reconnect...',
            graceSeconds: grace,
          );
        }
      } else if (type == 'peer_left') {
        if (mode != TransportMode.livekitCloud) {
          _handleIntentionalOpponentLeave();
        }
      }
    } catch (_) {}
  }

  Future<void> _sendOffer({bool iceRestart = false}) async {
    if (_pc == null || _fallbackStarted) return;
    final offer = iceRestart
        ? await _pc!.createOffer({'iceRestart': true})
        : await _pc!.createOffer();
    await _pc!.setLocalDescription(offer);
    _sendSignal({'type': 'offer', 'sdp': offer.sdp});
  }

  Future<void> _flushPendingIce() async {
    if (_pc == null) return;
    for (final c in _pendingIce) {
      try {
        await _pc!.addCandidate(c);
      } catch (_) {}
    }
    _pendingIce.clear();
  }

  void _startP2PWatchdog({int seconds = 10}) {
    _p2pWatchdog?.cancel();
    _p2pWatchdog = Timer(Duration(seconds: seconds), () {
      if (_disposed || _fallbackStarted) return;
      if (!(_p2pIceConnected && _p2pDataOpen)) {
        unawaited(_attemptP2PRecovery('p2p_timeout'));
      }
    });
  }

  void _clearRemoteMedia() {
    _remoteAudioTracks.clear();
    _remoteVideoTracks.clear();
    _remoteVideoStream = null;
    _remoteAudioStream = null;
    if (_renderersInitialized) {
      _remoteRenderer.srcObject = null;
      _remoteAudioRenderer.srcObject = null;
    }
  }

  Future<void> _disposePeerConnectionOnly() async {
    try {
      await _dc?.close();
    } catch (_) {}
    _dc = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
    _clearRemoteMedia();
  }

  Future<void> _teardownP2P() async {
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();
    await _disposePeerConnectionOnly();
    if (_localStream != null) {
      for (final t in _localStream!.getTracks()) {
        try {
          await t.stop();
        } catch (_) {}
      }
      try {
        await _localStream!.dispose();
      } catch (_) {}
      _localStream = null;
    }
    if (_renderersInitialized) {
      _localRenderer.srcObject = null;
    }
  }

  Future<void> _teardownLiveKit() async {
    _livekitLimitTimer?.cancel();
    _lkRoom?.removeListener(_syncLiveKitTracks);
    _lkRoom?.localParticipant?.removeListener(_syncLiveKitTracks);
    try {
      await _lkListener?.dispose();
    } catch (_) {}
    _lkListener = null;
    try {
      await _lkRoom?.disconnect();
    } catch (_) {}
    _lkRoom = null;
    _lkLocalVideoTrack = null;
    _lkRemoteVideoTrack = null;
  }

  Future<void> _switchToLiveKitFallback(
    String reason, {
    required bool notifyPeer,
  }) async {
    if (_fallbackStarted || _disposed) return;

    if (forceP2P) {
      _markTemporarilyPaused(
        'Direct P2P Only is enabled — retrying P2P connection...',
      );
      _schedulePeriodicP2PRetry();
      return;
    }
    if (!livekitAvailable || livekitQuotaExhausted) {
      _markTemporarilyPaused(
        livekitQuotaExhausted
            ? '10-minute LiveKit relay limit reached — retrying Direct P2P...'
            : 'Direct P2P blocked by firewall — retrying P2P...',
      );
      _schedulePeriodicP2PRetry();
      return;
    }

    _fallbackStarted = true;
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();

    if (notifyPeer) {
      _sendSignal({'type': 'fallback_livekit', 'reason': reason});
    }

    mode = TransportMode.switchingToLiveKit;
    onNotice(
      'Direct P2P blocked — switching to 10-minute LiveKit Relay...',
    );
    _notify();

    await _teardownP2P();

    try {
      final headers = await AuthService.authHeaders();
      final resp = await http
          .post(
            Uri.parse('${AppConfig.backendUrl}/api/session/fallback'),
            headers: headers,
            body: jsonEncode({'room_id': roomId, 'role': role}),
          )
          .timeout(const Duration(seconds: 12));

      if (resp.statusCode == 410) {
        livekitQuotaExhausted = true;
        _fallbackStarted = false;
        onNotice('LiveKit 10-minute relay quota used — returning to Direct P2P.');
        await retryDirectP2P();
        return;
      }
      if (resp.statusCode == 403) {
        forceP2P = true;
        _fallbackStarted = false;
        onNotice('Room is Direct P2P Only — retrying Direct P2P.');
        await retryDirectP2P();
        return;
      }
      if (resp.statusCode != 200) {
        throw Exception('Fallback server error (${resp.statusCode})');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final livekitUrl =
          AppConfig.formatLiveKitUrl(data['livekit_url'] as String);
      final token = data['token'] as String;
      final serverExpMs = (data['expires_at_ms'] as num?)?.toInt();
      final maxSec =
          (data['max_duration_seconds'] as num?)?.toInt() ?? livekitMaxSeconds;
      livekitMaxSeconds = maxSec;
      _livekitExpiresAtMs = serverExpMs ??
          (DateTime.now().millisecondsSinceEpoch + maxSec * 1000);
      _livekitOneMinWarned = false;

      _lkRoom = lk.Room();
      _lkListener = _lkRoom!.createListener();
      _lkListener!
        ..on<lk.ParticipantConnectedEvent>((_) {
          _cancelDisconnectGraceTimer();
          final wasPaused = opponentTemporarilyDisconnected;
          opponentConnected = true;
          opponentTemporarilyDisconnected = false;
          disconnectTimedOut = false;
          pauseReason = null;
          opponentEverJoined = true;
          unawaited(_flushPendingOutbound());
          if (wasPaused) onOpponentResumed?.call();
          onPeerReady?.call();
          _notify();
        })
        ..on<lk.TrackSubscribedEvent>((event) {
          _cancelDisconnectGraceTimer();
          final wasPaused = opponentTemporarilyDisconnected;
          opponentConnected = true;
          opponentTemporarilyDisconnected = false;
          disconnectTimedOut = false;
          pauseReason = null;
          opponentEverJoined = true;
          if (event.track is lk.RemoteVideoTrack) {
            _lkRemoteVideoTrack = event.track as lk.RemoteVideoTrack;
            _notify();
          } else if (event.track is lk.RemoteAudioTrack && opponentAudioMuted) {
            event.publication.unsubscribe();
          }
          if (wasPaused) onOpponentResumed?.call();
        })
        ..on<lk.TrackUnsubscribedEvent>((event) {
          if (event.track is lk.RemoteVideoTrack &&
              _lkRemoteVideoTrack == event.track) {
            _lkRemoteVideoTrack = null;
            _notify();
          }
        })
        ..on<lk.ParticipantDisconnectedEvent>((_) {
          _lkRemoteVideoTrack = null;
          // Pause and allow reconnect instead of hard exit!
          _markTemporarilyPaused(
            'Opponent disconnected from relay — game paused waiting for reconnect...',
          );
        })
        ..on<lk.DataReceivedEvent>((event) {
          try {
            final decoded = jsonDecode(utf8.decode(event.data));
            if (decoded is Map<String, dynamic>) {
              if (decoded['type'] == 'leave') {
                _handleIntentionalOpponentLeave();
                return;
              }
              onDataReceived(decoded);
            }
          } catch (_) {}
        });

      await _lkRoom!.connect(livekitUrl, token);
      if (_lkRoom!.remoteParticipants.isNotEmpty) {
        opponentConnected = true;
        opponentTemporarilyDisconnected = false;
        pauseReason = null;
        opponentEverJoined = true;
      }

      if (cameraOn) {
        try {
          await _lkRoom!.localParticipant?.setCameraEnabled(true);
        } catch (_) {
          cameraOn = false;
        }
      }
      if (!micMuted) {
        try {
          await _lkRoom!.localParticipant?.setMicrophoneEnabled(true);
        } catch (_) {
          micMuted = true;
        }
      }

      _lkRoom!.addListener(_syncLiveKitTracks);
      _lkRoom!.localParticipant?.addListener(_syncLiveKitTracks);
      _syncLiveKitTracks();

      mode = TransportMode.livekitCloud;
      isReady = true;
      _startLiveKitCountdownTimer();
      onNotice(
        'Connected via LiveKit Relay (10-minute free-tier cap). Tap "Retry P2P" anytime for 24h free!',
      );
      unawaited(_flushPendingOutbound());
      if (opponentConnected) {
        onOpponentResumed?.call();
        onPeerReady?.call();
      }
      _notify();
    } catch (e) {
      if (_disposed) return;
      _fallbackStarted = false;
      _markTemporarilyPaused('Relay failed ($e) — retrying Direct P2P...');
      _schedulePeriodicP2PRetry();
    }
  }

  void _startLiveKitCountdownTimer() {
    _livekitLimitTimer?.cancel();
    _livekitLimitTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (_disposed || mode != TransportMode.livekitCloud) {
        _livekitLimitTimer?.cancel();
        return;
      }
      final rem = livekitRemainingSeconds ?? 0;
      if (rem <= 60 && rem > 0 && !_livekitOneMinWarned) {
        _livekitOneMinWarned = true;
        onNotice(
          'LiveKit 10-minute relay ends in 1:00 — switching back to Direct P2P next.',
        );
      }
      if (rem <= 0) {
        _livekitLimitTimer?.cancel();
        livekitQuotaExhausted = true;
        _markTemporarilyPaused(
          '10-minute LiveKit relay cap reached — reconnecting via Direct P2P...',
        );
        onLiveKitExpired?.call();
        unawaited(retryDirectP2P());
        return;
      }
      _notify();
    });
  }

  void _syncLiveKitTracks() {
    if (_disposed) return;
    final opponent = _lkRoom?.remoteParticipants.values.firstOrNull;
    final remotePub = opponent?.videoTrackPublications.firstOrNull;
    _lkRemoteVideoTrack = remotePub?.track as lk.VideoTrack?;
    final localPub =
        _lkRoom?.localParticipant?.videoTrackPublications.firstOrNull;
    _lkLocalVideoTrack = localPub?.track as lk.VideoTrack?;
    _notify();
  }

  Future<void> _flushPendingOutbound() async {
    if (_disposed || _pendingOutbound.isEmpty) return;
    final queued = List<String>.from(_pendingOutbound);
    _pendingOutbound.clear();
    for (final text in queued) {
      final sent = await _sendRaw(text);
      if (!sent && _pendingOutbound.length < 32) {
        _pendingOutbound.add(text);
      }
    }
  }

  Future<bool> _sendRaw(String text) async {
    if (mode == TransportMode.livekitCloud) {
      final lp = _lkRoom?.localParticipant;
      if (lp != null) {
        try {
          await lp.publishData(utf8.encode(text), reliable: true);
          return true;
        } catch (_) {
          return false;
        }
      }
      return false;
    }

    if (_dc != null &&
        _dc!.state == rtc.RTCDataChannelState.RTCDataChannelOpen) {
      try {
        await _dc!.send(rtc.RTCDataChannelMessage(text));
        return true;
      } catch (_) {
        return false;
      }
    }
    return false;
  }

  Future<bool> sendData(Map<String, dynamic> data) async {
    final text = jsonEncode(data);
    final sent = await _sendRaw(text);
    if (!sent && _pendingOutbound.length < 32) {
      final type = data['type'];
      if (type == 'move' ||
          type == 'action' ||
          type == 'sync_state' ||
          type == 'sync_request') {
        _pendingOutbound.add(text);
      }
    }
    return sent;
  }

  /// Forwards a tiny read-only board/clock snapshot over `/ws/signal` ONLY when
  /// 1..3 spectators are actively watching (100% no-op when spectatorCount == 0!).
  void publishSpectatorState(Map<String, dynamic> state, {bool force = false}) {
    if (_disposed) return;
    if (!force && spectatorCount <= 0) return;
    _sendSignal({
      'type': 'spectator_state',
      ...state,
    });
  }

  /// Sends an explicit intentional leave signal before disposing so the opponent
  /// knows you left voluntarily (rather than suffering a temporary network drop).
  Future<void> leaveGracefully() async {
    try {
      await _sendRaw(jsonEncode({'type': 'leave'}));
    } catch (_) {}
    _sendSignal({'type': 'leave'});
    await Future.delayed(const Duration(milliseconds: 120));
  }

  Future<void> setMicrophoneMuted(bool mute) async {
    if (mode == TransportMode.livekitCloud) {
      try {
        await _lkRoom?.localParticipant?.setMicrophoneEnabled(!mute);
        micMuted = mute;
      } catch (_) {
        onError('Microphone unavailable or permission denied.');
      }
      _notify();
      return;
    }

    if (_localStream != null && _localStream!.getAudioTracks().isNotEmpty) {
      for (final track in _localStream!.getAudioTracks()) {
        track.enabled = !mute;
      }
      micMuted = mute;
      if (!mute) await _configureNativeAudioRoute();
    } else if (!mute) {
      // Acquire microphone dynamically if player started muted!
      try {
        final granted = await _requestMobilePermissions();
        if (!granted) throw Exception('Permission denied');
        final audioStream = await rtc.navigator.mediaDevices
            .getUserMedia({'audio': _voiceAudioConstraints(), 'video': false});
        final audioTrack = audioStream.getAudioTracks().firstOrNull;
        if (audioTrack != null) {
          _localStream ??= audioStream;
          if (_localStream != audioStream) {
            await _localStream!.addTrack(audioTrack);
          }
          if (_pc != null) {
            await _pc!.addTrack(audioTrack, _localStream!);
            if (isHost) {
              await _sendOffer(iceRestart: false);
            } else {
              _sendSignal({'type': 'ice_restart', 'reason': 'audio_added'});
            }
          }
          await _configureNativeAudioRoute();
          micMuted = false;
        }
      } catch (_) {
        onError('Microphone not available in this session.');
      }
    } else {
      micMuted = true;
    }
    _notify();
  }

  Future<void> setCameraEnabled(bool enable) async {
    if (mode == TransportMode.livekitCloud) {
      try {
        await _lkRoom?.localParticipant?.setCameraEnabled(enable);
        cameraOn = enable;
        _syncLiveKitTracks();
      } catch (_) {
        onError('Camera unavailable or permission denied.');
      }
      _notify();
      return;
    }

    if (_localStream != null && _localStream!.getVideoTracks().isNotEmpty) {
      for (final track in _localStream!.getVideoTracks()) {
        track.enabled = enable;
      }
      cameraOn = enable;
    } else if (enable) {
      try {
        final granted = await _requestMobilePermissions();
        if (!granted) throw Exception('Permission denied');
        final vidStream = await rtc.navigator.mediaDevices
            .getUserMedia({'audio': false, 'video': _videoConstraints()});
        final vidTrack = vidStream.getVideoTracks().firstOrNull;
        if (vidTrack != null) {
          _localStream ??= vidStream;
          if (_localStream != vidStream) {
            await _localStream!.addTrack(vidTrack);
          }
          if (_renderersInitialized) {
            _localRenderer.srcObject = _localStream;
          }
          if (_pc != null) {
            await _pc!.addTrack(vidTrack, _localStream!);
            if (isHost) {
              await _sendOffer(iceRestart: false);
            } else {
              _sendSignal({'type': 'ice_restart', 'reason': 'video_added'});
            }
          }
          cameraOn = true;
        }
      } catch (_) {
        onError('Camera not available in this session.');
      }
    } else {
      cameraOn = false;
    }
    _notify();
  }

  void setOpponentAudioMuted(bool mute) {
    opponentAudioMuted = mute;
    if (mode == TransportMode.livekitCloud) {
      final opponent = _lkRoom?.remoteParticipants.values.firstOrNull;
      if (opponent != null) {
        for (final pub in opponent.audioTrackPublications) {
          if (mute) {
            pub.unsubscribe();
          } else {
            pub.subscribe();
          }
        }
      }
    } else {
      _applyOpponentAudioMuteToP2P();
    }
    _notify();
  }

  void _applyOpponentAudioMuteToP2P() {
    for (final track in _remoteAudioTracks) {
      track.enabled = !opponentAudioMuted;
      if (!kIsWeb) {
        unawaited(
          rtc.Helper.setVolume(opponentAudioMuted ? 0.0 : 1.0, track)
              .catchError((_) {}),
        );
      }
    }
  }

  void _notify() {
    if (!_disposed) {
      onStateChanged();
    }
  }

  Future<void> dispose() async {
    _disposed = true;
    _p2pWatchdog?.cancel();
    _p2pRetryTimer?.cancel();
    _livekitLimitTimer?.cancel();
    _cancelDisconnectGraceTimer();
    _signalPingTimer?.cancel();
    _signalReconnectTimer?.cancel();
    await _signalSub?.cancel();
    try {
      await _signalChannel?.sink.close();
    } catch (_) {}
    await _teardownP2P();
    await _teardownLiveKit();

    if (_renderersInitialized) {
      try {
        await _localRenderer.dispose();
        await _remoteRenderer.dispose();
        await _remoteAudioRenderer.dispose();
      } catch (_) {}
    }
  }
}
