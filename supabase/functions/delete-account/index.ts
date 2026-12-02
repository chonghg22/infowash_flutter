// 계정 삭제(회원 탈퇴) Edge Function.
//
// 앱이 로그인한 사용자의 JWT로 호출하면, 그 JWT로 확인한 본인 계정만 삭제한다.
//   1) review.images 의 review-images Storage 객체 삭제
//   2) infowash.review / favorite / report / user_profile 행 삭제
//   3) auth.admin.deleteUser(uid)
// 카카오 연결 끊기(unlink)는 하지 않는다(앱 데이터만 삭제).
//
// 필요한 환경변수는 Supabase가 함수 런타임에 자동 주입하는 값뿐이다:
//   SUPABASE_URL, SUPABASE_SERVICE_ROLE_KEY
// service role 값은 저장소·코드에 두지 않는다.
//
// 모든 단계는 다시 호출해도 안전(idempotent)하므로, 중간에 실패하면
// 앱에서 다시 시도하면 된다. auth 사용자 삭제는 마지막에 한다.

import { createClient } from 'npm:@supabase/supabase-js@2.49.4';

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

const BUCKET = 'review-images';
const SCHEMA = 'infowash';

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

/** 공개 URL(…/storage/v1/object/public/review-images/<path>)에서 객체 경로를 뽑는다. */
export function storagePathFromUrl(url: string): string | null {
  const marker = `/object/public/${BUCKET}/`;
  const i = url.indexOf(marker);
  if (i < 0) return null;
  const raw = url.slice(i + marker.length).split(/[?#]/)[0];
  if (!raw) return null;
  try {
    return decodeURIComponent(raw);
  } catch {
    return raw;
  }
}

Deno.serve(async (req: Request) => {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (req.method !== 'POST') {
    return json(405, { error: 'method_not_allowed' });
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  const token = authHeader.replace(/^Bearer\s+/i, '').trim();
  if (!token) return json(401, { error: 'missing_token' });

  const admin = createClient(
    Deno.env.get('SUPABASE_URL')!,
    Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!,
    { auth: { persistSession: false, autoRefreshToken: false } },
  );

  // ── 1. JWT로 본인 확인 ────────────────────────────────────────────────────
  const { data: userData, error: userErr } = await admin.auth.getUser(token);
  const uid = userData?.user?.id;
  if (userErr || !uid) {
    return json(401, { error: 'invalid_token' });
  }

  const db = admin.schema(SCHEMA);
  const step = (name: string, e: { message: string }) => {
    console.error(`delete-account ${name} 실패 uid=${uid}: ${e.message}`);
    return json(500, { error: `${name}_failed` });
  };

  // ── 2. 리뷰 사진(Storage) 삭제 ────────────────────────────────────────────
  const { data: reviews, error: rErr } = await db
    .from('review')
    .select('images')
    .eq('user_id', uid);
  if (rErr) return step('select_review', rErr);

  const paths = [
    ...new Set(
      (reviews ?? [])
        .flatMap((r: { images: string[] | null }) => r.images ?? [])
        .map(storagePathFromUrl)
        .filter((p): p is string => !!p),
    ),
  ];
  for (let i = 0; i < paths.length; i += 100) {
    const { error } = await admin.storage
      .from(BUCKET)
      .remove(paths.slice(i, i + 100));
    if (error) return step('storage', error);
  }

  // ── 3. 앱 데이터 삭제 ─────────────────────────────────────────────────────
  for (const table of ['review', 'favorite', 'report'] as const) {
    const { error } = await db.from(table).delete().eq('user_id', uid);
    if (error) return step(`delete_${table}`, error);
  }
  {
    const { error } = await db.from('user_profile').delete().eq('id', uid);
    if (error) return step('delete_user_profile', error);
  }

  // ── 4. auth 사용자 삭제 ───────────────────────────────────────────────────
  const { error: delErr } = await admin.auth.admin.deleteUser(uid);
  if (delErr) return step('delete_auth_user', delErr);

  console.log(
    `delete-account 완료 uid=${uid} reviews=${reviews?.length ?? 0} images=${paths.length}`,
  );
  return json(200, { ok: true });
});
