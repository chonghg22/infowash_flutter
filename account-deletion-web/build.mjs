// 웹 삭제 화면에 서버 주소와 공개 키를 넣어 배포할 폴더를 만든다.
//   SUPABASE_URL=... SUPABASE_PUBLIC_KEY=... node account-deletion-web/build.mjs <나갈 폴더>
// 관리자 키가 들어오면 멈춘다. 값은 출력하지 않는다.
import { cpSync, mkdirSync, readFileSync, writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { pathToFileURL } from 'node:url';

/** 넣어도 되는 값인지. 아니면 이유를 담아 오류를 낸다. */
export function check(url, key) {
  const local = /^http:\/\/127\.0\.0\.1:\d+$/.test(url ?? '');
  if (!local && !/^https:\/\/[a-z0-9-]+\.supabase\.co$/.test(url ?? '')) {
    throw new Error('SUPABASE_URL은 https://<프로젝트>.supabase.co 모양이어야 한다');
  }
  if (/^sb_publishable_[\w-]+$/.test(key ?? '')) return;
  let role;
  // 화면에 그대로 들어가므로 역할뿐 아니라 모든 글자를 본다.
  if (/^[\w-]+\.[\w-]+\.[\w-]+$/.test(key ?? '')) {
    try {
      role = JSON.parse(Buffer.from(key.split('.')[1], 'base64url')).role;
    } catch {
      // 아래에서 막는다.
    }
  }
  if (role !== 'anon') throw new Error('SUPABASE_PUBLIC_KEY가 공개 키(anon 또는 sb_publishable_)가 아니다');
}

export function build(out, rawUrl, key) {
  const url = rawUrl?.replace(/\/$/, '');
  check(url, key);
  const here = import.meta.dirname;
  mkdirSync(out, { recursive: true });
  for (const f of ['app.js', 'style.css']) cpSync(join(here, f), join(out, f));
  const html = readFileSync(join(here, 'index.html'), 'utf8')
    .replaceAll('__SUPABASE_URL__', url)
    .replaceAll('__SUPABASE_PUBLIC_KEY__', key);
  if (/__SUPABASE_\w+__/.test(html)) throw new Error('채우지 못한 자리가 있다');
  writeFileSync(join(out, 'index.html'), html);
}

if (process.argv[1] && import.meta.url === pathToFileURL(process.argv[1]).href) {
  const out = process.argv[2];
  if (!out) throw new Error('나갈 폴더를 적어야 한다');
  build(out, process.env.SUPABASE_URL, process.env.SUPABASE_PUBLIC_KEY);
  console.log('만들었음');
}
