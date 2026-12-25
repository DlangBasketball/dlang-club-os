// UX audit crawler: every reachable route per role, mobile (FR) + desktop (EN).
import { createRequire } from "module"; import fs from "fs";
const require = createRequire(import.meta.url);
const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE0 = "http://localhost:3000";
const OUT = "/tmp/claude-0/s/967011967647/scratchpad/audit/ux";
const routes = fs.readFileSync("/tmp/claude-0/s/967011967647/scratchpad/routes.txt", "utf8").trim().split("\n")
  .map((r) => "/" + r.replace(/^\([^)]+\)\/?/, "").replace(/^page\.tsx$/, "")).map((r) => r === "/" ? "/" : r.replace(/\/$/, ""));
const ROLES = (process.env.ROLES || "admin,coach,parent,player,public").split(",");
const CFG = {
  admin: ["admin@dlang.test", "/admin"], coach: ["coach2@dlang.test", "/coach"], parent: ["parent1@dlang.test", "/parent"],
  player: ["player1@dlang.test", "/player"], public: [null, null],
};
const PUBLIC_SEEDS = ["/", "/login", "/signup", "/join", "/register/camps", "/register/camps/basket", "/club", "/club/schedule", "/shop", "/book", "/book/dlang", "/legal", "/legal/dlang", "/legal/dlang/privacy", "/onboarding", "/waitlist/x", "/offline", "/board"];
const MODES = (process.env.MODES || "mobile,desktop").split(",");
const pattern = (p) => p.split("/").map((s) => /^[0-9a-f]{8}-[0-9a-f-]{27,}$/i.test(s) || /^\d+$/.test(s) ? "[id]" : s).join("/");
const EN_RE = /\b(the|and|Upcoming|Nothing|Save|Cancel|Delete|Add|Edit|View|Search|Loading|Submit|Back|Settings|Players|Week|Today|Tomorrow|Invoice|Payment|Due|Paid|Status|Name|Email|Phone|Select|Create|Update|No [a-z]+ yet|Total|Amount|Open|Close)\b/;
const KEY_RE = /\b[a-z][a-zA-Z]+(\.[a-z][a-zA-Z0-9_]+){2,}\b/;
const b = await chromium.launch();
const results = []; const links = new Map();
for (const role of ROLES) for (const mode of MODES) {
  const [email, prefix] = CFG[role]; const BASE = prefix ? BASE0 : "http://dlang.localhost:3000"; const loc = mode === "mobile" ? "fr" : "en";
  const ctx = await b.newContext({ ...(mode === "mobile" ? devices["iPhone 13"] : { viewport: { width: 1440, height: 900 } }), deviceScaleFactor: 1, locale: loc === "fr" ? "fr-CH" : "en-GB" });
  await ctx.addCookies([{ name: "locale", value: loc, url: BASE }]);
  const page = await ctx.newPage(); let errs = [];
  page.on("pageerror", (e) => errs.push("pageerror: " + e.message.slice(0, 160)));
  page.on("console", (m) => { if (m.type() === "error") errs.push("console: " + m.text().slice(0, 160)); });
  if (email) {
    await page.goto(BASE + "/login"); await page.fill("#email", email); await page.fill("#password", process.env.TEST_PASSWORD); await page.click('button[type="submit"]');
    await page.waitForURL((u) => !u.pathname.startsWith("/login"), { timeout: 30000 });
  }
  await page.goto(BASE + (prefix || "/")); await page.getByRole("button", { name: /^(Necessary only|Nécessaires uniquement)$/ }).click({ timeout: 3000 }).catch(() => {});
  const seeds = prefix ? routes.filter((r) => r === prefix || r.startsWith(prefix + "/")).filter((r) => !r.includes("[")) : PUBLIC_SEEDS;
  const queue = [...seeds]; const seen = new Set(); const seenPat = new Set();
  while (queue.length) {
    const path = queue.shift(); const pat = pattern(path);
    if (seen.has(path) || (pat !== path && seenPat.has(pat))) continue; seen.add(path); seenPat.add(pat); errs = [];
    let status = 0; const t0 = Date.now();
    try { const r = await page.goto(BASE + path, { waitUntil: "load", timeout: 45000 }); status = r?.status() ?? 0; await page.waitForLoadState("networkidle", { timeout: 8000 }).catch(() => {}); }
    catch (e) { results.push({ role, mode, path, status: -1, problems: ["nav: " + String(e).slice(0, 100)] }); continue; }
    const ms = Date.now() - t0;
    const finalPath = new URL(page.url()).pathname;
    const info = await page.evaluate(({ mobile }) => {
      const vis = (el) => { const r = el.getBoundingClientRect(); const cs = getComputedStyle(el); return r.width > 0 && r.height > 0 && cs.visibility !== "hidden" && cs.display !== "none"; };
      const W = window.innerWidth; const over = document.documentElement.scrollWidth > W + 1;
      let culprit = "";
      if (over) { for (const el of document.querySelectorAll("body *")) { const r = el.getBoundingClientRect(); if (r.right > W + 2 && vis(el)) { culprit = el.tagName.toLowerCase() + "." + (el.className?.toString?.() || "").slice(0, 60); break; } } }
      const hashLinks = [...document.querySelectorAll('a[href="#"], a:not([href])')].filter(vis).map((a) => (a.innerText || a.getAttribute("aria-label") || "").trim().slice(0, 40));
      const disabled = [...document.querySelectorAll("button[disabled]")].filter(vis).map((x) => (x.innerText || x.getAttribute("aria-label") || "").trim().slice(0, 40));
      let small = 0; const smallEx = [];
      if (mobile) for (const el of document.querySelectorAll('a[href], button, input:not([type=hidden]), select, [role=button], [role=tab]')) {
        if (!vis(el)) continue; const r = el.getBoundingClientRect();
        if (el.tagName === "A" && el.closest("p")) continue; // inline text links exempt
        if (r.height < 44 || r.width < 44) { small++; if (smallEx.length < 4) smallEx.push(`${el.tagName.toLowerCase()}:${Math.round(r.width)}x${Math.round(r.height)}:${(el.innerText || el.getAttribute("aria-label") || "").trim().slice(0, 20)}`); }
      }
      const imgs = [...document.querySelectorAll("img")].filter(vis).map((i) => ({ src: i.currentSrc || i.src, alt: i.getAttribute("alt"), nextImg: i.hasAttribute("data-nimg"), nat: i.naturalWidth, disp: Math.round(i.getBoundingClientRect().width) }));
      const bgImgs = [...document.querySelectorAll("body *")].map((e) => getComputedStyle(e).backgroundImage).filter((s) => s && s.startsWith("url(")).slice(0, 5);
      const unlabeled = [...document.querySelectorAll("input:not([type=hidden]):not([type=submit]):not([type=button]), select, textarea")].filter(vis).filter((i) => !(i.labels?.length) && !i.getAttribute("aria-label") && !i.getAttribute("aria-labelledby") && !i.closest("label")).map((i) => i.name || i.id || i.type);
      const main = document.querySelector("main");
      return { over, culprit, hashLinks, disabled, small, smallEx, imgs, bgImgs, unlabeled, h1: document.querySelectorAll("h1").length, mainLen: (main?.innerText || "").trim().length, title: document.title,
        hrefs: [...document.querySelectorAll("a[href^='/']")].map((a) => a.getAttribute("href")) };
    }, { mobile: mode === "mobile" });
    const body = await page.locator("body").innerText().catch(() => "");
    const problems = [];
    if (status >= 400) problems.push("HTTP " + status);
    const em = body.match(/(Something went wrong|Application error|Unhandled Runtime Error|could not be found|Page not found|Une erreur est survenue|introuvable|This page could not be found)[^\n]*/i);
    if (em) problems.push("error screen: " + em[0].slice(0, 90));
    if (prefix && (finalPath.startsWith("/login") || finalPath === "/join")) problems.push("bounced to " + finalPath);
    if (errs.length) problems.push(...[...new Set(errs)].slice(0, 3));
    if (info.over) problems.push("h-overflow: " + info.culprit);
    if (info.hashLinks.length) problems.push("dead links(#/no href): " + info.hashLinks.slice(0, 3).join(","));
    if (info.unlabeled.length) problems.push("unlabeled inputs: " + info.unlabeled.slice(0, 4).join(","));
    if (info.h1 !== 1) problems.push("h1 count " + info.h1);
    const keys = body.split("\n").filter((l) => KEY_RE.test(l) && !/@|https?:|\.ch|\.com|\.test/.test(l)).slice(0, 3);
    if (keys.length) problems.push("raw keys?: " + keys.join(" / ").slice(0, 120));
    let en = [];
    if (loc === "fr") { en = [...new Set(body.split("\n").filter((l) => EN_RE.test(l) && l.length < 120))].slice(0, 6); if (en.length) problems.push("EN in FR: " + en.join(" / ").slice(0, 200)); }
    results.push({ role, mode, path, finalPath, status, ms, problems, small: info.small, smallEx: info.smallEx, imgs: info.imgs, bgImgs: info.bgImgs, disabled: info.disabled, h1: info.h1 });
    for (const h of info.hrefs) { const p = h.split("#")[0].split("?")[0]; if (!p) continue; if (!links.has(p)) links.set(p, `${role}:${path}`);
      if (prefix && p.startsWith(prefix) && !seen.has(p) && !/logout|sign-?out|export|\.pdf|\/download|\.csv/.test(p)) queue.push(p);
      if (!prefix && !/^\/(admin|coach|parent|player|platform|api)/.test(p) && !seen.has(p) && seen.size < 60 && !/\.pdf|\/download/.test(p)) queue.push(p); }
  }
  console.log(`${role}/${mode}: ${seen.size} pages`);
  await ctx.close();
}
await b.close();
fs.writeFileSync(`${OUT}/crawl-${process.env.TAG || "all"}.json`, JSON.stringify({ results, links: [...links] }, null, 1));
