// Backlight's crash reports: one POST of the JSON the app shows before it sends it (Sources/Backlight/CrashReport.swift).
// Kept in KV for 180 days. Nothing about the sender is kept: no address, no headers, no log.
// Reading them back: GET /reports with the bearer token set as the READ_TOKEN secret.

const MAX = 64 * 1024;

export default {
  async fetch(request, env) {
    const url = new URL(request.url);
    if (request.method === "POST" && url.pathname === "/report") return take(request, env);
    if (request.method === "GET" && url.pathname === "/reports") return give(request, env);
    return new Response("Backlight crash reports", { status: 404 });
  },
};

async function take(request, env) {
  const text = await request.text();
  if (text.length > MAX) return new Response("too big", { status: 413 });
  let report;
  try { report = JSON.parse(text); } catch { return new Response("not json", { status: 400 }); }
  // Only what the app makes: versions, and steps of a crashing thread.
  if (report.v !== 1 || typeof report.app_version !== "string" || typeof report.id !== "string" || !report.crashed_thread) {
    return new Response("not a report", { status: 400 });
  }
  const top = (report.crashed_thread.frames || []).slice(0, 8).map((f) => `${f.image}:${f.offset}`).join(",");
  const signature = await sha1(`${report.app_version}|${report.build_version}|${top}`);
  const day = new Date().toISOString().slice(0, 10);
  // A few of the same crash a day are enough; the rest only count.
  const seenKey = `count:${day}:${signature}`;
  const seen = parseInt((await env.REPORTS.get(seenKey)) || "0", 10);
  await env.REPORTS.put(seenKey, String(seen + 1), { expirationTtl: 3 * 86400 });
  if (seen >= 5) return new Response("thanks", { status: 202 });
  await env.REPORTS.put(`report:${day}:${signature.slice(0, 10)}:${crypto.randomUUID().slice(0, 8)}`, text, { expirationTtl: 180 * 86400 });
  return new Response("thanks", { status: 201 });
}

async function give(request, env) {
  const auth = request.headers.get("Authorization") || "";
  if (!env.READ_TOKEN || auth !== `Bearer ${env.READ_TOKEN}`) return new Response("no", { status: 401 });
  const listed = await env.REPORTS.list({ prefix: "report:" });
  const reports = await Promise.all(listed.keys.map(async (k) => ({ key: k.name, report: JSON.parse(await env.REPORTS.get(k.name)) })));
  return new Response(JSON.stringify(reports, null, 1), { headers: { "Content-Type": "application/json" } });
}

async function sha1(text) {
  const bytes = new TextEncoder().encode(text);
  const digest = await crypto.subtle.digest("SHA-1", bytes);
  return [...new Uint8Array(digest)].map((b) => b.toString(16).padStart(2, "0")).join("");
}
