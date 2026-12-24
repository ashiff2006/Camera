import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../services/pairing_service.dart';

/// Full-screen QR scanner. Calls [onToken] with the pairing token found in
/// a scanned `aura-pair:v1:` code. Unrelated QR codes are ignored.
class QrScannerView extends StatefulWidget {
  const QrScannerView({
    super.key,
    required this.onToken,
    this.statusMessage,
  });

  /// Should throw [PairingException] (or any error) on failure.
  final Future<void> Function(String token) onToken;
  final String? statusMessage;

  @override
  State<QrScannerView> createState() => _QrScannerViewState();
}

class _QrScannerViewState extends State<QrScannerView> {
  final _controller = MobileScannerController(
    formats: const [BarcodeFormat.qrCode],
    detectionSpeed: DetectionSpeed.noDuplicates,
  );

  bool _busy = false;
  String? _message;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _onDetect(BarcodeCapture capture) async {
    if (_busy) return;

    String? token;
    for (final barcode in capture.barcodes) {
      token = PairingService.extractToken(barcode.rawValue);
      if (token != null) break;
    }
    if (token == null) return;

    setState(() {
      _busy = true;
      _message = 'Pairing…';
    });

    try {
      await widget.onToken(token);
      if (mounted) setState(() => _message = 'Paired!');
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _message = e is PairingException
            ? e.message
            : 'Pairing failed. Please try again.';
      });
      // Pause so the same bad code isn't re-submitted in a tight loop.
      await Future<void>.delayed(const Duration(seconds: 2));
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _controller,
          onDetect: _onDetect,
          errorBuilder: (context, error) => const Center(
            child: Padding(
              padding: EdgeInsets.all(24),
              child: Text(
                'Camera access is required to scan the pairing code.',
                textAlign: TextAlign.center,
              ),
            ),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: 32,
          child: Container(
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
              color: Colors.black.withValues(alpha: .65),
              borderRadius: BorderRadius.circular(14),
            ),
            child: Text(
              _message ??
                  widget.statusMessage ??
                  "Point the camera at the owner's QR code.",
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ],
    );
  }
}
