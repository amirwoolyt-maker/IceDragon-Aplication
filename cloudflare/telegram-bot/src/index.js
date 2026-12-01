const TELEGRAM_API = 'https://api.telegram.org';
const URL_PATTERN = /https?:\/\/[^\s<>"'\]\[)]+/gi;
const MAX_TELEGRAM_BYTES = 50 * 1024 * 1024;
const MAX_GITHUB_ASSETS = 8;

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);

    if (request.method === 'GET' && url.pathname === '/health') {
      return json({ ok: true, service: 'icedragon-telegram-bot' });
    }

    if (request.method === 'GET' && url.pathname === '/dl') {
      return handleDirectDownload(request, url, env);
    }

    if (request.method !== 'POST' || url.pathname !== '/telegram/webhook') {
      return json({ ok: false, error: 'Not found' }, 404);
    }

    if (!env.TG_BOT_TOKEN) {
      return json({ ok: false, error: 'TG_BOT_TOKEN is not configured' }, 500);
    }

    const expectedSecret = env.WEBHOOK_SECRET?.trim();
    if (!expectedSecret) {
      return json({ ok: false, error: 'WEBHOOK_SECRET is not configured' }, 500);
    }
    const receivedSecret = request.headers.get('X-Telegram-Bot-Api-Secret-Token');
    if (receivedSecret !== expectedSecret) {
      return json({ ok: false, error: 'Unauthorized' }, 401);
    }

    let update;
    try {
      update = await request.json();
    } catch {
      return json({ ok: false, error: 'Invalid JSON' }, 400);
    }

    // Acknowledge Telegram quickly; the Worker keeps processing in the same
    // invocation after the response has been queued.
    ctx.waitUntil(
      handleUpdate(update, env, url.origin).catch((error) => {
        console.error('telegram update failed', safeError(error));
      }),
    );
    return json({ ok: true });
  },
};

async function handleUpdate(update, env, origin) {
  const message = update?.message || update?.channel_post || update?.edited_message;
  if (!message?.chat?.id) return;

  const chatId = message.chat.id;
  const command = commandName(message.text || message.caption || '');
  if (command === 'start' || command === 'help') {
    await sendMessage(env, chatId, helpText());
    return;
  }

  const media = mediaFromMessage(message);
  if (media) {
    await sendDirectMediaLink(env, chatId, media, origin);
    return;
  }

  const links = extractLinks(message.text || message.caption || '');
  if (links.length === 0) {
    await sendMessage(env, chatId, helpText());
    return;
  }

  // A t.me post is a Telegram page, not a file URL. The bot can only process
  // it when the user forwards the post and Telegram includes the media above.
  const telegramLinks = links.filter(isTelegramMessageLink);
  if (telegramLinks.length > 0) {
    await sendMessage(
      env,
      chatId,
      'این لینکِ پست تلگرام است، نه فایل مستقیم. پست را برای همین بات فوروارد کنید تا اگر رسانهٔ قابل‌دسترسی داشت، آن را برگردانم.',
    );
    return;
  }

  for (const link of links.slice(0, MAX_GITHUB_ASSETS)) {
    await processLink(env, chatId, link);
  }
  if (links.length > MAX_GITHUB_ASSETS) {
    await sendMessage(env, chatId, `فقط ${MAX_GITHUB_ASSETS} لینک اول پردازش شد.`);
  }
}

async function processLink(env, chatId, rawLink) {
  const safe = validatePublicUrl(rawLink);
  if (!safe.ok) {
    await sendMessage(env, chatId, `این لینک قابل پردازش نیست: ${safe.reason}`);
    return;
  }

  const downloadUrl = normalizeGithubBlobUrl(safe.url);

  if (isGithubReleasePage(downloadUrl)) {
    const assets = await githubReleaseAssets(downloadUrl);
    if (assets.length === 0) {
      await sendMessage(
        env,
        chatId,
        'صفحهٔ GitHub پیدا شد، اما لینک مستقیم فایل داخل آن پیدا نشد. لینک دکمهٔ Download asset را بفرستید.',
      );
      return;
    }
    for (const asset of assets.slice(0, MAX_GITHUB_ASSETS)) {
      await sendRemoteFile(env, chatId, asset);
    }
    return;
  }

  await sendRemoteFile(env, chatId, downloadUrl);
}

// GitHub's `blob` endpoint returns an HTML page. Convert it to the raw asset
// endpoint so Telegram receives the file bytes instead of the repository page.
// Keeping everything after `/blob/` also supports branch names containing `/`.
function normalizeGithubBlobUrl(value) {
  try {
    const url = new URL(value);
    if (url.hostname.toLowerCase() !== 'github.com') return value;
    const match = url.pathname.match(/^\/([^/]+)\/([^/]+)\/blob\/(.+)$/);
    if (!match) return value;
    url.hostname = 'raw.githubusercontent.com';
    url.pathname = `/${match[1]}/${match[2]}/${match[3]}`;
    return url.toString();
  } catch {
    return value;
  }
}

async function sendRemoteFile(env, chatId, url) {
  const metadata = await inspectRemoteUrl(url);
  if (!metadata.ok) {
    await sendMessage(env, chatId, `لینک قابل دانلود نیست یا دسترسی آن بسته است: ${metadata.reason}`);
    return;
  }

  if (metadata.bytes > MAX_TELEGRAM_BYTES) {
    await sendMessage(
      env,
      chatId,
      `حجم فایل از سقف Bot API تلگرام بیشتر است (${formatBytes(metadata.bytes)}). لینک مستقیم را برای دانلود در IceDragon استفاده کنید.\n${url}`,
    );
    return;
  }

  const title = metadata.name || fileNameFromUrl(url) || 'download';
  const result = await telegram(env, 'sendDocument', {
    chat_id: chatId,
    document: url,
    caption: `✅ ${title}`,
    disable_content_type_detection: false,
  });

  if (!result.ok) {
    // The Bot API may reject a remote URL even when it is valid. Keep the
    // user unblocked by returning the verified direct link as a fallback.
    await sendMessage(
      env,
      chatId,
      `تلگرام نتوانست فایل را از راه دور بگیرد؛ این لینک مستقیم را در IceDragon وارد کنید:\n${url}`,
    );
  }
}

const MAX_BOT_GETFILE_BYTES = 20 * 1024 * 1024;
const DL_LINK_TTL_MS = 24 * 60 * 60 * 1000;

async function sendDirectMediaLink(env, chatId, media, origin) {
  if (media.fileSize && media.fileSize > MAX_BOT_GETFILE_BYTES) {
    await sendMessage(
      env,
      chatId,
      `✅ فایل دریافت شد (${formatBytes(media.fileSize)}).\n\nچون حجم فایل بالای ۲۰ مگابایت است، مستقیم وارد اپ **Omnix** ← بخش **دانلودر تلگرام** شوید و بدون محدودیت دانلودش کنید.`,
    );
    return;
  }

  const info = await telegram(env, 'getFile', { file_id: media.fileId });
  if (!info.ok || !info.result?.file_path) {
    await sendMessage(
      env,
      chatId,
      'تلگرام اجازهٔ دریافت لینک این فایل را نداد (معمولاً به‌خاطر حجم بالای ۲۰ مگابایت).',
    );
    return;
  }

  const fileName = media.fileName || info.result.file_path.split('/').pop() || 'telegram_file';
  const exp = String(Date.now() + DL_LINK_TTL_MS);
  const secret = env.WEBHOOK_SECRET?.trim() || '';
  const sig = await signDownloadParams(secret, media.fileId, fileName, exp);
  const dlUrl = new URL('/dl', origin);
  dlUrl.searchParams.set('file_id', media.fileId);
  dlUrl.searchParams.set('name', fileName);
  dlUrl.searchParams.set('exp', exp);
  dlUrl.searchParams.set('sig', sig);

  await sendMessage(
    env,
    chatId,
    `✅ لینک مستقیم آماده است (برای دانلود در IceDragon این لینک را Share یا کپی کنید):\n${dlUrl.toString()}`,
  );
}

async function handleDirectDownload(request, url, env) {
  if (!env.TG_BOT_TOKEN || !env.WEBHOOK_SECRET?.trim()) {
    return json({ ok: false, error: 'Bot is not configured' }, 500);
  }
  const fileId = url.searchParams.get('file_id') || '';
  const name = url.searchParams.get('name') || 'download';
  const exp = url.searchParams.get('exp') || '';
  const sig = url.searchParams.get('sig') || '';
  if (!fileId || !exp || !sig || Number(exp) < Date.now()) {
    return json({ ok: false, error: 'Link expired or invalid' }, 403);
  }
  const expectedSig = await signDownloadParams(env.WEBHOOK_SECRET.trim(), fileId, name, exp);
  if (sig !== expectedSig) {
    return json({ ok: false, error: 'Invalid signature' }, 403);
  }

  const info = await telegram(env, 'getFile', { file_id: fileId });
  if (!info.ok || !info.result?.file_path) {
    return json({ ok: false, error: 'Telegram getFile failed' }, 404);
  }

  const tgFileUrl = `${TELEGRAM_API}/file/bot${env.TG_BOT_TOKEN}/${info.result.file_path}`;
  const forwardHeaders = new Headers();
  const range = request.headers.get('range');
  if (range) forwardHeaders.set('range', range);

  const tgResp = await fetch(tgFileUrl, { headers: forwardHeaders });
  if (!tgResp.ok && tgResp.status !== 206) {
    return json({ ok: false, error: `Telegram upstream ${tgResp.status}` }, 502);
  }

  const headers = new Headers();
  headers.set('content-type', tgResp.headers.get('content-type') || 'application/octet-stream');
  headers.set('content-disposition', `attachment; filename="${name.replace(/"/g, '_')}"`);
  for (const h of ['content-length', 'content-range', 'accept-ranges']) {
    const v = tgResp.headers.get(h);
    if (v) headers.set(h, v);
  }
  return new Response(tgResp.body, { status: tgResp.status, headers });
}

async function signDownloadParams(secret, fileId, name, exp) {
  const key = await crypto.subtle.importKey(
    'raw',
    new TextEncoder().encode(secret),
    { name: 'HMAC', hash: 'SHA-256' },
    false,
    ['sign'],
  );
  const mac = await crypto.subtle.sign(
    'HMAC',
    key,
    new TextEncoder().encode(`${fileId}|${name}|${exp}`),
  );
  return [...new Uint8Array(mac)].map((b) => b.toString(16).padStart(2, '0')).join('');
}

function mediaFromMessage(message) {
  if (message.document?.file_id) {
    return {
      fileId: message.document.file_id,
      fileName: message.document.file_name || '',
      fileSize: message.document.file_size || 0,
    };
  }
  if (message.video?.file_id) {
    return {
      fileId: message.video.file_id,
      fileName: message.video.file_name || 'video.mp4',
      fileSize: message.video.file_size || 0,
    };
  }
  if (message.audio?.file_id) {
    return {
      fileId: message.audio.file_id,
      fileName: message.audio.file_name || 'audio.mp3',
      fileSize: message.audio.file_size || 0,
    };
  }
  if (message.voice?.file_id) {
    return {
      fileId: message.voice.file_id,
      fileName: 'voice.ogg',
      fileSize: message.voice.file_size || 0,
    };
  }
  if (message.animation?.file_id) {
    return {
      fileId: message.animation.file_id,
      fileName: message.animation.file_name || 'animation.mp4',
      fileSize: message.animation.file_size || 0,
    };
  }
  if (Array.isArray(message.photo) && message.photo.length > 0) {
    const largest = message.photo.at(-1);
    return {
      fileId: largest.file_id,
      fileName: 'photo.jpg',
      fileSize: largest.file_size || 0,
    };
  }
  return null;
}

function commandName(text) {
  const match = text.trim().match(/^\/(start|help)(?:@[^\s]+)?(?:\s|$)/i);
  return match?.[1]?.toLowerCase() || '';
}

function extractLinks(text) {
  return [...new Set((text.match(URL_PATTERN) || []).map((item) => item.replace(/[.,;!?]+$/, '')))];
}

function isTelegramMessageLink(value) {
  try {
    const url = new URL(value);
    return ['t.me', 'telegram.me', 'www.t.me', 'www.telegram.me'].includes(url.hostname.toLowerCase());
  } catch {
    return false;
  }
}

function isGithubReleasePage(value) {
  try {
    const url = new URL(value);
    return url.hostname.toLowerCase() === 'github.com' && /\/releases(?:\/tag\/|\/latest)?/.test(url.pathname);
  } catch {
    return false;
  }
}

async function githubReleaseAssets(pageUrl) {
  try {
    const response = await fetch(pageUrl, {
      redirect: 'follow',
      headers: { 'user-agent': 'IceDragon-Telegram-Bot/1.0' },
    });
    if (!response.ok) return [];
    const html = await response.text();
    const found = new Set();
    const pattern = /(?:https:\/\/github\.com)?(\/[^\s"'<>]+\/releases\/download\/[^\s"'<>]+)/gi;
    for (const match of html.matchAll(pattern)) {
      const path = decodeHtml(match[1]).replace(/&amp;/g, '&');
      const absolute = new URL(path, 'https://github.com').toString();
      if (validatePublicUrl(absolute).ok) found.add(absolute);
      if (found.size >= MAX_GITHUB_ASSETS) break;
    }
    return [...found];
  } catch {
    return [];
  }
}

async function inspectRemoteUrl(url) {
  try {
    const response = await fetch(url, {
      method: 'HEAD',
      redirect: 'follow',
      headers: { 'user-agent': 'IceDragon-Telegram-Bot/1.0' },
    });
    if (!response.ok && response.status !== 405) {
      return { ok: false, reason: `HTTP ${response.status}` };
    }
    const bytes = Number(response.headers.get('content-length') || 0);
    const name = contentDispositionName(response.headers.get('content-disposition'));
    return { ok: true, bytes: Number.isFinite(bytes) ? bytes : 0, name };
  } catch (error) {
    return { ok: false, reason: safeError(error) };
  }
}

function validatePublicUrl(raw) {
  try {
    const url = new URL(raw);
    const hostname = url.hostname.toLowerCase();
    if (!['http:', 'https:'].includes(url.protocol)) return { ok: false, reason: 'فقط HTTP و HTTPS مجاز است.' };
    if (url.username || url.password) return { ok: false, reason: 'لینک‌های دارای نام کاربری یا رمز مجاز نیستند.' };
    if (isBlockedHostname(hostname)) return { ok: false, reason: 'میزبان خصوصی یا داخلی مجاز نیست.' };
    return { ok: true, url: url.toString() };
  } catch {
    return { ok: false, reason: 'نشانی معتبر نیست.' };
  }
}

function isBlockedHostname(hostname) {
  const normalized = hostname.replace(/^\[|\]$/g, '');
  if (
    normalized === 'localhost' ||
    normalized.endsWith('.localhost') ||
    normalized.endsWith('.local') ||
    normalized.endsWith('.internal') ||
    normalized.endsWith('.intranet') ||
    normalized.endsWith('.lan') ||
    normalized.endsWith('.home.arpa') ||
    normalized === 'metadata.google.internal'
  ) return true;
  if (normalized === '0.0.0.0' || normalized === '::1') return true;
  const parts = normalized.split('.').map((part) => Number(part));
  if (parts.length === 4 && parts.every((part) => Number.isInteger(part) && part >= 0 && part <= 255)) {
    const [a, b] = parts;
    if (a === 10 || a === 127 || a === 169 && b === 254 || a === 172 && b >= 16 && b <= 31 || a === 192 && b === 168) return true;
  }
  return false;
}

async function sendMessage(env, chatId, text) {
  return telegram(env, 'sendMessage', { chat_id: chatId, text, disable_web_page_preview: true });
}

async function telegram(env, method, payload) {
  const response = await fetch(`${TELEGRAM_API}/bot${env.TG_BOT_TOKEN}/${method}`, {
    method: 'POST',
    headers: { 'content-type': 'application/json' },
    body: JSON.stringify(payload),
  });
  const data = await response.json().catch(() => ({ ok: false, description: `HTTP ${response.status}` }));
  if (!data.ok) console.error(`Telegram ${method} failed`, data.description || `HTTP ${response.status}`);
  return data;
}

function helpText() {
  return [
    'سلام! لینک مستقیم فایل را برای من بفرستید تا آن را به‌صورت فایل برگردانم.',
    '',
    '• لینک‌های GitHub Release و فایل‌های مستقیم HTTP(S) پشتیبانی می‌شوند.',
    '• برای فایل تلگرام، خود پیام را برای من فوروارد کنید؛ لینک t.me به‌تنهایی فایل نیست.',
    '• اگر فایل بزرگ‌تر از سقف Bot API باشد، لینک مستقیم را برای دانلود در IceDragon برمی‌گردانم.',
  ].join('\n');
}

function fileNameFromUrl(value) {
  try {
    const name = decodeURIComponent(new URL(value).pathname.split('/').pop() || '');
    return name.length > 120 ? name.slice(-120) : name;
  } catch {
    return '';
  }
}

function contentDispositionName(value) {
  if (!value) return '';
  const utf = value.match(/filename\*=UTF-8''([^;]+)/i)?.[1];
  if (utf) return decodeURIComponent(utf.replace(/^"|"$/g, ''));
  return value.match(/filename="?([^";]+)"?/i)?.[1] || '';
}

function decodeHtml(value) {
  return value
    .replaceAll('&amp;', '&')
    .replaceAll('&#x2F;', '/')
    .replaceAll('&#47;', '/')
    .replaceAll('&quot;', '"');
}

function formatBytes(bytes) {
  if (!bytes) return 'نامشخص';
  const units = ['B', 'KB', 'MB', 'GB'];
  let value = bytes;
  let unit = 0;
  while (value >= 1024 && unit < units.length - 1) {
    value /= 1024;
    unit += 1;
  }
  return `${value.toFixed(value >= 100 ? 0 : 1)} ${units[unit]}`;
}

function safeError(error) {
  return error instanceof Error ? error.message.slice(0, 240) : 'خطای ناشناخته';
}

function json(value, status = 200) {
  return new Response(JSON.stringify(value), {
    status,
    headers: { 'content-type': 'application/json; charset=utf-8' },
  });
}
