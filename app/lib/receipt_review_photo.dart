import 'receipt_image.dart';
import 'dart:typed_data';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'receipt_ocr.dart';

/// 원본 사진 좌표로 상품명·금액 박스를 그린다. 확대 제스처는 고정된 사진 안에서만 처리한다.
class ReceiptReviewPhoto extends StatefulWidget {
  const ReceiptReviewPhoto({
    super.key,
    required this.path,
    this.photoBytes,
    required this.regions,
    this.onInteractionChanged,
  });
  final ValueChanged<bool>? onInteractionChanged;
  final Uint8List? photoBytes;
  final String path;
  final List<ReceiptOcrCandidate> regions;
  @override
  State<ReceiptReviewPhoto> createState() => _ReceiptReviewPhotoState();
}

class _ReceiptReviewPhotoState extends State<ReceiptReviewPhoto> {
  // 확대 중 손가락 하나를 먼저 떼도 목록이 움직이지 않도록 마지막 접점까지 기다린다.
  final _transform = TransformationController();
  final _photoPointers = <int>{};
  void _trackPhotoPointer(int pointer, bool down) {
    final wasActive = _photoPointers.isNotEmpty;
    if (down) {
      _photoPointers.add(pointer);
    } else {
      _photoPointers.remove(pointer);
    }
    if (wasActive == _photoPointers.isNotEmpty) {
      return;
    }
    widget.onInteractionChanged?.call(_photoPointers.isNotEmpty);
  }

  @override
  void dispose() {
    _transform.dispose();
    super.dispose();
  }

  Uint8List? _bytes;
  Size? _size;
  bool _failed = false;
  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      // 인식에 사용한 사진 바이트를 우선 읽어 초록 박스와 사진의 좌표 기준을 맞춘다.
      // 사진을 못 읽어도 목록은 수정할 수 있도록 오류 안내는 이 위젯에서 따로 처리한다.
      final photo = await loadReceiptPhoto(
        widget.path,
        photoBytes: widget.photoBytes,
      );
      if (!mounted) return;
      final bytes = photo.bytes;
      final size = photo.size;
      setState(() {
        _bytes = bytes;
        _size = size;
      });
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_failed) {
      return const Center(child: Text('사진을 열지 못했어요. 아래 항목은 수정할 수 있어요.'));
    }
    if (_size == null) {
      return const Center(child: CircularProgressIndicator());
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        // 긴 영수증은 가로폭에 맞춰 초기 배율에서도 세로로 움직일 수 있게 한다.
        final scale = constraints.maxWidth / _size!.width;
        return Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => _trackPhotoPointer(event.pointer, true),
          onPointerUp: (event) => _trackPhotoPointer(event.pointer, false),
          onPointerCancel: (event) => _trackPhotoPointer(event.pointer, false),
          onPointerPanZoomStart: (event) =>
              _trackPhotoPointer(event.pointer, true),
          onPointerPanZoomEnd: (event) =>
              _trackPhotoPointer(event.pointer, false),
          onPointerSignal: (event) => GestureBinding
              .instance
              .pointerSignalResolver
              .register(event, (_) {}),
          child: InteractiveViewer(
            transformationController: _transform,
            constrained: false,
            alignment: Alignment.topLeft,
            minScale: 1,
            maxScale: 6,
            child: SizedBox(
              width: _size!.width * scale,
              height: _size!.height * scale,
              child: Stack(
                children: [
                  Positioned.fill(
                    child: Image.memory(_bytes!, fit: BoxFit.fill),
                  ),
                  for (final region in {
                    for (final region in widget.regions) region.id: region,
                  }.values)
                    Positioned(
                      key: ValueKey('review-region-${region.id}'),
                      left: region.bounds.left * scale,
                      top: region.bounds.top * scale,
                      width: region.bounds.width * scale,
                      height: region.bounds.height * scale,
                      child: IgnorePointer(
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: Colors.green, width: 1),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
