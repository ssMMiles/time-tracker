/**
 * Time Tracker sync service.
 *
 * A single-user, token-protected Cloudflare Worker backed by D1. Each client
 * keeps its own local store and exchanges changes with POST /v1/sync.
 * Records and merge rules match the shared data model in the repo README.
 * See API.md for the wire format.
 */

export interface Env {
  DB: D1Database;
  SYNC_TOKEN: string;
}

// ---------------------------------------------------------------------------
// Wire types: camelCase keys, dates as ISO 8601 UTC strings with milliseconds.
// ---------------------------------------------------------------------------

export interface Project {
  id: string;
  name: string;
  description: string | null;
  colorHex: string | null;
  createdAt: string;
  updatedAt: string;
  deletedAt: string | null;
  doneAt: string | null;
  hourlyRate: number | null;
  currencyCode: string | null;
}

export interface TimeEntry {
  id: string;
  projectID: string;
  start: string;
  end: string | null;
  note: string | null;
  updatedAt: string;
  deletedAt: string | null;
}

/** Validated records with dates as epoch ms, ready for the database. */
interface ProjectRow {
  id: string;
  name: string;
  description: string | null;
  colorHex: string | null;
  createdAt: number;
  updatedAt: number;
  deletedAt: number | null;
  doneAt: number | null;
  hourlyRate: number | null;
  currencyCode: string | null;
}
interface EntryRow {
  id: string;
  projectID: string;
  start: number;
  end: number | null;
  note: string | null;
  updatedAt: number;
  deletedAt: number | null;
}

export const MAX_PUSH = 500; // records per request, both kinds together
export const DEFAULT_PULL = 500;
export const MAX_PULL = 1000;
const MAX_CLOCK_SKEW_MS = 24 * 60 * 60 * 1000; // reject updatedAt more than a day ahead

// ---------------------------------------------------------------------------
// HTTP plumbing
// ---------------------------------------------------------------------------

class HttpError extends Error {
  constructor(
    public status: number,
    public code: string,
    message: string,
  ) {
    super(message);
  }
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
  });
}

async function authorize(request: Request, env: Env): Promise<void> {
  if (!env.SYNC_TOKEN) {
    throw new HttpError(500, "not_configured", "SYNC_TOKEN secret is not set");
  }
  const match = /^Bearer\s+(.+)$/i.exec(request.headers.get("authorization") ?? "");
  if (!match) throw new HttpError(401, "unauthorized", "Missing bearer token");

  // Hash both sides so the comparison is constant-time and length-independent.
  const enc = new TextEncoder();
  const [a, b] = await Promise.all([
    crypto.subtle.digest("SHA-256", enc.encode(match[1].trim())),
    crypto.subtle.digest("SHA-256", enc.encode(env.SYNC_TOKEN)),
  ]);
  if (!crypto.subtle.timingSafeEqual(a, b)) {
    throw new HttpError(401, "unauthorized", "Invalid token");
  }
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    const { pathname } = new URL(request.url);
    try {
      if (pathname === "/v1/health") {
        if (request.method !== "GET") throw methodNotAllowed();
        return json({ ok: true });
      }
      await authorize(request, env);
      if (pathname === "/v1/sync") {
        if (request.method !== "POST") throw methodNotAllowed();
        return json(await handleSync(request, env));
      }
      throw new HttpError(404, "not_found", "No such endpoint");
    } catch (e) {
      if (e instanceof HttpError) return json({ error: { code: e.code, message: e.message } }, e.status);
      console.error(e);
      return json({ error: { code: "internal", message: "Internal error" } }, 500);
    }
  },
} satisfies ExportedHandler<Env>;

function methodNotAllowed() {
  return new HttpError(405, "method_not_allowed", "Method not allowed");
}

// ---------------------------------------------------------------------------
// Sync
// ---------------------------------------------------------------------------

async function handleSync(request: Request, env: Env) {
  let body: unknown;
  try {
    body = await request.json();
  } catch {
    throw new HttpError(400, "bad_json", "Body must be JSON");
  }
  if (!isObject(body)) bad("Body must be an object");

  const deviceId = str(body, "deviceId", 64, { min: 1 })!;
  const cursor = parseCursor(body.cursor);
  const limit = parseLimit(body.limit);
  const { projects, entries } = parseChanges(body);

  const { applied, ignored } = await push(env, deviceId, projects, entries);
  const pulled = await pull(env, cursor, limit);
  return { ...pulled, applied, ignored, serverTime: new Date().toISOString() };
}

// Incoming wins only if strictly newer; on a tie the stored copy stays,
// matching TimeStore.merge on the client.
const NEWER = (t: string) => `excluded.updated_at > ${t}.updated_at`;
const NEXT_SEQ = "(SELECT value FROM meta WHERE key = 'seq')";

function upsertSql(table: string, cols: string[]) {
  const all = [...cols, "device_id", "seq"];
  const params = cols.map((_, i) => `?${i + 1}`).concat(`?${cols.length + 1}`, NEXT_SEQ);
  return `INSERT INTO ${table} (${all.join(", ")}) VALUES (${params.join(", ")})
    ON CONFLICT (id) DO UPDATE SET ${all.filter((c) => c !== "id").map((c) => `${c} = excluded.${c}`).join(", ")}
    WHERE ${NEWER(table)}`;
}
const UPSERT_PROJECT = upsertSql("projects", ["id", "name", "description", "color_hex", "created_at", "updated_at", "deleted_at", "done_at", "hourly_rate", "currency_code"]);
const UPSERT_ENTRY = upsertSql("entries", ["id", "project_id", "start", '"end"', "note", "updated_at", "deleted_at"]);

/** Apply client changes. Returns which ids were stored and which lost to a newer copy. */
async function push(env: Env, deviceId: string, projects: ProjectRow[], entries: EntryRow[]) {
  const applied: string[] = [];
  const ignored: string[] = [];
  if (projects.length + entries.length === 0) return { applied, ignored };

  // Each upsert is preceded by a counter bump, and the upsert stamps the row
  // with the new counter value. A D1 batch is one transaction, so sequence
  // numbers are committed in order (gaps from ignored writes are harmless).
  const bump = env.DB.prepare("UPDATE meta SET value = value + 1 WHERE key = 'seq'");
  const stmts: D1PreparedStatement[] = [];
  const ids: string[] = [];
  for (const p of projects) {
    stmts.push(bump, env.DB.prepare(UPSERT_PROJECT).bind(p.id, p.name, p.description, p.colorHex, p.createdAt, p.updatedAt, p.deletedAt, p.doneAt, p.hourlyRate, p.currencyCode, deviceId));
    ids.push(p.id);
  }
  for (const e of entries) {
    stmts.push(bump, env.DB.prepare(UPSERT_ENTRY).bind(e.id, e.projectID, e.start, e.end, e.note, e.updatedAt, e.deletedAt, deviceId));
    ids.push(e.id);
  }

  const res = await env.DB.batch(stmts);
  ids.forEach((id, i) => ((res[i * 2 + 1].meta.changes ?? 0) > 0 ? applied : ignored).push(id));
  return { applied, ignored };
}

/** Everything changed after `cursor`, in server order, at most `limit` records. */
async function pull(env: Env, cursor: number, limit: number) {
  const [head, projects, entries] = await env.DB.batch<Record<string, unknown>>([
    env.DB.prepare("SELECT value FROM meta WHERE key = 'seq'"),
    env.DB.prepare("SELECT * FROM projects WHERE seq > ?1 ORDER BY seq LIMIT ?2").bind(cursor, limit + 1),
    env.DB.prepare("SELECT * FROM entries WHERE seq > ?1 ORDER BY seq LIMIT ?2").bind(cursor, limit + 1),
  ]);
  const current = (head.results[0]?.value as number) ?? 0;
  if (cursor > current) {
    // The client holds a cursor this database never issued (it was recreated).
    throw new HttpError(409, "cursor_ahead", "Cursor is ahead of the server; resync from scratch");
  }

  // Merge the two ordered lists and cut at `limit`, so the next cursor never
  // skips a row from either table.
  const merged = [
    ...projects.results.map((r) => ({ project: true, r })),
    ...entries.results.map((r) => ({ project: false, r })),
  ].sort((a, b) => (a.r.seq as number) - (b.r.seq as number));
  const page = merged.slice(0, limit);
  const next = page.length ? (page[page.length - 1].r.seq as number) : cursor;

  return {
    cursor: String(next),
    hasMore: merged.length > limit,
    projects: page.filter((x) => x.project).map((x) => projectFromRow(x.r)),
    entries: page.filter((x) => !x.project).map((x) => entryFromRow(x.r)),
  };
}

const iso = (v: unknown) => (v === null || v === undefined ? null : new Date(v as number).toISOString());

function projectFromRow(r: Record<string, unknown>): Project {
  return {
    id: r.id as string,
    name: r.name as string,
    description: (r.description as string | null) ?? null,
    colorHex: (r.color_hex as string | null) ?? null,
    createdAt: iso(r.created_at)!,
    updatedAt: iso(r.updated_at)!,
    deletedAt: iso(r.deleted_at),
    doneAt: iso(r.done_at),
    hourlyRate: (r.hourly_rate as number | null) ?? null,
    currencyCode: (r.currency_code as string | null) ?? null,
  };
}

function entryFromRow(r: Record<string, unknown>): TimeEntry {
  return {
    id: r.id as string,
    projectID: r.project_id as string,
    start: iso(r.start)!,
    end: iso(r.end),
    note: (r.note as string | null) ?? null,
    updatedAt: iso(r.updated_at)!,
    deletedAt: iso(r.deleted_at),
  };
}

// ---------------------------------------------------------------------------
// Validation
// ---------------------------------------------------------------------------

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i;
// ISO 8601 date-time with an explicit zone, optional fractional seconds.
const ISO = /^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2}(\.\d+)?(Z|[+-]\d{2}:\d{2})$/;
const COLOR = /^#[0-9a-f]{6}$/i;
const CURRENCY = /^[A-Z]{3}$/;
const MAX_RATE = 1_000_000;

function isObject(v: unknown): v is Record<string, unknown> {
  return typeof v === "object" && v !== null && !Array.isArray(v);
}

function bad(message: string): never {
  throw new HttpError(400, "invalid", message);
}

function parseCursor(v: unknown): number {
  if (v === undefined || v === null || v === "") return 0;
  if (typeof v !== "string" || !/^\d{1,15}$/.test(v)) bad("cursor must be a string returned by the server, or null");
  return Number(v);
}

function parseLimit(v: unknown): number {
  if (v === undefined || v === null) return DEFAULT_PULL;
  if (typeof v !== "number" || !Number.isSafeInteger(v) || v < 1) bad("limit must be a positive integer");
  return Math.min(v, MAX_PULL);
}

type Obj = Record<string, unknown>;

function str(o: Obj, k: string, max: number, opts: { nullable?: boolean; min?: number } = {}): string | null {
  const v = o[k];
  if ((v === null || v === undefined) && opts.nullable) return null;
  if (typeof v !== "string") bad(`${k} must be a string`);
  if (v.length < (opts.min ?? 0) || v.length > max) bad(`${k} must be ${opts.min ?? 0}-${max} characters`);
  return v;
}

function rate(o: Obj, k: string, where: string): number | null {
  const v = o[k];
  if (v === null || v === undefined) return null;
  if (typeof v !== "number" || !Number.isFinite(v) || v <= 0 || v > MAX_RATE) {
    bad(`${where}.${k} must be a number above 0 and at most ${MAX_RATE}, or null`);
  }
  return v;
}

function uuid(o: Obj, k: string, where: string): string {
  const v = o[k];
  if (typeof v !== "string" || !UUID.test(v)) bad(`${where}.${k} must be a UUID`);
  return v.toLowerCase();
}

function date(o: Obj, k: string, where: string, nullable = false): number | null {
  const v = o[k];
  if ((v === null || v === undefined) && nullable) return null;
  const t = typeof v === "string" && ISO.test(v) ? Date.parse(v) : NaN;
  if (Number.isNaN(t)) bad(`${where}.${k} must be an ISO 8601 date-time like 2026-12-16T07:30:00.123Z`);
  return t;
}

function updatedAt(o: Obj, where: string): number {
  const t = date(o, "updatedAt", where)!;
  if (t > Date.now() + MAX_CLOCK_SKEW_MS) bad(`${where}.updatedAt is too far in the future`);
  return t;
}

function list(o: Obj, k: string): unknown[] {
  const v = o[k] ?? [];
  if (!Array.isArray(v)) bad(`${k} must be an array`);
  return v;
}

function parseChanges(body: Obj): { projects: ProjectRow[]; entries: EntryRow[] } {
  const rawP = list(body, "projects");
  const rawE = list(body, "entries");
  if (rawP.length + rawE.length > MAX_PUSH) {
    throw new HttpError(413, "too_many_changes", `Send at most ${MAX_PUSH} records per request`);
  }

  const projects = rawP.map((o, i): ProjectRow => {
    const w = `projects[${i}]`;
    if (!isObject(o)) bad(`${w} must be an object`);
    const colorHex = str(o, "colorHex", 7, { nullable: true });
    if (colorHex !== null && !COLOR.test(colorHex)) bad(`${w}.colorHex must look like #RRGGBB`);
    const currencyCode = str(o, "currencyCode", 3, { nullable: true });
    if (currencyCode !== null && !CURRENCY.test(currencyCode)) bad(`${w}.currencyCode must be a 3-letter ISO 4217 code like USD`);
    return {
      id: uuid(o, "id", w),
      name: str(o, "name", 200, { min: 1 })!,
      description: str(o, "description", 5000, { nullable: true }),
      colorHex,
      createdAt: date(o, "createdAt", w)!,
      updatedAt: updatedAt(o, w),
      deletedAt: date(o, "deletedAt", w, true),
      doneAt: date(o, "doneAt", w, true),
      hourlyRate: rate(o, "hourlyRate", w),
      currencyCode,
    };
  });

  const entries = rawE.map((o, i): EntryRow => {
    const w = `entries[${i}]`;
    if (!isObject(o)) bad(`${w} must be an object`);
    const start = date(o, "start", w)!;
    const end = date(o, "end", w, true);
    if (end !== null && end < start) bad(`${w}.end is before start`);
    return {
      id: uuid(o, "id", w),
      projectID: uuid(o, "projectID", w),
      start,
      end,
      note: str(o, "note", 2000, { nullable: true }),
      updatedAt: updatedAt(o, w),
      deletedAt: date(o, "deletedAt", w, true),
    };
  });

  return { projects, entries };
}
