// 계정 삭제 처리. 외부 연결은 모두 deps로 받으므로 Deno 없이도 시험할 수 있다.
// 연결과 환경변수는 index.ts에 있다.

/** 한 번에 조회·삭제하는 사진 수. PostgREST 기본 최대 행 수(1000)보다 작게 둔다. */
export const PHOTO_BATCH = 100;
/** 조회·삭제 반복 상한(PHOTO_BATCH × 200 = 2만 장). 넘으면 500, 다시 호출하면 이어서 지운다. */
export const MAX_ROUNDS = 200;

const TABLES = [
  ['review', 'user_id'],
  ['favorite', 'user_id'],
  ['report', 'user_id'],
  ['user_profile', 'id'],
] as const;

type Failure = { message: string } | null;

export interface Deps {
  /** JWT의 주인. 확인되지 않으면 null. */
  getUserId(token: string): Promise<string | null>;
  /** 저장소가 기록한 소유자가 uid인 review-images 객체 경로(최대 limit개). */
  listOwnedPhotos(
    uid: string,
    limit: number,
  ): Promise<{ data: string[] | null; error: Failure }>;
  removePhotos(paths: string[]): Promise<{ error: Failure }>;
  deleteRows(
    table: string,
    column: string,
    uid: string,
  ): Promise<{ error: Failure }>;
  /** 같은 프로젝트의 다른 앱이 이 로그인 계정을 쓰고 있는지. */
  usedElsewhere(uid: string): Promise<{ data: boolean | null; error: Failure }>;
  /** 다시 확인하고, 다른 앱이 쓰지 않을 때만 로그인 계정을 지운다. 'deleted' 또는 'kept'. */
  finishAccount(uid: string): Promise<{ data: string | null; error: Failure }>;
  log(message: string): void;
  logError(message: string): void;
}

const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers':
    'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
};

function json(status: number, body: Record<string, unknown>): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  });
}

class StepError extends Error {
  step: string;
  constructor(step: string, message: string) {
    super(message);
    this.step = step;
  }
}

/**
 * 본인 소유 사진을 남은 것이 없을 때까지 지운다. 지운 수를 돌려준다.
 *
 * 삭제 대상은 저장소의 소유자 기록으로만 정한다. review.images는 앱이 보낸 값이라
 * 보지 않는다. 다른 사람의 사진, 다른 버킷, 소유자 기록이 없는 객체는 대상이 되지 않는다.
 */
async function removeOwnedPhotos(deps: Deps, uid: string): Promise<number> {
  const requested = new Set<string>();
  for (let round = 0; round < MAX_ROUNDS; round++) {
    const { data, error } = await deps.listOwnedPhotos(uid, PHOTO_BATCH);
    if (error) throw new StepError('list_photos', error.message);
    if (!Array.isArray(data)) {
      throw new StepError('list_photos', '목록 응답이 배열이 아님');
    }
    if (data.length === 0) return requested.size;

    // remove는 지우지 못한 객체가 있어도 오류를 내지 않을 수 있다.
    // 이미 지우라고 한 사진이 다시 나오면 실패로 본다.
    if (data.some((p) => requested.has(p))) {
      throw new StepError('storage', '삭제를 요청한 사진이 남아 있음');
    }
    const { error: removeError } = await deps.removePhotos(data);
    if (removeError) throw new StepError('storage', removeError.message);
    data.forEach((p) => requested.add(p));
  }
  throw new StepError('storage', '사진이 너무 많아 한 번에 끝내지 못함');
}

export async function handleDeleteAccount(
  req: Request,
  deps: Deps,
): Promise<Response> {
  if (req.method === 'OPTIONS') {
    return new Response('ok', { headers: corsHeaders });
  }
  if (req.method !== 'POST') {
    return json(405, { error: 'method_not_allowed' });
  }

  const authHeader = req.headers.get('Authorization') ?? '';
  const token = authHeader.replace(/^Bearer\s+/i, '').trim();
  if (!token) return json(401, { error: 'missing_token' });

  let uid: string | null = null;
  try {
    uid = await deps.getUserId(token);
    if (!uid) return json(401, { error: 'invalid_token' });

    // 확인할 수 없으면 아무것도 지우기 전에 멈춘다. 자료를 지운 뒤에 막히면
    // 사용자에게는 실패로 보이는데 되돌릴 수도, 끝낼 수도 없다.
    // 결과는 쓰지 않는다. 남길지는 마지막에 finishAccount가 다시 보고 정한다.
    const check = await deps.usedElsewhere(uid);
    if (check.error) throw new StepError('check_other_apps', check.error.message);
    if (typeof check.data !== 'boolean') {
      throw new StepError('check_other_apps', '확인 응답이 참/거짓이 아님');
    }

    // 두 번 돈다. 두 번째는 그 사이 다른 기기에서 올린 사진과 쓴 리뷰를 지운다.
    // 사진이 하나라도 남으면 거기서 멈춘다. 계정은 그대로라 다시 시도할 수 있다.
    let photos = 0;
    for (let pass = 0; pass < 2; pass++) {
      photos += await removeOwnedPhotos(deps, uid);
      for (const [table, column] of TABLES) {
        const { error } = await deps.deleteRows(table, column, uid);
        if (error) throw new StepError(`delete_${table}`, error.message);
      }
    }
    photos += await removeOwnedPhotos(deps, uid);

    const { data: account, error } = await deps.finishAccount(uid);
    if (error) throw new StepError('delete_auth_user', error.message);
    if (account !== 'deleted' && account !== 'kept') {
      throw new StepError('delete_auth_user', '알 수 없는 응답');
    }

    deps.log(`delete-account 완료 uid=${uid} photos=${photos} account=${account}`);
    // 앱 1.0.1은 상태 200만 본다. login_kept는 다음 버전이 안내 문구를 고를 때 쓴다.
    return json(200, account === 'kept' ? { ok: true, login_kept: true } : { ok: true });
  } catch (e) {
    const step = e instanceof StepError ? e.step : 'unexpected';
    const message = e instanceof Error ? e.message : String(e);
    deps.logError(`delete-account ${step} 실패 uid=${uid}: ${message}`);
    return json(500, { error: `${step}_failed` });
  }
}
