# Phase 2 setup: turning on the real backend

This connects the app to real AI. Every step uses free tiers except the AI usage itself (pay-as-you-go,
capped below). Nothing here puts a secret in the app or the repository.

| # | Who | What | Cost |
|---|---|---|---|
| 1 | Owner | Create a **free** Supabase organization | $0 |
| 2 | Claude | Create the `hvacmind` project in it, apply migrations, read the public URL and publishable key | $0 |
| 3 | Owner | Turn on Sign in with Apple in Supabase (bundle id only, no key file) | $0 |
| 4 | Owner | Create an Anthropic API key with a monthly spend limit | Pay per use; limit you choose (suggest $20/month) |
| 5 | Owner | Deploy the Cloudflare Worker and add its two secrets | $0 (Workers free plan) |
| 6 | Claude | Fill in `ios/Config/Backend.xcconfig` (public values only) | $0 |
| 7 | Owner | Run the app on a device and sign in | Needs an Apple Developer Program membership for Sign in with Apple |

## 1. Free Supabase organization (owner)

Your existing Supabase organization is on the Pro plan, so a new project there would add compute cost.
Create a separate free organization instead:

1. Open https://supabase.com/dashboard/new and choose **New organization**.
2. Name: `Aurora Development Group` (any name works). Type: Company. Plan: **Free – $0/month**.
3. Create it. Skip creating a project; Claude does that in step 2.

## 2. Project and database (Claude)

Claude creates project `hvacmind` (region us-east-2) in the free organization, applies every migration in
`backend/supabase/migrations/` in order, runs the security advisors, and reads:

- Project URL: `https://<ref>.supabase.co` (public)
- Publishable key: `sb_publishable_…` (public; only works with row-level security)

The **secret key** (`sb_secret_…`) is never read by Claude and never pasted into chat. You copy it straight
into Cloudflare in step 5.

## 3. Sign in with Apple in Supabase (owner)

The app uses native Sign in with Apple (ID token flow), so no Apple key file or Services ID is needed.

1. Supabase dashboard → your `hvacmind` project → **Authentication → Sign In / Providers → Apple**.
2. Turn it on. In **Client IDs**, enter `com.auroradevelopmentgroup.hvacmind`.
3. Leave the secret key field empty (that is only for web sign-in). Save.

Apple side: Sign in with Apple requires a paid Apple Developer Program membership ($99/year) on the team
that signs the app. With automatic signing, Xcode adds the capability to the App ID the first time you run
on a device (the app already contains the entitlement).

## 4. Anthropic API key (owner)

1. Go to https://console.anthropic.com → **Settings → Workspaces** → create workspace `HVACMind`.
2. In that workspace, set a **monthly spend limit** (suggestion: $20 while testing).
3. **API keys → Create key** in the `HVACMind` workspace. Copy it once. Do not paste it into chat, email, the app or the repo.

Models used: Claude Haiku 5.5 ($0.10 in / $0.50 out per million tokens) for general questions and Claude
Sonnet 5.5 ($2 / $10) for diagnostics and research. With the default plan limits a free user costs at most
about $0.15/month in Haiku output, and the Worker also stops all AI calls for the day once
`GLOBAL_DAILY_SPEND_CAP_USD` (default $5) is reached.

## 5. Deploy the Worker (owner, about 5 minutes, on your Mac)

```bash
cd hvacmind-ai/backend
npm ci
npx wrangler login                      # opens Cloudflare in the browser
```

Edit `backend/wrangler.jsonc` → `vars` (Claude can do this for you once step 2 is done):

```jsonc
"SUPABASE_URL": "https://<ref>.supabase.co",
"SUPABASE_PUBLISHABLE_KEY": "sb_publishable_…",
"ENVIRONMENT": "production"
```

Add the two secrets (each command prompts you to paste the value; it is stored encrypted at Cloudflare):

```bash
npx wrangler secret put SUPABASE_SECRET_KEY   # Supabase → Project Settings → API Keys → Secret key
npx wrangler secret put ANTHROPIC_API_KEY     # from step 4
npm run deploy
```

Wrangler prints the Worker address, for example `https://hvacmind-api.<your-subdomain>.workers.dev`.
Check it: open `https://hvacmind-api.<your-subdomain>.workers.dev/v1/health` → `{"status":"ok",…}`.

Emergency stop at any time (no redeploy needed): Cloudflare dashboard → Workers → `hvacmind-api` →
Settings → Variables → set `AI_DISABLED` to `true`.

## 6. Point the app at the backend (Claude or owner)

`ios/Config/Backend.xcconfig` (public values only; no `https://`, because `//` starts a comment in xcconfig):

```
HVACMIND_API_HOST = hvacmind-api.<your-subdomain>.workers.dev
HVACMIND_SUPABASE_REF = <ref>
HVACMIND_SUPABASE_PUBLISHABLE_KEY = sb_publishable_…
```

Then `cd ios && xcodegen generate`, open the project, select your team under Signing, and run on a device.
If any value is empty the app runs as the offline prototype with the labelled mock.

## 7. First run (owner)

Settings → Account → **Sign in with Apple** → ask a question. The reply header no longer shows the
"Mock provider" badge. Usage appears in Supabase → Table Editor → `usage_events`.
