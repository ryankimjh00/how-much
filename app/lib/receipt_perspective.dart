import 'dart:math' as math;
import 'dart:ui' as ui;
import 'package:flutter/foundation.dart';

/// 축소 이미지의 밝은 연결 영역에서 종이 모서리를 추정한다. 불확실하면 null을 반환한다.
List<ui.Offset>? detectReceiptCorners(Uint8List rgba, int width, int height) {
  final visited = Uint8List(width * height);
  List<int> largest = [];
  bool paper(int index) {
    final offset = index * 4;
    final red = rgba[offset];
    final green = rgba[offset + 1];
    final blue = rgba[offset + 2];
    return math.min(red, math.min(green, blue)) > 125 &&
        math.max(red, math.max(green, blue)) -
                math.min(red, math.min(green, blue)) <
            65;
  }

  // 글자 대신 종이의 연속된 밝은 영역을 이용해 배경과 구분한다.
  for (var index = 0; index < visited.length; index++) {
    if (visited[index] != 0 || !paper(index)) continue;
    final queue = <int>[index];
    visited[index] = 1;
    for (var head = 0; head < queue.length; head++) {
      final current = queue[head];
      final x = current % width;
      final y = current ~/ width;
      for (final next in [
        if (x > 0) current - 1,
        if (x + 1 < width) current + 1,
        if (y > 0) current - width,
        if (y + 1 < height) current + width,
      ]) {
        if (visited[next] == 0 && paper(next)) {
          visited[next] = 1;
          queue.add(next);
        }
      }
    }
    if (queue.length > largest.length) largest = queue;
  }
  if (largest.length < width * height * .15) return null;
  ui.Offset extreme(double Function(ui.Offset) score, bool minimum) {
    var best = ui.Offset(
      (largest.first % width).toDouble(),
      (largest.first ~/ width).toDouble(),
    );
    for (final index in largest) {
      final point = ui.Offset(
        (index % width).toDouble(),
        (index ~/ width).toDouble(),
      );
      if (minimum ? score(point) < score(best) : score(point) > score(best)) {
        best = point;
      }
    }
    return best;
  }

  final corners = [
    extreme((p) => p.dx + p.dy, true),
    extreme((p) => p.dx - p.dy, false),
    extreme((p) => p.dx + p.dy, false),
    extreme((p) => p.dx - p.dy, true),
  ];
  return validReceiptCorners(
        corners,
        ui.Size(width.toDouble(), height.toDouble()),
      )
      ? corners
      : null;
}

/// 좌상→우상→우하→좌하의 볼록 사각형만 허용하고 교차·극소 영역을 거부한다.
bool validReceiptCorners(List<ui.Offset> corners, ui.Size size) {
  if (corners.length != 4 ||
      corners.any(
        (p) =>
            !p.dx.isFinite ||
            !p.dy.isFinite ||
            p.dx < 0 ||
            p.dy < 0 ||
            p.dx > size.width - 1 ||
            p.dy > size.height - 1,
      )) {
    return false;
  }
  var area = 0.0;
  for (var index = 0; index < 4; index++) {
    final current = corners[index];
    final next = corners[(index + 1) % 4];
    final following = corners[(index + 2) % 4];
    final first = next - current;
    final second = following - next;
    if (first.dx * second.dy - first.dy * second.dx <= 1 ||
        first.distance < 8) {
      return false;
    }
    area += current.dx * next.dy - next.dx * current.dy;
  }
  return area / 2 >= size.width * size.height * .01;
}

/// 원본을 보존하고 축소 사진에서 찾은 좌표를 원본 좌표로 되돌린다.
Future<({ui.Size size, List<ui.Offset>? corners})> findReceiptCorners(
  Uint8List bytes,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  final scale = math.min(1.0, 400 / math.max(image.width, image.height));
  final width = (image.width * scale).round();
  final height = (image.height * scale).round();
  final recorder = ui.PictureRecorder();
  ui.Canvas(recorder).drawImageRect(
    image,
    ui.Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble()),
    ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    ui.Paint()..filterQuality = ui.FilterQuality.medium,
  );
  final picture = recorder.endRecording();
  final small = await picture.toImage(width, height);
  try {
    final data = await small.toByteData(format: ui.ImageByteFormat.rawRgba);
    final size = ui.Size(image.width.toDouble(), image.height.toDouble());
    final points = await compute(_detectPixels, (
      data!.buffer.asUint8List(),
      width,
      height,
    ));
    return (
      size: size,
      corners: points
          ?.map(
            (p) => ui.Offset(
              p.dx * (image.width - 1) / (width - 1),
              p.dy * (image.height - 1) / (height - 1),
            ),
          )
          .toList(),
    );
  } finally {
    small.dispose();
    picture.dispose();
    image.dispose();
  }
}

List<ui.Offset>? _detectPixels((Uint8List, int, int) input) =>
    detectReceiptCorners(input.$1, input.$2, input.$3);

// 출력→원본의 투영 행렬을 풀어 빈 픽셀이 생기지 않도록 역변환한다.
List<double> _inverseProjection(
  List<ui.Offset> corners,
  int width,
  int height,
) {
  final destinations = [
    ui.Offset.zero,
    ui.Offset(width - 1.0, 0),
    ui.Offset(width - 1.0, height - 1.0),
    ui.Offset(0, height - 1.0),
  ];
  final matrix = <List<double>>[];
  for (var index = 0; index < 4; index++) {
    final x = destinations[index].dx;
    final y = destinations[index].dy;
    final sourceX = corners[index].dx;
    final sourceY = corners[index].dy;
    matrix.add([x, y, 1, 0, 0, 0, -sourceX * x, -sourceX * y, sourceX]);
    matrix.add([0, 0, 0, x, y, 1, -sourceY * x, -sourceY * y, sourceY]);
  }
  for (var column = 0; column < 8; column++) {
    var pivot = column;
    for (var row = column + 1; row < 8; row++) {
      if (matrix[row][column].abs() > matrix[pivot][column].abs()) {
        pivot = row;
      }
    }
    if (matrix[pivot][column].abs() < 1e-10) {
      throw const FormatException('보정 영역을 다시 지정해주세요.');
    }
    final swap = matrix[column];
    matrix[column] = matrix[pivot];
    matrix[pivot] = swap;
    final divisor = matrix[column][column];
    for (var item = column; item <= 8; item++) {
      matrix[column][item] /= divisor;
    }
    for (var row = 0; row < 8; row++) {
      if (row == column) continue;
      final factor = matrix[row][column];
      for (var item = column; item <= 8; item++) {
        matrix[row][item] -= factor * matrix[column][item];
      }
    }
  }
  return [for (final row in matrix) row[8]];
}

/// 원본 사각형을 직사각형으로 보간한다. OCR과 독립된 순수 픽셀 변환이다.
({Uint8List pixels, int width, int height}) warpReceiptPixels(
  Uint8List pixels,
  int sourceWidth,
  int sourceHeight,
  List<ui.Offset> corners,
) {
  if (!validReceiptCorners(
    corners,
    ui.Size(sourceWidth.toDouble(), sourceHeight.toDouble()),
  )) {
    throw const FormatException('네 모서리가 교차하지 않도록 맞춰주세요.');
  }
  final width =
      math
          .max(
            (corners[1] - corners[0]).distance,
            (corners[2] - corners[3]).distance,
          )
          .round() +
      1;
  final height =
      math
          .max(
            (corners[3] - corners[0]).distance,
            (corners[2] - corners[1]).distance,
          )
          .round() +
      1;
  final matrix = _inverseProjection(corners, width, height);
  final output = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      final divisor = matrix[6] * x + matrix[7] * y + 1;
      final sourceX = ((matrix[0] * x + matrix[1] * y + matrix[2]) / divisor)
          .clamp(0.0, sourceWidth - 1.0);
      final sourceY = ((matrix[3] * x + matrix[4] * y + matrix[5]) / divisor)
          .clamp(0.0, sourceHeight - 1.0);
      final left = sourceX.floor();
      final top = sourceY.floor();
      final right = math.min(left + 1, sourceWidth - 1);
      final bottom = math.min(top + 1, sourceHeight - 1);
      final horizontal = sourceX - left;
      final vertical = sourceY - top;
      for (var channel = 0; channel < 4; channel++) {
        final upper =
            pixels[(top * sourceWidth + left) * 4 + channel] *
                (1 - horizontal) +
            pixels[(top * sourceWidth + right) * 4 + channel] * horizontal;
        final lower =
            pixels[(bottom * sourceWidth + left) * 4 + channel] *
                (1 - horizontal) +
            pixels[(bottom * sourceWidth + right) * 4 + channel] * horizontal;
        output[(y * width + x) * 4 + channel] =
            (upper * (1 - vertical) + lower * vertical).round();
      }
    }
  }
  return (pixels: output, width: width, height: height);
}

({Uint8List pixels, int width, int height}) _warpPixels(
  (Uint8List, int, int, List<ui.Offset>) input,
) => warpReceiptPixels(input.$1, input.$2, input.$3, input.$4);

/// 원본을 덮어쓰지 않고 PNG를 반환한다. 무거운 픽셀 연산은 별도 isolate에서 실행한다.
Future<Uint8List> correctReceiptPerspective(
  Uint8List bytes,
  List<ui.Offset> corners,
) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final image = (await codec.getNextFrame()).image;
  codec.dispose();
  late final ({Uint8List pixels, int width, int height}) warped;
  try {
    final data = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
    warped = await compute(_warpPixels, (
      data!.buffer.asUint8List(),
      image.width,
      image.height,
      corners,
    ));
  } finally {
    image.dispose();
  }
  final buffer = await ui.ImmutableBuffer.fromUint8List(warped.pixels);
  final descriptor = ui.ImageDescriptor.raw(
    buffer,
    width: warped.width,
    height: warped.height,
    pixelFormat: ui.PixelFormat.rgba8888,
  );
  final outputCodec = await descriptor.instantiateCodec();
  final output = (await outputCodec.getNextFrame()).image;
  try {
    final png = await output.toByteData(format: ui.ImageByteFormat.png);
    if (png == null) {
      throw const FormatException('보정 사진을 만들지 못했어요.');
    }
    return png.buffer.asUint8List(png.offsetInBytes, png.lengthInBytes);
  } finally {
    output.dispose();
    outputCodec.dispose();
    descriptor.dispose();
    buffer.dispose();
  }
}
