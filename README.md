# Time Tracker

A macOS menu bar app for tracking time on projects. Click the clock in the menu bar, pick a
project, then Start / Pause as needed and Finish to mark it done. The menu bar shows the
selected project and its all-time total, plus what you've earned on it when the project has an
hourly rate (set it when editing the project). The timer pauses when the Mac sleeps, and
after idle time (default 5 min without input) it asks whether to remove it. Breakdowns, manual time, export,
projects and settings live in the Edit window.

Data is stored locally first (`~/Library/Application Support/TimeTracker/data.json`) and
synced across devices through a small Cloudflare Worker (see `sync-worker/`).

## Hubstaff

A project can be linked to a Hubstaff project (Edit Project → Hubstaff project). Starting,
switching, pausing (including on sleep) or finishing a linked project does the same in the
Hubstaff desktop app on that Mac, through the `HubstaffCLI` tool inside `Hubstaff.app`
(Hubstaff's "scripted control", beta). The first command makes Hubstaff ask for permission:
choose **Always allow** (also in Hubstaff's preferences). Links live in UserDefaults on each
Mac and aren't synced; a timer started on another device doesn't start Hubstaff. The
Settings tab can turn it off and shows Hubstaff's status and any error. Hubstaff is started
hidden when needed (no `--autostart`), and if a command brings it to the front, focus goes
back to the app you were in (and Hubstaff is hidden again if it was hidden before).

## Install

Download the latest `TimeTracker-N` artifact from the
[Build macOS app](../../actions/workflows/build.yml) workflow, unzip it and move
`Time Tracker.app` to Applications. It is ad-hoc signed, so the first time
right-click it and choose **Open** (or run `xattr -dr com.apple.quarantine "/Applications/Time Tracker.app"`).

## Develop

Requires macOS 13+ and Xcode 15+ (or the Swift 5.9+ toolchain).

```sh
open Package.swift          # edit and run in Xcode (scheme: TimeTracker)
swift test                  # core tests
./scripts/bundle.sh         # builds build/Time Tracker.app
```

## Layout

| Path | What |
| --- | --- |
| `Sources/TimeTrackerCore/Models.swift` | `Project`, `TimeEntry`, `TimeData`, JSON coding (`TimeJSON`) |
| `Sources/TimeTrackerCore/TimeStore.swift` | Local store: mutations, save/load, sync helpers (`changes(since:)`, `merge`) |
| `Sources/TimeTracker/AppModel.swift` | `ObservableObject` the views use; wraps `TimeStore` |
| `Sources/TimeTracker/MenuBar.swift` | Menu bar label and dropdown |
| `Sources/TimeTrackerCore/Reports.swift` | Day/week/month totals, configurable week end (`WeekSettings`), CSV export |
| `Sources/TimeTracker/MainWindowView.swift` | Edit window: project sidebar, sheets |
| `Sources/TimeTracker/MainWindow/` | Report (breakdown + entries), entry and project editors, export, settings |
| `Sources/TimeTrackerCore/Hubstaff.swift` | Parses `HubstaffCLI` output; decides when to start/stop Hubstaff |
| `Sources/TimeTracker/HubstaffController.swift` | Runs `HubstaffCLI`; per-Mac links from projects to Hubstaff projects |
| `sync-worker/` | Cloudflare Worker + D1 sync server |

## Data model and sync rules

Shared by the Mac app, the sync Worker, and any future Windows app.

- **Project**: `id` (UUID), `name`, `description` (optional), `colorHex` (optional `#RRGGBB`), `createdAt`, `updatedAt`, `deletedAt` (optional), `doneAt` (optional; set when marked done), `hourlyRate` (optional number above 0), `currencyCode` (optional ISO 4217, e.g. `GBP`; unset means the device's currency).
- **TimeEntry**: `id` (UUID), `projectID`, `start`, `end` (null while running), `note` (optional), `updatedAt`, `deletedAt` (optional).
- JSON keys are camelCase. Dates are ISO 8601 UTC strings with milliseconds, e.g. `2026-12-16T07:30:00.123Z`.
- Every change bumps `updatedAt`. On merge, the record with the newest `updatedAt` wins per `id`.
- Deletes are soft (`deletedAt` set) so they sync; deleted records are hidden in the UI.
  Removing a project keeps its entries, so totals and exports still include them.
- Done projects (`doneAt` set) are hidden from the dropdown but still shown in the Edit window, totals and exports.
- `selectedProjectID`/`selectedAt` in `TimeData` are this device's dropdown selection and are never synced.
- Only one entry may be running. If a merge produces two, the one with the latest
  `start` keeps running and the other is ended at that start time.
- Each install has a random `deviceID` in `TimeData`; `lastSyncedAt` records the last successful sync.
