import 'package:flutter/foundation.dart';
import 'receipt_stitch_opencv.dart';
import 'receipt_stitch_layout.dart';
import 'receipt_stitch_render.dart';

/// 보정한 사진을 촬영 순서로 연결한다. 취소하거나 계정을 바꾸면 null을 반환한다.
Future<Uint8List?> stitchReceiptPhotos(
  List<Uint8List> photos, {
  required bool Function() isCurrent,
}) async {
  if (photos.length < 2 || photos.length > 10) {
    throw const FormatException('이어붙일 사진을 2~10장 선택해주세요.');
  }
  if (!isCurrent()) return null;
  // 인접 원본끼리 맞춘 뒤 사진마다 한 번만 변환한다. 변환을 반복하면 하단 폭이 줄어들 수 있다.
  final plans = <ReceiptStitchPairPlan>[];
  for (var i = 0; i < photos.length - 1; i++) {
    if (!isCurrent()) return null;
    final plan = await compute(planReceiptStitchPair, (
      first: photos[i],
      second: photos[i + 1],
    ));
    if (!isCurrent()) return null;
    plans.add(plan);
  }
  if (!isCurrent()) return null;
  final joined = await compute(renderReceiptStitch, (
    photos: photos,
    plans: plans,
  ));
  return isCurrent() ? joined : null;
}
