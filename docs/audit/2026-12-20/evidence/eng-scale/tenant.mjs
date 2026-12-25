import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const OUT="/home/user/dlang-club-os/docs/audit/2026-12-20/evidence/eng-scale";
const b=await chromium.launch();
for (const slug of ["riverside","fc-seeblick"]) { const BASE=`http://${slug}.localhost:3000`; const ctx=await b.newContext({viewport:{width:1280,height:800},deviceScaleFactor:1}); const p=await ctx.newPage();
  await p.goto(BASE+"/login"); await p.waitForLoadState("networkidle").catch(()=>{}); await p.getByRole("button",{name:/^(Necessary only|Nur notwendige|Nécessaires uniquement)/}).click({timeout:3000}).catch(()=>{}); await p.screenshot({path:`${OUT}/scale-login-${slug}.png`});
  console.log(slug, "login h1/text:", (await p.locator("body").innerText()).slice(0,160).replace(/\n/g," / "));
  await p.goto(BASE+"/register/camps"); await p.waitForLoadState("networkidle").catch(()=>{}); console.log(slug,"register/camps:", (await p.locator("body").innerText()).slice(0,200).replace(/\n/g," / "));
  // cross-tenant login: DLang admin on another club's host
  await p.goto(BASE+"/login"); await p.fill("#email","admin@dlang.test"); await p.fill("#password","password123"); await p.click('button[type="submit"]'); await p.waitForTimeout(4000); await p.waitForLoadState("networkidle").catch(()=>{});
  console.log(slug,"dlang admin login ->", new URL(p.url()).pathname, "|", (await p.locator("body").innerText()).slice(0,200).replace(/\n/g," / "));
  await p.goto(BASE+"/admin/athletes"); await p.waitForLoadState("networkidle").catch(()=>{}); const txt=await p.locator("body").innerText(); console.log(slug,"/admin/athletes ->", new URL(p.url()).pathname, "shows DLang athlete names:", /Müller|Testa/.test(txt));
  await p.screenshot({path:`${OUT}/scale-crosshost-${slug}.png`}); await ctx.close(); }
await b.close();
