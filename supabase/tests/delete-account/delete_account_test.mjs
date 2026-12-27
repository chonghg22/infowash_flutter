// 실행: node --test supabase/tests/delete-account/delete_account_test.mjs
import assert from 'node:assert/strict';
import { beforeEach, describe, test } from 'node:test';

import { FakeSupabase, HOST, publicUrl } from './harness.mjs';

const ME = '11111111-1111-4111-8111-111111111111';
const OTHER = '22222222-2222-4222-8222-222222222222';
const WASH = '33333333-3333-4333-8333-333333333333';

let s;
beforeEach(() => {
  s = new FakeSupabase();
  s.addUser(ME);
  s.addUser(OTHER);
});

describe('사진은 저장소의 소유자 기록으로만 고른다', () => {
  const otherPath = `${WASH}/1700000000000001.jpg`;
  beforeEach(() => s.review(OTHER, [s.upload(OTHER, otherPath)]));

  test('리뷰에 무엇이 적혀 있어도 소유자가 다른 사진은 남긴다', async () => {
    s.review(ME, [publicUrl(otherPath), publicUrl(otherPath.replace('/', '%2F')), `${publicUrl(otherPath)}?x=1`]);
    assert.equal((await s.call(ME)).status, 200);
    assert.ok(s.has(otherPath));
    assert.ok(s.users.has(OTHER));
    assert.equal(s.rowsOf(OTHER), 4);
  });

  test('소유자 기록이 없는 사진은 남긴다', async () => {
    s.review(ME, [s.upload(null, `${WASH}/9.jpg`)]);
    assert.equal((await s.call(ME)).status, 200);
    assert.ok(s.has(`${WASH}/9.jpg`));
  });
});

test('이상한 주소가 있어도 계정 삭제는 끝난다', async () => {
  s.review(ME, ['', 'not a url', publicUrl(''), publicUrl('../x'), publicUrl('%E0%A4%A'),
    `${HOST}/public/other/x.jpg`]);
  s.review(ME, null);
  assert.equal((await s.call(ME)).status, 200);
  assert.ok(!s.users.has(ME));
});

test('다른 버킷에 있는 본인 객체와 같은 이름의 객체는 건드리지 않는다', async () => {
  s.upload(ME, 'same.jpg', { bucket: 'other' });
  s.upload(ME, 'same.jpg');
  assert.equal((await s.call(ME)).status, 200);
  assert.ok(s.has('same.jpg', 'other'));
  assert.ok(!s.has('same.jpg'));
});

describe('본인 사진은 모두 지운다', () => {
  test('1.0.1 경로, 새 경로, 옛 owner 열만 있는 사진', async () => {
    s.review(ME, [s.upload(ME, `${WASH}/1.jpg`), s.upload(ME, `${ME}/2.png`)]);
    s.review(ME, [s.upload(null, `${WASH}/3.jpg`, { owner: ME })]);
    assert.deepEqual((await s.call(ME)).body, { ok: true });
    assert.equal(s.objects.length, 0);
    assert.equal(s.rowsOf(ME), 0);
    assert.ok(!s.users.has(ME));
  });

  test('등록을 끝내지 않아 리뷰에 없는 사진', async () => {
    s.upload(ME, `${WASH}/orphan.jpg`);
    assert.equal((await s.call(ME)).status, 200);
    assert.equal(s.objects.length, 0);
  });

  test('한 번에 받는 수보다 많은 사진', async () => {
    for (let i = 0; i < 250; i++) s.upload(ME, `${WASH}/${i}.jpg`);
    assert.equal((await s.call(ME)).status, 200);
    assert.equal(s.objects.length, 0);
  });

  test('삭제하는 동안 다른 기기에서 올린 사진', async () => {
    s.hooks['rows:user_profile'] = () => s.upload(ME, `${WASH}/late.jpg`);
    assert.equal((await s.call(ME)).status, 200);
    assert.equal(s.objects.length, 0);
  });
});

test('삭제하는 동안 다른 기기에서 쓴 리뷰도 지운다', async () => {
  let once = true;
  s.hooks['rows:user_profile'] = () => { if (once) s.review(ME, []); once = false; };
  assert.equal((await s.call(ME)).status, 200);
  assert.equal(s.rowsOf(ME), 0);
});

test('두 기기에서 동시에 지워도 남는 것이 없고 남의 것은 그대로다', async () => {
  s.review(ME, [s.upload(ME, `${WASH}/1.jpg`)]);
  s.review(OTHER, [s.upload(OTHER, `${WASH}/2.jpg`)]);
  const statuses = (await Promise.all([s.call(ME), s.call(ME)])).map((r) => r.status);
  assert.ok(statuses.includes(200), String(statuses));
  assert.deepEqual(s.objects.map((o) => o.name), [`${WASH}/2.jpg`]);
  assert.equal(s.rowsOf(ME), 0);
  assert.ok(!s.users.has(ME) && s.users.has(OTHER));
});

describe('실패하면 계정을 남기고, 다시 부르면 끝난다', () => {
  for (const step of ['check', 'list', 'storage', 'rows:review', 'rows:favorite', 'rows:report', 'rows:user_profile', 'auth']) {
    test(step, async () => {
      s.review(ME, [s.upload(ME, `${WASH}/1.jpg`)]);
      s.fail[step] = 1;
      const first = await s.call(ME);
      assert.equal(first.status, 500);
      assert.match(first.body.error, /_failed$/);
      assert.ok(!JSON.stringify(first.body).includes('가짜 오류'), '내부 오류가 응답에 나감');
      assert.ok(s.users.has(ME), '계정만 먼저 사라짐');
      if (['check', 'list', 'storage'].includes(step)) {
        assert.equal(s.rowsOf(ME), 4, '사진이 남았는데 행을 지움');
      }

      assert.equal((await s.call(ME)).status, 200);
      assert.equal(s.objects.length, 0);
      assert.equal(s.rowsOf(ME), 0);
      assert.ok(!s.users.has(ME));
    });
  }

  test('오류 없이 사진이 남아도 실패로 본다', async () => {
    s.upload(ME, 'stuck.jpg');
    s.stuck.add('stuck.jpg');
    const res = await s.call(ME);
    assert.deepEqual([res.status, res.body], [500, { error: 'storage_failed' }]);
    assert.ok(s.users.has(ME));
    assert.equal(s.rowsOf(ME), 3);
  });

  test('예외가 나도 500 JSON으로 답한다', async () => {
    s.hooks.list = () => { throw new Error('network'); };
    const res = await s.call(ME);
    assert.deepEqual([res.status, res.body], [500, { error: 'unexpected_failed' }]);
    assert.ok(s.users.has(ME));
  });

  test('순서: 다른 앱 확인 → (사진 → 행) 두 번 → 사진 → 계정', async () => {
    s.upload(ME, 'a.jpg');
    await s.call(ME);
    const rows = ['rows:review', 'rows:favorite', 'rows:report', 'rows:user_profile'];
    assert.deepEqual(s.calls, ['check', 'list', 'storage', 'list', ...rows, 'list', ...rows, 'list', 'auth']);
  });
});

describe('다른 앱도 쓰는 사람은 로그인 계정을 남긴다', () => {
  const infowashGone = () => {
    assert.equal(s.rowsOf(ME), 0);
    assert.equal(s.objects.length, 0);
  };
  beforeEach(() => s.review(ME, [s.upload(ME, `${WASH}/1.jpg`)]));

  for (const table of ['app_a.members', 'app_b.people']) {
    test(`인포워시와 ${table}`, async () => {
      s.joinOther(table, ME);
      const res = await s.call(ME);
      assert.deepEqual([res.status, res.body], [200, { ok: true, login_kept: true }]);
      infowashGone();
      assert.ok(s.users.has(ME), '로그인 계정이 지워짐');
      assert.deepEqual(s.otherApps[table], [ME], '다른 앱 자료가 지워짐');
      // 다시 로그인해 또 지워도 같다.
      assert.equal((await s.call(ME)).status, 200);
      assert.ok(s.users.has(ME));
    });
  }

  test('다른 앱에만 자료가 있는 사람이 불러도 그 앱 자료와 계정은 그대로다', async () => {
    s.users.add(WASH);
    s.joinOther('app_b.people', WASH);
    assert.deepEqual((await s.call(WASH)).body, { ok: true, login_kept: true });
    assert.ok(s.users.has(WASH) && s.inOther(WASH));
    assert.equal(s.rowsOf(ME), 4);
  });

  test('다른 앱을 쓰는 사람이 따로 있어도 인포워시만 쓰는 사람의 계정은 지운다', async () => {
    s.joinOther('app_b.people', OTHER);
    assert.deepEqual((await s.call(ME)).body, { ok: true });
    assert.equal(s.rowsOf(ME), 0);
    assert.ok(!s.users.has(ME) && s.users.has(OTHER) && s.inOther(OTHER));
  });

  test('어느 앱에도 자료가 없는 계정은 지운다', async () => {
    s.users.add(WASH);
    assert.deepEqual((await s.call(WASH)).body, { ok: true });
    assert.ok(!s.users.has(WASH));
  });

  test('지우는 동안 다른 앱에 가입하면 남긴다', async () => {
    let once = true;
    s.hooks['rows:user_profile'] = () => { if (once) s.joinOther('app_b.people', ME); once = false; };
    assert.deepEqual((await s.call(ME)).body, { ok: true, login_kept: true });
    infowashGone();
    assert.ok(s.users.has(ME) && s.inOther(ME));
  });

  for (const [name, setup] of [
    ['확인 실패', () => { s.fail.check = 1; }],
    ['SQL을 적용하지 않은 환경', () => { s.noKeepSql = true; }],
    ['확인 응답이 참/거짓이 아님', () => { s.answer = { delete_account_used_elsewhere: null }; }],
  ]) {
    test(`${name}: 아무것도 지우지 않고 500`, async () => {
      setup();
      const res = await s.call(ME);
      assert.deepEqual([res.status, res.body], [500, { error: 'check_other_apps_failed' }]);
      assert.ok(s.users.has(ME));
      assert.equal(s.rowsOf(ME), 4);
      assert.equal(s.objects.length, 1);
    });
  }

  test('마지막 응답을 알 수 없으면 성공이라고 하지 않는다', async () => {
    s.answer = { delete_account_finish: null };
    assert.deepEqual((await s.call(ME)).body, { error: 'delete_auth_user_failed' });
  });
});

describe('앱 1.0.1과의 약속', () => {
  test('성공은 200 {ok:true}', async () => {
    const res = await s.call(ME);
    assert.deepEqual([res.status, res.body], [200, { ok: true }]);
    assert.equal(res.headers.get('content-type'), 'application/json');
    assert.equal(res.headers.get('access-control-allow-origin'), '*');
  });
  test('토큰이 없거나 틀리면 401이고 아무것도 하지 않는다', async () => {
    assert.deepEqual((await s.call(ME, { headers: {} })).body, { error: 'missing_token' });
    const bad = await s.call('nobody');
    assert.deepEqual([bad.status, bad.body], [401, { error: 'invalid_token' }]);
    assert.deepEqual(s.calls, []);
  });
  test('인증 서버 장애는 401이 아니라 500이고 로그를 남긴다', async () => {
    s.fail.getUser = 1;
    assert.equal((await s.call(ME)).status, 500);
    assert.match(s.logs.join(), /가짜 오류 auth/);
    assert.deepEqual(s.calls, []);
  });
  test('GET은 405, OPTIONS는 200', async () => {
    assert.equal((await s.call(ME, { method: 'GET' })).status, 405);
    assert.equal((await s.call(ME, { method: 'OPTIONS' })).status, 200);
    assert.deepEqual(s.calls, []);
  });
});
