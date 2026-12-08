import 'dart:async';
import 'dart:convert';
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
  switchingToLiveKit,
  livekitCloud,
}

/// Hybrid 1v1 WebRTC transport for Chess Stream Arena:
///   1. Attempts direct peer-to-peer WebRTC (free STUN + lightweight /ws/signal relay) first.
///   2. If ICE fails or P2P cannot punch through NAT within 8 seconds, automatically coordinates
///      both players to switch seamlessly to LiveKit Cloud SFU/TURN via POST /api/session/fallback.
class MatchTransport {
  final String roomId;
  final bool isHost;
  final bool livekitAvailable;
  final VoidCallback onStateChanged;
  final ValueChanged<Map<String, dynamic>> onDataReceived;
  final ValueChanged<String> onNotice;
  final ValueChanged<String> onError;
  final VoidCallback onOpponentLeft;
  final VoidCallback? onPeerReady;

  TransportMode mode = TransportMode.waitingForPeer;
  bool isReady = false;
  bool opponentConnected = false;
  bool opponentEverJoined = false;
  bool cameraOn = true;
  bool micMuted = false;
  bool opponentAudioMuted = false;
  String? fatalError;

  // Queues critical chess/action packets during brief P2P -> LiveKit handovers.
  final List<String> _pendingOutbound = [];

  // Signaling WebSocket
  WebSocketChannel? _signalChannel;
  StreamSubscription? _signalSub;
  Timer? _signalPingTimer;
  Timer? _p2pWatchdog;

  // Direct P2P WebRTC state
  rtc.RTCPeerConnection? _pc;
  rtc.RTCDataChannel? _dc;
  rtc.MediaStream? _localStream;
  rtc.MediaStream? _remoteStream;
  final rtc.RTCVideoRenderer _localRenderer = rtc.RTCVideoRenderer();
  final rtc.RTCVideoRenderer _remoteRenderer = rtc.RTCVideoRenderer();
  bool _renderersInitialized = false;
  bool _remoteDescSet = false;
  final List<rtc.RTCIceCandidate> _pendingIce = [];
  bool _p2pIceConnected = false;
  bool _p2pDataOpen = false;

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
    required bool startCameraOff,
    required bool startMuted,
    required this.onStateChanged,
    required this.onDataReceived,
    required this.onNotice,
    required this.onError,
    required this.onOpponentLeft,
    this.onPeerReady,
  }) {
    cameraOn = !startCameraOff;
    micMuted = startMuted;
  }

  String get role => isHost ? 'host' : 'joiner';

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
    return _remoteStream != null && _remoteStream!.getVideoTracks().isNotEmpty;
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
        return 'Waiting...';
      case TransportMode.connectingP2P:
        return 'Connecting P2P...';
      case TransportMode.p2pDirect:
        return 'Direct P2P';
      case TransportMode.switchingToLiveKit:
        return 'Switching to Relay...';
      case TransportMode.livekitCloud:
        return 'LiveKit Relay';
    }
  }

  Future<void> start() async {
    try {
      await _localRenderer.initialize();
      await _remoteRenderer.initialize();
      _renderersInitialized = true;

      await _initLocalP2PMedia();
      await _createPeerConnection();
      await _connectSignaling();

      isReady = true;
      _notify();
    } catch (e) {
      if (_disposed) return;
      if (livekitAvailable) {
        await _switchToLiveKitFallback('p2p_init_failed', notifyPeer: false);
      } else {
        fatalError = 'Failed to initialize match connection: $e';
        isReady = true;
        _notify();
      }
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

  Future<void> _initLocalP2PMedia() async {
    final bool wantVideo = cameraOn;
    final bool wantAudio = !micMuted;
    if (!wantVideo && !wantAudio) return;

    final granted = await _requestMobilePermissions();
    if (!granted) {
      cameraOn = false;
      micMuted = true;
      onNotice('Camera/Mic unavailable — playing in chess & chat mode.');
      return;
    }

    // Try requested media, degrading gracefully so players without a webcam can still play.
    final attempts = <Map<String, dynamic>>[];
    if (wantVideo && wantAudio) {
      attempts.add({
        'audio': true,
        'video': {'facingMode': 'user', 'width': 640, 'height': 480},
      });
      attempts.add({'audio': true, 'video': false});
      attempts.add({
        'audio': false,
        'video': {'facingMode': 'user', 'width': 640, 'height': 480},
      });
    } else if (wantVideo) {
      attempts.add({
        'audio': false,
        'video': {'facingMode': 'user', 'width': 640, 'height': 480},
      });
    } else if (wantAudio) {
      attempts.add({'audio': true, 'video': false});
    }

    for (final constraints in attempts) {
      try {
        final stream = await rtc.navigator.mediaDevices.getUserMedia(constraints);
        _localStream = stream;
        cameraOn = stream.getVideoTracks().isNotEmpty && wantVideo;
        micMuted = stream.getAudioTracks().isEmpty || !wantAudio;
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
    final config = <String, dynamic>{
      'iceServers': [
        {'urls': 'stun:stun.l.google.com:19302'},
        {'urls': 'stun:stun1.l.google.com:19302'},
        {'urls': 'stun:stun.cloudflare.com:3478'},
      ],
      'sdpSemantics': 'unified-plan',
    };

    final pc = await rtc.createPeerConnection(config);
    _pc = pc;

    bool addedVideo = false;
    bool addedAudio = false;
    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await pc.addTrack(track, _localStream!);
        if (track.kind == 'video') addedVideo = true;
        if (track.kind == 'audio') addedAudio = true;
      }
    }
    // Ensure we can still receive opponent media even when local camera/mic is off.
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
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams.first;
        if (_renderersInitialized) {
          _remoteRenderer.srcObject = _remoteStream;
        }
        _applyOpponentAudioMuteToP2P();
        _notify();
      } else if (event.track.kind == 'audio') {
        event.track.enabled = !opponentAudioMuted;
      }
    };

    pc.onIceConnectionState = (rtc.RTCIceConnectionState state) {
      if (_disposed || _fallbackStarted) return;
      if (state == rtc.RTCIceConnectionState.RTCIceConnectionStateConnected ||
          state == rtc.RTCIceConnectionState.RTCIceConnectionStateCompleted) {
        _p2pIceConnected = true;
        _checkP2PReady();
      } else if (state == rtc.RTCIceConnectionState.RTCIceConnectionStateFailed) {
        unawaited(_switchToLiveKitFallback('ice_failed', notifyPeer: true));
      } else if (state == rtc.RTCIceConnectionState.RTCIceConnectionStateDisconnected) {
        // Give ICE 4 seconds to recover before falling back to LiveKit.
        Timer(const Duration(seconds: 4), () {
          if (_disposed || _fallbackStarted) return;
          if (_pc?.iceConnectionState ==
                  rtc.RTCIceConnectionState.RTCIceConnectionStateDisconnected ||
              _pc?.iceConnectionState ==
                  rtc.RTCIceConnectionState.RTCIceConnectionStateFailed) {
            unawaited(_switchToLiveKitFallback('ice_disconnected', notifyPeer: true));
          }
        });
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

  void _attachDataChannel(rtc.RTCDataChannel dc) {
    _dc = dc;
    dc.onDataChannelState = (rtc.RTCDataChannelState state) {
      if (_disposed || _fallbackStarted) return;
      if (state == rtc.RTCDataChannelState.RTCDataChannelOpen) {
        _p2pDataOpen = true;
        _checkP2PReady();
      }
    };
    dc.onMessage = (rtc.RTCDataChannelMessage msg) {
      if (_disposed) return;
      try {
        final raw = msg.isBinary ? utf8.decode(msg.binary) : msg.text;
        final decoded = jsonDecode(raw);
        if (decoded is Map<String, dynamic>) {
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
      opponentConnected = true;
      opponentEverJoined = true;
      final becameDirect = mode != TransportMode.p2pDirect;
      if (becameDirect) {
        mode = TransportMode.p2pDirect;
        onNotice('Connected directly Peer-to-Peer (zero relay latency).');
      }
      unawaited(_flushPendingOutbound());
      if (becameDirect) {
        onPeerReady?.call();
      }
      _notify();
    }
  }

  String _buildSignalUrl(String token) {
    final base = AppConfig.backendUrl;
    final wsBase = base.startsWith('https://')
        ? base.replaceFirst('https://', 'wss://')
        : base.replaceFirst('http://', 'ws://');
    return '$wsBase/ws/signal?room_id=${Uri.encodeQueryComponent(roomId)}&role=$role&token=${Uri.encodeQueryComponent(token)}';
  }

  Future<void> _connectSignaling() async {
    final token = await AuthService.getToken();
    if (token == null || token.isEmpty) {
      throw Exception('Session token missing. Please re-verify.');
    }

    final uri = Uri.parse(_buildSignalUrl(token));
    _signalChannel = WebSocketChannel.connect(uri);
    await _signalChannel!.ready;

    _signalPingTimer?.cancel();
    _signalPingTimer = Timer.periodic(const Duration(seconds: 20), (_) {
      _sendSignal({'type': 'ping'});
    });

    _signalSub = _signalChannel!.stream.listen(
      (raw) => _handleSignalMessage(raw),
      onError: (_) {
        if (!_disposed && mode != TransportMode.p2pDirect && !_fallbackStarted) {
          unawaited(_switchToLiveKitFallback('signal_error', notifyPeer: false));
        }
      },
      onDone: () {
        // Signaling socket can safely stay quiet once P2P is established.
      },
    );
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
        opponentEverJoined = true;
        mode = TransportMode.connectingP2P;
        _notify();
        _startP2PWatchdog();
        await _sendOffer();
      } else if (type == 'peer_ready') {
        opponentEverJoined = true;
        mode = TransportMode.connectingP2P;
        _notify();
        _startP2PWatchdog();
      } else if (type == 'offer' && !_fallbackStarted) {
        final sdp = decoded['sdp'] as String?;
        if (sdp == null || _pc == null) return;
        await _pc!.setRemoteDescription(rtc.RTCSessionDescription(sdp, 'offer'));
        _remoteDescSet = true;
        await _flushPendingIce();
        final answer = await _pc!.createAnswer();
        await _pc!.setLocalDescription(answer);
        _sendSignal({'type': 'answer', 'sdp': answer.sdp});
      } else if (type == 'answer' && !_fallbackStarted) {
        final sdp = decoded['sdp'] as String?;
        if (sdp == null || _pc == null) return;
        await _pc!.setRemoteDescription(rtc.RTCSessionDescription(sdp, 'answer'));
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
        await _switchToLiveKitFallback('peer_requested', notifyPeer: false);
      } else if (type == 'peer_left') {
        if (mode != TransportMode.livekitCloud) {
          opponentConnected = false;
          _remoteStream = null;
          if (_renderersInitialized) _remoteRenderer.srcObject = null;
          onOpponentLeft();
          _notify();
        }
      }
    } catch (_) {}
  }

  Future<void> _sendOffer() async {
    if (_pc == null || _fallbackStarted) return;
    final offer = await _pc!.createOffer();
    await _pc!.setLocalDescription(offer);
    _sendSignal({'type': 'offer', 'sdp': offer.sdp});
  }

  Future<void> _flushPendingIce() async {
    if (_pc == null) return;
    for (final c in _pendingIce) {
      await _pc!.addCandidate(c);
    }
    _pendingIce.clear();
  }

  void _startP2PWatchdog() {
    _p2pWatchdog?.cancel();
    _p2pWatchdog = Timer(const Duration(seconds: 8), () {
      if (_disposed || _fallbackStarted) return;
      if (!(_p2pIceConnected && _p2pDataOpen)) {
        unawaited(_switchToLiveKitFallback('p2p_timeout', notifyPeer: true));
      }
    });
  }

  Future<void> _teardownP2P() async {
    _p2pWatchdog?.cancel();
    try {
      await _dc?.close();
    } catch (_) {}
    _dc = null;
    try {
      await _pc?.close();
    } catch (_) {}
    _pc = null;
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
    _remoteStream = null;
    if (_renderersInitialized) {
      _localRenderer.srcObject = null;
      _remoteRenderer.srcObject = null;
    }
  }

  Future<void> _switchToLiveKitFallback(String reason, {required bool notifyPeer}) async {
    if (_fallbackStarted || _disposed) return;
    _fallbackStarted = true;
    _p2pWatchdog?.cancel();

    if (notifyPeer) {
      _sendSignal({'type': 'fallback_livekit', 'reason': reason});
    }

    if (!livekitAvailable) {
      onError('Direct P2P was blocked by a network firewall and LiveKit fallback is not configured.');
      _notify();
      return;
    }

    mode = TransportMode.switchingToLiveKit;
    onNotice('Direct P2P blocked by firewall — switching automatically to LiveKit Cloud relay...');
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

      if (resp.statusCode != 200) {
        throw Exception('Fallback server error (${resp.statusCode})');
      }
      final data = jsonDecode(resp.body) as Map<String, dynamic>;
      final livekitUrl = AppConfig.formatLiveKitUrl(data['livekit_url'] as String);
      final token = data['token'] as String;

      _lkRoom = lk.Room();
      _lkListener = _lkRoom!.createListener();
      _lkListener!
        ..on<lk.ParticipantConnectedEvent>((_) {
          opponentConnected = true;
          opponentEverJoined = true;
          unawaited(_flushPendingOutbound());
          onPeerReady?.call();
          _notify();
        })
        ..on<lk.TrackSubscribedEvent>((event) {
          opponentConnected = true;
          opponentEverJoined = true;
          if (event.track is lk.RemoteVideoTrack) {
            _lkRemoteVideoTrack = event.track as lk.RemoteVideoTrack;
            _notify();
          } else if (event.track is lk.RemoteAudioTrack && opponentAudioMuted) {
            event.publication.unsubscribe();
          }
        })
        ..on<lk.TrackUnsubscribedEvent>((event) {
          if (event.track is lk.RemoteVideoTrack && _lkRemoteVideoTrack == event.track) {
            _lkRemoteVideoTrack = null;
            _notify();
          }
        })
        ..on<lk.ParticipantDisconnectedEvent>((_) {
          _lkRemoteVideoTrack = null;
          opponentConnected = false;
          onOpponentLeft();
          _notify();
        })
        ..on<lk.DataReceivedEvent>((event) {
          try {
            final decoded = jsonDecode(utf8.decode(event.data));
            if (decoded is Map<String, dynamic>) {
              onDataReceived(decoded);
            }
          } catch (_) {}
        });

      await _lkRoom!.connect(livekitUrl, token);
      if (_lkRoom!.remoteParticipants.isNotEmpty) {
        opponentConnected = true;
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
      onNotice('Connected via LiveKit Cloud relay.');
      unawaited(_flushPendingOutbound());
      if (opponentConnected) {
        onPeerReady?.call();
      }
      _notify();
    } catch (e) {
      if (_disposed) return;
      fatalError = 'Both P2P and LiveKit Cloud fallback failed: $e';
      isReady = true;
      _notify();
    }
  }

  void _syncLiveKitTracks() {
    if (_disposed) return;
    final opponent = _lkRoom?.remoteParticipants.values.firstOrNull;
    final remotePub = opponent?.videoTrackPublications.firstOrNull;
    _lkRemoteVideoTrack = remotePub?.track as lk.VideoTrack?;
    final localPub = _lkRoom?.localParticipant?.videoTrackPublications.firstOrNull;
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

    if (_dc != null && _dc!.state == rtc.RTCDataChannelState.RTCDataChannelOpen) {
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
      if (type == 'move' || type == 'action' || type == 'sync_state' || type == 'sync_request') {
        _pendingOutbound.add(text);
      }
    }
    return sent;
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
    } else if (!mute) {
      onError('Microphone not available in this session.');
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
      onError('Camera not available in this session.');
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
    if (_remoteStream == null) return;
    for (final track in _remoteStream!.getAudioTracks()) {
      track.enabled = !opponentAudioMuted;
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
    _signalPingTimer?.cancel();
    await _signalSub?.cancel();
    try {
      await _signalChannel?.sink.close();
    } catch (_) {}
    await _teardownP2P();

    _lkRoom?.removeListener(_syncLiveKitTracks);
    _lkRoom?.localParticipant?.removeListener(_syncLiveKitTracks);
    await _lkListener?.dispose();
    try {
      await _lkRoom?.disconnect();
    } catch (_) {}

    if (_renderersInitialized) {
      try {
        await _localRenderer.dispose();
        await _remoteRenderer.dispose();
      } catch (_) {}
    }
  }
}
