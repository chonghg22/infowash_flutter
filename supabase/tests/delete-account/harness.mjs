// index.ts를 그대로 불러와 가짜 Supabase 위에서 돌린다. Deno와 네트워크가 필요 없다(Node 22.18 이상).
//   Deno.serve / Deno.env     → 아래 가짜
//   npm:@supabase/supabase-js → globalThis.__createClient
import { registerHooks } from 'node:module';

const FAKE_SDK =
  'data:text/javascript,export const createClient = (...a) => globalThis.__createClient(...a)';
registerHooks({
  resolve: (specifier, context, next) =>
    specifier.startsWith('npm:@supabase/supabase-js')
      ? { url: FAKE_SDK, shortCircuit: true }
      : next(specifier, context),
});

let handler;
/** 함수 비밀값. Apple 키는 넣은 시험에만 있다. */
export const env = {};
globalThis.Deno = {
  serve: (h) => { handler = h; },
  env: { get: (k) => (k.startsWith('SUPABASE_') ? `fake-${k}` : env[k]) },
};

await import(new URL('../../functions/delete-account/index.ts', import.meta.url).href);

export const HOST = 'https://fake.supabase.co/storage/v1/object';
export const publicUrl = (path, bucket = 'review-images') => `${HOST}/public/${bucket}/${path}`;

export class FakeSupabase {
  constructor() {
    this.users = new Set();
    this.identities = {};        // 사용자 id → 로그인 수단
    this.metadata = {};          // 사용자 id → 사용자가 고칠 수 있는 정보
    this.objects = [];           // { bucket, name, owner_id, owner }
    this.tables = { review: [], favorite: [], report: [], user_profile: [] };
    this.otherApps = {};         // 다른 앱 표 → 가입한 사용자 id. 계정이 지워지면 함께 지워진다(CASCADE)
    this.noKeepSql = false;      // 20261227100000 SQL을 아직 적용하지 않은 환경
    this.noKakaoSql = false;     // 20270102000000 SQL을 아직 적용하지 않은 환경
    this.kakaoNumbers = [];      // 다른 앱이 따로 적어 둔 카카오 회원번호(sharevault.profiles.kakao_id)
    this.calls = [];             // 실행 순서
    this.fail = {};              // 단계 이름 → 남은 실패 횟수
    this.logs = [];
    this.hooks = {};             // 단계 이름 → 그 단계 직전에 할 일
    this.stuck = new Set();      // 오류 없이 지워지지 않는 사진
  }

  addUser(id) {
    this.users.add(id);
    this.tables.user_profile.push({ id, nickname: `n-${id}` });
    this.tables.favorite.push({ user_id: id });
    this.tables.report.push({ user_id: id });
  }

  upload(owner_id, name, { bucket = 'review-images', owner = owner_id } = {}) {
    this.objects.push({ bucket, name, owner_id, owner });
    return publicUrl(name, bucket);
  }

  review(user_id, images) { this.tables.review.push({ user_id, images }); }
  has(name, bucket = 'review-images') {
    return this.objects.some((o) => o.name === name && o.bucket === bucket);
  }
  rowsOf(uid) {
    return Object.values(this.tables).flat().filter((r) => (r.user_id ?? r.id) === uid).length;
  }

  joinOther(table, uid) { (this.otherApps[table] ??= []).push(uid); }
  inOther(uid) { return Object.values(this.otherApps).some((ids) => ids.includes(uid)); }
  #dropUser(id) {
    for (const t in this.otherApps) this.otherApps[t] = this.otherApps[t].filter((u) => u !== id);
    return this.users.delete(id);
  }

  #step(name) {
    this.calls.push(name);
    this.hooks[name]?.();
    if (this.fail[name] > 0) {
      this.fail[name]--;
      return { message: `가짜 오류 ${name}` };
    }
    return null;
  }

  client() {
    const self = this;
    return {
      auth: {
        getUser: async (token) => {
          if (self.fail.getUser-- > 0) {
            return { data: { user: null }, error: Object.assign(new Error('가짜 오류 auth'), { status: 503 }) };
          }
          const id = token.replace(/^jwt-/, '');
          return self.users.has(id)
            ? { data: { user: { id, identities: self.identities[id], user_metadata: self.metadata[id] } }, error: null }
            : { data: { user: null }, error: { message: 'bad jwt', status: 403 } };
        },
        admin: {
          deleteUser: async (id) => {
            let error = self.#step('auth');
            if (!error && !self.#dropUser(id)) error = { message: 'User not found' };
            return { data: null, error };
          },
        },
      },
      storage: {
        from: (bucket) => ({
          // 진짜 API처럼 없는 경로는 오류 없이 넘어간다.
          remove: async (paths) => {
            const error = self.#step('storage');
            if (error) return { data: null, error };
            const gone = self.objects.filter(
              (o) => o.bucket === bucket && paths.includes(o.name) && !self.stuck.has(o.name));
            self.objects = self.objects.filter((o) => !gone.includes(o));
            return { data: gone, error: null };
          },
        }),
      },
      schema: (schema) => {
        if (schema !== 'infowash') throw new Error(`모르는 스키마 ${schema}`);
        return {
          // supabase/migrations의 delete_account_* SQL과 같은 규칙
          rpc: async (fn, { p_user_id, p_limit, p_kakao_id }) => {
            if (fn === 'delete_account_kakao_in_use') {
              if (self.noKakaoSql) return { data: null, error: { code: 'PGRST202', message: `Could not find ${fn} ${p_kakao_id}` } };
              const error = self.#step('kakao_number');
              if (error) return { data: null, error: { code: '57014', message: `가짜 오류 ${p_kakao_id}` } };
              if (self.answer?.[fn] !== undefined) return { data: self.answer[fn], error: null };
              return { data: self.kakaoNumbers.includes(p_kakao_id), error: null };
            }
            if (fn === 'delete_account_used_elsewhere' || fn === 'delete_account_finish') {
              if (self.noKeepSql) return { data: null, error: { message: `Could not find the function ${fn}` } };
              const check = fn === 'delete_account_used_elsewhere';
              const error = self.#step(check ? 'check' : 'auth');
              if (error) return { data: null, error };
              if (self.answer?.[fn] !== undefined) return { data: self.answer[fn], error: null };
              if (check) return { data: self.inOther(p_user_id), error: null };
              if (self.inOther(p_user_id)) return { data: 'kept', error: null };
              return { data: self.#dropUser(p_user_id) || self.noKakaoSql ? 'deleted' : 'gone', error: null };
            }
            if (fn !== 'delete_account_owned_photos') throw new Error(`모르는 함수 ${fn}`);
            const error = self.#step('list');
            if (error) return { data: null, error };
            const data = self.objects
              .filter((o) => o.bucket === 'review-images' && (o.owner_id ?? o.owner) === p_user_id)
              .map((o) => o.name).sort().slice(0, p_limit);
            return { data, error: null };
          },
          from: (table) => ({
            select: () => ({
              eq: async (col, v) => ({
                data: self.tables[table].filter((r) => r[col] === v), error: null,
              }),
            }),
            delete: () => ({
              eq: async (col, v) => {
                const error = self.#step(`rows:${table}`);
                if (!error) self.tables[table] = self.tables[table].filter((r) => r[col] !== v);
                return { data: null, error };
              },
            }),
          }),
        };
      },
    };
  }

  /** 앱 1.0.1의 client.functions.invoke('delete-account')와 같은 호출: 본문 없는 POST + JWT */
  async call(uid, { method = 'POST', headers = { Authorization: `Bearer jwt-${uid}` }, body } = {}) {
    globalThis.__createClient = () => this.client();
    console.log = console.error = (m) => this.logs.push(String(m));
    const res = await handler(new Request('https://fake/functions/v1/delete-account', { method, headers, body }));
    const text = await res.text();
    return { status: res.status, body: text.startsWith('{') ? JSON.parse(text) : text, headers: res.headers };
  }
}
