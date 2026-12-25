/**
 * Shared helpers for the i18n scripts (check, sync, coverage, export, import).
 * Zero dependencies. The registry and the overlay transforms are the app's own
 * TypeScript modules, loaded through Node's built-in type stripping.
 */
import { readFileSync, writeFileSync, existsSync, readdirSync, mkdirSync } from "node:fs";
import { join, dirname } from "node:path";
import { fileURLToPath } from "node:url";

export const ROOT = join(dirname(fileURLToPath(import.meta.url)), "..", "..");
export const MESSAGES_DIR = join(ROOT, "src", "messages");
export const OVERLAY_SOURCES_DIR = join(MESSAGES_DIR, "overlays");
export const SRC_DIR = join(ROOT, "src");

const registry = await import(join(ROOT, "src", "lib", "i18n", "languages.ts"));
const transforms = await import(join(ROOT, "src", "lib", "i18n", "overlay-transforms.ts"));

export const { LANGUAGES, SOURCE_LOCALE, fallbackChain, catalogChain } = registry;
export const { buildOverlay, mapMessageText, swissGerman, britishEnglish } = transforms;

/** Registry entries that ship a catalog file. */
export const CATALOG_LANGUAGES = LANGUAGES.filter((l) => l.status !== "none");

export function catalogPath(tag) {
  return join(MESSAGES_DIR, `${tag}.json`);
}

export function termsPath(tag) {
  return join(OVERLAY_SOURCES_DIR, `${tag}.terms.json`);
}

export function readJson(file, fallback = undefined) {
  if (!existsSync(file)) {
    if (fallback !== undefined) return fallback;
    throw new Error(`missing ${file}`);
  }
  try {
    return JSON.parse(readFileSync(file, "utf8"));
  } catch (e) {
    throw new Error(`${file}: invalid JSON — ${e.message}`);
  }
}

export function stringifyCatalog(tree) {
  return JSON.stringify(tree, null, 2) + "\n";
}

export function writeJson(file, tree) {
  mkdirSync(dirname(file), { recursive: true });
  writeFileSync(file, stringifyCatalog(tree));
}

/** Catalog files present on disk (tag -> tree). */
export function loadCatalogFiles() {
  const out = {};
  for (const f of readdirSync(MESSAGES_DIR)) {
    if (!f.endsWith(".json")) continue;
    out[f.replace(/\.json$/, "")] = readJson(join(MESSAGES_DIR, f));
  }
  return out;
}

/** Flatten nested JSON into { "a.b.c": value }. */
export function flatten(obj, prefix = "", out = {}) {
  for (const [k, v] of Object.entries(obj ?? {})) {
    const key = prefix ? `${prefix}.${k}` : k;
    if (v && typeof v === "object" && !Array.isArray(v)) flatten(v, key, out);
    else out[key] = v;
  }
  return out;
}

/** Inverse of flatten, keeping the order of `orderKeys` (the English key order). */
export function unflatten(flat, orderKeys = Object.keys(flat)) {
  const out = {};
  const keys = [...orderKeys.filter((k) => k in flat), ...Object.keys(flat).filter((k) => !orderKeys.includes(k))];
  for (const key of keys) {
    const parts = key.split(".");
    let node = out;
    for (const p of parts.slice(0, -1)) {
      if (!node[p] || typeof node[p] !== "object") node[p] = {};
      node = node[p];
    }
    node[parts[parts.length - 1]] = flat[key];
  }
  return out;
}

/**
 * Effective flat catalog for a tag: the catalog chain merged most general
 * first (en <- de <- de-CH), as the app's loader does.
 */
export function effectiveCatalog(tag, files) {
  const chain = [...catalogChain(tag)].reverse();
  const out = {};
  for (const t of chain) {
    for (const [k, v] of Object.entries(flatten(files[t] ?? {}))) {
      if (typeof v === "string" && v.trim() !== "") out[k] = v;
    }
  }
  return out;
}

function matchBrace(s, open) {
  let depth = 0;
  for (let i = open; i < s.length; i++) {
    if (s[i] === "{") depth++;
    else if (s[i] === "}" && --depth === 0) return i;
  }
  return -1;
}

/** Variable names in an ICU-lite message: {name}, {count, plural, …} (recursing into options). */
export function placeholders(msg, names = new Set()) {
  let i = 0;
  while (i < msg.length) {
    const open = msg.indexOf("{", i);
    if (open === -1) break;
    const close = matchBrace(msg, open);
    if (close === -1) break;
    const body = msg.slice(open + 1, close);
    const comma = body.indexOf(",");
    if (comma === -1) {
      if (/^\s*[a-zA-Z_]\w*\s*$/.test(body)) names.add(body.trim());
    } else {
      names.add(body.slice(0, comma).trim());
      const rest = body.slice(comma + 1);
      const opts = rest.slice(rest.indexOf(",") + 1);
      let j = 0;
      while (j < opts.length) {
        const ob = opts.indexOf("{", j);
        if (ob === -1) break;
        const cb = matchBrace(opts, ob);
        if (cb === -1) break;
        placeholders(opts.slice(ob + 1, cb), names);
        j = cb + 1;
      }
    }
    i = close + 1;
  }
  return names;
}

export function pluralBlocksMissingOther(msg) {
  const problems = [];
  const re = /\{\s*([a-zA-Z_]\w*)\s*,\s*(plural|select)\s*,/g;
  let m;
  while ((m = re.exec(msg))) {
    const end = matchBrace(msg, m.index);
    const body = end === -1 ? msg.slice(m.index) : msg.slice(m.index, end);
    if (!/\bother\s*\{/.test(body)) problems.push(`${m[2]} block for {${m[1]}} has no "other" branch`);
  }
  return problems;
}

/** Compare two messages' placeholders: { missing, extra }. */
export function placeholderDiff(source, target) {
  const a = placeholders(source);
  const b = placeholders(target);
  return { missing: [...a].filter((x) => !b.has(x)), extra: [...b].filter((x) => !a.has(x)) };
}

/**
 * Keys allowed to stay identical to English (brand names, international
 * words, pure placeholders). Shared by the checker and the coverage report.
 */
export const SAME_AS_EN_OK = new Set([
  // Camp package with its price: only placeholders.
  "camps.register.packageOption",
  // UX audit fixes 2026-12-20: words spelled the same in English and French / German.
  "de:adminReports.colTeam", "de:adminSchedule.result.optional", "fr:adminDocuments.title", "fr:adminInvitations.title",
  "fr:adminNotifications.title", "fr:adminNotifications.fieldMessage", "it:settingsStaff.area", "fr:teamForm.sport", "it:teamForm.sport", "it:parentAccount.shortTitle",
  "adminConsents.keyPlaceholder", "de:termPresets.team.one", "de:termPresets.team.other", "fr:termPresets.class.other", "es:systemPages.notFound.code", "de:themePreference.system", "fr:signupForm.sport", "it:signupForm.sport", "es:signupForm.plan", "fr:adminDocuments.fallbackName", "it:adminDocuments.file", "fr:adminReports.programsHint", "fr:adminReports.colProgram",
  "de:smallForms.season.name", "fr:attendanceSheet.note", "fr:smallForms.medical.allergies",
  // Role switcher: "Admin" is the label in every language, "Coach" in French.
  "roleMode.modes.admin", "fr:roleMode.modes.coach", "fr:roleMode.modes.parent",
  // "Team" is German too.
  "de:teamPlacement.team", "de:teamRequests.parent.legend", "de:weeklySchedule.team",
  "camps.approval.admin.forChild",
  "meta.direction",
  // Participant profiles: words spelled like English in German / French / Italian.
  "de:participants.positions.center", "de:participants.fields.position", "de:participants.review.impact.team",
  "fr:participants.someoneElse.participant", "fr:participants.someoneElse.guardianEmail", "fr:participants.review.impact.registration",
  "it:participants.someoneElse.guardianEmail",
  // Public entry + guardian consent: words spelled like English.
  "de:consentRequest.page.optional", "fr:entry.join.email", "it:entry.join.email",
  // Manual invoice form: "Total" (de/fr/es) and "Description" (fr) are spelled like English.
  "billing.invoiceForm.total", "billing.invoiceForm.description", "billing.invoiceForm.itemDescription",
  // Billing foundation: bank account terms, and German / French words spelled like English.
  "billing.entities.fields.iban",
  "billing.entities.fields.qrIban",
  "de:billing.activities.shop",
  "de:billing.activities.camp",
  "fr:billing.entities.inactive",
  "fr:billing.entities.fields.isActive",
  "editMoney.invoiceList.colTotal",
  "de:editMoney.invoiceList.colStatus",
  "fr:common.pager.page",
  "fr:editPeople.familyDetail.documents",
  "fr:attendance.admin.colDate",
  "fr:editMoney.paymentList.colDate",
  "fr:editPeople.registrationList.colAthlete",
  "fr:editPeople.registrationDetail.participant",
  "shell.clubOs",
  "registration.review.lineItem",
  "payments.methods.twint",
  "finance.methods.twint",
  "adminBooking.methods.twint",
  "notifications.channels.push",
  "notifications.channels.sms",
  "messaging.preferences.push",
  "booking.duration",
  "training.common.minutes",
  "website.widgets.duration",
  "camps.seasons.label",
  "camps.seasons.campNames.other",
  "editPeople.consents.version",
  "payments.taxLine",
  "website.social.facebook",
  "website.social.instagram",
  "website.social.youtube",
  "website.social.tiktok",
  "website.social.linkedin",
  "website.admin.embed.iframe",
  "website.admin.embed.widget",
  "website.nav.camps",
  "website.nav.shop",
  "website.kinds.camp",
  "website.sections.camps",
  "website.sections.shop",
  "website.widgetNames.shop",
  "website.admin.flags.public",
  "website.admin.flags.photo",
  "programKind.camp",
  "programKind.clinic",
  "selection.report.seasonValue",
  "roster.payments.methods.twint",
  "de:roster.filters.searchPlaceholder",
  "de:roster.cols.status",
  "de:roster.tournaments.name",
  "de:roster.tournaments.status",
  "clubadmin.common.status",
  "clubadmin.incidents.status",
  "clubadmin.compliance.team",
  "clubadmin.incidents.team",
  "clubadmin.membership.statuses.active",
  "clubadmin.waitlist.kinds.program",
  "clubadmin.js.title",
  "family.push.event.types.training",
  "family.placement.status",
  "family.placement.kind",
  "family.placement.kinds.club",
  "family.placement.kinds.college",
  "family.placement.documents",
  "family.scout.fieldNames.position",
  "family.scout.fieldNames.teams",
  "family.privacy.export.sections.documents",
  "family.pages.privacy.notifications",
  "accounting.common.date",
  "accounting.support.funders.canton",
  "camps.seasons.names.winter",
  "editMoney.adjust.kind",
  "editMoney.common.actions",
  "editMoney.common.date",
  "editMoney.common.note",
  "editMoney.invoice.description",
  "editMoney.invoice.lineDescription",
  "editMoney.invoice.notes",
  "editMoney.invoice.total",
  "editMoney.payment.note",
  "editMoney.payment.stripe",
  "editMoney.training.categories.mental",
  "editMoney.training.categories.nutrition",
  "editMoney.training.categories.personal",
  "editMoney.training.kindLabel",
  "editPeople.optional",
  "editPeople.consentSource.verbal",
  "editPeople.athlete.status",
  "editPeople.programmes.status",
  "editPeople.programmes.teams",
  "editPeople.registrations.status",
  "editPeople.consentSource.online",
  "editPeople.medical.allergies",
  "editPeople.registrations.program",
  "editPeople.documents.kind",
  "editPeople.documentKind.photo",
  "editPeople.documentScope.program",
  "athletePhoto.title",
  "auth.statusLabel",
  "nav.import",
  "nav.teams",
  "common.status",
  "nav.training",
  "training.book.stepService",
  "training.common.status",
  "training.groups.participants",
  "training.profile.link",
  "training.profile.pageTitle",
  "common.total",
  "common.date",
  "common.name",
  "common.notes",
  "common.actions",
  "common.no",
  "nav.assistant",
  "aiAssistant.pageTitle",
  "nav.documents",
  "nav.notifications",
  "nav.home",
  "nav.account",
  "shell.notifications",
  "status.open",
  "invoices.total",
  "notifications.title",
  "notifications.types.system",
  "parentHome.notifications",
  "roles.parent",
  "email.adminRegistrationAlert.parent",
  "common.optional",
  "common.subtotal",
  "registration.consents.optional",
  "nav.invitations",
  "finance.common.date",
  "finance.common.actions",
  "finance.expenses.program",
  "finance.payouts.minutes",
  "finance.reports.total",
  // per language ("tag:key"): correct in that language only
  "es:training.service.color",
  "es:shop.admin.color",
  // invoice PDF, language settings: international words
  "pdf.invoice.total",
  "pdf.invoice.status",
  "de:pdf.invoice.details",
  "languageSettings.statusPartial",
  // club website (site.*) and other merged keys: loanwords identical in that language
  "site.import.designLogo",
  "site.import.live.camps",
  "de:site.import.live.shop",
  "de:site.import.live.news",
  "de:site.menu.link",
  "it:site.menu.link",
  "fr:site.import.designContact",
  "site.admin.tabs.import",
  "site.admin.tabs.pages",
  "site.admin.tabs.posts",
  "site.admin.title",
  "site.blocks.image",
  "site.blocks.richText",
  "site.blocks.video",
  "site.editor.layout",
  "site.fields.body",
  "site.fields.html",
  "site.fields.image",
  "site.fields.images",
  "site.fields.intro",
  "site.fields.name",
  "site.fields.q",
  "site.fields.text",
  "site.fields.tone",
  "site.forms.status.spam",
  "site.live.duration",
  "site.live.googleCalendar",
  "site.live.titles.camps",
  "site.live.titles.news",
  "site.live.titles.training",
  "site.options.kind.contact",
  "site.options.layout.default",
  "site.options.source.camps",
  "site.options.source.news",
  "site.pages.heading",
  "site.posts.title",
  "site.settings.general",
  "site.settings.social",
  "site.settings.template",
  "site.starter.camps.nav",
  "site.starter.camps.title",
  "site.starter.contact.nav",
  "site.starter.contact.title",
  "site.starter.home.campsEyebrow",
  "site.starter.home.title",
  "site.starter.news.nav",
  "site.starter.news.title",
  "site.starter.staff.nav",
  "site.starter.staff.title",
  "site.starter.training.nav",
  "site.starter.training.title",
  "nav.site",
  // Sponsored players: "Sponsor" is the word in fr / de / it; date range is placeholders only.
  "sponsorship.sponsorName",
  "sponsorship.report.sponsor",
  "sponsorship.window",
  "fr:sponsorship.report.sponsors",
  "fr:sponsorship.report.date",
  "fr:sponsorship.scopes.camp",
  "de:sponsorship.scopes.camp",
  "de:sponsorship.scopes.shop",
  // Alumni & placements: US / Canadian programme names and words spelled the same.
  "alumni.counts.line",
  "alumni.types.junior_college",
  "fr:alumni.types.u_sports",
  "it:alumni.types.u_sports",
  "fr:alumni.types.club_amateur",
  "fr:alumni.groups.clubs",
  "fr:alumni.fields.consentOn",
  "fr:alumni.compose.body",
  "fr:alumni.contact.kind",
  "de:alumni.form.identity",
  "de:alumni.placement.position",
  "de:alumni.placement.status",
  "de:alumni.filters.status",
  "de:alumni.move.name",
  // Sport packs (20250420108600): sport names and terms spelled like English.
  "sportPacks.settings.months", "sportPacks.packs.tennis.name",
  "de:sportPacks.packs.basketball.name", "de:sportPacks.packs.volleyball.name", "de:sportPacks.packs.handball.name",
  "de:sportPacks.sessionTypes.training", "de:sportPacks.sessionTypes.match", "de:sportPacks.sessionTypes.camp",
  "de:sportPacks.positions.volleyball.libero", "de:sportPacks.stats.rebounds", "de:sportPacks.stats.blocks",
  "de:sportPacks.settings.version",
  "fr:termPresets.match.one", "fr:sportPacks.packs.handball.name", "fr:sportPacks.sessionTypes.match",
  "fr:sportPacks.skills.communication", "fr:sportPacks.skills.endurance", "fr:sportPacks.stats.points", "fr:sportPacks.stats.aces",
  "fr:sportPacks.settings.tab", "fr:sportPacks.settings.version", "fr:sportPacks.settings.termKeys.guardian",
  "it:sportPacks.sessionTypes.camp", "it:sportPacks.positions.volleyball.libero",
  "es:termPresets.instructor.one",
  // Sign-in & invites (N10 / N11): the same word in these languages.
  "fr:adminInvitations.testBadge", "de:adminInvitations.testBadge",
  "it:authFlows.password.sectionTitle", "it:authFlows.password.label", "it:authFlows.security.intro",
]);

/** A value counts as translated when it differs from English, is allow-listed, or has no words. */
export function isTranslated(key, value, english, tag = "") {
  if (typeof value !== "string" || !value.trim()) return false;
  if (value !== english) return true;
  return SAME_AS_EN_OK.has(key) || SAME_AS_EN_OK.has(`${tag}:${key}`) || !/[a-z]{3,}/i.test(value);
}
