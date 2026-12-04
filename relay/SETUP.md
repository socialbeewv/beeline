# Beeline sign-in service: one-time setup (about 10 minutes)

This tiny Cloudflare Worker lets each teammate click **Sign in with QuickBooks Time** in Beeline
Preferences and connect their *own* QuickBooks Time account. The QuickBooks client secret is kept
here as an encrypted Worker secret. It is never in the app or on GitHub.

## 1. Create the Worker
1. Cloudflare dashboard > **Workers & Pages** > **Create** > **Create Worker**.
2. Name it `beeline-auth` and click **Deploy**.
3. Click **Edit code**, replace everything with the contents of `relay/worker.js`, click **Deploy**.
4. Note the address, e.g. `https://beeline-auth.orange-smoke-171c.workers.dev`.

## 2. Storage for finished sign-ins
1. **Storage & Databases** > **KV** > **Create** > name `beeline-auth`.
2. Back in the Worker > **Settings** > **Bindings** > **Add** > **KV namespace**:
   variable name `AUTH_KV`, namespace `beeline-auth`.

## 3. QuickBooks Time app
In QuickBooks Time > Feature Add-ons > API > the **Beeline** application:
- Set **OAuth Redirect URI** to `https://beeline-auth.orange-smoke-171c.workers.dev/callback`
- Copy the **Client ID** and **Client Secret**.

## 4. Worker settings
Worker > **Settings** > **Variables and Secrets** > **Add**:
| Name | Type | Value |
|---|---|---|
| `CLIENT_ID` | Text | Client ID from step 3 |
| `CLIENT_SECRET` | Secret | Client Secret from step 3 |
| `REDIRECT_URI` | Text | `https://beeline-auth.orange-smoke-171c.workers.dev/callback` |

Click **Deploy**. Opening the Worker address in a browser should say "Beeline sign-in service is running."

## 5. Switch it on in Beeline
Put the Worker address in `latest.json` as `"authRelay"`. Every Beeline picks it up on its next update check;
no reinstall needed.
