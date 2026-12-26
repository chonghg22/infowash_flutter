/// 올릴 수 있는 사진 형식.
enum ImageFormat {
  jpeg('jpg', 'image/jpeg'),
  png('png', 'image/png');

  const ImageFormat(this.extension, this.contentType);
  final String extension;
  final String contentType;

  /// 파일 앞부분 바이트로 실제 형식을 가린다. 올릴 수 없는 형식이면 null.
  ///
  /// 사진 선택기는 사진을 줄이면서 JPEG나 PNG로 다시 저장하지만 이름은 `.heic`,
  /// `.webp`로 남겨 두므로 확장자를 믿을 수 없다. 다른 형식이 그대로 왔다면 기기가
  /// 풀지 못한 사진이라 올려도 보이지 않는다.
  static ImageFormat? of(List<int> bytes) {
    bool startsWith(List<int> magic) =>
        bytes.length >= magic.length &&
        [for (var i = 0; i < magic.length; i++) bytes[i] == magic[i]]
            .every((same) => same);
    if (startsWith(const [0xFF, 0xD8, 0xFF])) return jpeg;
    if (startsWith(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])) {
      return png;
    }
    return null;
  }
}
