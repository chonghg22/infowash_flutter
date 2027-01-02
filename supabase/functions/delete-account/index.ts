// 계정 삭제(회원 탈퇴) Edge Function.
//
// 앱이 로그인한 사용자의 JWT로 호출하면, 그 JWT로 확인한 본인 계정만 삭제한다.
//   1) review-images 버킷에서 저장소 소유자 기록이 본인인 사진 삭제
//   2) infowash.review / favorite / report / user_profile 행 삭제
//   3) 로그인 계정(auth.users) 삭제. 같은 프로젝트의 다른 앱도 쓰는 사람이면 남긴다
//   4) 3에서 정말 지웠으면 Apple과 카카오 연결 끊기(apple.ts, kakao.ts). 실패해도 삭제는 성공이다
//      다른 앱이 같은 카카오 회원번호를 쓰고 있으면 카카오 연결은 남긴다
//
// 먼저 적용할 SQL: supabase/migrations/20261226100000_delete_account_owned_photos.sql
//                  supabase/migrations/20261227100000_delete_account_keep_shared_login.sql
// (없으면 아무것도 지우지 않고 500을 돌려준다.)
//                  supabase/migrations/20270102000000_delete_account_kakao_in_use.sql
// (없으면 계정은 지우고 카카오 연결만 남긴다.)
//
// 꼭 필요한 환경변수는 Supabase가 함수 런타임에 자동 주입하는 값뿐이다:
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
// 연결 끊기에만 쓰는 값(함수 비밀값으로 넣는다. 없으면 그 연결만 남는다):
//   INFOWASH_APPLE_TEAM_ID, INFOWASH_APPLE_KEY_ID, INFOWASH_APPLE_PRIVATE_KEY(.p8 내용)
//   INFOWASH_KAKAO_ADMIN_KEY(연결 해제만 할 수 있게 만든 어드민 키)
// service role 값과 Apple, 카카오 키는 저장소·코드에 두지 않는다.
//
// 모든 단계는 다시 호출해도 안전(idempotent)하므로, 중간에 실패하면
// 앱에서 다시 시도하면 된다. 로그인 계정은 마지막에 지운다.

import { createClient } from 'npm:@supabase/supabase-js@2.49.4';

import { appleKey, revokeApple } from './apple.ts';
import { handleDeleteAccount } from './handler.ts';
import { kakaoKey, unlinkKakao } from './kakao.ts';

const BUCKET = 'review-images';
const SCHEMA = 'infowash';

Deno.serve((req: Request) => {
  const admin = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
  const db = admin.schema(SCHEMA);
  const env = (name: string) => Deno.env.get(name);
  const apple = appleKey(env);
  const kakao = kakaoKey(env);

  return handleDeleteAccount(req, {
    async getUser(token) {
      const { data, error } = await admin.auth.getUser(token);
      // 4xx는 잘못된 토큰(401). 인증 서버 장애는 로그를 남기고 500으로 답한다.
      const status = error?.status ?? 0;
      if (error && !(status >= 400 && status < 500)) throw error;
      const user = error ? null : data?.user;
      if (!user) return null;
      // Supabase는 sub가 없는 로그인 수단을 만들지 않는다. 카카오의 sub는 회원번호다.
      const sub = (provider: string) =>
        user.identities?.find((i) => i.provider === provider)?.identity_data?.sub;
      return { id: user.id, appleSub: sub('apple'), kakaoId: sub('kakao') };
    },
    async listOwnedPhotos(uid, limit) {
      const { data, error } = await db.rpc('delete_account_owned_photos', {
        p_user_id: uid,
        p_limit: limit,
      });
      return { data, error };
    },
    removePhotos: (paths) => admin.storage.from(BUCKET).remove(paths),
    async deleteRows(table, column, uid) {
      const { error } = await db.from(table).delete().eq(column, uid);
      return { error };
    },
    async usedElsewhere(uid) {
      const { data, error } = await db.rpc('delete_account_used_elsewhere', { p_user_id: uid });
      return { data, error };
    },
    async finishAccount(uid) {
      const { data, error } = await db.rpc('delete_account_finish', { p_user_id: uid });
      return { data, error };
    },
    async kakaoInUse(id) {
      const { data, error } = await db.rpc('delete_account_kakao_in_use', { p_kakao_id: id });
      // 오류 글에는 회원번호가 섞일 수 있어 코드만 남긴다.
      return { data, error: error && { message: `code=${error.code || '없음'}` } };
    },
    revokeApple: apple && ((code, sub) => revokeApple(apple, code, sub)),
    unlinkKakao: kakao ? (id) => unlinkKakao(kakao, id) : null,
    log: (m) => console.log(m),
    logError: (m) => console.error(m),
  });
});
