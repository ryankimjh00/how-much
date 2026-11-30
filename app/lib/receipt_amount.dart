import 'models.dart';

/// 단가/총액 입력을 기존 수량·결제금액 모델로 변환한다. 필수 수량 누락과 곱셈 초과를 거부한다.
ReceiptLineDraft receiptLineFromAmount({
  required String id,
  required String title,
  required int amount,
  required bool isUnitPrice,
  int? quantity,
}) {
  if (amount < 0 || amount > 9999999) {
    throw const FormatException('금액은 0~9,999,999원으로 입력해주세요.');
  }
  if (!isUnitPrice && quantity == null) {
    throw const FormatException('상품 결제금액을 입력할 때는 수량이 필요해요.');
  }
  final confirmedQuantity = quantity ?? 1;
  if (confirmedQuantity < 1 || confirmedQuantity > 999) {
    throw const FormatException('수량은 1~999개로 입력해주세요.');
  }
  final total = isUnitPrice ? amount * confirmedQuantity : amount;
  if (total > 9999999) {
    throw const FormatException('수량을 곱한 상품 결제금액은 9,999,999원을 넘을 수 없어요.');
  }
  return ReceiptLineDraft(
    id: id,
    title: title,
    quantity: confirmedQuantity,
    total: total,
  );
}
