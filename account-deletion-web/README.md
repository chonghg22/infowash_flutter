# 웹 계정 삭제 화면

앱이 없는 사람이 카카오로 로그인해 자기 계정을 지우는 한 장짜리 화면입니다. 앱과 같은 `delete-account` 함수를 부릅니다. 외부 스크립트는 쓰지 않습니다.

주소(열린 뒤): `https://chonghg22.github.io/infowash_flutter/delete-account/`

## 정한 것

- **로그인만으로는 아무것도 지우지 않습니다.** 닉네임과 지워지는 것을 보여 주고, 동의한 뒤 누를 때만 지웁니다.
- **프로필을 만들지 않습니다.** 읽기만 합니다.
- **처음 로그인한 카카오 계정**은 로그인하는 순간 Supabase가 빈 로그인 계정(카카오 회원 식별 값)을 만듭니다. 화면이 이 사실을 알리고, 같은 단추로 지울 수 있게 합니다. 자동으로 지우지는 않습니다. 지우지 않고 나가면 빈 로그인 계정이 남습니다.
- **다른 앱도 쓰는 로그인 계정**은 함수가 남기고, 화면도 남겼다고 알립니다.
- **로그인 정보는 화면의 변수에만 둡니다.** 로그인하러 나갔다 오는 동안 PKCE 확인 값만 이 탭의 `sessionStorage`에 두고 돌아오면 지웁니다. 끝내거나 나가면 서버의 로그인도 끊습니다.
- **로그인할 때마다 카카오가 다시 확인합니다**(`prompt=login`). 함께 쓰는 컴퓨터에 남은 카카오 로그인으로 남의 계정을 지우는 일을 막습니다. 카카오톡 안의 브라우저는 이 기능을 지원하지 않아 다른 브라우저로 열도록 알립니다.
- **같은 출처**: `chonghg22.github.io` 아래의 다른 화면은 이 화면과 같은 출처입니다. 그 아래에 외부 스크립트나 사용자가 쓴 글을 보여 주는 화면을 올리지 않습니다. 그래야 하면 이 화면을 따로 된 도메인으로 옮깁니다.
- **다른 사이트 안에 끼워 넣으면** 아무 단추도 보이지 않습니다. GitHub Pages는 `X-Frame-Options`를 보낼 수 없어 화면이 직접 봅니다.

## 값 넣기

저장소에는 서버 주소와 공개 키를 넣지 않습니다. 배포할 때 이미 있는 저장소 비밀값 `SUPABASE_URL`과 `SUPABASE_ANON_KEY`를 `build.mjs`가 화면에 넣습니다. 둘 다 앱 파일에도 들어 있는 공개 값이고, 배포된 화면에서도 보입니다. 이렇게 하면 키를 바꿀 때 코드를 고치지 않아도 되고, 관리자 키(service_role, `sb_secret_`)가 들어오면 `build.mjs`가 멈춥니다.

## 여는 순서

1. Supabase → Authentication → URL Configuration → Redirect URLs에 아래 한 줄을 더합니다. 기존 값은 그대로 둡니다. 끝의 `/`까지 같아야 합니다.
   `https://chonghg22.github.io/infowash_flutter/delete-account/`
2. 저장소 Settings → Pages → Source를 **GitHub Actions**로 고릅니다.
3. Actions → `account-deletion-page` → main에서 실행합니다.
4. 시험용 카카오 계정으로 끝까지 확인한 뒤 문서와 Play Console에 주소를 적습니다.

닫을 때는 Play Console과 문서의 주소를 먼저 되돌린 뒤 Pages를 끄고, 1번에서 더한 한 줄을 지웁니다.

## 시험

```
node --test account-deletion-web/*.test.mjs
```
