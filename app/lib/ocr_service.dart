import 'receipt_text_recognizer.dart';
import 'receipt_pages.dart';
import 'receipt_product_regions.dart';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'receipt_image.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';

import 'models.dart';
import 'memo_text_recognizer.dart';
import 'receipt_ocr.dart';
import 'receipt_column_scan.dart';

class OcrService {
  final ImagePicker _picker = ImagePicker();

  Future<ReceiptDraft?> pickFromGallery({
    Future<Uint8List?> Function(Uint8List)? correctPhoto,
  }) async {
    final image = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 92,
      maxWidth: 2400,
    );
    if (image == null) return null;
    final original = await File(image.path).readAsBytes();
    final corrected = correctPhoto == null
        ? original
        : await correctPhoto(original);
    if (corrected == null) return null; // 모서리 확인 취소 시 OCR을 실행하지 않는다.
    return recognizePath(
      image.path,
      allowManualRegions: true,
      photoBytes: corrected,
    );
  }

  /// 앨범에서 사진 경로만 수집한다. OCR은 실행하지 않으며 취소하면 빈 목록을 반환한다.
  Future<List<ReceiptPhotoPage>> pickReceiptPages({required int limit}) async {
    final images = await _picker.pickMultiImage(
      imageQuality: 92,
      maxWidth: 2400,
      limit: limit,
    );
    return [
      for (final image in images) ReceiptPhotoPage(path: image.path),
    ]; // 앨범에서 고를 때는 파일 경로만 반환한다.
  }

  Future<List<MemoLineDraft>?> pickMemo(ImageSource source) async {
    final image = await _picker.pickImage(
      source: source,
      imageQuality: 92,
      maxWidth: 2400,
    );
    if (image == null) return null;
    return recognizeMemoPath(image.path);
  }

  Future<List<MemoLineDraft>> recognizeMemoPath(String path) async {
    final lines = parseMemoText(await MemoTextRecognizer().processImage(path));
    if (lines.isEmpty) {
      throw const FormatException('메모에서 상품을 찾지 못했어요. 다시 촬영하거나 직접 입력해주세요.');
    }
    return lines;
  }

  /// 영수증 검토에 쓸 초안과 OCR 원문·좌표를 함께 반환한다.
  Future<ReceiptDraft> recognizePath(
    String path, {
    bool allowManualRegions = false,
    Uint8List? photoBytes,
  }) async {
    // 같은 사진을 다시 읽을 때는 인식기를 재사용한다. 사진마다 인식기는 따로 둔다.
    final recognizer = ReceiptTextRecognizer();
    try {
      return await _recognizeReceiptDraft(
        path,
        photoBytes: photoBytes,
        allowManualRegions: allowManualRegions,
        recognizer: recognizer,
      );
    } finally {
      await recognizer.close();
    }
  }

  Future<ReceiptDraft> _recognizeReceiptDraft(
    String path, {
    required Uint8List? photoBytes,
    required bool allowManualRegions,
    required ReceiptTextRecognizer recognizer,
  }) async {
    final photo = await _recognizeReceiptPhoto(path, photoBytes, recognizer);
    final recognized = photo.recognized;
    final draft = parseReceiptText(
      recognized.text,
      id: DateTime.now().microsecondsSinceEpoch.toString(),
    );
    // 사진 선택 화면은 인식된 글자가 없어도 사용자가 직접 영역을 지정할 수 있다.
    if (recognized.text.trim().isEmpty && !allowManualRegions) {
      throw const FormatException('영수증을 읽지 못했어요. 다시 촬영하거나 직접 입력해주세요.');
    }
    final result = mergeReceiptProductRegions(
      receiptOcrFromRecognizedText(recognized, path, photoBytes: photo.bytes),
    );
    draft.ocrResult = result;
    if (result.products.any((product) => product.isMergedName)) {
      try {
        final bytes = photo.bytes;
        draft.ocrResult = await rereadMergedProductNames(
          result,
          (bounds) => _recognizeRegion(bytes, bounds, recognizer: recognizer),
        );
      } on FileSystemException {
        // 일부 이름을 다시 읽지 못했다면 전체 인식에서 얻은 이름과 좌표를 쓴다.
      }
    }
    return draft;
  }

  // 표시할 사진과 그 사진에서 읽은 좌표를 함께 반환한다.
  Future<({RecognizedText recognized, Uint8List bytes})> _recognizeReceiptPhoto(
    String path,
    Uint8List? photoBytes,
    ReceiptTextRecognizer recognizer,
  ) async {
    final original = photoBytes ?? await File(path).readAsBytes();
    final firstPhoto = await prepareReceiptPhoto(original);
    final firstResult = await _recognizePhoto(
      firstPhoto.bytes,
      recognizer: recognizer,
    );
    final angle = estimateReceiptTilt([
      for (final block in firstResult.blocks)
        for (final line in block.lines)
          [
            for (final point in line.cornerPoints)
              ui.Offset(point.x.toDouble(), point.y.toDouble()),
          ],
    ]);
    if (angle != 0) {
      try {
        // 첫 확대 사진을 재확대하지 않고 최초 원본에 확대와 회전을 함께 적용한다.
        final corrected = await prepareReceiptPhoto(original, angle: angle);
        final recognized = await _recognizePhoto(
          corrected.bytes,
          recognizer: recognizer,
        );
        if (recognized.text.trim().isNotEmpty) {
          return (recognized: recognized, bytes: corrected.bytes);
        }
      } catch (_) {
        // 보정 재시도에 실패하면 첫 확대 사진과 그 좌표를 함께 유지한다.
      }
    }
    return (recognized: firstResult, bytes: firstPhoto.bytes);
  }

  // 호출별 임시 사진은 첫 인식과 재인식의 성공·실패 모두 정리한다.
  Future<RecognizedText> _recognizePhoto(
    Uint8List bytes, {
    ReceiptTextRecognizer? recognizer, // 사진별 호출자가 소유하는 인식기를 사용한다.
  }) async {
    final directory = await Directory.systemTemp.createTemp('receipt-ocr-');
    try {
      final file = File('${directory.path}/photo.png');
      await file.writeAsBytes(bytes, flush: true);
      return await _recognize(file.path, recognizer: recognizer);
    } finally {
      await directory.delete(recursive: true);
    }
  }

  /// 현재 한 장의 자동 선택 동안 사진·인식기만 재사용하고 작업 완료/취소/실패 후 정리한다.
  Future<T> withReceiptRegionSession<T>(
    Uint8List bytes,
    Future<T> Function(ReceiptRegionSession session) work, {
    bool parallelQuantity = false, // 사진은 공유하고 수량 전용 인식기/파일만 추가한다.
  }) async {
    final codec = await ui.instantiateImageCodec(bytes);
    ui.Image? photo;
    Directory? directory;
    ReceiptRegionSession? session;
    try {
      photo = (await codec.getNextFrame()).image;
      directory = await Directory.systemTemp.createTemp('receipt-session-');
      final quantitySession = parallelQuantity
          ? ReceiptRegionSession._(photo, directory, fileName: 'quantity.png')
          : null;
      session = ReceiptRegionSession._(
        photo,
        directory,
        quantitySession: quantitySession,
      );
      return await work(session);
    } finally {
      // 진행 중 호출이 끝나기 전 사진/파일/네이티브 인식기를 해제하지 않는다.
      try {
        await session?._close();
      } finally {
        photo?.dispose();
        codec.dispose();
        await directory?.delete(recursive: true);
      }
    }
  }

  /// 표시 사진 좌표의 부분만 인식하고 임시 파일과 인식기를 완료·실패 모두 정리한다.
  Future<String> recognizeRegion(Uint8List bytes, ui.Rect bounds) {
    return _recognizeRegion(bytes, bounds);
  }

  // 사진 초안 안에서만 인식기를 공유하며 독립 영역 인식의 종료 계약은 유지한다.
  Future<String> _recognizeRegion(
    Uint8List bytes,
    ui.Rect bounds, {
    ReceiptTextRecognizer? recognizer,
  }) async {
    final cropped = await cropReceiptRegion(bytes, bounds);
    final directory = await Directory.systemTemp.createTemp('receipt-region-');
    try {
      final image = File('${directory.path}/region.png');
      await image.writeAsBytes(cropped, flush: true);
      // 부분 인식에도 전체 사진과 같은 방향 기준을 적용해 세로 글씨를 거른다.
      final recognized = await _recognize(image.path, recognizer: recognizer);
      return receiptHorizontalText(
        receiptOcrFromRecognizedText(recognized, image.path),
      );
    } finally {
      await directory.delete(recursive: true);
    }
  }

  /// 열 크롭의 가로 행 위치를 보정 사진 좌표로 반환한다. 문자열의 숫자 정확도와 위치 탐색을 분리한다.
  Future<List<ReceiptOcrCandidate>> recognizeRegionRows(
    Uint8List bytes,
    ui.Rect bounds,
  ) async {
    // 호출 영역을 정수 경계로 맞춰 실제 크롭과 좌표 복원의 기준을 일치시킨다.
    final crop = ui.Rect.fromLTRB(
      bounds.left.floorToDouble(),
      bounds.top.floorToDouble(),
      bounds.right.ceilToDouble(),
      bounds.bottom.ceilToDouble(),
    );
    final cropped = await cropReceiptRegion(bytes, crop);
    final recognized = await _recognizePhoto(cropped);
    return receiptCropRowsInPhoto(
      receiptOcrFromRecognizedText(recognized, ''),
      crop,
    );
  }

  Future<RecognizedText> _recognize(
    String path, {
    ReceiptTextRecognizer? recognizer,
  }) async {
    // 공유 인식기는 소유자가 마지막 OCR 후 해제한다.
    if (recognizer != null) {
      return recognizer.processImage(InputImage.fromFilePath(path));
    }
    final ownedRecognizer = ReceiptTextRecognizer(); // 전체·부분 OCR은 ML Kit를 사용한다.
    try {
      final result = await ownedRecognizer.processImage(
        InputImage.fromFilePath(path),
      );
      return result;
    } finally {
      await ownedRecognizer.close();
    }
  }
}

/// 한 사진 전용 부분 OCR 세션이다. 순차 호출하며 세션 밖으로 보관하지 않는다.
class ReceiptRegionSession {
  ReceiptRegionSession._(
    this._photo,
    this._directory, {
    String fileName = 'region.png',
    this.quantitySession,
  }) : _fileName = fileName,
       _recognizer = ReceiptTextRecognizer(); // 수량·금액도 같은 ML Kit 경로를 사용한다.
  /// 같은 사진을 공유하는 별도 수량 작업자다. 각 작업자 내부는 순차 호출한다.
  final ReceiptRegionSession? quantitySession;
  final String _fileName;
  final ui.Image _photo;
  final Directory _directory;
  final ReceiptTextRecognizer _recognizer;
  Future<RecognizedText>? _pending;
  bool _closed = false;

  Future<RecognizedText> _read(ui.Rect bounds) async {
    if (_closed || _pending != null) {
      throw StateError('사진 인식 세션은 열린 상태에서 순차 호출해야 합니다.');
    }
    final pending = _process(bounds);
    _pending = pending;
    try {
      return await pending;
    } finally {
      _pending = null;
    }
  }

  Future<RecognizedText> _process(ui.Rect bounds) async {
    final cropped = await cropDecodedReceiptRegion(_photo, bounds);
    final file = File('${_directory.path}/$_fileName');
    await file.writeAsBytes(cropped, flush: true);
    return await _recognizer.processImage(InputImage.fromFilePath(file.path));
  }

  /// 기존 부분 인식과 같이 세로 글씨를 제외하고 가로 글씨만 반환한다.
  Future<String> recognizeRegion(ui.Rect bounds) async {
    final recognized = await _read(bounds);
    return receiptHorizontalText(receiptOcrFromRecognizedText(recognized, ''));
  }

  /// 수량 주변의 같은 높이 행을 함께 읽되 지정한 수량 영역 안의 값만 반환한다.
  Future<String> recognizeQuantityRegion(
    ui.Rect bounds, {
    required double horizontalContext,
  }) async {
    if (!bounds.isFinite ||
        bounds.isEmpty ||
        !horizontalContext.isFinite ||
        horizontalContext < 0) {
      throw const FormatException('사진 안의 수량 영역을 선택해주세요.');
    }
    // 작은 1도 행 문맥으로 인식하며 높이는 늘리지 않아 아래 상품을 읽지 않는다.
    final crop = ui.Rect.fromLTRB(
      (bounds.left - horizontalContext).clamp(0, _photo.width).floorToDouble(),
      bounds.top.clamp(0, _photo.height).floorToDouble(),
      (bounds.right + horizontalContext).clamp(0, _photo.width).ceilToDouble(),
      bounds.bottom.clamp(0, _photo.height).ceilToDouble(),
    );
    final recognized = await _read(crop);
    final result = receiptOcrFromRecognizedText(recognized, '');
    final values = <int>{};
    for (final candidate in result.numbers) {
      final center = candidate.bounds.center + crop.topLeft;
      if (!bounds.contains(center)) {
        continue; // 가격·할인 열의 숫자는 수량으로 가져오지 않는다.
      }
      final value = candidate.number!;
      if (value < 1 || value > 999) return '';
      values.add(value);
    }
    // 서로 다른 수량이 겹치거나 인식이 비면 임의의 1로 확정하지 않는다.
    return values.length == 1 ? values.single.toString() : '';
  }

  /// 크롭 행을 현재 표시 사진의 원본 좌표로 복원한다.
  Future<List<ReceiptOcrCandidate>> recognizeRegionRows(ui.Rect bounds) async {
    final crop = ui.Rect.fromLTRB(
      bounds.left.floorToDouble(),
      bounds.top.floorToDouble(),
      bounds.right.ceilToDouble(),
      bounds.bottom.ceilToDouble(),
    );
    final recognized = await _read(crop);
    return receiptCropRowsInPhoto(
      receiptOcrFromRecognizedText(recognized, ''),
      crop,
    );
  }

  Future<void> _close() async {
    _closed = true;
    try {
      await _pending;
    } catch (_) {
      // 인식 오류는 호출자에게 전달하며 정리까지 막지 않도록 한다.
    } finally {
      await Future.wait<void>([
        _recognizer.close(),
        if (quantitySession != null) quantitySession!._close(),
      ]); // 두 인식기의 종료까지 기다린 뒤 공유 사진·파일을 정리한다.
    }
  }
}

/// ML Kit 줄·단어 좌표를 보존한다. 단어가 없는 줄은 줄 좌표를 대신 사용한다.
ReceiptOcrResult receiptOcrFromRecognizedText(
  RecognizedText recognized,
  String path, {
  Uint8List? photoBytes,
}) {
  final rows = <ReceiptOcrRow>[];
  for (
    var blockIndex = 0;
    blockIndex < recognized.blocks.length;
    blockIndex++
  ) {
    final block = recognized.blocks[blockIndex];
    for (var lineIndex = 0; lineIndex < block.lines.length; lineIndex++) {
      final line = block.lines[lineIndex];
      final id = 'block-$blockIndex-line-$lineIndex';
      final tokens = <ReceiptOcrToken>[];
      for (var index = 0; index < line.elements.length; index++) {
        final element = line.elements[index];
        tokens.add(
          ReceiptOcrToken(
            id: '$id-element-$index',
            text: element.text,
            bounds: element.boundingBox,
            angle: element.angle ?? line.angle,
          ),
        );
      }
      if (tokens.isEmpty) {
        tokens.add(
          ReceiptOcrToken(
            id: '$id-fallback',
            text: line.text,
            bounds: line.boundingBox,
            angle: line.angle,
          ),
        );
      }
      rows.add(
        ReceiptOcrRow(
          id: id,
          text: line.text,
          bounds: line.boundingBox,
          tokens: tokens,
        ),
      );
    }
  }
  return buildReceiptOcrResult(
    text: recognized.text,
    photoPath: path,
    photoBytes: photoBytes,
    rows: rows,
  );
}
