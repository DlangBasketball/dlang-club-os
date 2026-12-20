import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium, devices } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE="http://localhost:3000", OUT="/home/user/dlang-club-os/docs/audit/2026-12-20/evidence/eng-scale";
const b=await chromium.launch();
async function as(email){ const ctx=await b.newContext({viewport:{width:1366,height:900}, locale:"en-GB"}); await ctx.addCookies([{name:"locale",value:"en",url:BASE}]);
 const p=await ctx.newPage(); await p.goto(BASE+"/login"); await p.fill("#email",email); await p.fill("#password","password123"); await p.click('button[type="submit"]'); await p.waitForURL(u=>!u.pathname.startsWith("/login"));
 await p.getByRole("button",{name:/^Necessary only$/}).click({timeout:3000}).catch(()=>{}); return {ctx,p};}
const cases={ "admin@dlang.test":["Mü","Leo","Noah","inv","camp","Riverside"], "parent1@dlang.test":["Mü","Leo","Noah","Testb","inv","camp"], "coach2@dlang.test":["Mü","Leo","inv"], "finance@dlang.test":["Leo","inv"] };
for (const [email,qs] of Object.entries(cases)){
 const {ctx,p}=await as(email); await p.waitForLoadState("networkidle").catch(()=>{});
 console.log("## "+email+" landed "+new URL(p.url()).pathname);
 for (const q of qs){
  await p.getByRole("button",{name:/Search \(Ctrl/}).first().click({timeout:5000}).catch(e=>console.log("  clickerr",e.message.slice(0,200))); const input=p.locator("[role=dialog] input[role=combobox]"); await input.waitFor({timeout:5000}).catch(()=>{});
  if(!(await input.isVisible().catch(()=>false))){ console.log("  palette not opened"); break;}
  await input.fill(q); await p.waitForTimeout(1500);
  const opts=await p.locator('[role="option"]').allInnerTexts();
  console.log(`  q=${q} -> ${opts.length} hits: ${opts.map(o=>o.replace(/\n/g," / ")).slice(0,8).join(" | ").slice(0,400)}`);
  if (q==="Mü"||q==="Leo") await p.screenshot({path:`${OUT}/search-${email.split("@")[0]}-${q==="Mü"?"mu":"leo"}.png`});
  await p.keyboard.press("Escape"); await p.waitForTimeout(300);
 }
 await ctx.close();
}
await b.close();
