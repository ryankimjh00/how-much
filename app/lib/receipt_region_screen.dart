import 'receipt_image.dart';
import 'receipt_region_retry.dart';
import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'app_theme.dart';
import 'design_widgets.dart';
import 'ocr_service.dart';

/// 적용된 원본 사진 좌표와 검증된 입력값이다. 취소하면 결과를 반환하지 않는다.
class ReceiptRegionValue {
  const ReceiptRegionValue(this.bounds, this.text);
  final Rect bounds;
  final String text;
}

/// 상품명·수량·금액 영역을 사본에서 편집한다. OCR 콜백은 실제 서비스와 실패 테스트에 같은 계약을 사용한다.
class ReceiptRegionScreen extends StatefulWidget {
  const ReceiptRegionScreen({
    super.key,
    required this.photoPath,
    this.photoBytes,
    required this.label,
    this.initialBounds,
    this.initialText = '',
    this.numeric = false,
    this.quantity = false,
    this.date = false,
    this.recognize,
  });
  final Uint8List? photoBytes;
  final String photoPath;
  final String label;
  final Rect? initialBounds;
  final String initialText;
  final bool numeric;
  final bool quantity;
  final bool date;
  final Future<String> Function(Uint8List, Rect)? recognize;
  @override
  State<ReceiptRegionScreen> createState() => _ReceiptRegionScreenState();
}

class _ReceiptRegionScreenState extends State<ReceiptRegionScreen> {
  final _transform = TransformationController();
  final _viewport = GlobalKey();
  final _form = GlobalKey<FormState>();
  late final _text = TextEditingController(text: widget.initialText);
  Uint8List? _bytes;
  Size? _size;
  Rect? _bounds;
  Rect? _dragBounds;
  Offset? _dragPoint;
  String _notice = '';
  bool _reading = false;
  bool _loadFailed = false;
  int _revision = 0;
  int _attempts = 0;
  bool _recognitionBusy = false;
  Rect? _retryBounds;
  Rect? _readingBounds;
  final _candidates = <ReceiptRegionCandidate>[];
  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _revision++;
    _text.dispose();
    _transform.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      // 전달받은 표시 사진의 크기를 사용해야 이동·크기 조절한 박스가 OCR 좌표와 맞는다.
      // 읽기 실패 처리는 아래 catch에서 이 화면의 기존 안내 방식으로 처리한다.
      final photo = await loadReceiptPhoto(
        widget.photoPath,
        photoBytes: widget.photoBytes,
      );
      if (!mounted) return;
      final bytes = photo.bytes;
      final size = photo.size;
      setState(() {
        _bytes = bytes;
        _size = size;
        if (widget.initialBounds != null && widget.initialBounds!.isFinite) {
          _bounds = _clamp(widget.initialBounds!);
        }
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _bounds == null || _viewport.currentContext == null) {
          return;
        }
        final viewport =
            _viewport.currentContext!.findRenderObject()! as RenderBox;
        final scale = viewport.size.width / size.width;
        final offset = (_bounds!.center.dy * scale - viewport.size.height / 2)
            .clamp(
              0.0,
              math.max(0.0, size.height * scale - viewport.size.height),
            );
        _transform.value = Matrix4.translationValues(0, -offset.toDouble(), 0);
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _loadFailed = true;
          _notice = '사진을 열지 못했어요. 이전 화면에서 직접 입력해주세요.';
        });
      }
    }
  }

  Rect _clamp(Rect rect) {
    final size = _size!;
    final width = rect.width
        .clamp(math.min(2.0, size.width), size.width)
        .toDouble();
    final height = rect.height
        .clamp(math.min(2.0, size.height), size.height)
        .toDouble();
    return Rect.fromLTWH(
      rect.left.clamp(0.0, size.width - width).toDouble(),
      rect.top.clamp(0.0, size.height - height).toDouble(),
      width,
      height,
    );
  }

  // 확대하거나 옮긴 사진에서 손잡이를 끌어도 영역은 원본 픽셀 좌표로 계산한다.
  Offset _sourcePoint(Offset global) {
    final viewport = _viewport.currentContext!.findRenderObject()! as RenderBox;
    return _transform.toScene(viewport.globalToLocal(global)) /
        (viewport.size.width / _size!.width);
  }

  void _change(Rect bounds) {
    setState(() {
      _bounds = _clamp(bounds);
      _revision++;
      _reading = false;
      _readingBounds = null;
      _retryBounds = null;
      _attempts = 0;
      _candidates.clear();
      _text.clear();
      _notice = '영역이 바뀌었어요. 다시 읽거나 직접 입력해주세요.';
    });
  }

  void _dragStart(DragStartDetails details) {
    _dragBounds = _bounds;
    _dragPoint = _sourcePoint(details.globalPosition);
  }

  void _dragUpdate(DragUpdateDetails details, [int? corner]) {
    if (_dragBounds == null || _dragPoint == null) return;
    final delta = _sourcePoint(details.globalPosition) - _dragPoint!;
    final bounds = _dragBounds!;
    if (corner == null) {
      _change(bounds.shift(delta));
      return;
    }
    final left = corner.isEven
        ? (bounds.left + delta.dx).clamp(0.0, bounds.right - 2).toDouble()
        : bounds.left;
    final right = corner.isOdd
        ? (bounds.right + delta.dx)
              .clamp(bounds.left + 2, _size!.width)
              .toDouble()
        : bounds.right;
    final top = corner < 2
        ? (bounds.top + delta.dy).clamp(0.0, bounds.bottom - 2).toDouble()
        : bounds.top;
    final bottom = corner >= 2
        ? (bounds.bottom + delta.dy)
              .clamp(bounds.top + 2, _size!.height)
              .toDouble()
        : bounds.bottom;
    _change(Rect.fromLTRB(left, top, right, bottom));
  }

  String? _validate(String? input) => receiptRegionValueError(
    input ?? '',
    numeric: widget.numeric,
    quantity: widget.quantity,
    date: widget.date,
  );

  void _chooseCandidate(ReceiptRegionCandidate candidate) {
    setState(() {
      _bounds = candidate.bounds;
      _text.text = candidate.text;
    });
  }

  Future<void> _read() async {
    if (_recognitionBusy || _bounds == null || _bytes == null) {
      return;
    }
    final revision = ++_revision;
    final base = _retryBounds ??= _bounds!;
    final firstAttempt = _attempts;
    setState(() {
      _recognitionBusy = true;
      _reading = true;
      _candidates.clear();
      _text.clear();
      _notice = '$_attempts회 인식 · 성공 0회';
    });
    try {
      final result = await readReceiptRegionRepeatedly(
        photoBytes: _bytes!,
        photoSize: _size!,
        bounds: base,
        recognize: widget.recognize ?? OcrService().recognizeRegion,
        isCurrent: () => mounted && revision == _revision,
        numeric: widget.numeric,
        quantity: widget.quantity,
        date: widget.date,
        firstAttempt: firstAttempt,
        onAttempt: (bounds, attempts, successes) {
          setState(() {
            _readingBounds = bounds;
            _attempts = firstAttempt + attempts;
            _notice = '$_attempts회 인식 · 성공 $successes회';
          });
        },
      );
      if (!mounted || revision != _revision || result == null) {
        return;
      }
      setState(() {
        _readingBounds = null;
        _candidates.addAll(result.candidates);
        if (result.candidates.isNotEmpty) {
          _bounds = result.candidates.first.bounds;
          _text.text = result.candidates.first.text;
        }
        // 실패한 이전 숫자는 복원하지 않고 이번에 실제로 읽힌 후보만 제시한다.
        _notice = result.candidates.isEmpty
            ? '$_attempts회 인식 · 읽지 못했어요. 다시 읽거나 직접 입력해주세요.'
            : '$_attempts회 인식 · 성공 ${result.successes}회';
      });
    } finally {
      if (mounted) {
        setState(() {
          _recognitionBusy = false;
          if (revision == _revision) _reading = false;
        });
      }
    }
  }

  List<ReceiptRegionCandidate> get _rankedCandidates =>
      _candidates.take(3).toList();

  Widget _photo() => LayoutBuilder(
    builder: (context, constraints) {
      final scale = constraints.maxWidth / _size!.width;
      final displayBounds = _readingBounds ?? _bounds;
      final rect = displayBounds == null
          ? null
          : Rect.fromLTRB(
              displayBounds.left * scale,
              displayBounds.top * scale,
              displayBounds.right * scale,
              displayBounds.bottom * scale,
            );
      return ClipRect(
        child: SizedBox.expand(
          key: _viewport,
          child: Stack(
            children: [
              InteractiveViewer(
                key: const ValueKey('region-photo'),
                transformationController: _transform,
                constrained: false,
                alignment: Alignment.topLeft,
                minScale: 1,
                maxScale: 6,
                child: GestureDetector(
                  key: const ValueKey('region-canvas'),
                  behavior: HitTestBehavior.opaque,
                  onTapUp: (details) {
                    final point = _sourcePoint(details.globalPosition);
                    _change(
                      Rect.fromCenter(
                        center: point,
                        width:
                            _bounds?.width ??
                            _size!.width * (widget.numeric ? .1 : .35),
                        height: _bounds?.height ?? _size!.width * .06,
                      ),
                    );
                  },
                  child: SizedBox(
                    width: constraints.maxWidth,
                    height: _size!.height * scale,
                    child: Image.memory(_bytes!, fit: BoxFit.fill),
                  ),
                ),
              ),
              // 이유: 이동 손잡이는 사진 확대 제스처와 경쟁하지 않는 별도 레이어로 표시한다.
              AnimatedBuilder(
                animation: _transform,
                builder: (context, child) {
                  // 긴 사진을 이동해도 화면에 보이는 손잡이의 터치 영역이 사진 밖으로 잘리지 않게 한다.
                  final screenRect = rect == null
                      ? null
                      : MatrixUtils.transformRect(_transform.value, rect);
                  return Stack(
                    clipBehavior: Clip.none,
                    children: [
                      if (screenRect != null) ...[
                        Positioned.fromRect(
                          rect: screenRect,
                          child: GestureDetector(
                            key: const ValueKey('region-box'),
                            behavior: HitTestBehavior.opaque,
                            onPanStart: _dragStart,
                            onPanUpdate: _dragUpdate,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.green.withValues(alpha: .05),
                                border: Border.all(
                                  color: Colors.green,
                                  width: 1,
                                ),
                              ),
                            ),
                          ),
                        ),
                        for (var corner = 0; corner < 4; corner++)
                          Positioned(
                            // 작은 수량 영역에서도 손잡이끼리 겹치지 않도록 모서리 바깥에 둔다.
                            left: corner.isEven
                                ? screenRect.left - 28
                                : screenRect.right,
                            top: corner < 2
                                ? screenRect.top - 28
                                : screenRect.bottom,
                            child: GestureDetector(
                              key: ValueKey('region-handle-$corner'),
                              behavior: HitTestBehavior.opaque,
                              onPanStart: _dragStart,
                              onPanUpdate: (details) =>
                                  _dragUpdate(details, corner),
                              // 사진 위에서도 보이는 불투명 배경과 테두리를 사용하고 작은 박스의 글자는 가리지 않는다.
                              child: SizedBox(
                                width: 28,
                                height: 28,
                                child: DecoratedBox(
                                  decoration: BoxDecoration(
                                    color: AppColors.surface,
                                    border: Border.all(
                                      color: AppColors.primary,
                                      width: 2,
                                    ),
                                    borderRadius: BorderRadius.circular(4),
                                    boxShadow: const [
                                      BoxShadow(
                                        color: Colors.black26,
                                        blurRadius: 3,
                                        offset: Offset(0, 1),
                                      ),
                                    ],
                                  ),
                                  child: const Icon(
                                    Icons.open_in_full,
                                    size: 16,
                                    color: AppColors.primary,
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ],
                  );
                },
              ),
            ],
          ),
        ),
      );
    },
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(
      leading: const DesignBackButton(),
      title: Text('${widget.label} 영역'),
    ),
    body: SafeArea(
      child: Column(
        children: [
          Expanded(
            flex: 3,
            child: _loadFailed
                ? Center(child: Text(_notice))
                : _size == null
                ? const Center(child: CircularProgressIndicator())
                : _photo(),
          ),
          Flexible(
            flex: 2,
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(16),
              child: Form(
                key: _form,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (_notice.isNotEmpty) Text(_notice),
                    if (!_reading && _candidates.isNotEmpty)
                      Wrap(
                        spacing: 8,
                        children: [
                          for (final candidate in _rankedCandidates)
                            OutlinedButton(
                              key: ValueKey(
                                'region-candidate-${_rankedCandidates.indexOf(candidate)}',
                              ),
                              onPressed: () => _chooseCandidate(candidate),
                              child: Text(
                                '${candidate.text} (${candidate.hits}회)',
                              ),
                            ),
                        ],
                      ),
                    TextFormField(
                      key: const ValueKey('region-value'),
                      controller: _text,
                      enabled: !_reading,
                      validator: _validate,
                      keyboardType: widget.numeric
                          ? TextInputType.number
                          : TextInputType.text,
                      decoration: InputDecoration(labelText: widget.label),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton(
                            onPressed: _bounds == null || _recognitionBusy
                                ? null
                                : _read,
                            child: Text(_reading ? '읽는 중…' : '영역 다시 읽기'),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: FilledButton(
                            onPressed: _bounds == null || _reading
                                ? null
                                : () {
                                    if (_form.currentState!.validate()) {
                                      Navigator.pop(
                                        context,
                                        ReceiptRegionValue(
                                          _bounds!,
                                          widget.date
                                              ? receiptRegionDate(_text.text)!
                                              : _text.text.trim(),
                                        ),
                                      );
                                    }
                                  },
                            child: const Text('적용'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        ],
      ),
    ),
  );
}
