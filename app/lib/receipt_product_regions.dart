import 'dart:math' as math;
import 'dart:ui';
import 'receipt_ocr.dart';

bool _sameNameRow(Rect anchor, Rect candidate) {
  final height = math.min(anchor.height, candidate.height);
  return (anchor.top - candidate.top).abs() <= height * .35 &&
      (anchor.center.dy - candidate.center.dy).abs() <= height * .4;
}

String _joinName(String first, String second) {
  if (first.contains(second)) return first;
  if (second.contains(first)) return second;
  for (
    var length = math.min(first.length, second.length);
    length > 0;
    length--
  ) {
    if (first.substring(first.length - length) == second.substring(0, length)) {
      return first + second.substring(length);
    }
  }
  return '$first $second';
}

ReceiptOcrResult _withProducts(
  ReceiptOcrResult source,
  List<ReceiptOcrCandidate> products,
) => ReceiptOcrResult(
  text: source.text,
  photoPath: source.photoPath,
  photoBytes: source.photoBytes,
  rows: source.rows,
  products: products,
  numbers: source.numbers,
);

/// 같은 행의 가까운 이름만 묶으며 원본 OCR 줄·단어와 숫자 좌표는 유지한다. 숫자·기호 영역을 넘어 합치지 않는다.
ReceiptOcrResult mergeReceiptProductRegions(ReceiptOcrResult source) {
  final candidates = List<ReceiptOcrCandidate>.of(source.products)
    ..sort((a, b) {
      final top = a.bounds.top.compareTo(b.bounds.top);
      return top == 0 ? a.bounds.left.compareTo(b.bounds.left) : top;
    });
  final groups = <ReceiptOcrCandidate>[];
  final anchors = <String, Rect>{};
  final barriers = [
    // 이유: 정규화한 금액도 이름 조각 사이에 있으면 병합을 막는다. 원·통화 기호가 있는 숫자 후보도 포함한다.
    for (final number in source.numbers)
      if (number.bounds.isFinite && !number.bounds.isEmpty) number.bounds,
    for (final row in source.rows)
      for (final token in row.tokens)
        if (token.bounds.isFinite &&
            !token.bounds.isEmpty &&
            RegExp(r'^[+＋\-−－–\d,，\s]+$').hasMatch(token.text.trim()) &&
            token.text.trim().isNotEmpty)
          token.bounds,
  ];
  for (final candidate in candidates) {
    var matched = -1;
    var bestGap = double.infinity;
    for (var index = 0; index < groups.length; index++) {
      final group = groups[index];
      // 이유: 누적 박스의 높이가 커져도 첫 이름의 행을 기준으로 판단해 이웃 행으로 병합이 번지지 않는다.
      if (!_sameNameRow(anchors[group.id]!, candidate.bounds)) {
        continue;
      }
      final left = group.bounds.left <= candidate.bounds.left
          ? group.bounds
          : candidate.bounds;
      final right = group.bounds.left <= candidate.bounds.left
          ? candidate.bounds
          : group.bounds;
      final gap = math.max(0.0, right.left - left.right);
      if (gap > math.max(left.height, right.height) * 2) continue;
      final start = math.min(left.right, right.left);
      final end = math.max(left.right, right.left);
      if (barriers.any(
        (bounds) =>
            bounds.center.dx > start &&
            bounds.center.dx < end &&
            (bounds.center.dy - anchors[group.id]!.center.dy).abs() <=
                math.max(bounds.height, anchors[group.id]!.height) * .6,
      )) {
        continue;
      }
      if (gap < bestGap) {
        matched = index;
        bestGap = gap;
      }
    }
    if (matched < 0) {
      groups.add(candidate);
      anchors[candidate.id] = candidate.bounds;
      continue;
    }
    final current = groups[matched];
    final text = candidate.bounds.left < current.bounds.left
        ? _joinName(candidate.text, current.text)
        : _joinName(current.text, candidate.text);
    groups[matched] = ReceiptOcrCandidate(
      id: current.id,
      text: text,
      bounds: current.bounds.expandToInclude(candidate.bounds),
      isMergedName: true,
    );
  }
  groups.sort((a, b) {
    final top = a.bounds.top.compareTo(b.bounds.top);
    return top == 0 ? a.bounds.left.compareTo(b.bounds.left) : top;
  });
  return _withProducts(source, groups);
}

/// 합친 이름 영역만 다시 읽는다. 빈값·숫자만인 값·예외는 합치기 전 이름 정보를 유지하며 다음 영역을 계속 처리한다.
Future<ReceiptOcrResult> rereadMergedProductNames(
  ReceiptOcrResult source,
  Future<String> Function(Rect) recognize,
) async {
  final products = <ReceiptOcrCandidate>[];
  for (final product in source.products) {
    var text = product.text;
    if (product.isMergedName) {
      try {
        final recognized = (await recognize(
          product.bounds,
        )).replaceAll(RegExp(r'\s+'), ' ').trim();
        if (recognized.isNotEmpty &&
            recognized.length <= 50 &&
            RegExp(r'[가-힣A-Za-z]').hasMatch(recognized)) {
          text = recognized;
        }
      } catch (_) {
        /* 실패해도 기존 이름·영역·ID를 보존한다. */
      }
    }
    products.add(
      ReceiptOcrCandidate(
        id: product.id,
        text: text,
        bounds: product.bounds,
        isMergedName: product.isMergedName,
      ),
    );
  }
  return _withProducts(source, products);
}
