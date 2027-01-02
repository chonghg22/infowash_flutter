// 실행: node --test supabase/tests/delete-account/apple_test.mjs
// Apple 연결 끊기. Apple에는 접속하지 않고 fetch를 가짜로 바꾼다.
import assert from 'node:assert/strict';
import crypto from 'node:crypto';
import { afterEach, beforeEach, describe, test } from 'node:test';

import { revokeApple } from '../../functions/delete-account/apple.ts';
import { env, FakeSupabase } from './harness.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const SUB = '001234.abcdef.5678';
const CODE = 'c-secret-code', REFRESH = 'r-secret-token';
const { privateKey, publicKey } = crypto.generateKeyPairSync('ec', { namedCurve: 'P-256' });
const P8 = privateKey.export({ type: 'pkcs8', format: 'pem' });

const b64 = (o) => Buffer.from(JSON.stringify(o)).toString('base64url');
const reply = (status, body) => new Response(body === undefined ? '' : JSON.stringify(body), { status });

let s, sent, apple;
const realFetch = globalThis.fetch;
beforeEach(() => {
  s = new FakeSupabase();
  s.addUser(ME);
  s.identities[ME] = [{ provider: 'apple', id: SUB, identity_data: { sub: SUB } }];
  Object.assign(env, {
    INFOWASH_APPLE_TEAM_ID: 'TEAM123456', INFOWASH_APPLE_KEY_ID: 'KEY1234567', INFOWASH_APPLE_PRIVATE_KEY: P8,
  });
  sent = [];
  apple = {
    token: () => reply(200, { refresh_token: REFRESH, id_token: `h.${b64({ sub: SUB })}.s` }),
    revoke: () => reply(200),
  };
  globalThis.fetch = async (url, init) => {
    const path = String(url).replace('https://appleid.apple.com/auth/', '');
    // 먼저 적는다. 여기서 난 오류는 함수가 삼켜서 시험이 알아채지 못한다.
    sent.push([path, Object.fromEntries(init.body)]);
    assert.ok(!s.users.has(ME), '계정을 지우기 전에는 Apple에 보내지 않는다');
    return apple[path](init.signal);
  };
});
afterEach(() => {
  globalThis.fetch = realFetch;
  for (const k in env) delete env[k];
});

const call = (body = JSON.stringify({ apple_code: CODE })) => s.call(ME, { body });
/** 삭제는 끝났고 연결만 남았다. */
function onlyLinkLeft(res) {
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { ok: true });
  assert.ok(!s.users.has(ME));
  assert.equal(s.rowsOf(ME), 0);
}

test('계정을 지운 뒤 코드를 토큰으로 바꿔 연결을 끊는다', async () => {
  assert.deepEqual((await call()).body, { ok: true, apple_revoked: true });
  assert.deepEqual(sent.map(([p]) => p), ['token', 'revoke']);
  const [token, revoke] = sent.map(([, form]) => form);
  assert.equal(token.grant_type, 'authorization_code');
  assert.equal(token.code, CODE);
  assert.equal(token.client_id, 'com.infowash.app');
  assert.equal(revoke.token, REFRESH);
  assert.equal(revoke.token_type_hint, 'refresh_token');

  const [h, p, sig] = token.client_secret.split('.');
  assert.ok(crypto.verify('sha256', Buffer.from(`${h}.${p}`), { key: publicKey, dsaEncoding: 'ieee-p1363' },
    Buffer.from(sig, 'base64url')));
  assert.deepEqual(JSON.parse(Buffer.from(h, 'base64url')), { alg: 'ES256', kid: 'KEY1234567' });
  const claims = JSON.parse(Buffer.from(p, 'base64url'));
  assert.equal(claims.iss, 'TEAM123456');
  assert.equal(claims.sub, 'com.infowash.app');
  assert.equal(claims.aud, 'https://appleid.apple.com');
  assert.equal(claims.exp - claims.iat, 300);
});

test('줄바꿈이 글자 \\n으로 들어간 키도 쓴다', async () => {
  env.INFOWASH_APPLE_PRIVATE_KEY = P8.replaceAll('\n', '\\n');
  assert.equal((await call()).body.apple_revoked, true);
});

describe('연결을 끊지 못해도 계정 삭제는 끝난다', () => {
  for (const name of ['INFOWASH_APPLE_TEAM_ID', 'INFOWASH_APPLE_KEY_ID', 'INFOWASH_APPLE_PRIVATE_KEY']) {
    test(`${name}이 아직 없다`, async () => {
      delete env[name];
      onlyLinkLeft(await call());
      assert.equal(sent.length, 0);
    });
  }
  for (const [name, body] of [['본문 없음', null], ['코드 없음', '{}'], ['JSON 아님', 'x'], ['null', 'null'],
    ['문자열 아님', '{"apple_code":1}'], ['너무 김', JSON.stringify({ apple_code: 'x'.repeat(2049) })]]) {
    test(`앱이 코드를 보내지 않음: ${name}`, async () => {
      onlyLinkLeft(await call(body));
      assert.equal(sent.length, 0);
    });
  }
  for (const [name, change] of [
    ['키가 잘못됨', () => { env.INFOWASH_APPLE_PRIVATE_KEY = 'not a key'; }],
    ['만료된 코드', () => { apple.token = () => reply(400, { error: 'invalid_grant' }); }],
    ['응답이 JSON이 아님', () => { apple.token = () => new Response('<html>'); }],
    ['refresh_token 없음', () => { apple.token = () => reply(200, { id_token: `h.${b64({ sub: SUB })}.s` }); }],
    ['네트워크 오류', () => { apple.token = () => { throw new TypeError('fetch failed'); }; }],
    ['취소 거절', () => { apple.revoke = () => reply(400, { error: 'invalid_client' }); }],
  ]) {
    test(name, async () => {
      change();
      onlyLinkLeft(await call());
      assert.ok(s.logs.some((l) => l.includes('apple 실패')));
      assert.ok(s.logs.some((l) => l.includes('apple=failed')));
    });
  }
});

for (const step of ['token', 'revoke']) {
  test(`Apple이 ${step}에 답하지 않으면 제한 시간에 끊는다`, async () => {
    s.users.delete(ME);
    apple[step] = (signal) => new Promise((_, reject) => {
      const late = setTimeout(() => reject(new Error('끊지 않음')), 2000);
      signal.addEventListener('abort', () => { clearTimeout(late); reject(signal.reason); });
    });
    await assert.rejects(
      revokeApple({ teamId: 'T', keyId: 'K', privateKey: P8 }, CODE, SUB, 30), { name: 'TimeoutError' });
  });
}

test('Apple의 답이 깨져도 그 내용은 로그에 남기지 않는다', async () => {
  for (const body of [`${REFRESH} not json`, `{"refresh_token":"${REFRESH}`, 'null',
    JSON.stringify({ id_token: `h.${Buffer.from(SUB).toString('base64url')}.s` }), '{"id_token":"x"}',
    '{"id_token":"h.%%%.s"}']) {
    if (!s.users.has(ME)) s.addUser(ME);
    s.logs = [];
    apple.token = () => new Response(body);
    onlyLinkLeft(await call());
    assert.equal(s.logs[0], 'delete-account apple 실패: Apple 응답을 읽지 못함', body);
  }
});

test('기기에 다른 Apple 계정이 로그인되어 있으면 그 사람의 연결은 끊지 않는다', async () => {
  apple.token = () => reply(200, { refresh_token: REFRESH, id_token: `h.${b64({ sub: 'someone-else' })}.s` });
  onlyLinkLeft(await call());
  assert.deepEqual(sent.map(([p]) => p), ['token']);
});

test('다른 앱도 쓰는 로그인 계정이면 Apple에 아무것도 보내지 않는다', async () => {
  s.joinOther('other.member', ME);
  assert.deepEqual((await call()).body, { ok: true, login_kept: true });
  assert.equal(sent.length, 0);
  assert.ok(s.users.has(ME));
});

test('삭제가 중간에 실패하면 코드를 쓰지 않는다', async () => {
  s.fail.auth = 1;
  assert.equal((await call()).status, 500);
  assert.equal(sent.length, 0);
});

test('카카오 사용자는 코드를 보내도 Apple과 이야기하지 않는다', async () => {
  s.identities[ME] = [{ provider: 'kakao', id: '1', identity_data: { sub: '1' } }];
  onlyLinkLeft(await call());
  assert.equal(sent.length, 0);
  assert.deepEqual(s.logs, [`delete-account 완료 uid=${ME} photos=0 account=deleted kakao=no_key`]);
});

test('로그에 코드, 토큰, Apple 식별 값, 키를 남기지 않는다', async () => {
  await call();
  s.addUser(ME);
  apple.revoke = () => reply(400, { error: 'invalid_client', token: REFRESH, sub: SUB });
  await call();
  const logs = s.logs.join('\n');
  for (const secret of [CODE, REFRESH, SUB, 'TEAM123456', 'KEY1234567']) assert.ok(!logs.includes(secret));
});
