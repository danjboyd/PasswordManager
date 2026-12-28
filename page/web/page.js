'use strict';
// Shows a code, waits two minutes for one password, shows it for a minute and
// forgets it. All encryption is in page.wasm, from ../src/lib.rs.
const $ = id => document.getElementById(id);
const SHOWN = 60, WAIT = 120, DOTS = '••••••••••••';
let wasm, timer, run = 0, visible = false;

function view(name) {
  for (const id of ['wait', 'got', 'end']) $(id).hidden = id !== name;
}

function give(...parts) {
  const all = parts.reduce((n, p) => n + p.length, 0);
  let at = wasm.input(all);
  for (const p of parts) {
    new Uint8Array(wasm.memory.buffer, at, p.length).set(p);
    at += p.length;
  }
}

const take = () => new Uint8Array(wasm.memory.buffer, wasm.output(), wasm.output_len()).slice();
const text = () => new TextDecoder().decode(take());

async function post(path, body) {
  const r = await fetch(path, {
    method: 'POST', body, cache: 'no-store', credentials: 'omit', redirect: 'error',
    headers: { 'Content-Type': 'application/cbor' },
  });
  return { status: r.status, body: new Uint8Array(await r.arrayBuffer()) };
}

function draw(rows) {
  const size = rows.length, edge = 4, c = $('qr'), scale = 6;
  c.width = c.height = (size + 2 * edge) * scale;
  const g = c.getContext('2d');
  g.fillStyle = '#fff';
  g.fillRect(0, 0, c.width, c.height);
  g.fillStyle = '#172C30';
  rows.forEach((row, y) => [...row].forEach((one, x) => {
    if (one === '1') g.fillRect((x + edge) * scale, (y + edge) * scale, scale, scale);
  }));
}

function end(title, words) {
  run++;
  clearInterval(timer);
  wasm?.forget();
  for (const id of ['user', 'password', 'words']) $(id).textContent = '';
  $('copy-code').dataset.code = '';
  $('end-title').textContent = title;
  $('end-text').textContent = words;
  view('end');
  $('again').focus();
}

const gone = () => end('It’s gone', 'Nothing was kept on this computer. If you copied it, copy something else to replace it.');
const failed = () => end('That didn’t work', 'Try again. If it keeps happening, tell whoever runs this server.');

function password(show) {
  visible = show;
  if (show) wasm.show(1);
  $('password').textContent = show ? text() : DOTS;
  $('show').textContent = show ? 'Hide' : 'Show';
  $('show').setAttribute('aria-pressed', show);
}

function show() {
  wasm.show(0);
  const user = text();
  $('user').textContent = user;
  $('user-row').hidden = user === '';
  password(false);
  view('got');
  $('copy-password').focus();
  const until = Date.now() + SHOWN * 1000;
  const tick = () => {
    const left = Math.ceil((until - Date.now()) / 1000);
    if (left <= 0) gone(); else $('left').textContent = left;
  };
  tick();
  timer = setInterval(tick, 250);
}

async function start() {
  const mine = ++run;
  clearInterval(timer);
  try {
    if (!wasm) {
      const page = { random: (at, len) => {
        crypto.getRandomValues(new Uint8Array(wasm.memory.buffer, at, len));
        return 1;
      } };
      const r = await fetch('/get/page.wasm', { cache: 'no-store' });
      wasm = (await WebAssembly.instantiate(await r.arrayBuffer(), { page })).instance.exports;
    }
    if (wasm.begin() !== 1) return failed();
    const made = await post('/v1/sends', take());
    if (mine !== run) return;
    if (made.status === 429) return end('Too many tries', 'Wait ten minutes, then try again.');
    const at = new TextEncoder().encode(location.origin);
    give(at, made.body);
    if (made.status !== 200 || wasm.named(at.length) !== 1) return failed();
    const [id, code, words, ...rows] = text().split('\n');
    draw(rows);
    $('words').textContent = words;
    $('copy-code').dataset.code = code;
    view('wait');
    const until = Date.now() + WAIT * 1000;
    while (Date.now() < until) {
      await new Promise(done => setTimeout(done, 1000));
      if (mine !== run) return;
      wasm.asking();
      let r;
      // A computer's network can come and go. The next try may work.
      try { r = await post('/v1/sends/' + id, take()); } catch { continue; }
      if (mine !== run) return;
      if (r.status === 404) break;
      if (r.status !== 200) continue;
      give(r.body);
      const what = wasm.arrived();
      if (what === 1) return show();
      if (what === 2) return failed();
    }
    end('That code has run out', 'A code works for two minutes. Nothing was sent.');
  } catch {
    if (mine === run) failed();
  }
}

async function copy(button, what) {
  const was = button.textContent;
  try {
    await navigator.clipboard.writeText(what);
    button.textContent = 'Copied';
  } catch {
    button.textContent = 'Couldn’t copy';
  }
  setTimeout(() => { button.textContent = was; }, 1500);
}

$('copy-code').onclick = e => copy(e.target, e.target.dataset.code);
$('copy-user').onclick = e => { wasm.show(0); copy(e.target, text()); };
$('copy-password').onclick = e => { wasm.show(1); copy(e.target, text()); };
$('show').onclick = () => password(!visible);
$('done').onclick = gone;
$('again').onclick = start;
// Going back to this page must not show what it held.
addEventListener('pagehide', () => { if (wasm) gone(); });
start();
