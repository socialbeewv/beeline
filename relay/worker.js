// Beeline sign-in service (Cloudflare Worker)
// Lets each teammate sign in to QuickBooks Time with their own account.
// The QuickBooks client secret lives only here, as a Worker secret, never in the app or on GitHub.
//
// Settings (Worker > Settings > Variables and Secrets):
//   CLIENT_ID (or AuthClientID)          text    - from the QuickBooks Time API app named "Beeline"
//   CLIENT_SECRET (or AuthClientSecret)  secret  - from the same app
//   REDIRECT_URI   text    - https://<this worker's address>/callback (must also be the app's OAuth Redirect URI)
//   QboClientID    text    - from the Intuit Developer app "Beeline" (QuickBooks Online, admins only)
//   QboClientSecret secret - from the same Intuit app
// KV namespace binding: AUTH_KV (holds a finished sign-in for at most 5 minutes until Beeline collects it)

const QB = "https://rest.tsheets.com/api/v1";
// The phone app's files live in the Beeline GitHub repo (web/ folder) and are served from here at /app,
// so app updates only need a GitHub push.
const WEB = "https://raw.githubusercontent.com/socialbeewv/beeline/main/web/";
// QuickBooks Online (service items only). Admins connect this separately from QuickBooks Time.
const QBO_AUTH = "https://appcenter.intuit.com/connect/oauth2";
const QBO_TOKEN = "https://oauth.platform.intuit.com/oauth2/v1/tokens/bearer";
const QBO_API = "https://quickbooks.api.intuit.com";
const TYPES = { html: "text/html; charset=utf-8", js: "text/javascript; charset=utf-8", css: "text/css; charset=utf-8",
  json: "application/json", webmanifest: "application/manifest+json", png: "image/png", svg: "image/svg+xml" };

export default {
  async fetch(req, env) {
    const url = new URL(req.url);

    if (req.method === "GET" && url.pathname === "/start") {
      const state = url.searchParams.get("state");
      if (!isHex64(state)) return page("Something's off", "Open Preferences in Beeline and click Sign in again.", 400);
      const a = new URL(QB + "/authorize");
      a.searchParams.set("response_type", "code");
      a.searchParams.set("client_id", (env.CLIENT_ID || env.AuthClientID));
      a.searchParams.set("redirect_uri", env.REDIRECT_URI);
      a.searchParams.set("state", state);
      return Response.redirect(a.toString(), 302);
    }

    if (req.method === "GET" && url.pathname === "/callback") {
      const state = url.searchParams.get("state");
      const code = url.searchParams.get("code");
      if (!isHex64(state)) return page("Something's off", "Open Preferences in Beeline and click Sign in again.", 400);
      if (!code) {
        const reason = url.searchParams.get("error_description") || url.searchParams.get("error") || "Sign-in was cancelled.";
        await env.AUTH_KV.put(state, JSON.stringify({ error: reason }), { expirationTtl: 300 });
        return page("Not connected", reason, 400);
      }
      const r = await grant(env, { grant_type: "authorization_code", code, redirect_uri: env.REDIRECT_URI });
      const body = await r.json().catch(() => ({}));
      if (!r.ok || !body.access_token) {
        const reason = body.error_description || body.error || `QuickBooks Time answered ${r.status}`;
        await env.AUTH_KV.put(state, JSON.stringify({ error: reason }), { expirationTtl: 300 });
        return page("Not connected", reason, 400);
      }
      await env.AUTH_KV.put(state, JSON.stringify(pick(body)), { expirationTtl: 300 });
      return page("You're connected", "Go back to Beeline (on your Mac or phone). It finishes on its own, and you can close this tab.");
    }

    if (req.method === "POST" && url.pathname === "/claim") {
      const { verifier } = await req.json().catch(() => ({}));
      if (!isHex64(verifier)) return json({ error: "bad request" }, 400);
      const state = await sha256hex(verifier);
      const stored = await env.AUTH_KV.get(state);
      if (!stored) return json({ pending: true }, 404);
      await env.AUTH_KV.delete(state);
      return json(JSON.parse(stored));
    }

    if (req.method === "POST" && url.pathname === "/refresh") {
      const { refresh_token, access_token } = await req.json().catch(() => ({}));
      if (!refresh_token) return json({ error: "missing refresh_token" }, 400);
      const r = await grant(env, { grant_type: "refresh_token", refresh_token }, access_token);
      const body = await r.json().catch(() => ({}));
      if (!r.ok || !body.access_token) {
        return json({ error: body.error_description || body.error || `QuickBooks Time answered ${r.status}` }, 401);
      }
      return json(pick(body));
    }

    // ---- QuickBooks Online sign-in (admins managing service items) ----
    if (req.method === "GET" && url.pathname === "/qbo/start") {
      const state = url.searchParams.get("state");
      if (!isHex64(state)) return page("Something's off", "Go back to Beeline and click Connect QuickBooks Online again.", 400);
      if (!env.QboClientID) return page("Not set up yet", "QuickBooks Online keys haven't been added to the Beeline sign-in service.", 400);
      const a = new URL(QBO_AUTH);
      a.searchParams.set("client_id", env.QboClientID);
      a.searchParams.set("response_type", "code");
      a.searchParams.set("scope", "com.intuit.quickbooks.accounting");
      a.searchParams.set("redirect_uri", url.origin + "/qbo/callback");
      a.searchParams.set("state", state);
      return Response.redirect(a.toString(), 302);
    }

    if (req.method === "GET" && url.pathname === "/qbo/callback") {
      const state = url.searchParams.get("state");
      const code = url.searchParams.get("code");
      const realm = url.searchParams.get("realmId");
      if (!isHex64(state)) return page("Something's off", "Go back to Beeline and try again.", 400);
      if (!code || !realm) {
        const msg = url.searchParams.get("error_description") || url.searchParams.get("error") || "Connection was cancelled.";
        await env.AUTH_KV.put(state, JSON.stringify({ error: msg }), { expirationTtl: 300 });
        return page("Not connected", msg, 400);
      }
      const r = await qboToken(env, { grant_type: "authorization_code", code, redirect_uri: url.origin + "/qbo/callback" });
      const body = await r.json().catch(() => ({}));
      if (!r.ok || !body.access_token) {
        const msg = body.error_description || body.error || `QuickBooks Online answered ${r.status}`;
        await env.AUTH_KV.put(state, JSON.stringify({ error: msg }), { expirationTtl: 300 });
        return page("Not connected", msg, 400);
      }
      await env.AUTH_KV.put(state, JSON.stringify({ access_token: body.access_token, refresh_token: body.refresh_token,
        expires_in: body.expires_in, realm_id: realm }), { expirationTtl: 300 });
      return page("QuickBooks Online connected", "Go back to Beeline. It finishes on its own, and you can close this tab.");
    }

    if (req.method === "POST" && url.pathname === "/qbo/refresh") {
      const { refresh_token } = await req.json().catch(() => ({}));
      if (!refresh_token) return json({ error: "missing refresh_token" }, 400);
      const r = await qboToken(env, { grant_type: "refresh_token", refresh_token });
      const body = await r.json().catch(() => ({}));
      if (!r.ok || !body.access_token) return json({ error: body.error_description || body.error || `QuickBooks Online answered ${r.status}` }, 401);
      return json({ access_token: body.access_token, refresh_token: body.refresh_token, expires_in: body.expires_in });
    }

    // Only the two QuickBooks Online calls Beeline needs: look up items/accounts, and save an item.
    if (url.pathname.startsWith("/qbo/api/")) {
      const path = url.pathname.slice(9);
      const ok = (req.method === "GET" && /^v3\/company\/\d+\/query$/.test(path)) ||
                 (req.method === "POST" && /^v3\/company\/\d+\/item$/.test(path));
      if (!ok) return json({ error: "not allowed" }, 403);
      if (req.method === "GET" && !/^select /i.test(url.searchParams.get("query") || "")) return json({ error: "not allowed" }, 403);
      const auth = req.headers.get("authorization") || "";
      if (!auth.startsWith("Bearer ")) return json({ error: "connect QuickBooks Online first" }, 401);
      const init = { method: req.method, headers: { authorization: auth, accept: "application/json" } };
      if (req.method === "POST") { init.headers["content-type"] = "application/json"; init.body = await req.text(); }
      const r = await fetch(QBO_API + "/" + path + url.search, init);
      return new Response(r.body, { status: r.status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
    }

    // Phone app: https://<this worker>/app
    if (req.method === "GET" && (url.pathname === "/app" || url.pathname.startsWith("/app/"))) {
      if (url.pathname === "/app") return Response.redirect(url.origin + "/app/", 302);
      let file = url.pathname.slice(5) || "index.html";
      if (!/^[A-Za-z0-9._-]+$/.test(file)) return new Response("Not found", { status: 404 });
      const r = await fetch(WEB + file, { cf: { cacheTtl: 60, cacheEverything: true } });
      if (!r.ok) return new Response("Not found", { status: 404 });
      const ext = file.split(".").pop();
      return new Response(r.body, { headers: {
        "content-type": TYPES[ext] || "application/octet-stream",
        "cache-control": ext === "html" ? "no-cache" : "max-age=300",
        "x-content-type-options": "nosniff",
      } });
    }

    // Phone app's QuickBooks Time calls, passed through with the person's own sign-in.
    if (url.pathname.startsWith("/api/")) {
      const path = url.pathname.slice(5);
      if (!/^[a-z_]+$/.test(path) || path === "grant" || path === "authorize") return json({ error: "not allowed" }, 403);
      if (!["GET", "POST", "PUT", "DELETE"].includes(req.method)) return json({ error: "not allowed" }, 405);
      const auth = req.headers.get("authorization") || "";
      if (!auth.startsWith("Bearer ")) return json({ error: "sign in first" }, 401);
      const init = { method: req.method, headers: { authorization: auth } };
      if (req.method === "POST" || req.method === "PUT") {
        init.headers["content-type"] = "application/json";
        init.body = await req.text();
      }
      const r = await fetch(QB + "/" + path + url.search, init);
      return new Response(r.body, { status: r.status, headers: { "content-type": "application/json", "cache-control": "no-store" } });
    }

    if (req.method === "GET" && url.pathname === "/") return new Response("Beeline sign-in service is running.");
    return new Response("Not found", { status: 404 });
  },
};

function grant(env, params, accessToken) {
  const headers = { "content-type": "application/x-www-form-urlencoded" };
  if (accessToken) headers.authorization = "Bearer " + accessToken;
  return fetch(QB + "/grant", {
    method: "POST",
    headers,
    body: new URLSearchParams({ ...params, client_id: (env.CLIENT_ID || env.AuthClientID), client_secret: (env.CLIENT_SECRET || env.AuthClientSecret) }),
  });
}

function pick(b) {
  return { access_token: b.access_token, refresh_token: b.refresh_token, expires_in: b.expires_in, user_id: b.user_id };
}

function isHex64(s) {
  return typeof s === "string" && /^[0-9a-f]{64}$/.test(s);
}

async function sha256hex(text) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(text));
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, "0")).join("");
}

function qboToken(env, params) {
  return fetch(QBO_TOKEN, {
    method: "POST",
    headers: { authorization: "Basic " + btoa(env.QboClientID + ":" + env.QboClientSecret),
      "content-type": "application/x-www-form-urlencoded", accept: "application/json" },
    body: new URLSearchParams(params),
  });
}

function json(obj, status = 200) {
  return new Response(JSON.stringify(obj), {
    status,
    headers: { "content-type": "application/json", "cache-control": "no-store" },
  });
}

function esc(s) {
  return String(s).replace(/[&<>"']/g, (c) => ({ "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" })[c]);
}

function page(title, text, status = 200) {
  const html = `<!doctype html><html><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Beeline</title><style>
body{margin:0;min-height:100vh;display:grid;place-items:center;background:#16140f;color:#f4ecd8;font:16px -apple-system,BlinkMacSystemFont,"Segoe UI",sans-serif}
.card{max-width:420px;padding:36px 32px;border:1px solid #f2b92e66;border-radius:18px;background:#211e17;text-align:center}
h1{margin:0 0 10px;font-size:24px;color:#f2b92e}p{margin:0;line-height:1.5;color:#d9cfb6}
.mark{font-weight:800;font-size:28px;letter-spacing:.5px;color:#f2b92e;margin-bottom:18px}
</style></head><body><div class="card"><div class="mark">Beeline</div><h1>${esc(title)}</h1><p>${esc(text)}</p></div></body></html>`;
  return new Response(html, { status, headers: { "content-type": "text/html; charset=utf-8", "cache-control": "no-store" } });
}
