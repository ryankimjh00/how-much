import 'dart:typed_data';
import 'dart:ui';
import 'receipt_region_retry.dart';
import 'dart:math' as math;
import 'models.dart';
import 'receipt_amount.dart';
import 'receipt_ocr.dart';
import 'receipt_column_scan.dart';

/// 첫 상품의 이름 앞부분과 금액 뒷부분, 필요한 수량 위치를 자동 입력 기준으로 사용한다.
class ReceiptAutomaticSeed {
  const ReceiptAutomaticSeed({
    required this.product,
    required this.amount,
    required this.isUnitPrice,
    this.quantity,
    this.includeQuantity = false,
  });
  final ReceiptOcrCandidate product;
  final ReceiptOcrCandidate amount;
  final ReceiptOcrCandidate? quantity;
  final bool isUnitPrice;
  final bool includeQuantity;
  bool get needsQuantity => !isUnitPrice || includeQuantity;
}

/// 첫 상품 주변의 오른쪽 금액을 제시한다. 선택한 수량의 세로 위치로 금액을 숨기지 않는다.
List<ReceiptOcrCandidate> receiptAutomaticAmountsNear(
  ReceiptOcrResult source,
  ReceiptOcrCandidate product, {
  ReceiptOcrCandidate? quantity,
  List<ReceiptOcrCandidate>? amounts,
}) {
  final candidates = (amounts ?? receiptPricesNear(source, product)).where((
    candidate,
  ) {
    if (candidate.id == quantity?.id ||
        candidate.number == null ||
        candidate.number! < 0) {
      return false;
    }
    return candidate.bounds.left >= product.bounds.right;
  }).toList();
  final nextProductTop = _nextReceiptProductTop(source.products, product);
  return candidates
      .where((candidate) => candidate.bounds.center.dy < nextProductTop)
      .toList();
}

// 같은 행의 이름 조각은 건너뛰고 다음 상품 시작점 전까지만 첫 상품 영역으로 취급한다.
double _nextReceiptProductTop(
  List<ReceiptOcrCandidate> products,
  ReceiptOcrCandidate product,
) {
  var nextTop = double.infinity;
  for (final other in products) {
    if (other.id == product.id) continue;
    final rowTolerance =
        math.min(product.bounds.height, other.bounds.height) * .65;
    if (other.bounds.top <= product.bounds.center.dy + rowTolerance) continue;
    nextTop = math.min(nextTop, other.bounds.top);
  }
  return nextTop;
}

// 머리글/첫 상품 아래의 이름 시작 열을 비교하고 한 글자 정도의 좌표 오차를 허용한다.
List<ReceiptOcrCandidate> _automaticProducts(
  List<ReceiptOcrCandidate> products,
  ReceiptAutomaticSeed seed, {
  double? startBelow,
  double? endBefore,
  List<ReceiptOcrCandidate> columnRows = const [],
}) {
  // 원문은 보존한다. 자동 입력은 이름 길이가 아니라 왼쪽 시작점으로 상품명 열을 좁힌다.
  final names = products.where((name) {
    if (name.id == seed.product.id) {
      return true; // 사용자가 확정한 기준은 자동 경계로 제외하지 않는다.
    }
    if (endBefore != null && name.bounds.bottom > endBefore) {
      return false;
    }
    // 원근·인식 오차로 글자 크기가 달라지므로 두 박스 중 큰 높이를 한 글자 폭의 근사값으로 쓴다.
    final characterTolerance = math.max(
      seed.product.bounds.height,
      name.bounds.height,
    );
    // 같은 상품명 열에서 읽힌 행과 겹치면 원근으로 시작점이 조금 밀린 원본 이름도 유지한다.
    final verifiedInColumn = columnRows.any(
      (row) =>
          !receiptIsNumericCode(row.text) &&
          RegExp(r'[가-힣A-Za-z]').hasMatch(row.text) &&
          row.bounds.overlaps(name.bounds) &&
          // 같은 긴 행에 걸친 오른쪽 조각은 독립 상품의 시작점으로 인정하지 않는다.
          name.bounds.left - row.bounds.left <=
              math.max(row.bounds.height, name.bounds.height) &&
          (row.bounds.center.dy - name.bounds.center.dy).abs() <=
              math.min(row.bounds.height, name.bounds.height) * .65,
    );
    return name.id == seed.product.id ||
        verifiedInColumn ||
        (name.bounds.left - seed.product.bounds.left).abs() <=
            characterTolerance;
  }).toList();
  // 후보 병합·필터 결과와 무관하게 첫 상품의 수정된 이름·좌표를 그대로 보존한다.
  names.removeWhere((name) => name.id == seed.product.id);
  names.add(seed.product);
  names.sort((a, b) {
    final row = a.bounds.top.compareTo(b.bounds.top);
    return row != 0 ? row : a.bounds.left.compareTo(b.bounds.left);
  });
  if (startBelow != null) {
    // 선택한 상품은 위치 관계의 기준이며, 머리글 아래의 앞선 상품도 누락하지 않는다.
    return names
        .where(
          (name) => name.id == seed.product.id || name.bounds.top >= startBelow,
        )
        .toList();
  }
  final first = names.indexWhere((name) => name.id == seed.product.id);
  if (first >= 0) return names.skip(first).toList();
  return [
    seed.product,
    ...names.where((name) => name.bounds.top >= seed.product.bounds.top),
  ];
}

// 이름 길이와 무관하게 각 상품명의 왼쪽 시작점/위쪽을 기준으로 수량 중심·금액 우측 끝을 예상한다.
Offset _automaticAnchor(
  ReceiptOcrCandidate name,
  ReceiptAutomaticSeed seed, {
  bool quantity = false,
}) {
  final number = quantity ? seed.quantity! : seed.amount;
  final numberX = quantity ? number.bounds.center.dx : number.bounds.right;
  return Offset(
    name.bounds.left + numberX - seed.product.bounds.left,
    name.bounds.top + number.bounds.center.dy - seed.product.bounds.top,
  );
}

Rect _automaticExpectedBounds(
  ReceiptOcrCandidate name,
  ReceiptAutomaticSeed seed, {
  bool quantity = false,
}) {
  final number = quantity ? seed.quantity! : seed.amount;
  final anchor = _automaticAnchor(name, seed, quantity: quantity);
  final left = quantity
      ? anchor.dx - number.bounds.width / 2
      : anchor.dx - number.bounds.width;
  return Rect.fromLTWH(
    left,
    anchor.dy - number.bounds.height / 2,
    number.bounds.width,
    number.bounds.height,
  );
}

// 금액 후보의 행에 의존하지 않고 이웃 상품명에서 예상한 행의 중간선을 넘는지 확인한다.
bool _belongsToAutomaticProduct(
  ReceiptOcrCandidate candidate,
  ReceiptOcrCandidate name,
  List<ReceiptOcrCandidate> names,
  ReceiptAutomaticSeed seed,
) {
  final row = _automaticAnchor(name, seed).dy;
  for (final other in names) {
    if (other.id == name.id) continue;
    final otherRow = _automaticAnchor(other, seed).dy;
    final middle = (row + otherRow) / 2;
    if (otherRow < row && candidate.bounds.center.dy <= middle) {
      return false;
    }
    if (otherRow > row && candidate.bounds.center.dy >= middle) {
      return false;
    }
  }
  return true;
}

// 상품명 열의 알려진 구매 후보로 수량 누락 구간을 보호한다.
// 결제·할인·숫자 코드와 세금 요약 아래는 빈 구간을 메우는 근거로 쓰지 않는다.
List<Rect> _knownAutomaticProductRows(
  ReceiptOcrResult source,
  ReceiptAutomaticSeed seed,
) {
  final taxEnd = receiptProductEndAboveTax(source.rows);
  return _automaticProducts(
        source.products,
        seed,
        startBelow: receiptProductStartBelowHeader(source.rows),
        endBefore: taxEnd,
      )
      .where(
        (name) =>
            !_receiptMetadata.hasMatch(name.text) &&
            !receiptIsNumericCode(name.text) &&
            RegExp(r'[가-힣A-Za-z]').hasMatch(name.text) &&
            name.text.trim().length <= 50,
      )
      .map((name) => name.bounds)
      .toList();
}

// 전체 OCR의 수량 열만 재사용해 간격을 잰다. 상품 코드나 금액 열의 숫자는 섞지 않는다.
double? _quantityGapEnd(
  ReceiptOcrResult source,
  ReceiptAutomaticSeed seed,
  double photoBottom,
) {
  if (!seed.needsQuantity) return null;
  final column = seed.quantity!.bounds.inflate(
    receiptAutomaticHorizontalPadding(seed.quantity!.bounds.height),
  );
  final top =
      receiptProductStartBelowHeader(source.rows) ?? seed.product.bounds.top;
  return receiptQuantityGapEnd(
    source.numbers
        .where(
          (number) =>
              number.bounds.top >= top &&
              number.bounds.center.dx >= column.left &&
              number.bounds.center.dx <= column.right,
        )
        .toList(),
    photoBottom,
    productRows: _knownAutomaticProductRows(source, seed),
  );
}

// 수량 공백·세금 행·전달된 경계 중 가장 위의 위치를 모든 자동 탐색에 적용한다.
double? _automaticProductEnd(
  ReceiptOcrResult source,
  ReceiptAutomaticSeed seed,
  double photoBottom, {
  double? endBefore,
}) {
  final ends = [
    _quantityGapEnd(source, seed, photoBottom),
    receiptProductEndAboveTax(source.rows),
    endBefore,
  ].whereType<double>().toList();
  return ends.isEmpty ? null : ends.reduce(math.min);
}

// 표시 여백으로 커진 선택 박스보다 원문 글자 높이의 중앙값으로 행을 비교한다.
double _receiptTextHeight(ReceiptOcrResult source, ReceiptAutomaticSeed seed) {
  final heights = [
    for (final row in source.rows)
      for (final token in row.tokens)
        if (token.bounds.isFinite && !token.bounds.isEmpty) token.bounds.height,
  ]..sort();
  return heights.isEmpty
      ? seed.amount.bounds.height
      : heights[heights.length ~/ 2];
}

// 사람이 확정한 첫 상품은 다른 후보의 행·경계·중복·구매 판정과 분리한다.
ReceiptLineDraft _confirmedReceiptSeedLine(ReceiptAutomaticSeed seed) {
  final amountValue = seed.amount.number;
  if (amountValue == null || amountValue < 0 || amountValue > 9999999) {
    throw const FormatException('첫 금액 영역을 확인해주세요.');
  }
  if (seed.needsQuantity &&
      (seed.quantity?.number == null ||
          seed.quantity!.number! < 1 ||
          seed.quantity!.number! > 999)) {
    throw const FormatException('첫 수량 영역을 선택해주세요.');
  }
  if (seed.needsQuantity && seed.quantity!.id == seed.amount.id) {
    throw const FormatException('수량과 금액은 서로 다른 영역을 선택해주세요.');
  }
  final line = receiptLineFromAmount(
    id: 'automatic-seed-${seed.product.id}',
    title: seed.product.text,
    amount: amountValue,
    isUnitPrice: seed.isUnitPrice,
    quantity: seed.needsQuantity ? seed.quantity!.number : 1,
  );
  line.ocrProduct = seed.product;
  line.ocrAmount = seed.amount;
  line.ocrQuantity = seed.quantity;
  line.ocrAmountIsUnitPrice = seed.isUnitPrice;
  line.ocrInputAmount = amountValue;
  return line;
}

/// 상품명부터 얻고 각 이름에서 수량·금액의 상대 위치를 직접 확인한다. 누락·모호한 항목은 체크 해제로 남긴다.
List<ReceiptLineDraft> automaticReceiptLines(
  ReceiptOcrResult source,
  ReceiptAutomaticSeed seed, {
  double? endBefore, // 수량 열의 공백으로 확인한 마지막 상품 행이다.
  List<ReceiptOcrCandidate>? products,
  List<ReceiptOcrCandidate> productColumnRows = const [], // 실제 이름 열에서 확인한 행이다.
}) {
  final confirmedSeed = _confirmedReceiptSeedLine(seed);
  final height = _receiptTextHeight(source, seed);
  final rowTolerance = height * .65;
  final names = _automaticProducts(
    products ?? source.products,
    seed,
    startBelow: receiptProductStartBelowHeader(source.rows),
    columnRows: productColumnRows,
    endBefore: _automaticProductEnd(
      source,
      seed,
      double.infinity,
      endBefore: endBefore,
    ),
  );
  final numbers = receiptNumbersWithCandidates(
    [],
    source.numbers,
  ); // 원본은 유지하고 연결 시 겹친 중복 숫자만 한 후보로 본다.
  final matches = <String, ReceiptOcrCandidate>{seed.product.id: seed.amount};
  for (final name in names.where((name) => name.id != seed.product.id)) {
    final expected = _automaticAnchor(name, seed);
    // 아래쪽 글자가 커지는 원근 오차를 첫 금액 높이만으로 제한하면 읽힌 금액을 버린다.
    final rightTolerance = math.max(
      math.max(seed.amount.bounds.height, name.bounds.height) * 1.5,
      seed.amount.bounds.width * .25,
    ); // 행 소속·유일 후보 검증은 그대로 유지한다.
    final candidates = numbers.where((candidate) {
      if (candidate.number == null ||
          candidate.number! < 0 ||
          candidate.number! > 9999999) {
        return false;
      }
      if ((candidate.bounds.right - expected.dx).abs() > rightTolerance ||
          (candidate.bounds.center.dy - expected.dy).abs() > rowTolerance ||
          candidate.bounds.left < name.bounds.left + height) {
        return false;
      }
      return _belongsToAutomaticProduct(candidate, name, names, seed);
    }).toList();
    // 같은 예상 영역에 여러 숫자가 있으면 임의로 하나를 확정하지 않는다.
    if (candidates.length == 1) {
      matches[name.id] = candidates.single;
    }
  }
  final assigned = <String, int>{};
  for (final amount in matches.values) {
    assigned.update(amount.id, (count) => count + 1, ifAbsent: () => 1);
  }
  final lines = <ReceiptLineDraft>[];
  for (final name in names) {
    if (name.id == seed.product.id) {
      lines.add(confirmedSeed); // 자동 판정이나 재인식으로 첫 항목을 다시 만들지 않는다.
      continue;
    }
    final amount = matches[name.id];
    ReceiptOcrCandidate? quantity;
    var notice = '';
    if (amount == null) {
      notice = '금액을 확인해주세요.';
    } else if (assigned[amount.id]! > 1) {
      notice = '여러 상품이 같은 금액 행에 있어 확인이 필요해요.';
    }
    if (seed.needsQuantity) {
      final expected = _automaticAnchor(name, seed, quantity: true);
      final candidates = numbers.where((number) {
        if (number.id == amount?.id ||
            number.number == null ||
            number.number! < 1 ||
            number.number! > 999) {
          return false;
        }
        // 수량도 해당 상품명과의 가로/세로 상대 거리를 직접 검사한다.
        if ((number.bounds.center.dx - expected.dx).abs() > height * 1.5 ||
            (number.bounds.center.dy - expected.dy).abs() > rowTolerance) {
          return false;
        }
        if (!_belongsToAutomaticProduct(number, name, names, seed)) {
          return false;
        }
        if (amount != null) {
          // 이름과 각각 맞아도 수량·금액끼리 다른 행/열이면 연결하지 않는다.
          final expectedX =
              seed.quantity!.bounds.center.dx - seed.amount.bounds.right;
          final expectedY =
              seed.quantity!.bounds.center.dy - seed.amount.bounds.center.dy;
          if ((number.bounds.center.dx - amount.bounds.right - expectedX)
                      .abs() >
                  height * 1.25 ||
              (number.bounds.center.dy - amount.bounds.center.dy - expectedY)
                      .abs() >
                  rowTolerance ||
              (number.bounds.center.dy - amount.bounds.center.dy).abs() >
                  rowTolerance) {
            return false;
          }
        }
        return true;
      }).toList();
      if (candidates.length == 1) quantity = candidates.single;
      if (quantity == null) notice = '같은 상품 행의 수량을 확인해주세요.';
    }
    if (_receiptMetadata.hasMatch(name.text) ||
        name.text.trim().isEmpty ||
        name.text.trim().length > 50) {
      notice = '구매 상품인지 확인해주세요.';
    }
    final count = seed.needsQuantity ? quantity?.number ?? 0 : 1;
    final value = amount?.number ?? 0;
    ReceiptLineDraft line;
    if (count > 0 && amount != null) {
      try {
        line = receiptLineFromAmount(
          id: 'automatic-${lines.length}',
          title: name.text,
          amount: value,
          isUnitPrice: seed.isUnitPrice,
          quantity: count,
        );
      } on FormatException {
        line = ReceiptLineDraft(
          id: 'automatic-${lines.length}',
          title: name.text,
          quantity: count,
          total: seed.isUnitPrice ? 0 : value,
          selected: false,
        );
        notice = '수량·금액 범위를 확인해주세요.';
      }
    } else {
      line = ReceiptLineDraft(
        id: 'automatic-${lines.length}',
        title: name.text,
        quantity: count,
        total: seed.isUnitPrice ? 0 : value,
        selected: false,
      );
    }
    line.selected = notice.isEmpty && count > 0 && amount != null;
    line.ocrProduct = name;
    line.ocrAmount = amount;
    line.ocrQuantity = quantity;
    line.ocrAmountIsUnitPrice = seed.isUnitPrice;
    line.ocrInputAmount = amount?.number;
    line.ocrNotice = notice;
    lines.add(line);
  }
  return lines;
}

final _receiptMetadata = RegExp(
  r'(포인트|카드|결제|합계|총액|승인|영수증|사업자|과세|면세|부가세|안내|거스름|고객센터|전화)',
);

// 이웃 상품명에서 예상한 행 중간까지만 허용해 다음 상품의 숫자를 읽지 않는다.
Rect _automaticRowBounds(
  List<ReceiptLineDraft> lines,
  int index,
  ReceiptAutomaticSeed seed,
  Size size,
) {
  double rowY(ReceiptLineDraft line) =>
      _automaticAnchor(line.ocrProduct!, seed).dy;
  final center = rowY(lines[index]);
  var top = 0.0;
  var bottom = size.height;
  for (var i = 0; i < lines.length; i++) {
    if (i == index) continue;
    final other = rowY(lines[i]);
    if (other < center) {
      top = math.max(top, (other + center) / 2);
    }
    if (other > center) {
      bottom = math.min(bottom, (other + center) / 2);
    }
  }
  return Rect.fromLTRB(0, top, size.width, bottom);
}

bool _unconfirmedRegion(ReceiptRegionRead result) {
  if (result.successes < 1 || result.candidates.isEmpty) {
    return true;
  }
  final candidates = result.candidates;
  return candidates.length > 1 && candidates[0].hits == candidates[1].hits;
}

// 실제 읽힌 숫자만 반환한다. 실패한 영역에는 전체 OCR의 옛 값을 다시 채우지 않는다.
ReceiptOcrCandidate? _automaticReadCandidate(
  ReceiptRegionRead? result,
  String id,
) {
  if (result == null || result.candidates.isEmpty) return null;
  final candidate = result.candidates.first;
  return ReceiptOcrCandidate(
    id: id,
    text: candidate.text,
    bounds: candidate.bounds,
    number: receiptSelectionAmount(candidate.text),
  );
}

// 열에서 읽힌 순수 숫자만 재사용한다. 글자와 섞인 행은 기존 부분 OCR로 확인한다.
ReceiptOcrCandidate? _columnNumber(ReceiptOcrCandidate? row) {
  if (row == null) return null;
  final value =
      row.number ??
      receiptSelectionAmount(row.text.replaceAll(RegExp(r'[\s₩￦원]'), ''));
  if (value == null) return null;
  return ReceiptOcrCandidate(
    id: row.id,
    text: row.text,
    number: value,
    bounds: row.bounds,
  );
}

// 이미 위치가 연결된 유효 후보는 한 번 읽힌 결과로 재사용하며 다시 OCR하지 않는다.
ReceiptRegionRead? _existingRegionRead(
  ReceiptOcrCandidate? candidate,
  Rect bounds, {
  bool quantity = false,
}) {
  if (candidate == null || candidate.number == null) {
    return null;
  }
  final value = candidate.number.toString(); // 원문 통화 기호보다 이미 파싱한 정수 값을 재사용한다.
  if (receiptRegionValueError(value, numeric: true, quantity: quantity) !=
      null) {
    return null;
  }
  return ReceiptRegionRead([ReceiptRegionCandidate(value, bounds)], 0, 1);
}

/// 전체 후보를 우선 재사용하고 열·부분 결과를 누적한다. 누락 영역만 최대5회/첫 성공까지 읽는다.
/// 값이 없으면 각 상품명에서 첫 기준의 상대 위치 관계로 영역을 추정한다. 중단은 null, 실패/모호함은 체크 해제한 검토 항목이다.
Future<List<ReceiptLineDraft>?> readAutomaticReceiptLines({
  required ReceiptOcrResult source,
  required ReceiptAutomaticSeed seed,
  required Uint8List photoBytes,
  required Size photoSize,
  required Future<String> Function(Uint8List, Rect) recognize,
  required bool Function() isCurrent,
  Future<String> Function(Uint8List, Rect)?
  recognizeQuantity, // 별도 인식기를 지정한 경우에만 수량·금액을 동시에 읽는다.
  List<ReceiptOcrCandidate>? products,
  Future<List<ReceiptOcrCandidate>> Function(Uint8List, Rect)? scanRegion,
  void Function(ReceiptOcrResult result)? onCandidates, // 완료된 누적 후보만 검토에 전달한다.
  Future<void> Function()? onProductShown,
  void Function(
    int item,
    int total,
    String field,
    int attempts,
    int successes,
    Rect bounds,
  )? // 실제 재인식에 전달하는 미세 조정 좌표도 함께 알린다.
  onProgress,
}) async {
  // 기존 이름을 보완하고 숫자가 부족한 열만 읽어 상대 위치로 누적 후보를 연결한다.
  final productStart = receiptProductStartBelowHeader(source.rows);
  final initialEnd = _automaticProductEnd(source, seed, photoSize.height);
  // 상품명과 필수 숫자가 모두 다른 행일 때만 전체 상품명 행을 병합한다.
  // 한 숫자라도 같은 행이면 기존 숫자 장벽을 유지해 가격·수량을 이름에 섞지 않는다.
  final rowTolerance = _receiptTextHeight(source, seed) * .65;
  final mergeNameRows =
      [
        seed.amount,
        if (seed.needsQuantity && seed.quantity != null) seed.quantity!,
      ].every(
        (field) =>
            field.bounds.center.dy - seed.product.bounds.center.dy >
            rowTolerance,
      );
  // 상품명·금액 열은 다시 읽지 않는다. 이름 조각은 전체 OCR에 보관된 행으로만 병합한다.
  final scanProducts = mergeNameRows
      ? receiptProductsWithExistingRows(
          products ?? source.products,
          source.rows,
          seed.product,
        )
      : products;
  bool shouldScan(String field, List<ReceiptOcrCandidate> productRows) {
    if (field != '수량') return false; // 재검사할 열은 수량뿐이다.
    final known = automaticReceiptLines(
      source,
      seed,
      products: scanProducts,
      endBefore: initialEnd,
    );
    return known.any(
      (line) =>
          line.ocrProduct!.id != seed.product.id &&
          !_receiptMetadata.hasMatch(line.title) &&
          line.ocrQuantity == null,
    );
  }

  final scan = scanRegion == null
      ? null
      : await scanReceiptColumns(
          product: seed.product,
          amount: seed.amount,
          quantity: seed.quantity,
          photoBytes: photoBytes,
          photoSize: photoSize,
          recognize: scanRegion,
          isCurrent: isCurrent,
          startBelow: productStart,
          endBefore: initialEnd,
          knownProductRows: _knownAutomaticProductRows(source, seed),
          shouldScan: shouldScan,
          onScan: (field, bounds) =>
              onProgress?.call(0, 0, '$field 열 탐색', 1, 0, bounds),
        );
  if (!isCurrent()) return null;
  var accumulatedNumbers = receiptNumbersWithCandidates(source.numbers, [
    for (final row in scan?.quantities ?? <ReceiptOcrCandidate>[])
      ReceiptOcrCandidate(
        id: 'column-quantity-${row.id}-${row.bounds.left}-${row.bounds.top}-${row.text}',
        text: row.text,
        bounds: row.bounds,
      ), // 열이 달라도 같은 ML Kit 줄 ID를 공유하지 않는다.
    for (final row in scan?.amounts ?? <ReceiptOcrCandidate>[])
      ReceiptOcrCandidate(
        id: 'column-amount-${row.id}-${row.bounds.left}-${row.bounds.top}-${row.text}',
        text: row.text,
        bounds: row.bounds,
      ),
  ]);
  ReceiptOcrResult accumulatedSource() {
    // 새 좌표도 OCR 행으로 남겨 검토에서 다시 선택할 때 후보 필터가 누락시키지 않게 한다.
    final knownIds = source.rows
        .expand((row) => row.tokens)
        .map((token) => token.id)
        .toSet();
    final names = scanProducts ?? source.products;
    final addedRows = [
      for (final candidate in [...names, ...accumulatedNumbers])
        if (!knownIds.contains(candidate.id))
          ReceiptOcrRow(
            id: 'accumulated-row-${candidate.id}',
            text: candidate.text,
            bounds: candidate.bounds,
            tokens: [
              ReceiptOcrToken(
                id: candidate.id,
                text: candidate.text,
                bounds: candidate.bounds,
              ),
            ],
          ),
    ];
    return ReceiptOcrResult(
      text: source.text,
      photoPath: source.photoPath,
      photoBytes: source.photoBytes,
      rows: [...source.rows, ...addedRows],
      products: names,
      numbers: accumulatedNumbers,
    ); // 기존 원문·사진·행을 덮어쓰지 않는다.
  }

  final productEnd = scan?.endBefore ?? initialEnd;
  final lines = automaticReceiptLines(
    accumulatedSource(),
    seed,
    products: scanProducts,
    productColumnRows: scan?.products ?? [],
    endBefore: productEnd,
  );

  final reread = <ReceiptLineDraft>[];
  for (var index = 0; index < lines.length; index++) {
    if (!isCurrent()) return null;
    final original = lines[index];
    final name = original.ocrProduct!;
    // 사용자가 확인한 첫 기준과 결제 안내/할인 행은 자동 재인식으로 덮어쓰지 않는다.
    if (name.id == seed.product.id ||
        _receiptMetadata.hasMatch(name.text) ||
        name.text.trim().isEmpty ||
        name.text.trim().length > 50) {
      reread.add(original);
      continue;
    }
    // 숫자 OCR 전에 현재 기준 상품명 위치가 실제로 그려질 시간을 확보한다.
    onProgress?.call(index + 1, lines.length, '상품명 확인', 0, 0, name.bounds);
    if (onProductShown != null) {
      // 화면 표시 대기가 있는 호출만 기다려 기존 부분 OCR 시작 시점을 유지한다.
      await onProductShown();
    }
    if (!isCurrent()) return null;
    final rowBounds = _automaticRowBounds(lines, index, seed, photoSize);
    final allowed = productEnd == null
        ? rowBounds
        : rowBounds.intersect(
            Rect.fromLTRB(0, 0, photoSize.width, productEnd),
          ); // 재시도 확대도 종료 행을 넘기지 않는다.
    final expectedAmount =
        original.ocrAmount?.bounds ?? _automaticExpectedBounds(name, seed);
    final scannedAmount = receiptColumnRowNear(
      scan?.amounts ?? [],
      _automaticExpectedBounds(name, seed),
      allowed,
      quantity: false,
      verifiedColumn: true, // 실제 금액 열 안의 행이므로 상품명 시작점 이동으로 버리지 않는다.
    );
    // 열/후보의 작은 숫자 박스는 위치만 참고하고 금액 높이는 첫 기준보다 작아지지 않게 한다.
    final amountBounds = scannedAmount?.bounds ?? expectedAmount;
    final searchAmountBounds = Rect.fromCenter(
      center: amountBounds.center,
      width:
          amountBounds.width +
          2 *
              receiptAutomaticHorizontalPadding(
                math.max(amountBounds.height, seed.amount.bounds.height),
              ), // 좌우 여백을 주고 중심과 높이는 유지한다.
      height: math.max(amountBounds.height, seed.amount.bounds.height),
    );
    Future<ReceiptRegionRead?> read(
      Rect bounds,
      String field, {
      bool quantity = false,
      ReceiptRegionRead? initialRead,
      Rect? scanBounds,
    }) async {
      if (!isCurrent()) return null;
      // 같은 상품 행으로 검증한 기존 값은 크롭 높이 제한으로 버리지 않는다.
      // 높이 제한은 새 OCR 영역이 이웃 행을 침범하지 않게 하는 조건이며 이미 읽힌 값에는 필요 없다.
      if (initialRead != null &&
          initialRead.successes >= 1 &&
          initialRead.candidates.isNotEmpty) {
        return initialRead; // 사용자 박스 크기는 유지하고 숫자 값만 재사용한다.
      }
      return await readReceiptRegionRepeatedly(
        photoBytes: photoBytes,
        photoSize: photoSize,
        bounds: bounds,
        // 탐색 행을 고르면 실패해도 다른 위치로 넘어가지 않고 같은 영역 주변에서만 반복한다.
        allowedBounds: scanBounds == null
            ? allowed
            : allowed.intersect(receiptRegionRetryEnvelope(scanBounds)),
        recognize: quantity ? (recognizeQuantity ?? recognize) : recognize,
        isCurrent: isCurrent,
        initialRead: initialRead,
        numeric: true,
        quantity: quantity,
        minimumHeight: quantity
            ? seed.quantity!.bounds.height
            : seed.amount.bounds.height,
        onAttempt: (region, attempts, successes) => onProgress?.call(
          index + 1,
          lines.length,
          field,
          attempts,
          successes,
          region,
        ),
      );
    }

    Future<ReceiptRegionRead?> readAmount() => read(
      searchAmountBounds,
      seed.isUnitPrice ? '단가' : '금액',
      scanBounds: scannedAmount == null ? null : searchAmountBounds,
      initialRead: _existingRegionRead(
        original.ocrAmount ??
            _columnNumber(scannedAmount), // 열에서 이미 읽은 금액을 잘린 예상 영역으로 재인식하지 않는다.
        searchAmountBounds,
      ),
    );
    ReceiptRegionRead? amountRead;
    ReceiptRegionRead? quantityRead;
    ReceiptOcrCandidate? quantity;
    Future<void> readQuantity() async {
      if (!seed.needsQuantity) return;
      // 수량 후보가 없어도 금액 위치에 종속시키지 않고 해당 상품명에서 직접 계산한다.
      final scannedQuantity = receiptColumnRowNear(
        scan?.quantities ?? [],
        _automaticExpectedBounds(name, seed, quantity: true),
        allowed,
        quantity: true,
        verifiedColumn: true,
      );
      final quantityBounds =
          scannedQuantity?.bounds ??
          original.ocrQuantity?.bounds ??
          _automaticExpectedBounds(name, seed, quantity: true);
      // 첫 수량 박스 높이를 유지하고 폭에만 여백을 더한다. 크롭 결과는 중심 위치만 참고한다.
      final searchQuantityBounds = Rect.fromCenter(
        center: quantityBounds.center,
        width:
            seed.quantity!.bounds.width +
            2 *
                receiptAutomaticHorizontalPadding(
                  seed.quantity!.bounds.height,
                ), // 첫 폭에 작은 좌우 여백을 더한다.
        height: seed.quantity!.bounds.height,
      );
      final currentQuantityRead = await read(
        searchQuantityBounds,
        '수량',
        initialRead: _existingRegionRead(
          original.ocrQuantity ??
              _columnNumber(scannedQuantity), // 열에서 읽힌 수량도 성공 결과로 재사용한다.
          searchQuantityBounds,
          quantity: true,
        ),
        quantity: true,
        scanBounds: scannedQuantity == null ? null : searchQuantityBounds,
      );
      quantityRead = currentQuantityRead;
      if (!isCurrent() || currentQuantityRead == null) return;
      quantity = _automaticReadCandidate(
        currentQuantityRead,
        '${original.id}-quantity-read',
      );
    }

    if (recognizeQuantity == null) {
      // 동일 인식기를 주입한 기존 호출은 순차 실행한다.
      amountRead = await readAmount();
      if (!isCurrent() || amountRead == null) return null;
      await readQuantity();
    } else {
      // 상품 간 순서는 유지하고 현재 상품의 두 필드만 병렬 실행한다. 한쪽 실패에도 다른 작업 종료를 기다린다.
      await Future.wait<void>([
        () async {
          amountRead = await readAmount();
        }(),
        readQuantity(),
      ]);
    }
    final confirmedAmountRead = amountRead;
    final confirmedQuantityRead = quantityRead;
    if (!isCurrent() ||
        confirmedAmountRead == null ||
        (seed.needsQuantity && confirmedQuantityRead == null)) {
      return null;
    }
    final amount = _automaticReadCandidate(
      confirmedAmountRead,
      '${original.id}-amount-read',
    );
    final count = seed.needsQuantity ? quantity?.number ?? 0 : 1;
    final value = amount?.number ?? 0;
    var notice = '';
    if (_unconfirmedRegion(confirmedAmountRead)) {
      notice = '다시 읽은 금액을 확인해주세요.';
    }
    if (confirmedQuantityRead != null &&
        _unconfirmedRegion(confirmedQuantityRead)) {
      notice = '다시 읽은 수량을 확인해주세요.';
    }
    if (original.ocrNotice == '여러 상품이 같은 금액 행에 있어 확인이 필요해요.') {
      notice = original.ocrNotice;
    }
    ReceiptLineDraft line;
    try {
      line = receiptLineFromAmount(
        id: original.id,
        title: original.title,
        amount: value,
        isUnitPrice: seed.isUnitPrice,
        quantity: count,
      );
    } on FormatException {
      line = ReceiptLineDraft(
        id: original.id,
        title: original.title,
        quantity: count,
        total: seed.isUnitPrice ? 0 : value,
        selected: false,
      );
      if (notice.isEmpty) notice = '수량·금액 범위를 확인해주세요.';
    }
    line.ocrProduct = name;
    line.ocrAmount = amount;
    line.ocrQuantity = quantity;
    line.ocrAmountIsUnitPrice = seed.isUnitPrice;
    line.ocrInputAmount = amount?.number;
    line.ocrNotice = notice;
    line.selected = notice.isEmpty && amount != null && count > 0;
    accumulatedNumbers = receiptNumbersWithCandidates(
      accumulatedNumbers,
      [amount, quantity].whereType<ReceiptOcrCandidate>().toList(),
    );
    reread.add(line);
  }
  if (!isCurrent()) return null;
  onCandidates?.call(accumulatedSource()); // 취소·실패한 작업은 누적 후보를 외부에 쓰지 않는다.
  return reread;
}
