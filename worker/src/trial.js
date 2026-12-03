// Пробный период: первые TRIAL_LIMIT запросов новой установки идут к Claude через наш ключ.
// Приложение шлёт обычный запрос Messages API, только вместо ключа — случайный номер установки (заголовок
// x-harno-install). Посредник подставляет свой ключ и модель и передаёт поток ответа как есть.
// Хранится только число запросов на номер установки и общее число пробных запросов за сутки; тексты — нигде.

const TRIAL_LIMIT = 100;
// Текст стиля, база знаний и исходник вместе. База знаний побольше не влезет — для неё нужен свой ключ.
const MAX_CHARS = 60000;
const MAX_TOKENS = 4096;
// Потолок пробных запросов за сутки на всех: ограничивает расходы, если кто-то начнёт перебирать номера.
const DAILY_CAP = 3000;
const INSTALL = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;

// Ошибки — в формате Messages API: приложение уже умеет их показывать.
function error(status, type, message, extra = {}) {
  return Response.json({ type: "error", error: { type, message } }, { status, headers: extra });
}

async function used(env, install) {
  const row = await env.DB.prepare("SELECT used FROM trial WHERE install = ?1").bind(install).first();
  return row?.used ?? 0;
}

export async function trialStatus(request, env) {
  const install = request.headers.get("x-harno-install") ?? "";
  if (!INSTALL.test(install)) return error(400, "invalid_request_error", "Bad install id");
  const count = await used(env, install);
  return Response.json({ limit: TRIAL_LIMIT, used: count, remaining: Math.max(TRIAL_LIMIT - count, 0) });
}

export async function trialMessages(request, env, ctx, today) {
  if (request.method !== "POST") return error(405, "invalid_request_error", "POST only");
  const install = request.headers.get("x-harno-install") ?? "";
  if (!INSTALL.test(install)) return error(400, "invalid_request_error", "Bad install id");

  // Частота — по установке и по адресу: лимитер Cloudflare ничего не сохраняет у нас.
  const ip = request.headers.get("CF-Connecting-IP") ?? "";
  if (!(await env.TRIAL_LIMITER.limit({ key: install })).success || !(await env.IP_LIMITER.limit({ key: ip })).success) {
    return error(429, "rate_limit_error", "Too many requests, try again in a minute");
  }

  const count = await used(env, install);
  if (count >= TRIAL_LIMIT) return error(402, "trial_exhausted", "The free requests are used up", { "x-harno-remaining": "0" });
  const day = today();
  const daily = await env.DB.prepare("SELECT requests FROM trial_daily WHERE day = ?1").bind(day).first();
  if ((daily?.requests ?? 0) >= DAILY_CAP) return error(503, "trial_busy", "The free trial is busy today, try again tomorrow");

  let body;
  try { body = await request.json(); } catch { return error(400, "invalid_request_error", "Bad JSON"); }
  const system = typeof body.system === "string" ? body.system
    : Array.isArray(body.system) ? body.system.map(block => block?.text ?? "").join("") : "";
  const messages = Array.isArray(body.messages) ? body.messages : [];
  const text = messages.length === 1 && messages[0]?.role === "user" && typeof messages[0].content === "string"
    ? messages[0].content : null;
  if (text === null) return error(400, "invalid_request_error", "One user message with text is expected");
  if (system.length + text.length > MAX_CHARS) return error(413, "trial_too_large", "The text is too long for the free trial");

  // Только поля, нужные Harno: модель и потолок ответа — наши, никаких инструментов и прочего.
  // Творческий стиль («Колорит», заголовок x-harno-creative) — моделью посильнее, остальное — дешёвой.
  const creative = request.headers.get("x-harno-creative") === "1";
  const upstreamBody = {
    model: creative ? env.TRIAL_MODEL_CREATIVE : env.TRIAL_MODEL,
    max_tokens: Math.min(Number(body.max_tokens) || MAX_TOKENS, MAX_TOKENS),
    stream: body.stream === true,
    system: body.system ?? "",
    messages: [{ role: "user", content: text }],
  };
  if (body.output_config?.effort) upstreamBody.output_config = { effort: String(body.output_config.effort) };

  const upstream = await fetch(env.UPSTREAM_URL, {
    method: "POST",
    headers: { "content-type": "application/json", "x-api-key": env.UPSTREAM_KEY ?? "", "anthropic-version": env.ANTHROPIC_VERSION },
    body: JSON.stringify(upstreamBody),
  });
  if (!upstream.ok) {
    // Сбой на нашей стороне (ключ, лимит провайдера) запрос не съедает.
    return error(502, "trial_upstream", `The free trial model answered ${upstream.status}`);
  }
  ctx.waitUntil(env.DB.batch([
    env.DB.prepare("INSERT INTO trial (install, used) VALUES (?1, 1) ON CONFLICT (install) DO UPDATE SET used = used + 1").bind(install),
    env.DB.prepare("INSERT INTO trial_daily (day, requests) VALUES (?1, 1) ON CONFLICT (day) DO UPDATE SET requests = requests + 1").bind(day),
  ]));
  return new Response(upstream.body, {
    headers: {
      "content-type": upstream.headers.get("content-type") ?? "text/event-stream",
      "x-harno-remaining": String(Math.max(TRIAL_LIMIT - count - 1, 0)),
    },
  });
}
