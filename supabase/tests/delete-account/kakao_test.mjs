// 실행: node --test supabase/tests/delete-account/kakao_test.mjs
// 카카오 연결 끊기. 카카오에는 접속하지 않고 fetch를 가짜로 바꾼다.
import assert from 'node:assert/strict';
import { afterEach, beforeEach, describe, test } from 'node:test';

import { unlinkKakao } from '../../functions/delete-account/kakao.ts';
import { env, FakeSupabase } from './harness.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
// Number로 바꾸면 9007199254740992가 되는 값
const ID = '9007199254740993', OTHER_ID = '4200000002';
const KEY = 'k-secret-admin-key';
const identity = (provider, sub) => ({ provider, id: sub, identity_data: { sub } });
const error = (status, code) => new Response(
  JSON.stringify({ msg: `NotRegisteredUserException ${ID} appKey(${KEY})`, code }), { status });

let s, sent, answers;
const realFetch = globalThis.fetch;
beforeEach(() => {
  s = new FakeSupabase();
  s.addUser(ME);
  s.addUser(OTHER);
  s.identities[ME] = [identity('kakao', ID)];
  s.identities[OTHER] = [identity('kakao', OTHER_ID)];
  env.INFOWASH_KAKAO_ADMIN_KEY = KEY;
  sent = [];
  answers = [];
  globalThis.fetch = async (url, init) => {
    // 먼저 적는다. 여기서 난 오류는 함수가 삼켜서 시험이 알아채지 못한다.
    sent.push({ url: String(url), method: init.method, auth: init.headers.Authorization,
      body: Object.fromEntries(init.body), userLeft: s.users.has(ME) });
    const answer = answers.shift() ?? (() => new Response(JSON.stringify({ id: Number(ID) })));
    return answer(init.signal);
  };
});
afterEach(() => {
  globalThis.fetch = realFetch;
  for (const k in env) delete env[k];
});

/** 삭제는 끝났고 카카오 연결만 남았다. */
function onlyLinkLeft(res, word) {
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { ok: true });
  assert.ok(!s.users.has(ME));
  assert.equal(s.rowsOf(ME), 0);
  assert.ok(s.logs.at(-1).endsWith(` kakao=${word}`), s.logs.at(-1));
}

test('로그인 계정을 지운 뒤 본인의 회원번호로 연결을 끊는다', async () => {
  assert.deepEqual((await s.call(ME)).body, { ok: true, kakao_unlinked: true });
  assert.deepEqual(sent, [{
    url: 'https://kapi.kakao.com/v1/user/unlink', method: 'POST', auth: `KakaoAK ${KEY}`,
    body: { target_id_type: 'user_id', target_id: ID }, userLeft: false,
  }]);
  assert.ok(s.logs.at(-1).endsWith(' kakao=unlinked'));
});

describe('다른 앱도 쓰는 계정의 연결은 끊지 않는다', () => {
  test('처음부터 쓰고 있음', async () => {
    s.joinOther('other.member', ME);
    assert.deepEqual((await s.call(ME)).body, { ok: true, login_kept: true });
    assert.deepEqual(sent, []);
    assert.ok(s.logs.at(-1).endsWith(' account=kept kakao=kept'));
  });

  test('지우는 동안 가입함', async () => {
    s.hooks['rows:user_profile'] = () => s.inOther(ME) || s.joinOther('other.member', ME);
    assert.equal((await s.call(ME)).body.login_kept, true);
    assert.deepEqual(sent, []);
  });

  for (const [name, change] of [
    ['먼저 보는 확인이 실패', () => { s.fail.check = 1; }],
    ['확인 답을 알 수 없음', () => { s.answer = { delete_account_used_elsewhere: 'x' }; }],
    ['마지막 확인이 실패', () => { s.fail.auth = 1; }],
    ['마지막 답이 비어 있음', () => { s.answer = { delete_account_finish: null }; }],
    ['마지막 답을 알 수 없음', () => { s.answer = { delete_account_finish: 'x' }; }],
    ['확인 SQL이 없음', () => { s.noKeepSql = true; }],
    ['사진 삭제가 실패', () => { s.upload(ME, 'a.jpg'); s.fail.storage = 1; }],
  ]) {
    test(`${name}: 500이고 끊지 않는다`, async () => {
      change();
      assert.equal((await s.call(ME)).status, 500);
      assert.deepEqual(sent, []);
    });
  }
});

describe('다른 앱이 로그인 계정은 따로 두고 같은 회원번호를 쓰면 연결만 남긴다', () => {
  test('쓰고 있음: 계정은 지우고 카카오를 부르지 않는다', async () => {
    s.kakaoNumbers = [OTHER_ID, ID];
    onlyLinkLeft(await s.call(ME), 'in_use');
    assert.deepEqual(sent, []);
  });

  test('다른 사람의 번호만 있으면 끊는다', async () => {
    s.kakaoNumbers = [OTHER_ID, String(Number(ID)), `${ID}0`];
    assert.equal((await s.call(ME)).body.kakao_unlinked, true);
    assert.equal(sent.length, 1);
  });

  test('계정을 지우는 동안 가입해도 남긴다: 끊기 직전에 본다', async () => {
    s.hooks.auth = () => { s.kakaoNumbers = [ID]; };
    onlyLinkLeft(await s.call(ME), 'in_use');
    assert.deepEqual(sent, []);
    assert.deepEqual(s.calls.slice(-2), ['auth', 'kakao_number']);
  });

  for (const [name, change] of [
    ['확인이 실패', () => { s.fail.kakao_number = 1; }],
    ['확인 SQL이 없음', () => { s.noKakaoSql = true; }],
    ['답이 비어 있음', () => { s.answer = { delete_account_kakao_in_use: null }; }],
    ['답을 알 수 없음', () => { s.answer = { delete_account_kakao_in_use: 'false' }; }],
    ['예외', () => { s.hooks.kakao_number = () => { throw new TypeError('fetch failed'); }; }],
  ]) {
    test(`${name}: 계정은 지우고 끊지 않는다`, async () => {
      change();
      onlyLinkLeft(await s.call(ME), 'failed');
      assert.deepEqual(sent, []);
      const reason = s.logs.find((l) => l.startsWith('delete-account kakao 실패: '));
      assert.ok(reason && !s.logs.join().includes(ID), s.logs.join('\n'));
    });
  }

  test('키를 넣기 전에도 확인 결과를 볼 수 있다', async () => {
    delete env.INFOWASH_KAKAO_ADMIN_KEY;
    s.kakaoNumbers = [ID];
    onlyLinkLeft(await s.call(ME), 'in_use');
  });

  test('로그인 계정을 남길 때는 번호를 볼 것도 없다', async () => {
    s.joinOther('other.member', ME);
    assert.equal((await s.call(ME)).body.login_kept, true);
    assert.ok(!s.calls.includes('kakao_number'));
  });
});

test('다른 기기에서 먼저 지웠으면 성공으로 답하되 연결은 끊지 않는다', async () => {
  // 먼저 지운 뒤 같은 사람이 다시 로그인해 새 계정이 같은 번호를 쓰고 있다.
  s.identities[ME].push(identity('apple', '001.a'));
  s.hooks.auth = () => { s.users.delete(ME); s.addUser(OTHER); s.identities[OTHER] = [identity('kakao', ID)]; };
  const res = await s.call(ME, { body: JSON.stringify({ apple_code: 'c' }) });
  assert.equal(res.status, 200);
  assert.deepEqual(res.body, { ok: true });
  assert.deepEqual(sent, []);
  assert.ok(s.logs.at(-1).endsWith(' account=gone apple=gone kakao=gone'), s.logs.at(-1));
});

describe('남의 연결은 끊지 않는다', () => {
  test('요청에 적은 번호는 보지 않는다', async () => {
    const body = JSON.stringify({ target_id: OTHER_ID, kakao_id: OTHER_ID, kakaoId: OTHER_ID, user_id: OTHER,
      apple_code: OTHER_ID });
    await s.call(ME, { body });
    assert.deepEqual(sent.map((r) => r.body.target_id), [ID]);
    assert.ok(s.users.has(OTHER));
  });

  test('사용자가 고칠 수 있는 user_metadata는 보지 않는다', async () => {
    s.metadata[ME] = { sub: OTHER_ID, provider_id: OTHER_ID };
    await s.call(ME);
    assert.deepEqual(sent.map((r) => r.body.target_id), [ID]);
  });

  test('로그인하지 않았으면 부르지 않는다', async () => {
    assert.equal((await s.call(ME, { headers: {} })).status, 401);
    assert.equal((await s.call('no-such-user')).status, 401);
    assert.deepEqual(sent, []);
  });

  for (const bad of ['', '0', '-1', '12a', ' 1', '1.5', '1,2', '12345678901234567890', undefined, 7]) {
    test(`회원번호가 이상하면 부르지 않는다: ${JSON.stringify(bad)}`, async () => {
      if (typeof bad === 'string' && bad) {
        s.identities[ME] = [identity('kakao', bad)];
        onlyLinkLeft(await s.call(ME), 'failed');
      } else {
        await assert.rejects(unlinkKakao(KEY, bad === 7 ? '7x' : String(bad)), /형식/);
      }
      assert.deepEqual(sent, []);
    });
  }
});

describe('카카오가 답하지 않거나 거절해도 계정 삭제는 끝난다', () => {
  test('키가 아직 없다', async () => {
    delete env.INFOWASH_KAKAO_ADMIN_KEY;
    onlyLinkLeft(await s.call(ME), 'no_key');
    env.INFOWASH_KAKAO_ADMIN_KEY = '  ';
    s.addUser(ME);
    onlyLinkLeft(await s.call(ME), 'no_key');
    assert.deepEqual(sent, []);
  });

  for (const [name, status, code] of [
    ['키가 틀리거나 허용하지 않은 IP', 401, -401], ['연결 해제를 고르지 않은 키', 403, -3], ['한도 초과', 400, -10],
  ]) {
    test(`${name}: 다시 부르지 않는다`, async () => {
      answers = [() => error(status, code)];
      onlyLinkLeft(await s.call(ME), 'failed');
      assert.equal(sent.length, 1);
      assert.ok(s.logs.includes(`delete-account kakao 실패: ${status} code=${code}`));
    });
  }

  test('이미 끊긴 사람은 끊은 것으로 알리고 로그로 구분한다', async () => {
    answers = [() => error(400, -101)];
    assert.deepEqual((await s.call(ME)).body, { ok: true, kakao_unlinked: true });
    assert.ok(s.logs.at(-1).endsWith(' kakao=not_linked'));
  });
});

describe('일시 오류는 한 번만 다시 부른다', () => {
  const quick = { retryMs: 1 };
  const temporary = [['-1', () => error(400, -1)], ['5xx', () => new Response('<html>', { status: 502 })],
    ['네트워크', () => { throw new TypeError(`fetch failed ${ID}`); }]];
  for (const [name, fail] of temporary) {
    test(`${name}: 두 번째에 됨`, async () => {
      answers = [fail];
      assert.equal(await unlinkKakao(KEY, ID, quick), 'unlinked');
      assert.equal(sent.length, 2);
    });
    test(`${name}: 두 번 다 실패`, async () => {
      answers = [fail, fail, fail];
      await assert.rejects(unlinkKakao(KEY, ID, quick));
      assert.equal(sent.length, 2);
    });
  }

  test('앞 요청이 처리되고 답만 끊겼으면 다시 불러 확인한다', async () => {
    answers = [temporary[2][1], () => error(400, -101)];
    assert.equal(await unlinkKakao(KEY, ID, quick), 'not_linked');
  });

  test('답이 없으면 제한 시간에 끊고 다시 부르지 않는다', async () => {
    const hang = (signal) => new Promise((_, reject) => {
      const late = setTimeout(() => reject(new Error('끊지 않음')), 2000);
      signal.addEventListener('abort', () => { clearTimeout(late); reject(signal.reason); });
    });
    answers = [hang, hang];
    await assert.rejects(unlinkKakao(KEY, ID, { ...quick, timeoutMs: 30 }), { message: '시간 초과' });
    assert.equal(sent.length, 1);
  });
});

test('Apple도 이어진 계정은 한쪽이 실패해도 다른 쪽을 끊는다', async () => {
  s.identities[ME].unshift(identity('apple', '001.a'));
  assert.deepEqual((await s.call(ME)).body, { ok: true, kakao_unlinked: true });
  assert.deepEqual(sent.map((r) => r.body.target_id), [ID]);
  assert.ok(s.logs.at(-1).endsWith(' apple=no_key kakao=unlinked'));
});

test('Apple로만 로그인한 사람은 카카오를 부르지 않는다', async () => {
  s.identities[ME] = [identity('apple', '001.a')];
  assert.deepEqual((await s.call(ME)).body, { ok: true });
  assert.deepEqual(sent, []);
  assert.ok(s.logs.at(-1).endsWith(' account=deleted apple=no_key'));
});

test('로그와 응답에 키, 회원번호, 카카오의 답을 남기지 않는다', async () => {
  let all = '';
  for (const answer of [undefined, () => error(401, -401), () => error(400, -101),
    () => new Response(`${ID} ${KEY}`, { status: 403 }), () => { throw new Error(`${ID} ${KEY}`); }]) {
    if (!s.users.has(ME)) s.addUser(ME);
    answers = answer ? [answer, answer] : [];
    all += JSON.stringify((await s.call(ME)).body);
  }
  all += s.logs.join('\n');
  for (const secret of [ID, KEY, 'NotRegistered', String(Number(ID))]) assert.ok(!all.includes(secret), secret);
});
