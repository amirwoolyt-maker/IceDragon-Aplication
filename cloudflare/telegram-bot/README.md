# IceDragon Telegram Bot (Cloudflare Worker)

This Worker keeps the Telegram bot online without a server. It accepts direct
`http://` and `https://` file URLs, GitHub release pages/assets, and media that
the user forwards to the bot. The Worker never contains a bot token in source
control; `TG_BOT_TOKEN` and `WEBHOOK_SECRET` are Cloudflare secrets.

## What the bot can and cannot do

- A direct URL is validated, checked with a `HEAD` request, and sent to the
  Telegram Bot API as a document URL. Telegram fetches the file from the URL.
- GitHub `blob` file links are automatically converted to the raw file URL,
  so sending a repository file link downloads the file rather than its HTML page.
- A GitHub release page is scanned for up to eight release assets and each asset
  is sent separately. A GitHub asset URL is handled directly, including the
  normal redirect to GitHub's object storage.
- If a user forwards a document, photo, video, audio, or animation to the bot,
  the bot sends the Telegram media back using its `file_id`; no account login is
  required.
- A `t.me` post link alone is not the media. The user must forward that post to
  this bot, and protected content cannot be accessed by the bot.
- Telegram's Bot API file-size limits still apply. For a larger file or a source
  that blocks Telegram, the bot returns the verified direct link for IceDragon.

## Deploy and connect it to Telegram

Run these commands inside this directory:

```bash
npm install
npx wrangler login
npx wrangler secret put TG_BOT_TOKEN
npx wrangler secret put WEBHOOK_SECRET
npm run deploy
```

`TG_BOT_TOKEN` is the token from BotFather. If it has ever been posted in a
chat, rotate it in BotFather first and store only the replacement as the secret.
For `WEBHOOK_SECRET`, generate a long random value; it is sent by Telegram in
the `X-Telegram-Bot-Api-Secret-Token` header.

After deploy, copy the Worker URL and register the webhook (replace placeholders
locally; do not put the token in a committed file):

```bash
curl -X POST "https://api.telegram.org/bot${TG_BOT_TOKEN}/setWebhook" \
  --data-urlencode "url=https://YOUR_WORKER.workers.dev/telegram/webhook" \
  --data-urlencode "secret_token=${WEBHOOK_SECRET}" \
  --data-urlencode "drop_pending_updates=true"
```

Check the Worker without exposing secrets:

```bash
curl https://YOUR_WORKER.workers.dev/health
```

Then open the bot in Telegram, send `/start`, send a direct GitHub asset URL,
and forward a Telegram message containing a document. A GitHub release page URL
is also accepted; the bot will send the assets it can discover.

## Local checks

```bash
npm run check
npx wrangler dev
```

Do not add `.dev.vars` or any file containing `TG_BOT_TOKEN` to Git.
