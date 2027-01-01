import 'package:flutter_test/flutter_test.dart';
import 'package:infowash/core/utils/content_filter.dart';

void main() {
  test('욕설을 찾는다. 기호를 끼워 넣어도 찾는다', () {
    for (final text in ['아 씨발 진짜', '씨.발', '병~신 같은 곳', 'FUCK this', 'ㅅㅂ']) {
      expect(hasBannedWord(text), isTrue, reason: text);
    }
  });

  test('다른 뜻으로 쓰는 말은 막지 않는다', () {
    for (final text in [
      '다시 발견한 좋은 세차장',
      '다시발견한 세차장',
      '드라이브의 시발점으로 좋아요',
      '늦은 시간에는 가지 마세요. 기대도 하지 마세요',
      '새끼 고양이가 있어요',
      '물이 약해요. 다시는 안 갑니다!',
    ]) {
      expect(hasBannedWord(text), isFalse, reason: text);
    }
  });
}
