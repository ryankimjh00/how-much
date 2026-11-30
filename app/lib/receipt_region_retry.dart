import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui';
import 'receipt_ocr.dart';

/// 실제 성공한 값과 그 사진 좌표, 같은 값이 읽힌 횟수다.
class ReceiptRegionCandidate {
  ReceiptRegionCandidate(this.text, this.bounds);
  final String text;
  final Rect bounds;
  int hits = 1;
}

/// 한 번 누른 재인식의 실제 시도/성공 횟수와 중복을 합친 후보다.
class ReceiptRegionRead {
  ReceiptRegionRead(this.candidates, this.attempts, this.successes);
  final List<ReceiptRegionCandidate> candidates;
  final int attempts;
  final int successes;
}

/// 영수증 날짜를 yyyy-MM-dd로 정규화하며 없는 날짜와 미래 날짜는 거절한다.
String? receiptRegionDate(String input) {
  // 날짜 뒤의 시간은 제외하되 월/일 넘침을 Dart의 자동 보정으로 확정하지 않는다.
  final match = RegExp(
    r'(?<!\d)(20\d{2})\s*[-./]\s*(\d{1,2})\s*[-./]\s*(\d{1,2})(?!\d)',
  ).firstMatch(input);
  if (match == null) return null;
  final year = int.parse(match.group(1)!);
  final month = int.parse(match.group(2)!);
  final day = int.parse(match.group(3)!);
  final date = DateTime(year, month, day);
  final now = DateTime.now();
  if (date.year != year ||
      date.month != month ||
      date.day != day ||
      date.isAfter(DateTime(now.year, now.month, now.day))) {
    return null;
  }
  return date.toIso8601String().substring(0, 10);
}

/// 화면의 직접 입력과 반복 인식에서 같은 필드 범위를 검사한다.
String? receiptRegionValueError(
  String input, {
  bool numeric = false,
  bool quantity = false,
  bool date = false,
}) {
  final text = input.trim();
  if (date) {
    return receiptRegionDate(text) == null ? '구매일은 오늘까지의 실제 날짜로 입력해주세요.' : null;
  }
  if (!numeric) {
    return text.isEmpty || text.length > 50 ? '상품명을 1~50자로 입력해주세요.' : null;
  }
  final value = receiptSelectionAmount(text);
  if (value == null || (quantity && (value < 1 || value > 999))) {
    return quantity ? '수량은 1~999개로 입력해주세요.' : '금액은 0~9,999,999원으로 입력해주세요.';
  }
  return null;
}

const _horizontalExpansion = 6.0; // 작은 숫자 앞뒤가 잘리지 않도록 가로 확대를 더 크게 허용한다.
const _verticalExpansion = 3.0;
const _maximumBoundaryStep = 4;

/// 반복 인식이 확장할 수 있는 최대 경계다. 자동 인식은 이 경계와 해당 상품 행을 함께 제한한다.
Rect receiptRegionRetryEnvelope(Rect bounds) => Rect.fromLTRB(
  bounds.left - _horizontalExpansion * _maximumBoundaryStep,
  bounds.top - _verticalExpansion * _maximumBoundaryStep,
  bounds.right + _horizontalExpansion * _maximumBoundaryStep,
  bounds.bottom + _verticalExpansion * _maximumBoundaryStep,
);

// 시작 박스보다 줄이지 않고 가로 6px/세로 3px씩 확대하며 사진/해당 상품 행 밖으로 확장하지 않는다.
Rect _attemptBounds(
  Rect base,
  Rect allowed,
  int attempt,
  double minimumHeight,
) {
  const edges = <(int, int, int, int)>[
    (0, 0, 0, 0),
    (-1, -1, 1, 1),
    (-1, 0, 1, 0),
    (0, -1, 0, 1),
    (-1, 0, 0, 0),
    (0, 0, 1, 0),
    (0, -1, 0, 0),
    (0, 0, 0, 1),
    (-1, -1, 0, 0),
    (0, 0, 1, 1),
    (-1, 0, 0, 1),
    (0, -1, 1, 0),
    (-1, -1, 1, 0),
    (-1, 0, 1, 1),
    (-1, -1, 0, 1),
    (0, -1, 1, 1),
    (-1, -1, 1, 1),
    (-1, 0, 1, 0),
    (0, -1, 0, 1),
    (-1, -1, 1, 0),
  ];

  final edge = edges[attempt % edges.length];
  final step = math.min(_maximumBoundaryStep, 1 + attempt ~/ edges.length);
  // 왼쪽/위쪽은 음수가 확대이고 오른쪽/아래쪽은 양수가 확대다.
  // 방향표는 바깥 이동만 포함해 시작 글자 영역을 잘라내지 않는다.
  final left = edge.$1 * _horizontalExpansion * step;
  final top = edge.$2 * _verticalExpansion * step;
  final right = edge.$3 * _horizontalExpansion * step;
  final bottom = edge.$4 * _verticalExpansion * step;
  final width = (base.width + right - left)
      .clamp(2.0, allowed.width)
      .toDouble();
  final height = (base.height + bottom - top)
      .clamp(math.max(2.0, minimumHeight), allowed.height)
      .toDouble();
  return Rect.fromLTWH(
    (base.left + left).clamp(allowed.left, allowed.right - width).toDouble(),
    (base.top + top).clamp(allowed.top, allowed.bottom - height).toDouble(),
    width,
    height,
  );
}

/// 최대 5회 순차 인식하고 첫 유효 결과에서 즉시 중단한다.
/// 화면/기준이 바뀌면 null을 반환한다. initialRead의 실제 열 인식 횟수를 합산하고 firstAttempt는 경계 조합을 이어간다.
Future<ReceiptRegionRead?> readReceiptRegionRepeatedly({
  required Uint8List photoBytes,
  required Size photoSize,
  required Rect bounds,
  required Future<String> Function(Uint8List, Rect) recognize,
  required bool Function() isCurrent,
  bool numeric = false,
  bool quantity = false,
  bool date = false,
  ReceiptRegionRead? initialRead, // 같은 상품 행의 열 OCR 결과를 포함해 총 5회 시도와 첫 성공을 센다.
  int firstAttempt = 0,
  double minimumHeight = 0, // 자동 선택은 사용자가 정한 높이 아래로 축소하지 않는다.
  Rect? allowedBounds,
  void Function(Rect bounds, int attempts, int successes)? onAttempt,
}) async {
  if (!isCurrent()) return null; // 열에서 한 번 읽혀 부분 호출을 건너뛰어도 취소는 반영한다.
  final photo = Offset.zero & photoSize;
  final allowed = photo.intersect(allowedBounds ?? photo);
  if (!bounds.isFinite ||
      !allowed.isFinite ||
      allowed.width < 2 ||
      allowed.height <
          math.max(
            2.0,
            minimumHeight,
          ) || // 기준 높이가 들어갈 수 없는 행은 다른 행까지 넓히지 않고 미확정으로 남긴다.
      bounds.intersect(allowed).isEmpty) {
    return ReceiptRegionRead([], 0, 0);
  }
  final candidates = <String, ReceiptRegionCandidate>{};
  // 다른 항목과 후보 객체를 공유하지 않고 복제해 횟수 변경이 전파되지 않게 한다.
  for (final candidate
      in initialRead?.candidates ?? <ReceiptRegionCandidate>[]) {
    final copy = ReceiptRegionCandidate(candidate.text, candidate.bounds);
    copy.hits = candidate.hits;
    final key = numeric
        ? receiptSelectionAmount(copy.text).toString()
        : copy.text;
    candidates[key] = copy;
  }
  var attempts = initialRead?.attempts ?? 0;
  var successes = initialRead?.successes ?? 0;
  for (var i = 0; attempts < 5 && successes < 1; i++) {
    if (!isCurrent()) return null;
    final region = _attemptBounds(
      bounds,
      allowed,
      firstAttempt + i,
      minimumHeight,
    );
    attempts++;
    onAttempt?.call(region, attempts, successes);
    String value;
    try {
      value = (await recognize(photoBytes, region)).trim();
    } catch (_) {
      if (!isCurrent()) return null;
      continue;
    }
    if (!isCurrent()) return null;
    if (date) {
      value = receiptRegionDate(value) ?? ''; // 날짜가 없는 응답은 실패로 처리하고 다시 시도한다.
    }
    if (numeric) value = value.replaceAll(RegExp(r'[\s₩￦원]'), '');
    if (receiptRegionValueError(
          value,
          numeric: numeric,
          quantity: quantity,
          date: date,
        ) !=
        null) {
      continue;
    }
    successes++;
    final key = numeric
        ? receiptSelectionAmount(value).toString()
        : value.replaceAll(RegExp(r'\s+'), ' ');
    final existing = candidates[key];
    if (existing == null) {
      candidates[key] = ReceiptRegionCandidate(value, region);
    } else {
      existing.hits++;
    }
    if (successes >= 1) break; // 첫 성공값 이후에는 추가 호출하지 않는다.
  }
  final ranked = candidates.values.toList();
  final order = {for (var i = 0; i < ranked.length; i++) ranked[i]: i};
  ranked.sort((a, b) {
    final frequency = b.hits.compareTo(a.hits);
    return frequency != 0 ? frequency : order[a]!.compareTo(order[b]!);
  });
  return isCurrent() ? ReceiptRegionRead(ranked, attempts, successes) : null;
}
