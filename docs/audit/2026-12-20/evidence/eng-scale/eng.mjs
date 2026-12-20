import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE="http://localhost:3000", OUT="/home/user/dlang-club-os/docs/audit/2026-12-20/evidence/eng-scale";
const b=await chromium.launch(); const log=(...a)=>console.log(...a);
async function as(email, phone=true){ const ctx=await b.newContext({...(phone?devices["iPhone 13"]:{viewport:{width:1366,height:900}}), deviceScaleFactor:1, locale:"en-GB"}); await ctx.addCookies([{name:"locale",value:"en",url:BASE}]);
 const p=await ctx.newPage(); const errs=[]; p.on("pageerror",e=>errs.push(e.message)); await p.goto(BASE+"/login"); await p.fill("#email",email); await p.fill("#password","password123"); await p.click('button[type="submit"]'); await p.waitForURL(u=>!u.pathname.startsWith("/login"));
 await p.getByRole("button",{name:/^Necessary only$/}).click({timeout:3000}).catch(()=>{}); return {ctx,p,errs};}
const go=async(p,path)=>{ const r=await p.goto(BASE+path); await p.waitForLoadState("networkidle").catch(()=>{}); return r?.status(); };
// 1 preferences
{ const {ctx,p,errs}=await as("parent1@dlang.test");
  log("prefs status", await go(p,"/parent/messages/preferences"));
  await p.screenshot({path:`${OUT}/eng-prefs-parent.png`});
  const cb=p.getByLabel(/announcements — Email/i); const before=await cb.isChecked(); log("announcements email before", before);
  log("push column checkboxes", await p.getByLabel(/— Push/).count(), "push opt-in card text present", /notification|push/i.test(await p.locator("main").innerText()) );
  await cb.setChecked(!before); await p.getByRole("button",{name:/^Save$/}).first().click(); await p.waitForTimeout(1500);
  await go(p,"/parent/messages/preferences"); const after=await p.getByLabel(/announcements — Email/i).isChecked(); log("after reload", after, after!==before?"PERSISTED":"NOT PERSISTED");
  await p.getByLabel(/announcements — Email/i).setChecked(before); await p.getByRole("button",{name:/^Save$/}).first().click(); await p.waitForTimeout(1500); log("restored");
  // 3 messaging
  log("new msg status", await go(p,"/parent/messages/new"));
  const opts=await p.locator("#nt-to option").allInnerTexts(); log("recipients", opts.length, opts.map(o=>o.replace(/·.*/,"").trim()).join(" | "));
  const vals=await p.locator("#nt-to option").evaluateAll(os=>os.map(o=>({v:o.value,g:o.parentElement.tagName==="OPTGROUP"?o.parentElement.label:""})));
  const coachOpt=vals.find(v=>/Coach/i.test(v.g)) ?? vals.find(v=>v.v && v.v!=="");
  log("chosen group", coachOpt?.g);
  if (coachOpt){ await p.selectOption("#nt-to", coachOpt.v); await p.fill("#nt-subject","AUDIT test message"); await p.fill("#nt-body","Synthetic audit message, please ignore."); await p.getByRole("button",{name:/Send/}).click(); await p.waitForURL(u=>/messages\/[0-9a-f-]{36}/.test(u.pathname),{timeout:10000}).catch(()=>{}); log("after send url", new URL(p.url()).pathname); await p.screenshot({path:`${OUT}/eng-msg-parent-thread.png`}); }
  // 4 calendar
  log("calendar status", await go(p,"/parent/calendar"));
  const createBtn=p.getByRole("button",{name:/Create link|Create a new link/}); 
  if (await createBtn.count()){ await createBtn.first().click(); await p.waitForTimeout(2000); const url=await p.locator('input[readonly]').first().inputValue().catch(()=>null); log("feed url", url? url.replace(/feed\/.*/,"feed/<token>"):null); if(url){ const fs=await import("fs"); fs.writeFileSync("/tmp/claude-0/s/967011967647/scratchpad/audit/eng/feedurl.txt", url);} }
  else log("no create link button");
  await p.screenshot({path:`${OUT}/eng-calendar-parent.png`});
  // 5 support
  log("support status", await go(p,"/parent/support")); await p.screenshot({path:`${OUT}/eng-support-parent.png`});
  log("support linked from nav/home?", await (async()=>{ await go(p,"/parent/home"); return await p.locator('a[href="/parent/support"]').count(); })());
  log("assistant parent", await go(p,"/parent/assistant"), (await p.locator("main").innerText()).slice(0,200).replace(/\n/g," / "));
  log("parent errors", errs.length, errs.slice(0,3).join(" | ").slice(0,300)); await ctx.close(); }
// coach sees message
{ const {ctx,p,errs}=await as("derrick@dlang.test");
  for (const path of ["/coach/messages","/admin/messages"]) { const s=await go(p,path); const txt=await p.locator("main").innerText().catch(()=>""); log(path, s, "has AUDIT msg:", txt.includes("AUDIT test message")); }
  await ctx.close(); }
{ const {ctx,p}=await as("coach2@dlang.test"); const s=await go(p,"/coach/messages"); log("coach2 /coach/messages", s, "has AUDIT msg:", (await p.locator("main").innerText()).includes("AUDIT test message")); await ctx.close(); }
{ const {ctx,p}=await as("admin@dlang.test", false);
  log("admin assistant", await go(p,"/admin/assistant"), (await p.locator("main").innerText()).slice(0,300).replace(/\n/g," / ")); await p.screenshot({path:`${OUT}/eng-assistant-admin.png`});
  log("admin memberships", await go(p,"/admin/memberships"), (await p.locator("main").innerText()).slice(0,300).replace(/\n/g," / "));
  await ctx.close(); }
{ const {ctx,p}=await as("player1@dlang.test");
  log("player notifications", await go(p,"/player/notifications")); log("player prefs link", await p.locator('a[href*="preferences"]').count()); await ctx.close(); }
await b.close();
