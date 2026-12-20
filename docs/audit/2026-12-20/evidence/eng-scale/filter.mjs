import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE="http://localhost:3000"; const b=await chromium.launch(); const ctx=await b.newContext({viewport:{width:1366,height:900}}); await ctx.addCookies([{name:"locale",value:"en",url:BASE}]);
const p=await ctx.newPage(); await p.goto(BASE+"/login"); await p.fill("#email","admin@dlang.test"); await p.fill("#password","password123"); await p.click('button[type="submit"]'); await p.waitForURL(u=>!u.pathname.startsWith("/login"));
await p.getByRole("button",{name:/^Necessary only$/}).click({timeout:3000}).catch(()=>{});
await p.goto(BASE+"/admin/athletes"); await p.waitForLoadState("networkidle"); const all=await p.locator("tbody tr").count();
await p.getByPlaceholder(/Name or licence/).fill("Testa"); await p.getByRole("button",{name:/^Search$/}).last().click(); await p.waitForLoadState("networkidle"); await p.waitForTimeout(1000);
const rows=await p.locator("tbody tr").allInnerTexts(); console.log("athletes all rows", all, "| q=Testa ->", rows.length, "rows, all match:", rows.every(r=>/Testa/.test(r)), "url", new URL(p.url()).search);
await p.goto(BASE+"/admin/invoices"); await p.waitForLoadState("networkidle"); console.log("invoices filters present:", await p.locator("main a[href*='status='], main select, main input[type=search], main input[name=q]").count());
await b.close();
