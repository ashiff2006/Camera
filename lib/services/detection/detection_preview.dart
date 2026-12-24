import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import 'detection_box.dart';

/// Live camera preview with a green box around every detected person.
class DetectionPreview extends StatelessWidget {
  const DetectionPreview({
    super.key,
    required this.renderer,
    required this.boxes,
  });

  final RTCVideoRenderer renderer;
  final ValueNotifier<List<DetectionBox>> boxes;

  @override
  Widget build(BuildContext context) {
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720, maxHeight: 420),
        child: ValueListenableBuilder<RTCVideoValue>(
          valueListenable: renderer,
          builder: (context, video, _) {
            final ratio = video.aspectRatio > 0 ? video.aspectRatio : 4 / 3;
            return AspectRatio(
              aspectRatio: ratio,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    RTCVideoView(
                      renderer,
                      objectFit:
                          RTCVideoViewObjectFit.RTCVideoViewObjectFitContain,
                    ),
                    ValueListenableBuilder<List<DetectionBox>>(
                      valueListenable: boxes,
                      builder: (context, list, _) => LayoutBuilder(
                        builder: (context, c) => Stack(
                          children: [
                            for (var i = 0; i < list.length; i++)
                              AnimatedPositioned(
                                key: ValueKey(i),
                                duration: const Duration(milliseconds: 350),
                                curve: Curves.easeOut,
                                left: list[i].rect.left * c.maxWidth,
                                top: list[i].rect.top * c.maxHeight,
                                width: list[i].rect.width * c.maxWidth,
                                height: list[i].rect.height * c.maxHeight,
                                child: _BoxFrame(label: list[i].label),
                              ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            );
          },
        ),
      ),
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
        border: Border.all(color: Colors.greenAccent, width: 3),
      ),
      child: Align(
        alignment: Alignment.topLeft,
        child: Container(
          color: Colors.greenAccent,
          padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
          child: Text(
            label,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Colors.black,
              fontSize: 11,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
      ),
    );
  }
}