import 'dart:convert';
import 'dart:math';

/// 무작위 UUID v4.
String randomUuid([Random? random]) {
  final r = random ?? Random.secure();
  final b = List<int>.generate(16, (_) => r.nextInt(256));
  b[6] = (b[6] & 0x0f) | 0x40;
  b[8] = (b[8] & 0x3f) | 0x80;
  final h = b.map((x) => x.toRadixString(16).padLeft(2, '0')).join();
  return '${h.substring(0, 8)}-${h.substring(8, 12)}-${h.substring(12, 16)}-'
      '${h.substring(16, 20)}-${h.substring(20)}';
}

/// 같은 내용을 다시 보낼 때 같은 id를 쓰게 한다.
///
/// 저장은 됐는데 응답만 늦어 실패로 보이면 사용자가 다시 누른다. id가 같으면 서버가
/// 두 번째를 거절하므로 두 번 등록되지 않는다. 내용을 고치면 새 id를 쓴다.
class SubmissionId {
  String? _content;
  String _id = '';

  String forContent(Object content) {
    final key = jsonEncode(content);
    if (key != _content) {
      _content = key;
      _id = randomUuid();
    }
    return _id;
  }
}
