# 인포워시 (InfoWash)

전국 셀프세차장 위치 정보 검색 앱

현재 위치 주변의 셀프세차장을 지도에서 빠르게 찾고, 상세 정보 확인 및 리뷰를 작성할 수 있습니다.

## 주요 기능

- **지도 기반 검색** — 네이버 지도에서 주변 셀프세차장을 마커로 표시, 줌 레벨에 따라 검색 반경 자동 조정 (1~10km)
- **목록 검색** — 이름/주소 기반 세차장 검색 및 페이지네이션
- **상세 정보** — 주소, 연락처, 운영시간, 베이 수, 가격, 편의시설(청소기·에어건·매트세척기·화장실·대기공간) 등
- **리뷰 시스템** — 청결도/시설/가격 3가지 항목 별점 + 텍스트 리뷰 + 사진 첨부(최대 2장)
- **즐겨찾기** — 로컬 저장 기반 오프라인 즐겨찾기
- **카카오 로그인** — OAuth PKCE 플로우 기반 소셜 로그인
- **Apple 로그인** — iPhone과 iPad에만 있음
- **정보 수정 제안/신고** — 사용자가 잘못된 정보를 신고하거나 수정 제안 가능

## 기술 스택

| 영역 | 기술 |
|------|------|
| Framework | Flutter 3.11+ / Dart 3.11+ |
| 상태 관리 | Riverpod + riverpod_generator |
| 라우팅 | GoRouter (딥링크 지원) |
| 백엔드 | Supabase (PostgreSQL + PostGIS + Auth + Storage + Edge Functions) |
| 지도 | Naver Map SDK (flutter_naver_map) |
| 인증 | Kakao OAuth via Supabase Auth (PKCE) |
| 모델 | Freezed + json_serializable |
| 로컬 저장 | SharedPreferences |

## 프로젝트 구조

```
lib/
├── main.dart
├── core/
│   ├── constants/          # 앱 상수 (API 키는 환경변수로 주입)
│   ├── router/             # GoRouter 라우팅 설정
│   ├── theme/              # Material Design 3 테마
│   └── utils/              # 유틸리티 (닉네임 생성기 등)
├── data/
│   ├── models/             # Freezed 데이터 모델 (CarWash, Review, Favorite)
│   └── repositories/       # Supabase 데이터 접근 계층
├── providers/              # Riverpod 프로바이더 (인증, 위치, 세차장, 리뷰 등)
└── presentation/
    ├── screens/            # 화면 (홈, 목록, 상세, 리뷰, 즐겨찾기, 로그인, 신고)
    └── widgets/            # 공통 위젯 (네비게이션 쉘, 별점 바)

scripts/                    # 데이터 수집 스크립트 (Python)
supabase/
├── functions/              # Edge Functions (PostGIS 기반 거리 검색)
└── migrations/             # DB 마이그레이션
```

## 데이터 수집

세차장 데이터는 이용 제한이 없는 공공데이터에서 수집합니다.

- **행정안전부 세차장정보**([data.go.kr 15155084](https://www.data.go.kr/data/15155084/openapi.do)) — 전국 세차장. 매월 비교해 승인받은 변경만 반영합니다([pipeline/README.md](pipeline/README.md)).

카카오 등 지도 서비스의 검색 결과(상호, 주소, 좌표, 전화)는 저장하지 않습니다.

## 환경 설정

### 1. 환경변수

`scripts/.env.example`을 참고하여 `scripts/.env` 파일을 생성합니다:

```env
SUPABASE_URL=https://your-project.supabase.co
SUPABASE_SERVICE_KEY=your-service-key
PUBLIC_API_KEY=your-public-api-key
```

### 2. Flutter 빌드

API 키는 `--dart-define`으로 주입합니다:

```bash
flutter run \
  --dart-define=SUPABASE_URL=https://your-project.supabase.co \
  --dart-define=SUPABASE_ANON_KEY=your-anon-key \
  --dart-define=NAVER_MAP_CLIENT_ID=your-naver-client-id
```

### 릴리스 빌드 (Play 업로드용 AAB)

툴체인: Flutter 3.50.x (Gradle 9.5 / AGP 9.3.1 / Kotlin 2.4.20). 아래 파일은 모두 gitignore 대상이며 **절대 커밋하지 않습니다.**

- `.env` — `SUPABASE_URL`, `SUPABASE_ANON_KEY`, `NAVER_MAP_CLIENT_ID`
- `android/local.properties` — `naver.map.client.id` (AndroidManifest 치환)
- `android/key.properties` — `storeFile`(키스토어 절대경로), `storePassword`, `keyAlias`, `keyPassword`

`android/key.properties`가 없거나 값이 비어 있으면 릴리스 빌드는 실패합니다(debug 서명 폴백 없음).

```bash
flutter build appbundle --release --dart-define-from-file=.env
keytool -printcert -jarfile build/app/outputs/bundle/release/app-release.aab   # 업로드 키 SHA-1 확인
```

업로드 전 `pubspec.yaml`의 `+빌드번호`(versionCode)가 Play Console 최신 값보다 큰지 확인합니다.

### iOS (iPhone, iPad)

Xcode 26과 iOS 15 이상이 필요합니다. 플러그인은 모두 Swift Package Manager로 받으므로 CocoaPods는 쓰지 않습니다.

```bash
flutter run -d <시뮬레이터> --dart-define-from-file=.env
flutter build ios --simulator --debug --dart-define-from-file=.env
```

- 번들 ID는 Android와 같은 `com.infowash.app`입니다. 네이버 클라우드 콘솔의 Maps Application에 이 값을 iOS Bundle ID로 등록해야 지도가 나옵니다.
- 네이버 지도 SDK는 `Package.resolved`에서 3.23.0으로 고정합니다. 3.24.3은 iOS 15 이상만 지원해 `flutter_naver_map` 1.4.4와 함께 빌드되지 않습니다.
- 키는 모두 위의 `.env`에서 읽습니다. `ios/` 안에는 키를 쓰지 않습니다.
- 카카오 로그인은 앱 안의 인증 창(`ios/Runner/WebLogin.swift`)에서 하고 `io.supabase.infowash://login-callback`으로 돌아옵니다. 이 주소는 인증 창에만 넘기고 `Info.plist`에는 등록하지 않습니다.
- Apple 로그인은 `ios/Runner/AppleLogin.swift`가 기본 인증 창을 띄우고, 받은 값을 Supabase에 넘깁니다. 이름과 이메일은 요청하지 않습니다. 시뮬레이터 빌드는 서명 없이 되지만, 실제 로그인은 App ID와 Supabase의 Apple 설정이 있어야 됩니다.
- Apple 계정을 지울 때 연결을 끊으려면 `delete-account` 함수에 `INFOWASH_APPLE_TEAM_ID`, `INFOWASH_APPLE_KEY_ID`, `INFOWASH_APPLE_PRIVATE_KEY`를 비밀값으로 넣습니다. 없으면 계정만 지웁니다. 카카오 연결은 `INFOWASH_KAKAO_ADMIN_KEY`(연결 해제만 할 수 있게 만든 어드민 키)가 있을 때 끊습니다.
- 실제 기기 설치와 App Store 업로드에는 Xcode에서 서명 팀을 골라야 합니다.

### 3. 코드 생성

Freezed/json_serializable 모델 변경 시:

```bash
dart run build_runner build --delete-conflicting-outputs
```

## 라우팅

| 경로 | 화면 | 비고 |
|------|------|------|
| `/` | 스플래시 | 앱 시작 |
| `/home` | 지도 (메인) | 하단 탭 |
| `/list` | 세차장 목록 | 하단 탭 |
| `/favorite` | 즐겨찾기 | 하단 탭 |
| `/detail/:id` | 세차장 상세 | |
| `/review/:id` | 리뷰 작성 | 로그인 필수 |
| `/report` | 정보 수정 제안 | 로그인 필수 |
| `/blocked` | 차단한 작성자 | |
| `/login` | 로그인 | |

## 라이선스

이 프로젝트는 개인 프로젝트로 별도의 라이선스가 지정되어 있지 않습니다.
