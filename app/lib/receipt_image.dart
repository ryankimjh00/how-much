import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

/// 표시할 사진과 픽셀 크기를 반환한다. 보정된 사진이 있으면 OCR 좌표를 맞추기 위해 그 사진을 사용한다.
Future<({Uint8List bytes, ui.Size size})> loadReceiptPhoto(
  String path, {
  Uint8List? photoBytes,
}) async {
  final bytes = photoBytes ?? await File(path).readAsBytes();
  final codec = await ui.instantiateImageCodec(bytes);
  ui.Image? image;
  try {
    image = (await codec.getNextFrame()).image;
    return (
      bytes: bytes,
      size: ui.Size(image.width.toDouble(), image.height.toDouble()),
    );
  } finally {
    // 크기를 확인하려고 만든 이미지와 디코더는 성공·실패 모두 정리한다.
    // 반환값에는 사진 바이트와 크기만 담기므로 임시 이미지를 해제해도 화면에서 사용할 수 있다.
    image?.dispose();
    codec.dispose();
  }
}

/// 긴 가로 글줄 세 개 이상이 일치할 때만 작은 기울기(라디안)를 반환한다.
double estimateReceiptTilt(Iterable<List<ui.Offset>> lines) {
  final angles = <double>[];
  for (final points in lines) {
    if (points.length != 4 ||
        points.any((point) => !point.dx.isFinite || !point.dy.isFinite)) {
      continue;
    }
    final edge = points[1] - points[0];
    final height = (points[3] - points[0]).distance;
    if (edge.dx <= 0 || height <= 0 || edge.distance < height * 3) {
      continue;
    }
    final angle = math.atan2(edge.dy, edge.dx);
    if (angle.abs() <= 12 * math.pi / 180) angles.add(angle);
  }
  if (angles.length < 3) return 0;
  angles.sort();
  final middle = angles[angles.length ~/ 2];
  final consistent = angles
      .where((angle) => (angle - middle).abs() <= 2 * math.pi / 180)
      .toList();
  if (consistent.length < 3 || consistent.length < angles.length * .6) {
    return 0;
  }
  final angle = consistent[consistent.length ~/ 2];
  return angle.abs() < .5 * math.pi / 180 ? 0 : angle;
}

/// 긴 변 1600px를 목표로 최대 3배 확대하고 선택적 기울기를 원본에서 함께 보정한다.
Future<({Uint8List bytes, ui.Size size})> prepareReceiptPhoto(
  Uint8List bytes, {
  double angle = 0,
}) async {
  if (!angle.isFinite || angle.abs() > 12 * math.pi / 180) {
    throw const FormatException('보정할 기울기가 올바르지 않아요.');
  }
  final codec = await ui.instantiateImageCodec(bytes);
  ui.Image? source;
  ui.Picture? picture;
  ui.Image? corrected;
  try {
    source = (await codec.getNextFrame()).image;
    final scale = (1600 / math.max(source.width, source.height)).clamp(
      1.0,
      3.0,
    );
    if (scale == 1 && angle == 0) {
      return (
        bytes: bytes,
        size: ui.Size(source.width.toDouble(), source.height.toDouble()),
      );
    }
    final width = source.width * scale;
    final height = source.height * scale;
    final cosine = math.cos(angle).abs();
    final sine = math.sin(angle).abs();
    final outputWidth = (width * cosine + height * sine).ceil();
    final outputHeight = (height * cosine + width * sine).ceil();
    final recorder = ui.PictureRecorder();
    final canvas = ui.Canvas(recorder);
    // 확대와 회전을 원본에서 한 번에 처리해 같은 픽셀을 두 번 보간하지 않는다.
    canvas.drawColor(const ui.Color(0xffffffff), ui.BlendMode.src);
    canvas.translate(outputWidth / 2, outputHeight / 2);
    canvas.rotate(-angle);
    canvas.drawImageRect(
      source,
      ui.Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
      ui.Rect.fromLTWH(-width / 2, -height / 2, width, height),
      ui.Paint()..filterQuality = ui.FilterQuality.high,
    );
    picture = recorder.endRecording();
    corrected = await picture.toImage(outputWidth, outputHeight);
    final data = await corrected.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw const FormatException('영수증 보정 사진을 만들지 못했어요.');
    }
    return (
      bytes: data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      size: ui.Size(outputWidth.toDouble(), outputHeight.toDouble()),
    );
  } finally {
    corrected?.dispose();
    picture?.dispose();
    source?.dispose();
    codec.dispose();
  }
}

/// 화면에 사용한 사진의 지정 좌표만 자른다. 부분 OCR에는 추가 확대·대비·회전을 적용하지 않는다.
Future<Uint8List> cropReceiptRegion(Uint8List bytes, ui.Rect bounds) async {
  if (!bounds.isFinite || bounds.isEmpty) {
    throw const FormatException('사진 안의 영역을 선택해주세요.');
  }
  final codec = await ui.instantiateImageCodec(bytes);
  ui.Image? source;
  try {
    source = (await codec.getNextFrame()).image;
    return await cropDecodedReceiptRegion(source, bounds);
  } finally {
    source?.dispose();
    codec.dispose();
  }
}

/// 디코딩된 사진에서 기존과 같은 좌표·픽셀로 자른다. 원본 이미지의 수명은 호출자가 관리한다.
Future<Uint8List> cropDecodedReceiptRegion(
  ui.Image source,
  ui.Rect bounds,
) async {
  if (!bounds.isFinite || bounds.isEmpty) {
    throw const FormatException('사진 안의 영역을 선택해주세요.');
  }
  ui.Picture? picture;
  ui.Image? cropped;
  try {
    final clipped = bounds.intersect(
      ui.Rect.fromLTWH(0, 0, source.width.toDouble(), source.height.toDouble()),
    );
    if (clipped.isEmpty) {
      throw const FormatException('사진 안의 영역을 선택해주세요.');
    }
    final rect = ui.Rect.fromLTRB(
      clipped.left.floorToDouble(),
      clipped.top.floorToDouble(),
      clipped.right.ceilToDouble(),
      clipped.bottom.ceilToDouble(),
    );
    final recorder = ui.PictureRecorder();
    ui.Canvas(recorder).drawImageRect(
      source,
      rect,
      ui.Rect.fromLTWH(0, 0, rect.width, rect.height),
      ui.Paint(),
    );
    picture = recorder.endRecording();
    cropped = await picture.toImage(rect.width.toInt(), rect.height.toInt());
    final data = await cropped.toByteData(format: ui.ImageByteFormat.png);
    if (data == null) {
      throw const FormatException('선택 영역을 읽지 못했어요.');
    }
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  } finally {
    cropped?.dispose();
    picture?.dispose();
  }
}
