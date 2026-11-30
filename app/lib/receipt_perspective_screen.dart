import 'dart:typed_data';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'receipt_perspective.dart';

/// 원본 사진 위에서 자동 모서리를 확인·조정하고 적용한 사진만 반환한다. 뒤로 가면 취소한다.
class ReceiptPerspectiveScreen extends StatefulWidget {
  const ReceiptPerspectiveScreen({super.key, required this.bytes});
  final Uint8List bytes;
  @override
  State<ReceiptPerspectiveScreen> createState() =>
      _ReceiptPerspectiveScreenState();
}

class _ReceiptPerspectiveScreenState extends State<ReceiptPerspectiveScreen> {
  ui.Size? _size;
  List<Offset> _corners = [];
  bool _busy = true;
  String? _error;
  @override
  void initState() {
    super.initState();
    _detect();
  }

  List<Offset> _fullCorners(ui.Size size) => [
    Offset.zero,
    Offset(size.width - 1, 0),
    Offset(size.width - 1, size.height - 1),
    Offset(0, size.height - 1),
  ];
  Future<void> _detect() async {
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final result = await findReceiptCorners(widget.bytes);
      if (!mounted) return;
      setState(() {
        _size = result.size;
        _corners = result.corners ?? _fullCorners(result.size);
        _error = result.corners == null ? '모서리를 직접 맞춰주세요.' : null;
      });
    } catch (_) {
      if (mounted) {
        setState(() => _error = '사진을 열지 못했어요. 원본으로 진행할 수 있어요.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() async {
    if (_busy || _size == null) return;
    if (!validReceiptCorners(_corners, _size!)) {
      setState(() => _error = '네 모서리가 교차하지 않도록 맞춰주세요.');
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final bytes = await correctReceiptPerspective(
        widget.bytes,
        List.of(_corners),
      );
      if (mounted) Navigator.pop(context, bytes);
    } catch (_) {
      if (mounted) {
        setState(() => _error = '보정하지 못했어요. 영역을 다시 맞추거나 원본으로 진행해주세요.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_busy,
    child: Scaffold(
      appBar: AppBar(title: const Text('영수증 모양 보정')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: _size == null
                  ? Center(
                      child: _busy
                          ? const CircularProgressIndicator()
                          : const Icon(Icons.broken_image_outlined),
                    )
                  : LayoutBuilder(
                      builder: (context, constraints) {
                        final fitted = applyBoxFit(
                          BoxFit.contain,
                          _size!,
                          Size(
                            constraints.maxWidth - 48,
                            constraints.maxHeight - 48,
                          ),
                        ).destination;
                        return Center(
                          child: SizedBox(
                            width: fitted.width,
                            height: fitted.height,
                            child: Stack(
                              clipBehavior: Clip.none,
                              children: [
                                Positioned.fill(
                                  child: Image.memory(
                                    widget.bytes,
                                    fit: BoxFit.fill,
                                  ),
                                ),
                                Positioned.fill(
                                  child: IgnorePointer(
                                    child: CustomPaint(
                                      painter: _CornersPainter(
                                        _corners,
                                        _size!,
                                      ),
                                    ),
                                  ),
                                ),
                                for (var index = 0; index < 4; index++)
                                  Positioned(
                                    left:
                                        _corners[index].dx /
                                            _size!.width *
                                            fitted.width -
                                        22,
                                    top:
                                        _corners[index].dy /
                                            _size!.height *
                                            fitted.height -
                                        22,
                                    child: GestureDetector(
                                      key: ValueKey(
                                        'perspective-corner-$index',
                                      ),
                                      behavior: HitTestBehavior.opaque,
                                      onPanUpdate: _busy
                                          ? null
                                          : (details) => setState(() {
                                              final point =
                                                  _corners[index] +
                                                  Offset(
                                                    details.delta.dx *
                                                        _size!.width /
                                                        fitted.width,
                                                    details.delta.dy *
                                                        _size!.height /
                                                        fitted.height,
                                                  );
                                              _corners[index] = Offset(
                                                point.dx.clamp(
                                                  0,
                                                  _size!.width - 1,
                                                ),
                                                point.dy.clamp(
                                                  0,
                                                  _size!.height - 1,
                                                ),
                                              );
                                              _error = null;
                                            }),
                                      child: Container(
                                        width: 44,
                                        height: 44,
                                        decoration: BoxDecoration(
                                          color: AppColors.surface,
                                          shape: BoxShape.circle,
                                          border: Border.all(
                                            color: AppColors.primary,
                                            width: 2,
                                          ),
                                        ),
                                        child: Icon(
                                          Icons.open_with,
                                          color: AppColors.primary,
                                          size: 24,
                                        ),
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
            if (_error != null)
              Padding(padding: const EdgeInsets.all(8), child: Text(_error!)),
            if (_busy) const LinearProgressIndicator(),
            Padding(
              padding: const EdgeInsets.all(12),
              child: Wrap(
                spacing: 8,
                runSpacing: 8,
                alignment: WrapAlignment.center,
                children: [
                  TextButton(
                    onPressed: _busy ? null : _detect,
                    child: const Text('자동 찾기'),
                  ),
                  TextButton(
                    onPressed: _busy
                        ? null
                        : () => Navigator.pop(context, widget.bytes),
                    child: const Text('원본 사용'),
                  ),
                  FilledButton(
                    onPressed: _busy || _size == null ? null : _apply,
                    child: const Text('보정 적용'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    ),
  );
}

class _CornersPainter extends CustomPainter {
  _CornersPainter(this.corners, this.photoSize);
  final List<Offset> corners;
  final ui.Size photoSize;
  @override
  void paint(Canvas canvas, Size size) {
    final path = Path();
    for (var index = 0; index < corners.length; index++) {
      final point = Offset(
        corners[index].dx / photoSize.width * size.width,
        corners[index].dy / photoSize.height * size.height,
      );
      if (index == 0) {
        path.moveTo(point.dx, point.dy);
      } else {
        path.lineTo(point.dx, point.dy);
      }
    }
    path.close();
    canvas.drawPath(
      path,
      Paint()
        ..color = AppColors.primary
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.5,
    );
  }

  @override
  bool shouldRepaint(covariant _CornersPainter oldDelegate) => true;
}
