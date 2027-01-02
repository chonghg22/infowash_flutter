// 카카오 연결 끊기(문서의 이름은 '연결 해제').
// https://developers.kakao.com/docs/latest/ko/kakaologin/rest-api#unlink
//
// 어드민 키는 누구의 연결이든 끊을 수 있다. 이 파일의 요청 한 곳에서만 쓰고,
// 키, 회원번호, 카카오의 답은 로그와 응답에 남기지 않는다.

const UNLINK = 'https://kapi.kakao.com/v1/user/unlink';
/** 계정은 이미 지운 뒤라 오래 기다리지 않는다. 다시 부르는 것까지 합친 시간이다. */
const TIMEOUT_MS = 10_000;
const RETRY_MS = 500;
/** 카카오 서버의 일시 오류. HTTP 400으로 온다. */
const TEMPORARY = -1;
/** 이 카카오 앱에 연결되지 않은 회원. */
const NOT_LINKED = -101;

/** 연결 해제만 할 수 있게 만든 어드민 키. 없으면 null: 연결 끊기를 건너뛴다. */
export const kakaoKey = (env: (name: string) => string | undefined): string | null =>
  env('INFOWASH_KAKAO_ADMIN_KEY')?.trim() || null;

/**
 * 회원번호 [id]의 연결을 끊는다. 이미 끊겨 있었으면 'not_linked'. 실패하면 예외를 던진다.
 * 일시 오류는 한 번만 다시 부른다. 앞 요청이 처리됐더라도 이때는 'not_linked'로 온다.
 */
export async function unlinkKakao(
  key: string,
  id: string,
  { timeoutMs = TIMEOUT_MS, retryMs = RETRY_MS } = {},
): Promise<'unlinked' | 'not_linked'> {
  // 숫자로 바꾸면 큰 번호가 다른 사람의 번호가 될 수 있어 글자 그대로 쓴다.
  if (!/^[1-9]\d{0,18}$/.test(id)) throw new Error('회원번호 형식이 아님');
  const signal = AbortSignal.timeout(timeoutMs);
  for (let last = false; ; last = true) {
    let failure: string;
    try {
      const res = await fetch(UNLINK, {
        method: 'POST',
        headers: { Authorization: `KakaoAK ${key}` },
        body: new URLSearchParams({ target_id_type: 'user_id', target_id: id }),
        redirect: 'error',
        signal,
      });
      if (res.ok) {
        await res.body?.cancel();
        return 'unlinked';
      }
      const code = Number((await res.text()).match(/"code"\s*:\s*(-?\d{1,6})\b/)?.[1]);
      if (code === NOT_LINKED) return 'not_linked';
      failure = `${res.status} code=${code}`;
      if (code !== TEMPORARY && res.status < 500) last = true;
    } catch {
      failure = signal.aborted ? '시간 초과' : '연결 실패';
    }
    if (last || signal.aborted) throw new Error(failure);
    await new Promise((resolve) => setTimeout(resolve, retryMs));
  }
}
