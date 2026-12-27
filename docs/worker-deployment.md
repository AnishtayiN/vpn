# License / bot Worker deployment

The production Worker is `cloudflare/license-worker.js` (Telegram bot +
license API on Cloudflare KV). The VLESS relay in `worker/worker.js` is
deployed per-user from the in-app wizard and is not deployed from here.

## First deploy

```bash
cp cloudflare/wrangler.toml.example cloudflare/wrangler.toml  # git-ignored
# Edit wrangler.toml: set the KV namespace id of the EXISTING production
# LICENSES namespace. Never create a fresh namespace for production —
# existing licences live in the old one.
cd cloudflare
wrangler secret put BOT_TOKEN        # from @BotFather
wrangler secret put ADMIN_ID         # numeric Telegram id of the admin
wrangler secret put BOT_USERNAME     # without @
wrangler secret put WEBHOOK_SECRET   # random 64-hex: openssl rand -hex 32
wrangler deploy
```

`cloudflare/wrangler.toml` is git-ignored on purpose: it contains the real
KV namespace id. Only `wrangler.toml.example` (placeholders) is committed.

## Webhook

After deploy, register the webhook **with the secret** (the Worker fails
closed: no `WEBHOOK_SECRET`, no updates processed). Use the bot's admin
`/setup` flow or Telegram `setWebhook` with `secret_token` set to the same
value. Verify: `getWebhookInfo` shows the Worker URL and no pending errors;
a forged POST without the secret header returns 403; `/api/health` is OK.

## Durable Objects

No Durable Objects are bound today; KV is the store and money/entitlement
mutations use claim-verify guards. If/when DOs land, add the migration in
`wrangler.toml` (`[[migrations]]` with `new_sqlite_classes`) and migrate KV
state lazily and non-destructively on first access — never wipe KV.

## Secret rotation

Rotate `BOT_TOKEN` (BotFather `/revoke`), `WEBHOOK_SECRET` (re-register the
webhook after changing it) and any Cloudflare API token after exposure or
when a maintainer leaves. Secrets are set with `wrangler secret put` only —
never commit them, never paste them into chat or issues.
