import { exports } from "cloudflare:workers";
import { describe, expect, it } from "vitest";

// Storage is shared between tests in this file, so every test uses fresh ids
// and reads from a cursor taken at its own start.

const BASE = "https://sync.test";
const AUTH = { authorization: "Bearer test-token" };
const DEVICE = "6f1c2b8e-0000-4000-8000-00000000aaaa";

const id = () => crypto.randomUUID().toUpperCase(); // Swift sends uppercase
const at = (ms: number) => new Date(ms).toISOString();
const T0 = Date.parse("2026-12-16T09:00:00.000Z");

function project(over: Record<string, unknown> = {}) {
  return { id: id(), name: "Client A", description: null, colorHex: null, createdAt: at(T0), updatedAt: at(T0), deletedAt: null, doneAt: null, hourlyRate: null, currencyCode: null, ...over };
}
function entry(projectID: string, over: Record<string, unknown> = {}) {
  return { id: id(), projectID, start: at(T0), end: at(T0 + 3_600_000), note: null, updatedAt: at(T0 + 3_600_000), deletedAt: null, ...over };
}

async function sync(body: Record<string, unknown>, headers: Record<string, string> = AUTH) {
  const res = await exports.default.fetch(
    new Request(`${BASE}/v1/sync`, {
      method: "POST",
      headers: { ...headers, "content-type": "application/json" },
      body: JSON.stringify({ deviceId: DEVICE, ...body }),
    }),
  );
  return { status: res.status, body: (await res.json()) as any };
}

/** The current head cursor, so a test only sees its own writes. */
async function head(): Promise<string> {
  let cursor: string | null = null;
  for (;;) {
    const r = await sync({ cursor, limit: 1000 });
    cursor = r.body.cursor;
    if (!r.body.hasMore) return cursor!;
  }
}

const lower = (o: any) => ({ ...o, id: o.id.toLowerCase(), ...(o.projectID ? { projectID: o.projectID.toLowerCase() } : {}) });

describe("auth", () => {
  it("health needs no token", async () => {
    const res = await exports.default.fetch(`${BASE}/v1/health`);
    expect(res.status).toBe(200);
    expect(await res.json()).toEqual({ ok: true });
  });

  it("rejects missing and wrong tokens", async () => {
    expect((await sync({}, {})).status).toBe(401);
    expect((await sync({}, { authorization: "Bearer nope" })).status).toBe(401);
    expect((await sync({})).status).toBe(200);
  });
});

describe("sync", () => {
  it("round-trips projects and entries in the shared JSON format", async () => {
    const cursor = await head();
    const p = project({ colorHex: "#FF9500", description: "Retainer", doneAt: at(T0 + 1000) });
    const e = entry(p.id, { note: "standup" });
    const r = await sync({ cursor, projects: [p], entries: [e] });

    expect(r.status).toBe(200);
    expect(r.body.applied).toEqual([p.id.toLowerCase(), e.id.toLowerCase()]);
    expect(r.body.ignored).toEqual([]);
    expect(r.body.projects).toEqual([lower(p)]);
    expect(r.body.entries).toEqual([lower(e)]);
    expect(r.body.hasMore).toBe(false);
    expect(typeof r.body.cursor).toBe("string");
    expect(Date.parse(r.body.serverTime)).not.toBeNaN();

    // Nothing new after the returned cursor.
    const again = await sync({ cursor: r.body.cursor });
    expect(again.body.projects).toEqual([]);
    expect(again.body.entries).toEqual([]);
    expect(again.body.cursor).toBe(r.body.cursor);
  });

  it("a fresh device (cursor null) gets everything", async () => {
    const p = project();
    await sync({ projects: [p] });
    const seen: string[] = [];
    let cursor: string | null = null;
    for (;;) {
      const r = await sync({ cursor, limit: 2 });
      seen.push(...r.body.projects.map((x: any) => x.id));
      cursor = r.body.cursor;
      if (!r.body.hasMore) break;
    }
    expect(seen).toContain(p.id.toLowerCase());
  });

  it("newest updatedAt wins; ties keep the stored copy", async () => {
    const p = project({ name: "v1", updatedAt: at(T0 + 5000) });
    await sync({ projects: [p] });

    const older = await sync({ projects: [{ ...p, name: "old", updatedAt: at(T0 + 4000) }] });
    expect(older.body.ignored).toEqual([p.id.toLowerCase()]);

    const tie = await sync({ projects: [{ ...p, name: "tie" }] });
    expect(tie.body.ignored).toEqual([p.id.toLowerCase()]);

    const cursor = await head();
    const newer = await sync({ cursor, projects: [{ ...p, name: "new", updatedAt: at(T0 + 6000) }] });
    expect(newer.body.applied).toEqual([p.id.toLowerCase()]);
    expect(newer.body.projects).toEqual([lower({ ...p, name: "new", updatedAt: at(T0 + 6000) })]);
  });

  it("soft deletes sync like any other edit", async () => {
    const p = project();
    const e = entry(p.id);
    await sync({ projects: [p], entries: [e] });
    const cursor = await head();
    const del = await sync({ cursor, entries: [{ ...e, deletedAt: at(T0 + 9_000_000), updatedAt: at(T0 + 9_000_000) }] });
    expect(del.body.entries).toHaveLength(1);
    expect(del.body.entries[0].deletedAt).toBe(at(T0 + 9_000_000));
  });

  it("pages with limit and hasMore without skipping rows", async () => {
    const cursor0 = await head();
    const ps = [project(), project()];
    const es = Array.from({ length: 7 }, () => entry(ps[0].id));
    await sync({ projects: ps, entries: es });

    const seen: string[] = [];
    let cursor = cursor0;
    for (let i = 0; i < 10; i++) {
      const r = await sync({ cursor, limit: 3 });
      expect(r.body.projects.length + r.body.entries.length).toBeLessThanOrEqual(3);
      seen.push(...r.body.projects.map((x: any) => x.id), ...r.body.entries.map((x: any) => x.id));
      cursor = r.body.cursor;
      if (!r.body.hasMore) break;
    }
    expect(seen.sort()).toEqual([...ps, ...es].map((x) => x.id.toLowerCase()).sort());
  });

  it("a re-edited record comes back once, with its newest version", async () => {
    const p = project();
    const e1 = entry(p.id);
    const e2 = entry(p.id);
    const cursor = await head();
    await sync({ entries: [e1, e2] });
    await sync({ entries: [{ ...e1, note: "edited", updatedAt: at(T0 + 7_200_000) }] });
    const r = await sync({ cursor });
    expect(r.body.entries.map((x: any) => x.id)).toEqual([e2.id.toLowerCase(), e1.id.toLowerCase()]);
    expect(r.body.entries[1].note).toBe("edited");
  });

  it("treats omitted optional fields as null (Swift omits nil keys)", async () => {
    const cursor = await head();
    const { description, colorHex, deletedAt, doneAt, hourlyRate, currencyCode, ...bare } = project();
    const r = await sync({ cursor, projects: [bare] });
    expect(r.body.projects[0]).toMatchObject({ description: null, colorHex: null, deletedAt: null, doneAt: null, hourlyRate: null, currencyCode: null });
  });

  it("round-trips a project's hourly rate and currency", async () => {
    const cursor = await head();
    const p = project({ hourlyRate: 87.5, currencyCode: "GBP" });
    const r = await sync({ cursor, projects: [p] });
    expect(r.body.projects[0]).toMatchObject({ hourlyRate: 87.5, currencyCode: "GBP" });
  });

  it("rejects a bad hourly rate or currency", async () => {
    for (const over of [{ hourlyRate: -5 }, { hourlyRate: "90" }, { currencyCode: "pounds" }]) {
      const r = await sync({ projects: [project(over)] });
      expect(r.status).toBe(400);
    }
  });

  it("accepts running entries and second-precision dates", async () => {
    const cursor = await head();
    const e = entry(id(), { end: null, start: "2026-12-16T09:00:00Z", updatedAt: "2026-12-16T09:00:00+00:00" });
    const r = await sync({ cursor, entries: [e] });
    expect(r.body.entries[0]).toMatchObject({ end: null, start: "2026-12-16T09:00:00.000Z", updatedAt: "2026-12-16T09:00:00.000Z" });
  });

  it("signals when a client cursor is ahead of the server", async () => {
    const r = await sync({ cursor: "999999999" });
    expect(r.status).toBe(409);
    expect(r.body.error.code).toBe("cursor_ahead");
  });

  it("validates input", async () => {
    const p = project();
    const bad = async (body: Record<string, unknown>) => (await sync(body)).status;
    expect(await bad({ projects: [{ ...p, id: "nope" }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, name: "" }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, colorHex: "orange" }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, doneAt: "soon" }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, createdAt: 12345 }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, updatedAt: "yesterday" }] })).toBe(400);
    expect(await bad({ projects: [{ ...p, updatedAt: at(Date.now() + 3 * 86_400_000) }] })).toBe(400);
    expect(await bad({ entries: [entry(p.id, { end: at(T0 - 1) })] })).toBe(400);
    expect(await bad({ cursor: 5 })).toBe(400);
    expect(await bad({ deviceId: "" })).toBe(400);
    expect(await bad({ entries: Array.from({ length: 501 }, () => entry(p.id)) })).toBe(413);
  });
});
