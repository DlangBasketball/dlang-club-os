#!/usr/bin/env node
/**
 * Client translation allow-list (PERF-05).
 *
 * The root layout used to hand the whole merged catalog (~550-700 KB per
 * language) to the client <I18nProvider>, so every HTML page carried it in the
 * RSC payload. Client components only use a fraction of it. This script
 * derives that fraction from the source and writes
 * src/lib/i18n/client-keys.generated.ts, which src/lib/i18n/client-catalog.ts
 * uses to prune the catalog on the server before it is serialised.
 *
 * What counts as "client-reachable":
 *  1. Every module in the client bundle graph: files with a "use client"
 *     directive plus everything they import (transitively, value imports
 *     only). Every string literal or template-literal prefix in those files
 *     that names a catalog key (or a key prefix such as `status.`) is kept.
 *  2. Every other module (server components, server actions, lib code):
 *     key literals are kept too, EXCEPT when the literal is the first
 *     argument of a translator call (`t("x.y")`, `t.dynamic(...)`,
 *     `t.has(...)`), because those resolve on the server. This catches keys
 *     that cross the boundary as data: props (`labelKey="nav.home"`), config
 *     tables, and server-action results (`{ error: "forms.errors.x" }`).
 *  3. EXTRA_PREFIXES below, for keys built entirely at runtime that no
 *     literal reveals (the script lists such call sites with --report).
 *
 * Missing a key does not break the page: the client translator returns the
 * key itself; in development the root provider also gets the full catalog as
 * a fallback and logs "[i18n] client key not in allow-list" (client.tsx).
 *
 * Usage:
 *   node scripts/i18n-client-keys.mjs           # regenerate the allow-list
 *   node scripts/i18n-client-keys.mjs --check   # exit 1 if it is stale (CI / tests)
 *   node scripts/i18n-client-keys.mjs --report  # also list fully dynamic key call sites
 */
import fs from "node:fs";
import path from "node:path";
import { fileURLToPath } from "node:url";
import ts from "typescript";

const ROOT = path.resolve(path.dirname(fileURLToPath(import.meta.url)), "..");
const SRC = path.join(ROOT, "src");
const OUT = path.join(SRC, "lib/i18n/client-keys.generated.ts");
const CATALOG = path.join(SRC, "messages/en.json");

/** Key prefixes always sent to the client (runtime-built keys, see --report). */
const EXTRA_PREFIXES = [
  // Shared vocabularies used by many client components through helpers.
  "common.",
  "status.",
  "roles.",
];

const args = new Set(process.argv.slice(2));

// ---------- catalog ----------
const catalog = JSON.parse(fs.readFileSync(CATALOG, "utf8"));
/** All leaf keys, sorted. */
const leaves = [];
(function walk(node, prefix) {
  for (const [k, v] of Object.entries(node)) {
    const key = prefix ? `${prefix}.${k}` : k;
    if (typeof v === "string") leaves.push(key);
    else if (v && typeof v === "object") walk(v, key);
  }
})(catalog, "");
leaves.sort();
const leafSet = new Set(leaves);
const namespaces = new Set(Object.keys(catalog));

/** Leaves starting with `prefix` (binary search on the sorted list). */
function leavesWithPrefix(prefix) {
  let lo = 0;
  let hi = leaves.length;
  while (lo < hi) {
    const mid = (lo + hi) >> 1;
    if (leaves[mid] < prefix) lo = mid + 1;
    else hi = mid;
  }
  const out = [];
  for (let i = lo; i < leaves.length && leaves[i].startsWith(prefix); i++) out.push(leaves[i]);
  return out;
}

// ---------- source files ----------
function listFiles(dir, acc = []) {
  for (const e of fs.readdirSync(dir, { withFileTypes: true })) {
    const p = path.join(dir, e.name);
    if (e.isDirectory()) {
      if (e.name === "node_modules" || e.name === "__tests__" || e.name === "messages") continue;
      listFiles(p, acc);
    } else if (/\.(ts|tsx|mts)$/.test(e.name) && !/\.(test|spec)\.tsx?$/.test(e.name) && !e.name.endsWith(".d.ts")) {
      acc.push(p);
    }
  }
  return acc;
}
const files = listFiles(SRC).filter((f) => f !== OUT);
const fileSet = new Set(files);

const parsed = new Map();
function parse(file) {
  let sf = parsed.get(file);
  if (!sf) {
    sf = ts.createSourceFile(file, fs.readFileSync(file, "utf8"), ts.ScriptTarget.Latest, true, file.endsWith(".tsx") ? ts.ScriptKind.TSX : ts.ScriptKind.TS);
    parsed.set(file, sf);
  }
  return sf;
}

function directive(sf) {
  for (const st of sf.statements) {
    if (ts.isExpressionStatement(st) && ts.isStringLiteral(st.expression)) {
      if (st.expression.text === "use client") return "client";
      if (st.expression.text === "use server") return "server";
    } else break;
  }
  return null;
}

function resolveImport(from, spec) {
  let base;
  if (spec.startsWith("@/")) base = path.join(SRC, spec.slice(2));
  else if (spec.startsWith(".")) base = path.resolve(path.dirname(from), spec);
  else return null;
  for (const cand of [base, `${base}.ts`, `${base}.tsx`, path.join(base, "index.ts"), path.join(base, "index.tsx")]) {
    if (fileSet.has(cand)) return cand;
  }
  return null;
}

function valueImports(file) {
  const sf = parse(file);
  const out = [];
  const visit = (node) => {
    if (ts.isImportDeclaration(node) && ts.isStringLiteral(node.moduleSpecifier)) {
      const clause = node.importClause;
      const typeOnly = clause?.isTypeOnly ||
        (clause && !clause.name && clause.namedBindings && ts.isNamedImports(clause.namedBindings) &&
          clause.namedBindings.elements.length > 0 && clause.namedBindings.elements.every((e) => e.isTypeOnly));
      if (!typeOnly) out.push(node.moduleSpecifier.text);
    } else if (ts.isExportDeclaration(node) && node.moduleSpecifier && ts.isStringLiteral(node.moduleSpecifier) && !node.isTypeOnly) {
      out.push(node.moduleSpecifier.text);
    } else if (ts.isCallExpression(node) && node.expression.kind === ts.SyntaxKind.ImportKeyword && node.arguments[0] && ts.isStringLiteralLike(node.arguments[0])) {
      out.push(node.arguments[0].text);
    }
    ts.forEachChild(node, visit);
  };
  visit(sf);
  return out.map((s) => resolveImport(file, s)).filter(Boolean);
}

// Client graph: "use client" roots + transitive value imports ("use server"
// modules are RPC stubs on the client: their bodies run on the server).
const clientFiles = new Set();
const queue = files.filter((f) => directive(parse(f)) === "client");
while (queue.length) {
  const f = queue.pop();
  if (clientFiles.has(f)) continue;
  if (directive(parse(f)) === "server") continue;
  clientFiles.add(f);
  for (const dep of valueImports(f)) if (!clientFiles.has(dep)) queue.push(dep);
}

// ---------- scopes ----------
// A scope is a set of app-router directories whose layout renders its own
// <ScopedI18nProvider scope="..."> (src/lib/i18n/scoped-provider.tsx). Every
// route not in a scope is served by the root layout's provider ("root").
// Scopes are resolved per layout, never per request path, so client-side
// navigation between scopes always re-renders the right provider.
const SCOPES = {
  admin: ["src/app/(admin)"],
  coach: ["src/app/(coach)"],
  parent: ["src/app/(parent)"],
  player: ["src/app/(player)"],
  // Public booking / registration flows (camp + programme registration,
  // service booking, waitlist offers). Their pages also render nested
  // providers with getI18n().messages, which is this scope's catalog.
  flows: ["src/app/register", "src/app/book", "src/app/waitlist"],
  // Signed-in areas outside the role groups (PERF-wave1): kept out of "root",
  // which every public page (login, join, club hub) carries.
  board: ["src/app/board"],
  shop: ["src/app/shop"],
};
const APP = path.join(SRC, "app");
const scopeDirs = Object.fromEntries(Object.entries(SCOPES).map(([k, dirs]) => [k, dirs.map((d) => path.join(ROOT, d) + path.sep)]));
const scopeOfAppFile = (f) => Object.keys(scopeDirs).find((k) => scopeDirs[k].some((d) => f.startsWith(d))) ?? "root";
// Route handlers (API, sitemap, robots, manifest, service worker) render no
// client components, so they are not entry points.
const appFiles = files.filter((f) => f.startsWith(APP + path.sep) && !f.startsWith(path.join(APP, "api") + path.sep) && !/[\\/]route\.tsx?$/.test(f));
const entries = { root: [] };
for (const k of Object.keys(SCOPES)) entries[k] = [];
for (const f of appFiles) entries[scopeOfAppFile(f)].push(f);

// ---------- sections (PERF-wave1) ----------
// A directory inside a scope whose layout.tsx renders
//   <ScopedI18nProvider scope="parent" section="home">
// is a section: its files leave the scope's own allow-list and get one of
// their own ("parent/home"), which the section layout sends and the client
// provider merges over the scope's (shell) catalog. The scope layout then
// carries only the shell keys (layout, navigation, loading/error states and
// any section without its own layout). Sections are opt-in per directory and
// re-render on navigation between sections like any layout.
const SECTION_RE = /<ScopedI18nProvider\s+scope="([a-z]+)"\s+section="([a-z0-9-]+)"/;
const sections = {}; // "scope/section" -> { scope, dir }
for (const f of appFiles) {
  if (!/[\\/]layout\.tsx$/.test(f)) continue;
  const m = SECTION_RE.exec(fs.readFileSync(f, "utf8"));
  if (!m) continue;
  const [, scope, section] = m;
  const id = `${scope}/${section}`;
  if (scopeOfAppFile(f) !== scope) throw new Error(`${path.relative(ROOT, f)}: section "${id}" is not inside scope "${scope}"`);
  if (sections[id]) throw new Error(`${path.relative(ROOT, f)}: section "${id}" is declared twice`);
  sections[id] = { scope, dir: path.dirname(f) + path.sep };
}
const sectionIds = Object.keys(sections).sort();
for (const a of sectionIds) for (const b of sectionIds) {
  if (a !== b && sections[b].dir.startsWith(sections[a].dir)) throw new Error(`nested i18n sections are not supported: ${b} inside ${a}`);
}
for (const id of sectionIds) {
  const { scope, dir } = sections[id];
  entries[id] = entries[scope].filter((f) => f.startsWith(dir));
  entries[scope] = entries[scope].filter((f) => !f.startsWith(dir));
}

const importCache = new Map();
const depsOf = (f) => {
  let d = importCache.get(f);
  if (!d) importCache.set(f, (d = valueImports(f)));
  return d;
};
function reachable(roots) {
  const seen = new Set();
  const q = [...roots];
  while (q.length) {
    const f = q.pop();
    if (seen.has(f)) continue;
    seen.add(f);
    for (const d of depsOf(f)) if (!seen.has(d)) q.push(d);
  }
  return seen;
}

// ---------- literal extraction (per file, cached) ----------
const TRANSLATOR_CALL = /^(t|tt|tr|tx|translate|tFor|tLocale)$/;
function isServerTranslatorArg(node) {
  const call = node.parent;
  if (!call || !ts.isCallExpression(call) || call.arguments[0] !== node) return false;
  const callee = call.expression;
  if (ts.isIdentifier(callee)) return TRANSLATOR_CALL.test(callee.text);
  if (ts.isPropertyAccessExpression(callee)) return callee.name.text === "dynamic" || callee.name.text === "has";
  return false;
}
function isTranslatorCall(call) {
  const callee = call.expression;
  if (ts.isIdentifier(callee)) return TRANSLATOR_CALL.test(callee.text);
  if (ts.isPropertyAccessExpression(callee)) return (callee.name.text === "dynamic" || callee.name.text === "has") && ts.isIdentifier(callee.expression) && TRANSLATOR_CALL.test(callee.expression.text);
  return false;
}

const dynamicSites = [];
const fileKeys = new Map(); // file -> { keys:Set, prefixes:Set }
function keysOf(file) {
  let r = fileKeys.get(file);
  if (r) return r;
  r = { keys: new Set(), prefixes: new Set() };
  fileKeys.set(file, r);
  const consider = (text, isPrefix) => {
    if (!text || !text.includes(".")) return; // a bare namespace word is not a key
    if (!namespaces.has(text.slice(0, text.indexOf(".")))) return;
    if (!isPrefix) {
      if (leafSet.has(text)) r.keys.add(text);
      else if (leavesWithPrefix(`${text}.`).length) r.prefixes.add(`${text}.`); // subtree used as a base
    } else if (leavesWithPrefix(text).length) r.prefixes.add(text);
  };
  const sf = parse(file);
  const client = clientFiles.has(file);
  const visit = (node) => {
    if (ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) {
      if (client || !isServerTranslatorArg(node)) consider(node.text, false);
    } else if (ts.isTemplateExpression(node)) {
      // Only the head is static; "${ns}.title" cannot be resolved (see --report).
      if (client || !isServerTranslatorArg(node)) consider(node.head.text, true);
    } else if (client && ts.isCallExpression(node) && isTranslatorCall(node) && node.arguments[0]) {
      const a = node.arguments[0];
      const dyn = !(ts.isStringLiteralLike(a) || (ts.isTemplateExpression(a) && a.head.text.includes(".")) || ts.isConditionalExpression(a));
      if (dyn) {
        const { line } = sf.getLineAndCharacterOfPosition(node.getStart());
        dynamicSites.push(`${path.relative(ROOT, file)}:${line + 1}  ${node.getText().slice(0, 100)}`);
      }
    }
    ts.forEachChild(node, visit);
  };
  visit(sf);
  return r;
}

function compress(keys, prefixes) {
  const sorted = [...prefixes].sort();
  const minimal = [];
  for (const p of sorted) if (!minimal.some((m) => p.startsWith(m))) minimal.push(p);
  const exact = [...keys].filter((k) => !minimal.some((m) => k.startsWith(m))).sort();
  const covered = new Set(exact);
  for (const p of minimal) for (const l of leavesWithPrefix(p)) covered.add(l);
  return { prefixes: minimal, keys: exact, count: covered.size };
}

const result = {};
const collect = (roots, base) => {
  const keys = new Set();
  const prefixes = new Set(base);
  for (const f of reachable(roots)) {
    const r = keysOf(f);
    for (const k of r.keys) keys.add(k);
    for (const p of r.prefixes) prefixes.add(p);
  }
  return { keys, prefixes };
};
for (const [scope, roots] of Object.entries(entries)) {
  if (sections[scope]) continue;
  const { keys, prefixes } = collect(roots, EXTRA_PREFIXES.filter((p) => leavesWithPrefix(p).length));
  result[scope] = compress(keys, prefixes);
}
// A section lists only what its scope's (shell) allow-list does not already
// cover: the client provider merges the two.
for (const id of sectionIds) {
  const shell = result[sections[id].scope];
  const shellKeys = new Set(shell.keys);
  const inShell = (k) => shellKeys.has(k) || shell.prefixes.some((p) => k.startsWith(p));
  const { keys, prefixes } = collect(entries[id], []);
  const c = compress(
    new Set([...keys].filter((k) => !inShell(k))),
    new Set([...prefixes].filter((p) => !shell.prefixes.some((q) => p.startsWith(q)))),
  );
  result[id] = c;
}

const summary = Object.entries(result).map(([k, v]) => `${k} ${v.count}`).join(", ");
const body = `// Generated by scripts/i18n-client-keys.mjs (PERF-05). Do not edit by hand:
// run \`npm run i18n:client-keys\` after adding or moving client-side translations.
// Catalog keys per scope: ${summary}.

export type ClientKeyScope = ${Object.keys(result).map((k) => JSON.stringify(k)).join(" | ")};

/** Scopes that own a layout provider; sections ("scope/section") refine one of them. */
export type ClientKeyGroup = ${Object.keys(result).filter((k) => !k.includes("/")).map((k) => JSON.stringify(k)).join(" | ")};

/**
 * Per scope: key prefixes (ending in ".") whose whole subtree is sent to the
 * client, and individual keys.
 */
export const CLIENT_KEYS: Record<ClientKeyScope, { readonly prefixes: readonly string[]; readonly keys: readonly string[] }> = ${JSON.stringify(
  Object.fromEntries(Object.entries(result).map(([k, v]) => [k, { prefixes: v.prefixes, keys: v.keys }])),
  null,
  1,
)};
`;

if (args.has("--report")) {
  console.log(`client graph: ${clientFiles.size} files; fully dynamic translator calls in client code: ${dynamicSites.length}`);
  for (const s of dynamicSites) console.log(`  ${s}`);
}

const current = fs.existsSync(OUT) ? fs.readFileSync(OUT, "utf8") : "";
if (args.has("--check")) {
  if (current !== body) {
    console.error("i18n client allow-list is stale: run `npm run i18n:client-keys`.");
    process.exit(1);
  }
  console.log(`i18n client allow-list up to date (${summary}).`);
} else {
  if (current !== body) fs.writeFileSync(OUT, body);
  console.log(`wrote ${path.relative(ROOT, OUT)} (${summary}; catalog ${leaves.length} keys).`);
}

if (args.has("--attribute")) {
  const byDir = {};
  for (const f of entries.root) {
    const rel = path.relative(APP, f).split(path.sep);
    const top = rel.length > 1 ? rel[0] : "(root files)";
    (byDir[top] ??= []).push(f);
  }
  for (const [d, fs_] of Object.entries(byDir)) {
    const ns = {};
    for (const f of reachable(fs_)) {
      const r = keysOf(f);
      for (const k of r.keys) ns[k.split(".")[0]] = (ns[k.split(".")[0]] ?? 0) + 1;
      for (const p of r.prefixes) ns[p.split(".")[0]] = (ns[p.split(".")[0]] ?? 0) + leavesWithPrefix(p).length;
    }
    const top = Object.entries(ns).sort((a, b) => b[1] - a[1]).slice(0, 8).map(([k, v]) => `${k}:${v}`).join(" ");
    console.log(`${d}: ${top}`);
  }
}
