# Sync API (v1)

One Worker, one user, one secret token. Each device keeps its own local store and
calls a single endpoint to swap changes. The format is plain JSON over HTTPS, so the
Mac app and a future Windows app use it the same way.

## Basics

- Base URL: your Worker, e.g. `https://time-tracker-sync.<account>.workers.dev`
- Auth: every request except `/v1/health` sends `Authorization: Bearer <SYNC_TOKEN>`.
- Bodies are JSON (`Content-Type: application/json`).
- Records use the shared data model from the repo README: camelCase keys, dates as ISO 8601
  UTC strings with milliseconds (`2026-12-16T07:30:00.123Z`). The server also accepts dates
  without milliseconds or with an offset, and always returns the `...sssZ` form.
- UUIDs are accepted in any case and returned lowercase. Compare them case-insensitively
  (Swift's `UUID` and .NET's `Guid` both do).

## Records

```jsonc
// Project
{ "id": "UUID", "name": "Client A", "description": null /* or text */,
  "colorHex": "#FF9500" /* or null */,
  "createdAt": "2026-12-16T09:00:00.000Z", "updatedAt": "2026-12-16T09:00:00.000Z",
  "deletedAt": null /* or a date */, "doneAt": null /* set when marked done */,
  "hourlyRate": null /* or a number, e.g. 87.5 */, "currencyCode": null /* or ISO 4217, e.g. "GBP" */ }

// TimeEntry
{ "id": "UUID", "projectID": "UUID",
  "start": "2026-12-16T09:00:00.000Z", "end": null /* null while running */,
  "note": null, "updatedAt": "2026-12-16T09:00:00.000Z", "deletedAt": null }
```

Optional fields may be sent as `null` or left out; the server always returns them, as `null` when unset.

Validation (otherwise `400 invalid`): `name` 1–200 chars, `description` at most 5000 chars, `colorHex` is `#RRGGBB` or null,
`hourlyRate` is a number above 0 and at most 1,000,000 or null, `currencyCode` is three uppercase letters or null,
`note` at most 2000 chars, `end` not before `start`, `updatedAt` not more than 24 hours in
the future. The server does not check that `projectID` exists, so records may arrive in any order.

## `POST /v1/sync`

Push local changes and pull everything changed on the server since your cursor, in one call.

Request:

```jsonc
{
  "deviceId": "UUID",         // this install (TimeData.deviceID); stored for debugging
  "cursor": "1234",           // from the last response; null on first sync
  "limit": 500,               // optional, max records to return (default 500, max 1000)
  "projects": [ /* Project */ ],   // local records changed since the last sync, deleted ones too
  "entries":  [ /* TimeEntry */ ]  // at most 500 records in total per request
}
```

Response `200`:

```jsonc
{
  "cursor": "1290",        // opaque; store it and send it next time
  "hasMore": false,        // true: call again with the new cursor (and empty arrays)
  "projects": [ ... ],     // server records changed after the request's cursor
  "entries":  [ ... ],
  "applied": ["id", ...],  // pushed ids the server stored
  "ignored": ["id", ...],  // pushed ids where the server already had a same-or-newer updatedAt
  "serverTime": "2026-12-16T09:00:01.234Z"   // informational
}
```

### Merge rules

- Per `id`, the copy with the newest `updatedAt` wins. On an exact tie the server keeps what
  it already has, the same as `TimeStore.merge`.
- A delete is just an edit that sets `deletedAt` (and bumps `updatedAt`), so it wins or loses
  by the same rule.
- The pull includes records you just pushed. Merging them is harmless; if one of yours was
  `ignored`, the pull contains the newer server copy.
- "Only one running entry" is enforced by clients on merge, not by the server.

### Client loop

```text
t = now()                                   // local clock, used only for the local filter
(projects, entries) = store.changes(since: lastSyncedAt)
send in chunks of ≤ 500 records:
    resp = POST /v1/sync { deviceId, cursor, projects, entries }
    store.merge(resp.projects, resp.entries); cursor = resp.cursor
while resp.hasMore:
    resp = POST /v1/sync { deviceId, cursor, projects: [], entries: [] }
    store.merge(...); cursor = resp.cursor
save cursor; store.setLastSyncedAt(t)
```

Only save the cursor and `lastSyncedAt` after the whole loop succeeds. A failed sync is safe
to retry: pushes are idempotent and the cursor never skips records.

The cursor is a server sequence number, so device clocks only matter for `updatedAt`
comparisons, never for deciding what to download.

## `GET /v1/health`

No auth. Returns `{"ok": true}`. Useful to check the URL before asking for a token.

## Errors

Every error is `{"error": {"code": "...", "message": "..."}}`.

| Status | code | What to do |
| --- | --- | --- |
| 400 | `invalid`, `bad_json` | Bug in the client; `message` names the bad field. |
| 401 | `unauthorized` | Token missing or wrong. Ask the user to re-enter it. |
| 404 / 405 | `not_found`, `method_not_allowed` | Wrong URL or method. |
| 409 | `cursor_ahead` | The server database was recreated. Set cursor and `lastSyncedAt` to null and sync again, which re-uploads everything. |
| 413 | `too_many_changes` | More than 500 records in one request. Send smaller chunks. |
| 500 | `not_configured`, `internal` | `SYNC_TOKEN` isn't set, or a server bug. Retry later. |
