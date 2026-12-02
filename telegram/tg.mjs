#!/usr/bin/env node
// Telegram-канал семьи dev.txt™: у каждого приложения свой пост с файлом последнего выпуска,
// сверху закреплённый «Каталог». Node 18+, без зависимостей.
//
//   node telegram/tg.mjs setup            описание канала, посты приложений и каталог (один раз)
//   node telegram/tg.mjs update <app>     заменить файл и подпись в посте приложения
//   node telegram/tg.mjs catalog          пересобрать текст каталога
//   --dry     ничего не отправлять и не скачивать, только показать запросы (токен не нужен)
//   --force   update: заменить файл, даже если выпуск тот же
//
// Токен бота — только из TG_BOT_TOKEN. GITHUB_TOKEN необязателен (поднимает лимит GitHub API).
import { readFileSync, writeFileSync, statSync } from 'node:fs';
import { dirname, join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';

const here = dirname(fileURLToPath(import.meta.url));
const root = dirname(here);
const cfgPath = join(here, 'channel.json');
const cfg = JSON.parse(readFileSync(cfgPath, 'utf8'));

const args = process.argv.slice(2);
const dry = args.includes('--dry');
const force = args.includes('--force');
const [cmd, appArg] = args.filter(a => !a.startsWith('--'));

const TOKEN = process.env.TG_BOT_TOKEN || '';
const GH_TOKEN = process.env.GITHUB_TOKEN || '';
const FILE_LIMIT = 50 * 1024 * 1024; // Bot API: файл до 50 МБ
const CAPTION_LIMIT = 1024;

class Fail extends Error {}

// ---------- Telegram ----------

const chatId = () => {
  const c = String(cfg.channel || '').trim().replace(/^https?:\/\/t\.me\//, '').replace(/^@/, '');
  if (!c) {
    if (dry) return '@<канал>';
    throw new Fail('В telegram/channel.json не указан канал (поле "channel").');
  }
  return /^-?\d+$/.test(c) ? c : '@' + c;
};

const postLink = id => {
  const c = chatId();
  return c.startsWith('@') ? `https://t.me/${c.slice(1)}/${id}` : `https://t.me/c/${c.replace(/^-100/, '')}/${id}`;
};

const kb = n => Math.ceil(n / 1024).toLocaleString('ru-RU') + ' КБ';

function printCall(method, fields, files) {
  console.log(`\n→ ${method}`);
  for (const [k, v] of Object.entries(fields)) {
    if (v === undefined) continue;
    const s = typeof v === 'string' ? v : JSON.stringify(v);
    if (s.includes('\n')) console.log(`  ${k}:\n` + s.split('\n').map(l => '    │ ' + l).join('\n'));
    else console.log(`  ${k}: ${s}`);
  }
  for (const [k, f] of Object.entries(files || {})) console.log(`  ${k}: <файл ${f.describe}>`);
}

// files: { поле: { name, path } | { name, url, size } | { name, data } }
async function tg(method, fields = {}, files = null) {
  if (dry) {
    printCall(method, fields, files);
    return { message_id: 'ID', document: null };
  }
  if (!TOKEN) throw new Fail('Нет токена бота: задайте переменную окружения TG_BOT_TOKEN.');
  let body;
  const headers = {};
  if (files && Object.keys(files).length) {
    body = new FormData();
    for (const [k, v] of Object.entries(fields)) {
      if (v === undefined) continue;
      body.append(k, typeof v === 'string' ? v : JSON.stringify(v));
    }
    for (const [k, f] of Object.entries(files)) {
      const data = f.data || readFileSync(f.path);
      body.append(k, new Blob([data]), f.name);
    }
  } else {
    body = JSON.stringify(fields);
    headers['Content-Type'] = 'application/json';
  }
  let res;
  try {
    res = await fetch(`https://api.telegram.org/bot${TOKEN}/${method}`, { method: 'POST', body, headers });
  } catch (e) {
    const why = String(e.cause?.message || e.message || e).split(TOKEN).join('***');
    throw new Fail(`Telegram: ${method} — нет связи (${why})`);
  }
  let json;
  try { json = await res.json(); } catch { json = { ok: false, description: `HTTP ${res.status}` }; }
  if (!json.ok) {
    const err = new Fail(`Telegram: ${method} — ${json.description || 'ошибка'} (код ${json.error_code ?? res.status})`);
    err.description = json.description || '';
    throw err;
  }
  return json.result;
}

const notModified = e => /message is not modified/i.test(e?.description || '');

// ---------- GitHub ----------

async function gh(path) {
  const headers = { Accept: 'application/vnd.github+json', 'User-Agent': 'kit.txt-telegram', 'X-GitHub-Api-Version': '2022-11-28' };
  if (GH_TOKEN) headers.Authorization = `Bearer ${GH_TOKEN}`;
  let res;
  try { res = await fetch(`https://api.github.com${path}`, { headers }); } catch (e) {
    throw new Fail(`GitHub: ${path} — нет связи (${e.cause?.message || e.message})`);
  }
  if (!res.ok) {
    let msg = '';
    try { msg = (await res.json()).message || ''; } catch {}
    throw new Fail(`GitHub: ${path} — HTTP ${res.status}${msg ? ': ' + msg : ''}`);
  }
  return res.json();
}

const globRe = glob => new RegExp('^' + glob.split('*').map(s => s.replace(/[.+?^${}()|[\]\\]/g, '\\$&')).join('.*') + '$', 'i');

// Последний выпуск, включая предварительные. Если у приложения задан файл — последний выпуск с этим файлом.
async function latest(app) {
  const list = (await gh(`/repos/${app.repo}/releases?per_page=30`))
    .filter(r => !r.draft)
    .sort((a, b) => new Date(b.published_at || b.created_at) - new Date(a.published_at || a.created_at));
  if (!list.length) return { rel: null, asset: null };
  if (app.asset) {
    const re = globRe(app.asset);
    for (const rel of list) {
      const asset = rel.assets.find(a => re.test(a.name));
      if (asset) return { rel, asset };
    }
  }
  return { rel: list[0], asset: null };
}

// ---------- Подпись ----------

const esc = s => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;');
const visible = s => s.replace(/<[^>]+>/g, '').replace(/&(amp|lt|gt|quot);/g, '_').length;

function version(rel) {
  const t = rel.tag_name.match(/^v?(\d+(?:\.\d+)+\S*)$/);
  if (t) return t[1];
  const n = (rel.name || '').match(/\d+\.\d+(?:\.\d+)?/);
  return n ? n[0] : rel.tag_name;
}

const date = iso => {
  const d = new Date(iso);
  return [d.getUTCDate(), d.getUTCMonth() + 1].map(n => String(n).padStart(2, '0')).join('.') + '.' + d.getUTCFullYear();
};

// Дата выпуска; у сборок, которые перезаливают файлы в тот же тег (maska devbuild), — дата свежего файла
const released = rel => [rel.published_at || rel.created_at, ...rel.assets.map(a => a.updated_at)]
  .filter(Boolean).sort().pop();

// Тело выпуска из markdown в строки HTML для Telegram
function notes(rel) {
  let lines = String(rel.body || '').replace(/\r/g, '').replace(/<!--[\s\S]*?-->/g, '').split('\n');
  if (lines.length && rel.name && lines[0].trim() === rel.name.trim()) lines.shift();
  const out = [];
  for (let l of lines) {
    if (/^\s*(\*\*|__)?full changelog(\*\*|__)?\s*:/i.test(l)) continue;
    if (/^\s*([-*_]\s*){3,}$/.test(l) || /^\s*\|?\s*:?-{3,}/.test(l)) continue;
    l = l.replace(/!\[[^\]]*\]\([^)]*\)/g, '')
      .replace(/\[([^\]]+)\]\([^)]*\)/g, '$1')
      .replace(/<[^>]+>/g, '')
      .replace(/(\*\*|__|~~|`)/g, '')
      .replace(/^\s*>\s?/, '')
      .replace(/^(\s*)[-*+]\s+/, '$1• ')
      .replace(/\s+$/, '');
    const h = l.match(/^\s*#{1,6}\s+(.*)$/);
    if (h) { out.push(`<b>${esc(h[1].replace(/#+\s*$/, '').trim())}</b>`); continue; }
    out.push(esc(l.replace(/^\s*\|(.*)\|\s*$/, '$1').replace(/\s*\|\s*/g, ' · ')));
  }
  const res = [];
  for (const l of out) if (l.trim() || (res.length && res[res.length - 1].trim())) res.push(l);
  while (res.length && !res[res.length - 1].trim()) res.pop();
  return res;
}

// Что будет в посте приложения
function post(key, app, { rel, asset }) {
  const releases = `https://github.com/${app.repo}/releases`;
  const head = [`<b>${esc(app.title)}</b>`, esc(app.line), ''];
  const top = [];
  let kind, button = null;
  if (!rel) {
    kind = 'photo';
    head.push('<i>Скоро</i> — выпусков пока нет.');
  } else {
    head.push(`Версия ${esc(version(rel))}${rel.prerelease ? ' · бета' : ''} · ${date(released(rel))}`);
    if (asset && asset.size <= FILE_LIMIT) {
      kind = 'document';
    } else if (asset) {
      kind = 'photo';
      head.push(`Файл ${esc(asset.name)} больше 50 МБ — скачайте его по кнопке.`);
      button = { text: 'Скачать', url: asset.browser_download_url || rel.html_url };
    } else {
      kind = 'photo';
      head.push('Отдельного файла для установки у выпуска нет — всё на странице выпусков.');
      button = { text: 'Выпуски', url: releases };
    }
  }
  if (button) top.push([button]);
  // Ссылка «GitHub» ведёт на страницу выпуска: по ней update узнаёт, что выпуск сменился
  const row = [{ text: 'GitHub', url: rel ? rel.html_url : `https://github.com/${app.repo}` }];
  if (cfg.site) row.push({ text: 'Сайт', url: cfg.site });
  const markup = { inline_keyboard: [...top, row] };

  let caption = head.join('\n');
  if (rel) {
    const body = notes(rel);
    const sec = ['', '<b>Что нового</b>'];
    let n = body.length;
    const build = k => caption + '\n' + [...sec, ...body.slice(0, k), ...(k < body.length ? ['…'] : [])].join('\n');
    while (n > 0 && visible(build(n)) > CAPTION_LIMIT) n--;
    if (n > 0) caption = build(n).replace(/\n+…$/, '\n…');
  }
  return { key, app, rel, asset, kind, caption, markup, tag: rel?.tag_name || null };
}

const imgFile = name => {
  const path = join(here, 'img', name);
  const size = statSync(path).size;
  return { name, path, describe: `${relative(root, path).replace(/\\/g, '/')}, ${kb(size)}` };
};

async function download(asset) {
  if (dry) return { name: asset.name, describe: `${asset.name} из ${asset.browser_download_url}, ${kb(asset.size)} — в --dry не скачивается` };
  console.log(`Скачиваю ${asset.name} (${kb(asset.size)})…`);
  const res = await fetch(asset.browser_download_url, { headers: { 'User-Agent': 'kit.txt-telegram' } });
  if (!res.ok) throw new Fail(`GitHub: не удалось скачать ${asset.name} — HTTP ${res.status}`);
  const data = Buffer.from(await res.arrayBuffer());
  if (data.length !== asset.size) throw new Fail(`GitHub: ${asset.name} скачан не целиком (${data.length} из ${asset.size} байт)`);
  return { name: asset.name, data, describe: asset.name };
}

// Файлы и описание медиа для поста
async function media(p) {
  if (p.kind === 'document') {
    return {
      files: { file: await download(p.asset), thumb: imgFile(`thumb-${p.key}.jpg`) },
      input: { type: 'document', media: 'attach://file', thumbnail: 'attach://thumb', caption: p.caption, parse_mode: 'HTML' },
    };
  }
  return {
    files: { photo: imgFile(`cover-${p.key}.png`) },
    input: { type: 'photo', media: 'attach://photo', caption: p.caption, parse_mode: 'HTML' },
  };
}

// ---------- Каталог ----------

function catalogText() {
  const lines = ['<b>dev.txt™ — каталог</b>', 'У каждого приложения свой пост: в нём последняя версия, файл заменяется при каждом выпуске.', ''];
  for (const app of Object.values(cfg.apps)) {
    const title = app.message ? `<a href="${postLink(app.message)}">${esc(app.title)}</a>` : `<b>${esc(app.title)}</b>`;
    lines.push(`• ${title} — ${esc(app.line)}`);
  }
  if (cfg.site) lines.push('', `<a href="${esc(cfg.site)}">Сайт dev.txt™</a>`);
  return lines.join('\n');
}

const DESCRIPTION = 'Приложения dev.txt™ для Windows. У каждого свой пост с последней версией — файл в нём заменяется при каждом выпуске. Список — в закреплённом «Каталоге».';

function save() {
  if (dry) return;
  writeFileSync(cfgPath, JSON.stringify(cfg, null, 2) + '\n');
}

// ---------- Команды ----------

async function setup() {
  const chat = chatId();
  // Аватар и название канала бот не трогает; описание — только если "setDescription": true
  if (cfg.setDescription) await tg('setChatDescription', { chat_id: chat, description: DESCRIPTION });

  for (const [key, app] of Object.entries(cfg.apps)) {
    if (app.message) { console.log(`\n${app.title}: пост уже есть (${app.message}), пропускаю.`); continue; }
    const p = post(key, app, await latest(app));
    const m = await media(p);
    const fields = { chat_id: chat, caption: p.caption, parse_mode: 'HTML', reply_markup: p.markup };
    const sent = p.kind === 'document'
      ? await tg('sendDocument', { ...fields, document: 'attach://file', thumbnail: 'attach://thumb' }, m.files)
      : await tg('sendPhoto', { ...fields, photo: 'attach://photo' }, m.files);
    app.message = sent.message_id;
    save();
    if (!dry) console.log(`${app.title}: опубликован пост ${postLink(app.message)}`);
  }

  if (cfg.catalog) {
    await catalog();
  } else {
    const sent = await tg('sendMessage', { chat_id: chat, text: catalogText(), parse_mode: 'HTML', link_preview_options: { is_disabled: true } });
    cfg.catalog = sent.message_id;
    save();
    await tg('pinChatMessage', { chat_id: chat, message_id: sent.message_id, disable_notification: true });
  }

  if (dry) console.log('\n--dry: ничего не отправлено, channel.json не изменён.');
  else console.log('\nГотово. Номера постов записаны в telegram/channel.json — закоммитьте его.');
}

async function update(key) {
  const app = cfg.apps[key];
  if (!app) throw new Fail(`Нет приложения «${key}». Есть: ${Object.keys(cfg.apps).join(', ')}.`);
  if (!app.message && !dry) throw new Fail(`У ${app.title} ещё нет поста: сначала node telegram/tg.mjs setup.`);
  const chat = chatId();
  const id = app.message ?? 'ID';
  const p = post(key, app, await latest(app));
  console.log(`${app.title}: ${p.rel ? `выпуск ${p.tag}${p.rel.prerelease ? ' (бета)' : ''}` : 'выпусков нет'}, ` +
    (p.kind === 'document' ? `файл ${p.asset.name} (${kb(p.asset.size)})` : p.asset ? `файл ${p.asset.name} больше 50 МБ — кнопка «Скачать»` : 'без файла'));

  // Bot API не умеет читать пост, поэтому выпуск сверяется по кнопке «GitHub» (в ней ссылка на тег):
  // если кнопки те же, Telegram отвечает «message is not modified» — выпуск тот же, файл не трогаем.
  let sameRelease = false;
  if (!force) {
    try {
      await tg('editMessageReplyMarkup', { chat_id: chat, message_id: id, reply_markup: p.markup });
    } catch (e) {
      if (!notModified(e)) throw e;
      sameRelease = true;
    }
    if (dry) console.log('  (если кнопки не изменились, выпуск тот же: дальше обновится только подпись)');
  }

  if (sameRelease) {
    try {
      await tg('editMessageCaption', { chat_id: chat, message_id: id, caption: p.caption, parse_mode: 'HTML', reply_markup: p.markup });
      console.log(`${app.title}: выпуск тот же, подпись обновлена.`);
    } catch (e) {
      if (!notModified(e)) throw e;
      console.log(`${app.title}: выпуск тот же, пост уже актуален — ничего не делаю.`);
    }
    return;
  }

  try {
    const m = await media(p);
    await tg('editMessageMedia', { chat_id: chat, message_id: id, media: m.input, reply_markup: p.markup }, m.files);
  } catch (e) {
    if (!force && !dry) e.message += `\nКнопки поста уже указывают на ${p.tag}; чтобы заменить файл, запустите: node telegram/tg.mjs update ${key} --force`;
    throw e;
  }
  if (dry) console.log('\n--dry: ничего не отправлено и не скачано.');
  else console.log(`${app.title}: пост обновлён — ${postLink(id)}`);
}

async function catalog() {
  if (!cfg.catalog && !dry) throw new Fail('Каталога ещё нет: сначала node telegram/tg.mjs setup.');
  try {
    await tg('editMessageText', { chat_id: chatId(), message_id: cfg.catalog ?? 'ID', text: catalogText(), parse_mode: 'HTML', link_preview_options: { is_disabled: true } });
    if (!dry) console.log('Каталог обновлён.');
  } catch (e) {
    if (!notModified(e)) throw e;
    console.log('Каталог уже актуален.');
  }
}

const usage = `Команды:
  node telegram/tg.mjs setup [--dry]
  node telegram/tg.mjs update <app> [--dry] [--force]   app: ${Object.keys(cfg.apps).join(', ')}
  node telegram/tg.mjs catalog [--dry]`;

try {
  if (cmd === 'setup') await setup();
  else if (cmd === 'update' && appArg) await update(appArg);
  else if (cmd === 'catalog') await catalog();
  else { console.error(usage); process.exit(2); }
} catch (e) {
  console.error(e instanceof Fail ? e.message : (e.stack || String(e)).split(TOKEN || '\u0000').join('***'));
  process.exit(1);
}
