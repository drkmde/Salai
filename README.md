# Salai

A menu bar app that makes dated, complete backups of a local DaVinci Resolve
project library into a cloud-synced folder. Backups only happen while Resolve is closed.

## Build and install (one time)

1. Open **Terminal** and go to this folder:
   `cd ~/Downloads/Salai` (or wherever you unzipped it)
2. Run: `./build.sh --install`
3. Three stacked squares appear in the menu bar and Settings opens.

If it complains about the Xcode licence, run `sudo xcodebuild -license accept` once.
If it says it can't find `xcrun` or the SDK, run `sudo xcode-select -s /Applications/Xcode.app`.

## Setup

- **DaVinci Resolve library**: your local library folder: the one that *contains*
  a `Resolve Projects` folder (not `Resolve Projects` itself). In Resolve:
  Project Manager → right-click the library → Reveal in Finder.
  Settings shows a ✓ when the folder looks right.
  Keep it OUT of Dropbox / Google Drive / iCloud.
- **Back up to**: a folder inside your cloud drive, e.g. `Dropbox/Resolve Backups`.
  Use a dedicated folder for this.
- Turn on **Open at login** (this works best when the app is in /Applications).

## How it behaves

| When | What happens |
|---|---|
| Resolve is open | Paused. Back Up Now is disabled. |
| Resolve quits | About 30 s later: check → back up if anything changed |
| App starts / login | Same check (catches anything missed) |
| Back Up Now | Always makes a backup (unless Resolve is open) |

Each backup looks like this:

```
2026-12-15_0833_LATEST/
├── My Library/            ← your library folder, exactly as it was
│   └── Resolve Projects/…
├── checksums.md5          ← only if MD5 is switched on
└── .resolvebackup.json    ← Salai's record (hidden)
```

How it's made:
1. Copies the library into a hidden `.resolvebackup-inprogress-…` folder
2. Checks every file against the original (SHA-256, plus MD5 if switched on)
3. Renames it to `2026-12-15_0833_LATEST` and removes `_LATEST` from the previous one
4. Deletes the oldest backups beyond your "keep" number

You can restore without Salai: **copy** (don't move) the `My Library` folder out of
the backup onto a local drive, then connect it in Resolve. Moving it out of the cloud
folder would delete that backup from the cloud.

(Backups made before v1.3 are the library folder itself, with no outer folder.
Salai still restores and verifies those.)

Only folders containing the app's `.resolvebackup.json` marker are ever deleted.
Anything else you put in the backup folder is never touched.

## The menu bar panel

Click the icon to open the panel:
- **Status card** with a live countdown after Resolve quits, plus **Skip Timer, Start Now**
- **Back Up Now**: always makes a fresh backup
- **Big switches**: Automatic backups on/off, MD5 checksums on/off
- Restore, Backups folder, Settings, Log

Click anywhere else or press Esc to close it.

## MD5 checksums (optional, off by default)

Every backup is always verified with SHA-256. With MD5 switched on, each file is also
checked with MD5, and a standard `checksums.md5` file is written into the backup.
You can check that file with other tools, e.g. `md5sum -c checksums.md5`
(md5sum comes with Homebrew's `coreutils`) or DIT offload software.

To re-check a backup at any time: **Restore → pick a backup → Verify**.

## Restore

Menu → **Restore a Backup…** → pick one → choose a local folder.
It copies the backup there as `<Library> (restored 2026-12-09_1430)`.
It always comes out in the layout Resolve expects:

```
<Library> (restored 2026-12-09_1430)/      ← connect Resolve to this folder
└── Resolve Projects/
    └── Users/…/Projects/…
```

Then in Resolve: Project Manager → add/connect a project library → choose that folder.
(Backups made while Salai was pointed at `Resolve Projects` itself are wrapped
in a library folder automatically when restored.)

Don't open a backup directly from the cloud folder in Resolve: Resolve would
start editing it there.

## Log

Menu → **View Log**, or `~/Library/Logs/Salai.log`.

## About the name

Salai was Leonardo da Vinci's apprentice, known for copying his master's style.

## Menu bar icon

| Icon | Meaning |
|---|---|
| Three squares | Up to date / waiting |
| Squares cycling red, green and blue | Backing up |
| Green with a tick, fading out | Backup finished |
| Greyed out | Paused (Resolve open, or paused by you) |
| Squares + ! | Last backup failed, see the menu |
| Squares + ? | Not set up |

Note: internally the backups still use `.resolvebackup.json` markers (from the
working name). Don't change `markerAppID` in `BackupEngine.swift`, or existing
backups won't be recognised.
