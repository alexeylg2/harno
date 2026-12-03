// Посредник проверки обновлений Harno: отдаёт последний релиз с GitHub и считает запросы по дням.
// Приложение проверяет обновления раз в сутки, поэтому число запросов за день ≈ число Mac, где Harno работал.
// Сохраняется только это число: ни IP-адресов, ни заголовков, ни версий.
// Он же ведёт пробный период — первые запросы новой установки к Claude через наш ключ (trial.js).

import { trialMessages, trialStatus } from "./trial.js";

const FEED = "https://api.github.com/repos/alexeylg2/text-enhancer-releases/releases/latest";
// Релиз берётся с GitHub не чаще раза в 10 минут: без токена у API GitHub лимит 60 запросов в час.
const FRESH_MS = 10 * 60 * 1000;
const STALE_MS = 60 * 60 * 1000;

export default {
  async fetch(request, env, ctx) {
    const url = new URL(request.url);
    if (url.pathname === "/stats") return stats(request, env, url);
    if (url.pathname === "/trial/v1/messages") return trialMessages(request, env, ctx, today);
    if (url.pathname === "/trial/status") return trialStatus(request, env);
    if (url.pathname !== "/latest") return new Response("Not found", { status: 404 });
    ctx.waitUntil(count(env));
    const body = await latestRelease(env);
    if (!body) return new Response("GitHub is unavailable", { status: 502 });
    return new Response(body, { headers: { "Content-Type": "application/json; charset=utf-8" } });
  },
};

// Числа по дням для scripts/stats.sh — только с ключом из секрета STATS_KEY (он же в Связке ключей владельца).
// Без верного ключа ответ такой же, как у несуществующего адреса.
async function stats(request, env, url) {
  const given = new TextEncoder().encode(request.headers.get("Authorization") ?? "");
  const expected = new TextEncoder().encode(`Bearer ${env.STATS_KEY ?? ""}`);
  if (!env.STATS_KEY || given.byteLength !== expected.byteLength || !crypto.subtle.timingSafeEqual(given, expected)) {
    return new Response("Not found", { status: 404 });
  }
  const days = Math.min(Math.max(parseInt(url.searchParams.get("days") ?? "30", 10) || 30, 1), 3650);
  // Проверки обновлений и пробные запросы — по дням; в днях без пробных запросов trial = 0.
  const { results } = await env.DB.prepare(
    `SELECT d.day, COALESCE(c.checks, 0) AS checks, COALESCE(t.requests, 0) AS trial
     FROM (SELECT day FROM daily UNION SELECT day FROM trial_daily) d
     LEFT JOIN daily c ON c.day = d.day LEFT JOIN trial_daily t ON t.day = d.day
     ORDER BY d.day DESC LIMIT ?1`).bind(days).all();
  return Response.json(results);
}

// Сутки — по киевскому времени: так их считает большинство пользователей.
function today() {
  return new Intl.DateTimeFormat("en-CA", { timeZone: "Europe/Kyiv" }).format(new Date());
}

async function count(env) {
  await env.DB.prepare("INSERT INTO daily (day, checks) VALUES (?1, 1) ON CONFLICT (day) DO UPDATE SET checks = checks + 1")
    .bind(today()).run();
}

// Ответ GitHub хранится в базе: Cache API на адресах workers.dev не работает.
// Если GitHub недоступен (у общих IP Cloudflare он бывает исчерпан), отдаём сохранённый ответ не старше часа,
// а дальше — ошибку: приложение тогда спросит GitHub напрямую и не пропустит новый релиз.
async function latestRelease(env) {
  const saved = await env.DB.prepare("SELECT body, fetched_at FROM feed WHERE id = 1").first();
  if (saved && Date.now() - saved.fetched_at < FRESH_MS) return saved.body;
  const fallback = saved && Date.now() - saved.fetched_at < STALE_MS ? saved.body : null;
  try {
    const response = await fetch(FEED, { headers: { Accept: "application/vnd.github+json", "User-Agent": "harno-updates" } });
    if (!response.ok) return fallback;
    const body = await response.text();
    await env.DB.prepare("INSERT INTO feed (id, body, fetched_at) VALUES (1, ?1, ?2) ON CONFLICT (id) DO UPDATE SET body = ?1, fetched_at = ?2")
      .bind(body, Date.now()).run();
    return body;
  } catch {
    return fallback;
  }
}
