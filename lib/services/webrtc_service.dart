import 'dart:async';
import 'dart:convert';

import 'detection/detection_box.dart';
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:uuid/uuid.dart';

/// Signaling lives at /devices/{deviceId}/signaling/room with two
/// subcollections: callerCandidates (Owner) and calleeCandidates (Camera).
///
/// TURN values are supplied at runtime, for example with --dart-define. No
/// credential is stored in the application source.
class WebRTCService {
  static Map<String, dynamic> get _config {
    final turnUrls = const String.fromEnvironment('TURN_URLS');
    final turnUsername = const String.fromEnvironment('TURN_USERNAME');
    final turnCredential = const String.fromEnvironment('TURN_CREDENTIAL');
    final servers = <Map<String, dynamic>>[
      {
        'urls': ['stun:stun.l.google.com:19302', 'stun:stun1.l.google.com:19302'],
      },
    ];
    if (turnUrls.isNotEmpty &&
        turnUsername.isNotEmpty &&
        turnCredential.isNotEmpty) {
      servers.add({
        'urls': turnUrls.split(',').map((url) => url.trim()).toList(),
        'username': turnUsername,
        'credential': turnCredential,
      });
    }
    return {'sdpSemantics': 'unified-plan', 'iceServers': servers};
  }

  final _firestore = FirebaseFirestore.instance;
  final _uuid = const Uuid();

  RTCPeerConnection? _pc;
  RTCVideoRenderer? _remoteRenderer;
  StreamSubscription<DocumentSnapshot<Map<String, dynamic>>>? _roomSub;
  final List<StreamSubscription<QuerySnapshot<Map<String, dynamic>>>> _peerSubs =
      [];
  String? _sessionId;
  bool _answering = false;

  ValueListenable<List<DetectionBox>>? detectionSource;
  Timer? _detectionTimer;
  List<DetectionBox>? _lastBoxes;
  bool _wasStrong = false;
  bool _confirmed = false;

  final ValueNotifier<RTCPeerConnectionState?> connectionState =
      ValueNotifier(null);
  final ValueNotifier<RTCIceConnectionState?> iceConnectionState =
      ValueNotifier(null);
  final ValueNotifier<String> debugInfo = ValueNotifier('');

  void _dbg(String message) {
    debugPrint('[webrtc] $message');
    final lines = [...debugInfo.value.split('\n'), message]
        .where((line) => line.isNotEmpty)
        .toList();
    debugInfo.value =
        lines.skip(lines.length > 10 ? lines.length - 10 : 0).join('\n');
  }

  DocumentReference<Map<String, dynamic>> _room(String deviceId) =>
      _firestore.collection('devices').doc(deviceId).collection('signaling').doc('room');

  CollectionReference<Map<String, dynamic>> _candidates(
    String deviceId,
    String side,
  ) =>
      _room(deviceId).collection(side == 'caller' ? 'callerCandidates' : 'calleeCandidates');

  Future<void> createOffer(
    String deviceId,
    RTCVideoRenderer remoteRenderer,
  ) async {
    await _closePeer();
    await _roomSub?.cancel();
    _remoteRenderer = remoteRenderer;
    final sessionId = _uuid.v4();
    _sessionId = sessionId;
    await _ensureRoomAvailable(deviceId);

    final pc = await createPeerConnection(_config);
    _pc = pc;
    _wireConnectionDiagnostics(pc, sessionId);
    pc.onIceCandidate = (candidate) {
      if (_pc != pc || candidate.candidate == null) return;
      unawaited(_writeCandidate(deviceId, 'caller', sessionId, candidate));
    };
    pc.onTrack = (event) async {
      _dbg('track kind=${event.track.kind} streams=${event.streams.length}');
      if (event.track.kind != 'video' || _pc != pc) return;
      final stream = event.streams.isNotEmpty
          ? event.streams.first
          : await _streamForTrack(event.track);
      if (_pc == pc) {
        remoteRenderer.srcObject = stream;
        _dbg('video frame source attached');
      }
    };
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeVideo,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );
    await pc.addTransceiver(
      kind: RTCRtpMediaType.RTCRtpMediaTypeAudio,
      init: RTCRtpTransceiverInit(direction: TransceiverDirection.RecvOnly),
    );

    final offer = await pc.createOffer();
    await pc.setLocalDescription(offer);
    await _room(deviceId).set({
      'sessionId': sessionId,
      'offer': offer.toMap(),
      'createdAt': FieldValue.serverTimestamp(),
    });
    _dbg('offer published session=$sessionId');

    var answerApplied = false;
    _roomSub = _room(deviceId).snapshots().listen((snap) async {
      final data = snap.data();
      final answer = data?['answer'];
      if (answerApplied ||
          data?['sessionId'] != sessionId ||
          answer is! Map<String, dynamic> ||
          _pc != pc) {
        return;
      }
      answerApplied = true;
      await pc.setRemoteDescription(
        RTCSessionDescription(answer['sdp'] as String?, answer['type'] as String?),
      );
      if (_pc == pc) {
        _dbg('answer applied session=$sessionId');
        _listenCandidates(pc, _candidates(deviceId, 'callee'), sessionId);
      }
    }, onError: (Object error) => _dbg('room listener error: $error'));
  }

  Future<void> answerCall(String deviceId, MediaStream localStream) async {
    await _roomSub?.cancel();
    await _closePeer();
    _roomSub = _room(deviceId).snapshots().listen((snap) async {
      final data = snap.data();
      final offer = data?['offer'];
      final sessionId = data?['sessionId'];
      if (data == null && _pc != null && !_answering) {
        _dbg('signaling room ended; closing camera peer');
        await _closePeer();
        return;
      }
      if (offer is! Map<String, dynamic> ||
          sessionId is! String ||
          data?['answer'] != null ||
          _answering) {
        return;
      }
      _answering = true;
      try {
        await _closePeer();
        await _handleOffer(deviceId, localStream, offer, sessionId);
      } catch (error) {
        _dbg('answer failed: $error');
        await _closePeer();
      } finally {
        _answering = false;
      }
    }, onError: (Object error) => _dbg('camera room error: $error'));
  }

  Future<void> _handleOffer(
    String deviceId,
    MediaStream localStream,
    Map<String, dynamic> offer,
    String sessionId,
  ) async {
    final pc = await createPeerConnection(_config);
    _pc = pc;
    _sessionId = sessionId;
    _wireConnectionDiagnostics(pc, sessionId);
    pc.onIceCandidate = (candidate) {
      if (_pc != pc || candidate.candidate == null) return;
      unawaited(_writeCandidate(deviceId, 'callee', sessionId, candidate));
    };
    pc.onDataChannel = (channel) {
      if (_pc != pc || channel.label != 'detections') return;
      _detectionTimer?.cancel();
      _detectionTimer = Timer.periodic(
        const Duration(milliseconds: 500),
        (_) => unawaited(_sendDetections(channel)),
      );
    };
    await pc.setRemoteDescription(
      RTCSessionDescription(offer['sdp'] as String?, offer['type'] as String?),
    );
    for (final track in localStream.getTracks()) {
      await pc.addTrack(track, localStream);
    }
    final answer = await pc.createAnswer();
    await pc.setLocalDescription(answer);
    await _room(deviceId).update({
      'sessionId': sessionId,
      'answer': answer.toMap(),
    });
    _dbg('answer published session=$sessionId');
    _listenCandidates(pc, _candidates(deviceId, 'caller'), sessionId);
  }

  Future<void> _sendDetections(RTCDataChannel channel) async {
    final boxes = detectionSource?.value ?? const <DetectionBox>[];
    if (!identical(boxes, _lastBoxes)) {
      final strong = boxes.any((b) => b.score >= 0.55);
      _confirmed = strong && _wasStrong;
      _wasStrong = strong;
      _lastBoxes = boxes;
    }
    try {
      await channel.send(RTCDataChannelMessage(jsonEncode({
        'boxes': [
          for (final b in boxes)
            {
              'l': b.rect.left,
              't': b.rect.top,
              'r': b.rect.right,
              'b': b.rect.bottom,
              'c': b.label == 'Face' || (_confirmed && b.score >= 0.55),
                            'a': b.animal,
            },
        ],
      })));
    } catch (_) {
      // Channel not open yet, or already closed.
    }
  }

  void _wireConnectionDiagnostics(RTCPeerConnection pc, String sessionId) {
    pc.onConnectionState = (state) {
      if (_pc != pc) return;
      connectionState.value = state;
      _dbg('peer state=$state session=$sessionId');
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateConnected) {
        unawaited(_logInboundStats(pc));
      }
      if (state == RTCPeerConnectionState.RTCPeerConnectionStateFailed ||
          state == RTCPeerConnectionState.RTCPeerConnectionStateClosed) {
        unawaited(_closePeer());
      }
    };
    pc.onIceConnectionState = (state) {
      if (_pc != pc) return;
      iceConnectionState.value = state;
      _dbg('ice state=$state session=$sessionId');
    };
  }

  Future<void> _writeCandidate(
    String deviceId,
    String side,
    String sessionId,
    RTCIceCandidate candidate,
  ) async {
    try {
      await _candidates(deviceId, side).add({
        ...candidate.toMap(),
        'sessionId': sessionId,
      });
    } catch (error) {
      _dbg('ICE write failed: $error');
    }
  }

  void _listenCandidates(
    RTCPeerConnection pc,
    CollectionReference<Map<String, dynamic>> collection,
    String sessionId,
  ) {
    final sub = collection.snapshots().listen((snap) async {
      for (final change in snap.docChanges) {
        final data = change.doc.data();
        if (change.type != DocumentChangeType.added ||
            data?['sessionId'] != sessionId ||
            _pc != pc) {
          continue;
        }
        try {
          await pc.addCandidate(RTCIceCandidate(
            data?['candidate'] as String?,
            data?['sdpMid'] as String?,
            (data?['sdpMLineIndex'] as num?)?.toInt(),
          ));
        } catch (error) {
          _dbg('ICE candidate rejected: $error');
        }
      }
    }, onError: (Object error) => _dbg('ICE listener error: $error'));
    _peerSubs.add(sub);
  }

  Future<MediaStream> _streamForTrack(MediaStreamTrack track) async {
    final stream = await createLocalMediaStream('remote_video');
    await stream.addTrack(track);
    return stream;
  }

  Future<void> endCall(String deviceId) async {
    final sessionId = _sessionId;
    await _roomSub?.cancel();
    _roomSub = null;
    await _closePeer();
    final renderer = _remoteRenderer;
    _remoteRenderer = null;
    if (renderer != null) {
      renderer.srcObject = null;
      try {
        await renderer.dispose();
      } catch (error) {
        _dbg('renderer dispose failed: $error');
      }
    }
    await _clearRoomIfOwned(deviceId, sessionId);
    _sessionId = null;
  }

  Future<void> _closePeer() async {
    for (final sub in _peerSubs) {
      await sub.cancel();
    }
    _peerSubs.clear();
    _detectionTimer?.cancel();
    final pc = _pc;
    _pc = null;
    if (pc != null) {
      try {
        await pc.close();
        await pc.dispose();
      } catch (error) {
        _dbg('peer dispose failed: $error');
      }
    }
  }

  Future<void> _logInboundStats(RTCPeerConnection pc) async {
    if (_pc != pc) return;
    try {
      final stats = await pc.getStats();
      for (final report in stats) {
        if (report.type == 'inbound-rtp') {
          _dbg('inbound ${report.values['kind'] ?? report.values['mediaType']} '
              'bytes=${report.values['bytesReceived']} '
              'frames=${report.values['framesDecoded']}');
        }
      }
    } catch (error) {
      _dbg('stats failed: $error');
    }
  }

  Future<void> _clearRoomIfOwned(String deviceId, String? sessionId) async {
    final room = _room(deviceId);
    final snapshot = await room.get();
    final current = snapshot.data()?['sessionId'];
    if (sessionId != null && current != sessionId) {
      _dbg('skip room cleanup; session is no longer owner');
      return;
    }
    final batch = _firestore.batch();
    for (final side in ['caller', 'callee']) {
      final candidates = await _candidates(deviceId, side).get();
      for (final doc in candidates.docs) {
        if (sessionId == null || doc.data()['sessionId'] == sessionId) {
          batch.delete(doc.reference);
        }
      }
    }
    if (sessionId == null || current == sessionId) batch.delete(room);
    await batch.commit();
  }

  Future<void> _ensureRoomAvailable(String deviceId) async {
    // One Owner per camera, so any existing room is a leftover from a dead or
    // previous session. Clear it instead of refusing to start.
    try {
      final snapshot = await _room(deviceId).get();
      _dbg('room exists=${snapshot.exists}');
      if (snapshot.exists) {
        await _clearRoomIfOwned(deviceId, null); // null = clear everything
        _dbg('stale room cleared');
      }
    } catch (error) {
      _dbg('ensureRoomAvailable FAILED: $error');
      rethrow;
    }
  }
}
