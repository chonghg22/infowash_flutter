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

export interface User {
  id: string;
  appleSub?: string;
  kakaoId?: string;
}

export interface Deps {
  /**
   * JWT의 주인. 확인되지 않으면 null.
   * appleSub와 kakaoId(카카오 회원번호)는 그 방법으로 로그인한 적이 있을 때만 있다.
   */
  getUser(token: string): Promise<User | null>;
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
  /** 다시 확인하고, 다른 앱이 쓰지 않을 때만 로그인 계정을 지운다. 'deleted', 'kept', 'gone'(이미 없음). */
  finishAccount(uid: string): Promise<{ data: string | null; error: Failure }>;
  /** 다른 앱이 이 카카오 회원번호를 따로 적어 두고 쓰는지. 오류에는 회원번호를 넣지 않는다. */
  kakaoInUse(id: string): Promise<{ data: boolean | null; error: Failure }>;
  /** Apple 연결 끊기. 서버에 Apple 키가 없으면 null. */
  revokeApple: ((code: string, sub: string) => Promise<void>) | null;
  /** 카카오 연결 끊기. 서버에 카카오 키가 없으면 null. */
  unlinkKakao: ((id: string) => Promise<'unlinked' | 'not_linked'>) | null;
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

/** 앱이 삭제 직전에 Apple에서 받은 인증 코드. 앱 1.0.1과 카카오 사용자는 본문 없이 부른다. */
async function readAppleCode(req: Request): Promise<string | null> {
  try {
    const code = (await req.json())?.apple_code;
    return typeof code === 'string' && code.length > 0 && code.length <= 2048 ? code : null;
  } catch {
    return null;
  }
}

/**
 * Apple 연결을 끊고 결과를 한 단어로 준다. 계정을 지운 뒤에 부르므로 예외를 던지지 않는다.
 */
async function unlinkApple(
  deps: Deps,
  code: string | null,
  sub: string,
): Promise<string> {
  if (!deps.revokeApple) return 'no_key';
  if (!code) return 'no_code';
  try {
    await deps.revokeApple(code, sub);
    return 'revoked';
  } catch (e) {
    deps.logError(`delete-account apple 실패: ${e instanceof Error ? e.message : e}`);
    return 'failed';
  }
}

/**
 * 카카오 연결을 끊고 결과를 한 단어로 준다. 계정을 지운 뒤에 부르므로 예외를 던지지 않는다.
 *
 * 연결은 카카오 앱마다 하나라, 로그인 계정이 달라도 같은 회원번호를 쓰는 앱이 있으면 함께 끊긴다.
 * 끊기 직전에 보고, 쓰고 있거나 확인하지 못하면 남긴다. 키가 없어도 확인해 키를 넣기 전에 시험할 수 있다.
 */
async function unlinkKakao(deps: Deps, id: string): Promise<string> {
  try {
    const { data, error } = await deps.kakaoInUse(id);
    if (error) throw new Error(`다른 앱 확인 ${error.message}`);
    if (typeof data !== 'boolean') throw new Error('다른 앱 확인 응답이 참/거짓이 아님');
    if (data) return 'in_use';
    if (!deps.unlinkKakao) return 'no_key';
    return await deps.unlinkKakao(id);
  } catch (e) {
    deps.logError(`delete-account kakao 실패: ${e instanceof Error ? e.message : e}`);
    return 'failed';
  }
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
    const user = await deps.getUser(token);
    if (!user) return json(401, { error: 'invalid_token' });
    uid = user.id;
    const appleCode = user.appleSub ? await readAppleCode(req) : null;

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
    if (account !== 'deleted' && account !== 'kept' && account !== 'gone') {
      throw new StepError('delete_auth_user', '알 수 없는 응답');
    }

    // 로그인 계정을 정말 지웠을 때만 연결을 끊는다. 다른 앱도 쓰는 계정이면 그 앱의 로그인까지
    // 풀리므로 끊지 않는다. 먼저 끊으면 그 뒤에 다른 앱이 쓰는 것으로 나와도 되돌릴 수 없다.
    // Apple 코드는 한 번만 쓸 수 있어 이 순서가 맞다. 앞에서 실패하면 앱이 새로 받아 온다.
    // 계정이 이미 없었으면('gone') 먼저 지운 요청이 끊는다. 그 사이 다시 가입했으면 새 계정의 연결이다.
    const deleted = account === 'deleted';
    const [apple, kakao] = await Promise.all([
      user.appleSub && (deleted ? unlinkApple(deps, appleCode, user.appleSub) : account),
      user.kakaoId && (deleted ? unlinkKakao(deps, user.kakaoId) : account),
    ]);

    deps.log(
      `delete-account 완료 uid=${uid} photos=${photos} account=${account}` +
        (apple ? ` apple=${apple}` : '') + (kakao ? ` kakao=${kakao}` : ''),
    );
    // 앱 1.0.1과 1.1.0은 상태 200만 본다. 나머지는 그 뒤 버전과 웹 화면이 안내를 고를 때 쓴다.
    // 끊은 것만 알린다. 값이 없으면 연결이 남은 것이다.
    return json(200, {
      ok: true,
      ...(account === 'kept' && { login_kept: true }),
      ...(apple === 'revoked' && { apple_revoked: true }),
      ...((kakao === 'unlinked' || kakao === 'not_linked') && { kakao_unlinked: true }),
    });
  } catch (e) {
    const step = e instanceof StepError ? e.step : 'unexpected';
    const message = e instanceof Error ? e.message : String(e);
    deps.logError(`delete-account ${step} 실패 uid=${uid}: ${message}`);
    return json(500, { error: `${step}_failed` });
  }
}
