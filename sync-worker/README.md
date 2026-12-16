# Sync Worker

Cloudflare Worker + D1 database that syncs projects and time entries between devices.
Single user, protected by one secret token. The wire format is in [API.md](API.md).

## Develop

```sh
cd sync-worker
npm install
npm test               # runs the Worker and D1 locally in workerd
npm run typecheck
```

To try it by hand:

```sh
echo 'SYNC_TOKEN=dev-token' > .dev.vars
npm run db:migrate:local
npm run dev            # http://localhost:8787
curl -s -X POST localhost:8787/v1/sync -H 'Authorization: Bearer dev-token' \
  -H 'Content-Type: application/json' -d '{"deviceId":"test","cursor":null}'
```

## Deploy (one time, on your Cloudflare account)

The free Workers and D1 plans are plenty for this.

```sh
npx wrangler login
npx wrangler d1 create time-tracker-sync     # copy the database_id into wrangler.jsonc
npm run db:migrate:remote
openssl rand -base64 32 | tr -d '\n' | npx wrangler secret put SYNC_TOKEN   # keep this value
npm run deploy                               # prints the https://...workers.dev URL
```

Enter the Worker URL and the token in the app's sync settings on each device.
To rotate the token, run `wrangler secret put SYNC_TOKEN` again and update each device.

## How it works

- `projects` and `entries` tables mirror the shared data model, with dates stored as epoch ms.
- A counter in `meta` gives every accepted write a sequence number. The client's cursor is the
  last number it has seen, so a pull returns exactly what changed since then, regardless of
  device clocks.
- Writes are upserts that only replace a row when the incoming `updatedAt` is newer.
- Each push runs as a single D1 batch (one transaction).
