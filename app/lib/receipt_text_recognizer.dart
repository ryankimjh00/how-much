import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

/// 영수증과 메모에서 공통으로 사용하는 한국어 ML Kit 인식기다.
class ReceiptTextRecognizer {
  TextRecognizer? _recognizer;
  bool _closed = false;

  /// 인식한 글자와 좌표를 반환한다. 호출자는 인식이 끝난 뒤 [close]를 호출한다.
  Future<RecognizedText> processImage(InputImage image) async {
    if (_closed) throw StateError('종료된 OCR 인식기입니다.');
    // 첫 요청에 만든 모델을 같은 사진의 부분 인식에도 재사용한다.
    final recognizer = _recognizer ??= TextRecognizer(
      script: TextRecognitionScript.korean,
    );
    return recognizer.processImage(image);
  }

  /// 사용을 마친 네이티브 인식기를 해제한다. 여러 번 호출해도 한 번만 해제한다.
  Future<void> close() async {
    if (_closed) return;
    // 네이티브에서 해제하는 동안 새 인식 요청이 들어오는 것을 막는다.
    _closed = true;
    await _recognizer?.close();
  }
}
