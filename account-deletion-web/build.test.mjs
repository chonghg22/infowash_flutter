// node --test account-deletion-web/
import assert from 'node:assert/strict';
import { mkdtempSync, readFileSync, rmSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import { test } from 'node:test';

import { build, check } from './build.mjs';

const URL_ = 'https://example.supabase.co';
const jwt = (role) => `e30.${Buffer.from(JSON.stringify({ role })).toString('base64url')}.sig`;

test('공개 키만 받는다', () => {
  check(URL_, jwt('anon'));
  check(URL_, 'sb_publishable_abc-123');
  for (const key of [jwt('service_role'), 'sb_secret_abc', '', undefined, 'abc', 'a"><script>.b.c',
    `"><script>${jwt('anon')}`, `${jwt('anon')}"><b>`, `${jwt('anon')}\n`, `${jwt('anon')}.x`]) {
    assert.throws(() => check(URL_, key), /공개 키/);
  }
});

test('Supabase 주소만 받는다', () => {
  for (const url of ['', undefined, 'http://example.supabase.co', `${URL_}/x`, 'https://evil.example', `${URL_}; script-src *`]) {
    assert.throws(() => check(url, jwt('anon')), /SUPABASE_URL/);
  }
});

test('값을 채우고, 저장소의 원본에는 값이 없다', () => {
  const out = mkdtempSync(join(tmpdir(), 'page-'));
  try {
    build(out, `${URL_}/`, jwt('anon'));
    const html = readFileSync(join(out, 'index.html'), 'utf8');
    assert.ok(html.includes(`connect-src ${URL_};`));
    assert.ok(html.includes(`content="${jwt('anon')}"`));
    const source = readFileSync(join(import.meta.dirname, 'index.html'), 'utf8');
    assert.ok(source.includes('__SUPABASE_URL__') && !source.includes('.supabase.co'));
  } finally {
    rmSync(out, { recursive: true });
  }
});
