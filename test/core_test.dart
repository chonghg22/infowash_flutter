import 'dart:async';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:infowash/core/network/timeout_client.dart';
import 'package:infowash/core/utils/error_message.dart';
import 'package:infowash/core/utils/image_format.dart';
import 'package:infowash/core/utils/submission_id.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() {
  group('TimeoutClient', () {
    TimeoutClient client(MockClientStreamHandler handler) => TimeoutClient(
          inner: MockClient.streaming(handler),
          timeout: const Duration(milliseconds: 30),
          longTimeout: const Duration(milliseconds: 300),
        );
    final never = Completer<http.StreamedResponse>().future;

    test('응답이 없으면 끝낸다', () {
      expect(
        client((_, __) => never).get(Uri.parse('https://x/rest/v1/car_wash')),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('본문이 오다가 멈춰도 끝낸다', () {
      final body = StreamController<List<int>>()..add([1]);
      addTearDown(body.close);
      expect(
        client((_, __) async => http.StreamedResponse(body.stream, 200))
            .get(Uri.parse('https://x/rest/v1/car_wash')),
        throwsA(isA<TimeoutException>()),
      );
    });

    test('사진 업로드는 더 오래 기다린다', () async {
      final res = await client((_, __) async {
        await Future<void>.delayed(const Duration(milliseconds: 80));
        return http.StreamedResponse(Stream.value([1]), 200);
      }).post(Uri.parse('https://x/storage/v1/object/a'));
      expect(res.statusCode, 200);
    });
  });

  test('오류 문장은 원인에 맞고 원문을 담지 않는다', () {
    const secret = 'https://secret.example/rest';
    final network = [
      const SocketException(secret),
      TimeoutException(secret),
      http.ClientException(secret),
      AuthRetryableFetchException(message: secret),
    ];
    for (final e in network) {
      expect(userErrorMessage(e), contains('네트워크'));
    }
    final expired = [
      const PostgrestException(message: secret, code: 'PGRST301'),
      const AuthException(secret),
      const StorageException(secret, statusCode: '401'),
    ];
    for (final e in expired) {
      expect(userErrorMessage(e), contains('다시 로그인'));
    }
    const other = PostgrestException(message: secret, code: '42501');
    expect(userErrorMessage(other), '잠시 후 다시 시도해 주세요.');
    for (final e in [...network, ...expired, other]) {
      expect(userErrorMessage(e), isNot(contains('secret')));
    }
  });

  test('사진 형식은 이름이 아니라 내용으로 가린다', () {
    expect(ImageFormat.of([0xFF, 0xD8, 0xFF, 0xE0]), ImageFormat.jpeg);
    expect(
      ImageFormat.of([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0]),
      ImageFormat.png,
    );
    // HEIC(....ftypheic), 빈 파일, 잘린 파일
    expect(ImageFormat.of([0, 0, 0, 24, ...'ftypheic'.codeUnits]), isNull);
    expect(ImageFormat.of([]), isNull);
    expect(ImageFormat.of([0xFF, 0xD8]), isNull);
  });

  test('같은 내용은 같은 id, 고친 내용은 새 id를 쓴다', () {
    final id = SubmissionId();
    final first = id.forContent(['좋아요', 5]);
    expect(id.forContent(['좋아요', 5]), first);
    expect(id.forContent(['좋아요', 4]), isNot(first));
    // 되돌리면 처음 id로 돌아온다. 처음 것이 이미 저장됐을 수 있다.
    expect(id.forContent(['좋아요', 5]), first);
  });
}
