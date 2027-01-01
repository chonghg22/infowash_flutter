// 계정 삭제(회원 탈퇴) Edge Function.
//
// 앱이 로그인한 사용자의 JWT로 호출하면, 그 JWT로 확인한 본인 계정만 삭제한다.
//   1) review-images 버킷에서 저장소 소유자 기록이 본인인 사진 삭제
//   2) infowash.review / favorite / report / user_profile 행 삭제
//   3) 로그인 계정(auth.users) 삭제. 같은 프로젝트의 다른 앱도 쓰는 사람이면 남긴다
//   4) Apple로 로그인한 사람이면 Apple 연결 끊기(apple.ts). 실패해도 삭제는 성공이다
// 카카오 연결 끊기(unlink)는 하지 않는다(앱 데이터만 삭제).
//
// 먼저 적용할 SQL: supabase/migrations/20261226100000_delete_account_owned_photos.sql
//                  supabase/migrations/20261227100000_delete_account_keep_shared_login.sql
// (없으면 아무것도 지우지 않고 500을 돌려준다.)
//
// 꼭 필요한 환경변수는 Supabase가 함수 런타임에 자동 주입하는 값뿐이다:
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
// Apple 연결 끊기에만 쓰는 값(함수 비밀값으로 넣는다. 없으면 4번만 건너뛴다):
//   INFOWASH_APPLE_TEAM_ID, INFOWASH_APPLE_KEY_ID, INFOWASH_APPLE_PRIVATE_KEY(.p8 내용)
// service role 값과 Apple 키는 저장소·코드에 두지 않는다.
//
// 모든 단계는 다시 호출해도 안전(idempotent)하므로, 중간에 실패하면
// 앱에서 다시 시도하면 된다. 로그인 계정은 마지막에 지운다.

import { createClient } from 'npm:@supabase/supabase-js@2.49.4';

import { appleKey, revokeApple } from './apple.ts';
import { handleDeleteAccount } from './handler.ts';

const BUCKET = 'review-images';
const SCHEMA = 'infowash';

Deno.serve((req: Request) => {
  const admin = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );
  const db = admin.schema(SCHEMA);
  const key = appleKey((name) => Deno.env.get(name));

  return handleDeleteAccount(req, {
    async getUser(token) {
      const { data, error } = await admin.auth.getUser(token);
      // 4xx는 잘못된 토큰(401). 인증 서버 장애는 로그를 남기고 500으로 답한다.
      const status = error?.status ?? 0;
      if (error && !(status >= 400 && status < 500)) throw error;
      const user = error ? null : data?.user;
      if (!user) return null;
      // Supabase는 sub가 없는 로그인 수단을 만들지 않는다.
      const apple = user.identities?.find((i) => i.provider === 'apple');
      return { id: user.id, appleSub: apple?.identity_data?.sub };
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
    revokeApple: key && ((code, sub) => revokeApple(key, code, sub)),
    log: (m) => console.log(m),
    logError: (m) => console.error(m),
  });
});
