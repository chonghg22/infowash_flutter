// 웹 계정 삭제. 카카오로 로그인해 본인을 확인하고 기존 delete-account 함수를 부른다.
//
// - 로그인 정보는 이 스크립트의 변수에만 둔다. 저장소나 쿠키에 쓰지 않는다.
//   로그인하러 나갔다 오는 동안에만 PKCE 확인 값을 sessionStorage(이 탭)에 두고,
//   돌아오면 바로 지운다.
// - 프로필은 읽기만 한다. 처음 로그인한 사람의 프로필을 만들지 않는다.
// - 서버에서 온 값은 textContent로만 넣는다.
'use strict';

(() => {
  const $ = (id) => document.getElementById(id);

  // 다른 사이트 안에 끼워 넣어 누르게 하는 것을 막는다. GitHub Pages는 응답 머리말을
  // 정할 수 없어 여기서 본다. 스크립트를 끄고 끼워 넣어도 화면은 숨은 채다.
  if (window.top !== window.self) {
    $('framed').hidden = false;
    return;
  }

  const meta = (name) => document.querySelector(`meta[name="${name}"]`).content;
  const API = meta('supabase-url');
  const KEY = meta('supabase-key');
  // 돌아올 주소. Supabase의 허용 목록과 글자까지 같아야 한다.
  const PAGE = location.origin + location.pathname.replace(/index\.html$/, '');

  const PKCE = 'infowash-delete-pkce';
  const PKCE_MINUTES = 10;
  const TIMEOUT_MS = 30000;
  // 사진이 많으면 삭제가 오래 걸린다.
  const DELETE_TIMEOUT_MS = 150000;

  const MAYBE_DELETED =
    '로그인이 만료됐거나 계정이 이미 삭제됐을 수 있습니다. ' +
    '이미 삭제됐다면 다시 로그인할 때 빈 로그인 계정이 새로 만들어집니다.';

  /** 로그인한 동안의 { token, userId, expiresAt, tried }. tried는 삭제를 보낸 적이 있는지. */
  let session = null;
  let deleting = false;

  function show(id) {
    for (const s of document.querySelectorAll('main > section')) s.hidden = s.id !== id;
    $(id).querySelector('h2').focus();
  }

  function showError(text) {
    $('error').textContent = text ?? '';
    $('error').hidden = !text;
  }

  function busy(text) {
    showError(null);
    $('busy-text').textContent = text;
    show('busy');
  }

  function restart(text) {
    session = null;
    $('agree').checked = false;
    $('delete').disabled = true;
    show('start');
    showError(text);
  }

  // ── 서버 ────────────────────────────────────────────────────────────────
  function request(path, { token, timeout = TIMEOUT_MS, headers, ...init } = {}) {
    return fetch(API + path, {
      ...init,
      headers: {
        apikey: KEY,
        ...(token ? { Authorization: `Bearer ${token}` } : {}),
        ...headers,
      },
      credentials: 'omit',
      cache: 'no-store',
      signal: AbortSignal.timeout?.(timeout),
    });
  }

  /** 서버의 로그인을 끊는다. 화면을 닫는 중에도 보낸다. */
  function signOut() {
    const old = session;
    session = null;
    if (!old) return;
    fetch(`${API}/auth/v1/logout?scope=local`, {
      method: 'POST',
      headers: { apikey: KEY, Authorization: `Bearer ${old.token}` },
      credentials: 'omit',
      keepalive: true,
    }).catch(() => {});
  }

  // ── 로그인(PKCE) ────────────────────────────────────────────────────────
  const base64Url = (bytes) =>
    btoa(String.fromCharCode(...bytes)).replaceAll('+', '-').replaceAll('/', '_').replace(/=+$/, '');

  async function login() {
    $('login').disabled = true;
    try {
      const verifier = base64Url(crypto.getRandomValues(new Uint8Array(48)));
      const hash = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(verifier));
      sessionStorage.setItem(PKCE, JSON.stringify({ verifier, at: Date.now() }));
      const query = new URLSearchParams({
        provider: 'kakao',
        redirect_to: PAGE,
        scope: '', // 앱과 같다. 기본 동의 항목을 요청하지 않는다.
        // 브라우저에 남은 카카오 로그인을 쓰지 않고 다시 로그인하게 한다. 함께 쓰는 컴퓨터에서
        // 남의 계정을 지우는 일을 막고, 다른 카카오 계정으로 바꿀 수도 있다. Supabase가 카카오에 그대로 넘긴다.
        prompt: 'login',
        code_challenge: base64Url(new Uint8Array(hash)),
        code_challenge_method: 's256',
      });
      location.assign(`${API}/auth/v1/authorize?${query}`);
    } catch {
      $('login').disabled = false;
      showError('로그인을 시작하지 못했습니다. 다른 브라우저에서 열어 주세요.');
    }
  }

  function takeVerifier() {
    try {
      const saved = JSON.parse(sessionStorage.getItem(PKCE));
      sessionStorage.removeItem(PKCE);
      if (saved && Date.now() - saved.at < PKCE_MINUTES * 60000) return saved.verifier;
    } catch {
      // 없거나 읽을 수 없으면 이 탭에서 시작한 로그인이 아니다.
    }
    return null;
  }

  async function finishLogin(params) {
    const verifier = takeVerifier();
    if (params.has('error')) {
      const cancelled = params.get('error') === 'access_denied' && !params.has('error_code');
      restart(cancelled ? null : '로그인하지 못했습니다. 다시 시도해 주세요.');
      return;
    }
    // 남이 만든 링크로 들어왔거나 이 탭에서 시작하지 않은 로그인은 쓰지 않는다.
    if (!verifier) {
      restart('이 화면에서 시작한 로그인이 아닙니다. 다시 로그인해 주세요.');
      return;
    }
    busy('본인을 확인하고 있어요');
    try {
      const res = await request('/auth/v1/token?grant_type=pkce', {
        method: 'POST',
        headers: { 'Content-Type': 'application/json' },
        body: JSON.stringify({ auth_code: params.get('code'), code_verifier: verifier }),
      });
      if (!res.ok) throw new Error(`token ${res.status}`);
      const body = await res.json();
      session = {
        token: body.access_token,
        userId: body.user.id,
        expiresAt: Date.now() + body.expires_in * 1000,
      };
    } catch {
      restart('로그인하지 못했습니다. 네트워크 연결을 확인하고 다시 시도해 주세요.');
      return;
    }
    await showAccount();
  }

  // ── 누구의 계정인지 ─────────────────────────────────────────────────────
  async function showAccount() {
    let nickname;
    try {
      const query = new URLSearchParams({ select: 'nickname', id: `eq.${session.userId}` });
      const res = await request(`/rest/v1/user_profile?${query}`, {
        token: session.token,
        headers: { 'Accept-Profile': 'infowash' },
      });
      if (!res.ok) throw new Error(`profile ${res.status}`);
      nickname = (await res.json())[0]?.nickname;
    } catch {
      // 누구의 계정인지 보여 주지 못하면 삭제로 넘어가지 않는다.
      signOut();
      restart('계정을 확인하지 못했습니다. 네트워크 연결을 확인하고 다시 로그인해 주세요.');
      return;
    }
    if (nickname) {
      $('who').textContent = `${nickname}님의 계정을 삭제합니다`;
      $('who-sub').textContent = '계정을 삭제하면 아래 정보가 모두 지워지며 복구할 수 없습니다.';
    } else {
      $('who').textContent = '인포워시 프로필이 없는 카카오 계정입니다';
      $('who-sub').textContent =
        '인포워시에서 쓰던 카카오 계정이 맞는지 확인해 주세요. 다른 계정이면 나가기를 누르고 다시 로그인해 주세요. ' +
        '처음 로그인한 계정이면 방금 빈 로그인 계정이 만들어졌고, 아래에서 삭제할 수 있습니다. ' +
        '운영팀의 다른 앱에서 쓰는 로그인 계정이면 삭제를 눌러도 남습니다.';
    }
    show('confirm');
  }

  // ── 삭제 ────────────────────────────────────────────────────────────────
  async function deleteAccount() {
    if (deleting || !session || !$('agree').checked) return;
    if (Date.now() > session.expiresAt) {
      const { tried } = session;
      signOut();
      restart(tried ? MAYBE_DELETED : '로그인이 만료됐습니다. 다시 로그인해 주세요.');
      return;
    }
    deleting = true;
    session.tried = true;
    busy('계정을 삭제하고 있어요');
    let res;
    let body;
    try {
      res = await request('/functions/v1/delete-account', {
        method: 'POST',
        token: session.token,
        timeout: DELETE_TIMEOUT_MS,
      });
      body = await res.json().catch(() => ({}));
    } catch {
      // 서버가 처리했는데 응답만 못 받았을 수 있다.
      show('confirm');
      showError(
        '삭제 결과를 받지 못했습니다. 이미 삭제됐을 수 있습니다. ' +
          '네트워크 연결을 확인하고 이 화면에서 계정 삭제를 다시 눌러 주세요.',
      );
      return;
    } finally {
      deleting = false;
    }
    if (res.status === 200 && body.ok === true) {
      const kept = body.login_kept === true;
      signOut();
      $('done-title').textContent = kept ? '인포워시 자료를 삭제했습니다' : '계정을 삭제했습니다';
      $('done-text').textContent = kept
        ? '인포워시에 저장된 정보를 모두 지웠습니다. 로그인 계정과 카카오 연결은 운영팀의 다른 앱에서 쓰고 있어 남겼습니다.'
        : body.kakao_unlinked === true
          ? '인포워시에 저장된 정보와 로그인 계정을 모두 지우고 카카오 연결도 끊었습니다.'
          : '인포워시에 저장된 정보와 로그인 계정을 모두 지웠습니다. 카카오 연결은 남아 있습니다. ' +
            '카카오톡 더보기 > 설정 > 카카오계정 > 계정 이용 > 연결된 서비스 관리에서 끊을 수 있습니다.';
      show('done');
      return;
    }
    if (res.status === 401) {
      // 앞선 시도가 끝났는데 응답만 못 받은 경우에도 이렇게 온다.
      signOut();
      restart(MAYBE_DELETED);
      return;
    }
    show('confirm');
    showError('계정을 삭제하지 못했습니다. 일부 정보는 이미 지워졌을 수 있습니다. 잠시 후 계정 삭제를 다시 눌러 주세요.');
  }

  // ── 시작 ────────────────────────────────────────────────────────────────
  $('login').addEventListener('click', login);
  $('agree').addEventListener('change', () => {
    $('delete').disabled = !$('agree').checked;
  });
  $('delete').addEventListener('click', deleteAccount);
  $('cancel').addEventListener('click', () => {
    signOut();
    restart(null);
  });
  // 삭제하는 중에 끊으면 삭제가 끝나지 않을 수 있다. 그때는 로그인이 한 시간 안에 만료된다.
  window.addEventListener('pagehide', () => {
    if (!deleting) signOut();
  });
  // 뒤로 가기로 되살아난 화면은 처음부터 다시 시작한다.
  window.addEventListener('pageshow', (e) => {
    if (e.persisted) location.reload();
  });

  // 주소에 붙어 온 로그인 응답은 읽자마자 주소와 방문 기록에서 지운다.
  const params = new URLSearchParams(location.search);
  if (location.search || location.hash) history.replaceState(null, '', PAGE);
  $('app').hidden = false;
  // 카카오톡 안의 브라우저에서는 다시 로그인하기(prompt=login)가 되지 않는다.
  $('kakaotalk').hidden = !/KAKAOTALK/i.test(navigator.userAgent);
  if (params.has('code') || params.has('error')) {
    finishLogin(params);
  } else {
    try {
      sessionStorage.removeItem(PKCE);
    } catch {
      // 저장소를 막아 둔 브라우저. 로그인을 누를 때 알린다.
    }
    show('start');
  }
})();
