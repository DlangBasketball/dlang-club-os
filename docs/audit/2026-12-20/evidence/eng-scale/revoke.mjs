import { createRequire } from "module"; const require = createRequire(import.meta.url); const { chromium } = require(require.resolve("playwright", { paths: [process.env.PWROOT] }));
const BASE="http://localhost:3000"; const b=await chromium.launch(); const ctx=await b.newContext(); await ctx.addCookies([{name:"locale",value:"en",url:BASE}]);
const p=await ctx.newPage(); await p.goto(BASE+"/login"); await p.fill("#email","parent1@dlang.test"); await p.fill("#password","password123"); await p.click('button[type="submit"]'); await p.waitForURL(u=>!u.pathname.startsWith("/login"));
await p.getByRole("button",{name:/^Necessary only$/}).click({timeout:3000}).catch(()=>{});
await p.goto(BASE+"/parent/calendar"); await p.waitForLoadState("networkidle"); await p.getByRole("button",{name:/^Turn off$/}).click(); await p.waitForTimeout(2000); console.log("clicked turn off"); await b.close();
