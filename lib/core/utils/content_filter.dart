/// 리뷰에 쓸 수 없는 욕설이 들어 있는지.
///
/// 다른 뜻으로도 쓰는 말('새끼 고양이', '보지 마세요')은 넣지 않는다. 여기서 걸리지 않는
/// 내용은 신고와 차단으로 처리한다.
bool hasBannedWord(String text) =>
    _banned.hasMatch(text.toLowerCase().replaceAll(_fillers, ''));

/// 글자 사이에 끼워 넣는 기호. 띄어쓰기는 빼지 않는다('다시 발견').
final _fillers = RegExp(r'[.,\-_*~!^/|]');

final _banned = RegExp(
  '씨발|씨팔|(?<!다)시발(?![점역택])|ㅅㅂ|ㅆㅂ|병신|좆|개새끼|개색끼|지랄|느금마|니애미|'
  r'\bfuck|\bbitch',
);
