import 'package:flutter/material.dart';
import 'models.dart';
import 'receipt_selection_screen.dart';

/// 촬영/앨범 선택 단계에는 사진 경로만 보관하고 OCR은 실행하지 않는다.
class ReceiptPhotoPage {
  const ReceiptPhotoPage({required this.path});
  final String path;
}

/// 장별 선택을 독립 ID와 원래 사진 좌표로 모은다. 같은 상품의 중복은 사용자가 검토에서 제외한다.
ReceiptDraft combineReceiptPages(List<ReceiptDraft> pages) {
  if (pages.isEmpty || pages.any((page) => page.ocrResult == null)) {
    throw const FormatException('선택한 영수증 사진을 확인해주세요.');
  }
  final first = pages.first;
  return ReceiptDraft(
    id: 'pages-${first.id}',
    store: first.store,
    purchasedOn: first.purchasedOn,
    condition: first.condition,
    share: first.share,
    ocrResult: first.ocrResult,
    ocrPages: [for (final page in pages) page.ocrResult!],
    lines: [
      for (var i = 0; i < pages.length; i++)
        for (final line in pages[i].lines)
          ReceiptLineDraft(
            id: 'page-$i-${line.id}',
            title: line.title,
            quantity: line.quantity,
            total: line.total,
            selected: line.selected,
            itemId: line.itemId,
            spec: line.spec,
            ocrProduct: line.ocrProduct,
            ocrAmount: line.ocrAmount,
            ocrQuantity: line.ocrQuantity,
            ocrAmountIsUnitPrice: line.ocrAmountIsUnitPrice,
            ocrInputAmount: line.ocrInputAmount,
            ocrNotice: line.ocrNotice,
            receiptPhotoIndex: i,
            setParentId: line.setParentId.isEmpty
                ? ''
                : 'page-$i-${line.setParentId}',
          ),
    ],
  );
}

/// 각 장에서 첫 상품 기준을 새로 받는다. 완료한 장은 보존하며 모든 장이 끝나야 통합 검토 초안을 반환한다.
Future<ReceiptDraft?> selectReceiptPages(
  BuildContext context,
  List<ReceiptPhotoPage> pages, {
  required Map<ReceiptPhotoPage, ReceiptDraft> selections,
  required Map<ReceiptPhotoPage, ReceiptDraft> recognizedPages,
  required Future<ReceiptDraft?> Function(ReceiptPhotoPage) recognize,
  required bool Function() isCurrent,
}) async {
  for (var i = 0; i < pages.length; i++) {
    if (!context.mounted || !isCurrent()) return null;
    final page = pages[i];
    if (selections.containsKey(page)) continue;
    var draft = recognizedPages[page];
    if (draft == null) {
      draft = await recognize(page); // 촬영 완료 이후 해당 장을 선택할 때 처음 읽는다.
      if (draft == null || !context.mounted || !isCurrent()) {
        return null;
      }
      recognizedPages[page] = draft; // 취소 후 다시 선택해도 완료된 OCR을 반복하지 않는다.
    }
    final selected = await Navigator.push<ReceiptDraft>(
      context,
      MaterialPageRoute(
        builder: (_) => ReceiptSelectionScreen(
          draft: draft!,
          pageNumber: i + 1,
          pageCount: pages.length,
        ),
      ),
    );
    // 취소·계정 변경·화면 종료 시 다음 장과 최종 검토로 진행하지 않는다.
    if (selected == null || !context.mounted || !isCurrent()) {
      return null;
    }
    selections[page] = selected;
  }
  return combineReceiptPages([for (final page in pages) selections[page]!]);
}
