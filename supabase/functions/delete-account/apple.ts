// Apple 로그인 연결 끊기. 토큰은 저장하지 않고, 삭제할 때 앱이 새로 받은 인증 코드로만 처리한다.
//   코드(한 번만, 5분) → /auth/token → refresh_token → /auth/revoke
// https://developer.apple.com/documentation/signinwithapplerestapi/revoke-tokens

const APPLE = 'https://appleid.apple.com';
/** iOS 번들 ID. 앱이 받은 코드는 이 값으로만 바꿀 수 있다. */
const CLIENT_ID = 'com.infowash.app';
/** 계정은 이미 지운 뒤라 오래 기다리지 않는다. 두 요청을 합친 시간이다. */
const TIMEOUT_MS = 10_000;

export interface AppleKey {
  teamId: string;
  keyId: string;
  /** .p8 파일의 내용 */
  privateKey: string;
}

/** 셋 중 하나라도 없으면 null: 연결 끊기를 건너뛴다. */
export function appleKey(env: (name: string) => string | undefined): AppleKey | null {
  const teamId = env('INFOWASH_APPLE_TEAM_ID')?.trim();
  const keyId = env('INFOWASH_APPLE_KEY_ID')?.trim();
  const privateKey = env('INFOWASH_APPLE_PRIVATE_KEY')?.trim();
  return teamId && keyId && privateKey ? { teamId, keyId, privateKey } : null;
}

const base64url = (data: Uint8Array | string) =>
  btoa(typeof data === 'string' ? data : String.fromCharCode(...data))
    .replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');

/** JSON.parse의 오류 문구에는 읽던 내용이 섞이므로 고정 문구로 바꾼다. */
// deno-lint-ignore no-explicit-any
function parse(text: string, decode = (t: string) => t): any {
  let value;
  try {
    value = JSON.parse(decode(text));
  } catch {
    // 아래에서 던진다.
  }
  if (typeof value !== 'object' || value === null) throw new Error('Apple 응답을 읽지 못함');
  return value;
}

async function clientSecret(key: AppleKey): Promise<string> {
  // 줄바꿈이 글자 \n으로 들어간 값도 받는다.
  const pem = key.privateKey.replaceAll('\\n', '\n').replace(/-----[^-]+-----/g, '').replace(/\s/g, '');
  const signer = await crypto.subtle.importKey(
    'pkcs8',
    Uint8Array.from(atob(pem), (c) => c.charCodeAt(0)),
    { name: 'ECDSA', namedCurve: 'P-256' },
    false,
    ['sign'],
  );
  const now = Math.floor(Date.now() / 1000);
  const body = [
    { alg: 'ES256', kid: key.keyId },
    { iss: key.teamId, iat: now, exp: now + 300, aud: APPLE, sub: CLIENT_ID },
  ].map((part) => base64url(JSON.stringify(part))).join('.');
  const signature = await crypto.subtle.sign(
    { name: 'ECDSA', hash: 'SHA-256' }, signer, new TextEncoder().encode(body));
  return `${body}.${base64url(new Uint8Array(signature))}`;
}

/**
 * 코드의 주인이 [sub]일 때만 연결을 끊는다. 실패하면 예외를 던진다.
 * 예외 문구는 로그에 남으므로 코드, 토큰, sub를 넣지 않는다.
 */
export async function revokeApple(
  key: AppleKey,
  code: string,
  sub: string,
  timeoutMs = TIMEOUT_MS,
): Promise<void> {
  const signal = AbortSignal.timeout(timeoutMs);
  const client = { client_id: CLIENT_ID, client_secret: await clientSecret(key) };
  const post = async (path: string, form: Record<string, string>) => {
    const res = await fetch(`${APPLE}/auth/${path}`, {
      method: 'POST',
      body: new URLSearchParams({ ...client, ...form }),
      signal,
    });
    const text = await res.text();
    if (res.ok) return text;
    const reason = text.match(/"error"\s*:\s*"([a-z_]{1,40})"/)?.[1] ?? '';
    throw new Error(`${path} ${res.status} ${reason}`.trim());
  };

  const token = parse(await post('token', { grant_type: 'authorization_code', code }));
  // Apple에서 바로 받은 값이라 서명은 다시 보지 않는다. 기기에 다른 Apple 계정이 로그인되어
  // 있으면 그 사람의 연결이 끊기므로 주인은 확인한다.
  const payload = String(token.id_token).split('.')[1] ?? '';
  const claims = parse(payload.replaceAll('-', '+').replaceAll('_', '/'), atob);
  if (claims.sub !== sub) throw new Error('다른 Apple 계정의 코드');
  if (!token.refresh_token) throw new Error('token 응답에 refresh_token 없음');
  await post('revoke', { token: token.refresh_token, token_type_hint: 'refresh_token' });
}
