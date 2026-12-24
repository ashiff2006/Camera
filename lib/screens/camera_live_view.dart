import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import '../models/device_model.dart';
import '../services/detection/animal_rules.dart';
import '../services/detection/detection_box.dart';

/// Full-screen camera view: live video with person boxes, and the important
/// details floating on a top bar and a bottom bar.
class CameraLiveView extends StatelessWidget {
  const CameraLiveView({
    super.key,
    required this.device,
    required this.renderer,
    required this.hasStream,
    required this.boxes,
    required this.humanOn,
    required this.animalOn,
    required this.status,
    required this.onLogout,
    this.debugStatus,
  });

  final DeviceModel device;
  final RTCVideoRenderer renderer;
  final bool hasStream;
  final ValueNotifier<List<DetectionBox>> boxes;
  final bool humanOn;
  final bool animalOn;
  final String? status;
  final VoidCallback onLogout;
  final ValueNotifier<String>? debugStatus;

  static String _short(String id) => id.length <= 8 ? id : id.substring(0, 8);

  @override
  Widget build(BuildContext context) {
    final ownerId = device.ownerId ?? '';
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          if (hasStream)
            _VideoWithBoxes(renderer: renderer, boxes: boxes)
          else
            const Center(child: CircularProgressIndicator()),

          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _OverlayBar(
              top: true,
              child: Row(
                children: [
                  const Icon(Icons.circle, color: Colors.redAccent, size: 12),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text(
                          'LIVE  •  Paired with Owner',
                          style: TextStyle(
                            color: Colors.white,
                            fontSize: 16,
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                        Text(
                          'Owner ${_short(ownerId)}  •  Device ${_short(device.id)}',
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 12,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: 'Log out',
                    onPressed: onLogout,
                    icon: const Icon(Icons.logout, color: Colors.white),
                  ),
                ],
              ),
            ),
          ),

          Positioned(
            bottom: 0,
            left: 0,
            right: 0,
            child: _OverlayBar(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  ValueListenableBuilder<List<DetectionBox>>(
                    valueListenable: boxes,
                    builder: (context, list, _) => Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 12,
                        vertical: 6,
                      ),
                      decoration: BoxDecoration(
                        color: list.isEmpty
                            ? Colors.black54
                            : Colors.red.shade700,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Text(
                        kIsWeb
                            ? 'Detection runs on Android only'
                            : detectionSummary(
                                humanOn: humanOn,
                                animalOn: animalOn,
                                humanSeen: list.any((b) => b.animal == null),
                                animals: {
                                  for (final b in list) ?b.animal,
                                },
                              ),
                        style: const TextStyle(
                          color: Colors.white,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ),
                  if (status != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      status!,
                      style: const TextStyle(color: Colors.white, fontSize: 14),
                    ),
                  ],
                  if (debugStatus != null)
                    ValueListenableBuilder<String>(
                      valueListenable: debugStatus!,
                      builder: (context, v, _) => Padding(
                        padding: const EdgeInsets.only(top: 4),
                        child: Text(
                          v,
                          style: const TextStyle(
                            color: Colors.white60,
                            fontSize: 11,
                            fontFamily: 'monospace',
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _OverlayBar extends StatelessWidget {
  const _OverlayBar({required this.top, required this.child});

  final bool top;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: top ? Alignment.topCenter : Alignment.bottomCenter,
          end: top ? Alignment.bottomCenter : Alignment.topCenter,
          colors: const [Color(0xCC000000), Color(0x00000000)],
        ),
      ),
      child: SafeArea(
        top: top,
        bottom: !top,
        child: Padding(
          padding: EdgeInsets.fromLTRB(16, top ? 8 : 28, 16, top ? 28 : 12),
          child: child,
        ),
      ),
    );
  }
}

class _VideoWithBoxes extends StatelessWidget {
  const _VideoWithBoxes({required this.renderer, required this.boxes});

  final RTCVideoRenderer renderer;
  final ValueNotifier<List<DetectionBox>> boxes;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<RTCVideoValue>(
      valueListenable: renderer,
      builder: (context, video, _) {
        final ratio = video.aspectRatio > 0 ? video.aspectRatio : 16 / 9;
        return LayoutBuilder(
          builder: (context, c) {
            var dispW = c.maxWidth;
            var dispH = c.maxWidth / ratio;
            if (dispH < c.maxHeight) {
              dispH = c.maxHeight;
              dispW = c.maxHeight * ratio;
            }
            final dx = (c.maxWidth - dispW) / 2;
            final dy = (c.maxHeight - dispH) / 2;
            return ClipRect(
              child: Stack(
                children: [
                  Positioned.fill(
                    child: RTCVideoView(
                      renderer,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    ),
                  ),
                  Positioned.fill(
                    child: ValueListenableBuilder<List<DetectionBox>>(
                      valueListenable: boxes,
                      builder: (context, list, _) => Stack(
                        children: [
                          for (var i = 0; i < list.length; i++)
                            AnimatedPositioned(
                              key: ValueKey(i),
                              duration: const Duration(milliseconds: 350),
                              curve: Curves.easeOut,
                              left: dx + list[i].rect.left * dispW,
                              top: dy + list[i].rect.top * dispH,
                              width: list[i].rect.width * dispW,
                              height: list[i].rect.height * dispH,
                              child: _BoxFrame(label: list[i].label),
                            ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }
}

class _BoxFrame extends StatelessWidget {
  const _BoxFrame({required this.label});

  final String label;

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        border: Border.all(color: Colors.red, width: 3),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: Container(
          color: Colors.red,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}
