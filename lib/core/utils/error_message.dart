import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' show ClientException;
import 'package:supabase_flutter/supabase_flutter.dart';

/// 예외를 사용자에게 보여 줄 문장으로 바꾼다. 예외 원문은 화면에 내보내지 않는다.
String userErrorMessage(Object error) {
  if (error is SocketException ||
      error is TimeoutException ||
      error is ClientException ||
      error is AuthRetryableFetchException) {
    return '네트워크 연결을 확인하고 다시 시도해 주세요.';
  }
  final expired = error is AuthException ||
      // PGRST301~303: 만료되거나 잘못된 토큰
      (error is PostgrestException &&
          (error.code?.startsWith('PGRST30') ?? false)) ||
      (error is StorageException && error.statusCode == '401');
  if (expired) return '로그인이 만료됐어요. 다시 로그인해 주세요.';
  return '잠시 후 다시 시도해 주세요.';
}
