# Plan: Back up the external drive `lbbackup01` to the restic S3 repo

## Context

The user wants their external USB drive included in the restic S3 backups. The
drive is currently attached: **`/Volumes/lbbackup01`**, 8 TB exFAT (`/dev/disk4s2`),
**~1.4 TB used**, Volume UUID **`F2EC3016-2007-3356-BDA0-6876935EDFC6`**, contents
`photos/ temp/ Seagate/` plus vendor/OS cruft (`System Volume Information`,
`.Spotlight-V100`, `Autorun.inf`, Seagate installers).

It is **detachable** (absent most of the time) and **large**. Confirmed decisions:
- **Scope:** the **entire volume as-is** (including cruft) — no exclude filtering.
- **How it runs:** a **separate dedicated launchd job**, on its own daily cadence,
  that runs **only when the drive is attached** (matched by UUID, wrong-disk-safe),
  writes to the **same repo**, tagged `lbbackup01`. The existing every-4h home
  backup is left untouched.

Why this is low-risk to build: the existing FDA wrapper
[zuruck-runner.c](../../scripts/zuruck-runner.c) **forwards its argv to backup.sh**
(lines 22-23, 55), so the drive job reuses the **already-FDA-granted binary** — no
second binary, no new Full Disk Access grant. `backup.sh` already has the
hardening this needs (caffeinate keeps the Mac awake through a long seed, the
runtime watchdog, stale-lock `unlock`, exit-3 tolerance). And restic `forget`
defaults to `--group-by host,paths`, so drive snapshots (paths=`/Volumes/lbbackup01`)
form their **own retention group**, independent from the home snapshots.

⚠️ **The ~1.4 TB first upload is the main cost/time item** (S3 Standard ≈ $32/mo
for the first 90 days, then ≈ $5/mo in Glacier, ≈ $1.4/mo in Deep Archive after
365 days; plus one-time PUT costs). The initial seed needs a deliberate one-time
procedure and is resumable.

## Deliverables

### 1. `scripts/backup.sh` — two small, backward-compatible flags
- **`--optional-mount <UUID>`** (present-only guard). After the env is loaded and
  before path resolution: look the UUID up with `diskutil info`. If it isn't
  currently mounted (drive detached, or a *different* disk mounted under the same
  name), log `[skip] volume <UUID> not attached — nothing to do` and **`exit 0`**
  (success). This is what makes a detachable drive safe: a scheduled run with the
  drive absent is a clean no-op, not a failure. When mounted, proceed normally.
- **`--no-excludes`** (as-is). Skip exclude-file resolution and drop
  `--exclude-caches`, so the whole volume is captured verbatim. Keep
  `--one-file-system` (keeps restic on the drive's filesystem — [backup.sh](../../scripts/backup.sh):148).
- Default behavior for the home job is unchanged (both flags off).

### 2. `scripts/install-schedule.sh` — three small, reusable additions
The installer is already parameterized by `--label`, `--every`, and `-- <args>`
([install-schedule.sh](../../scripts/install-schedule.sh):31-44). Add:
- **`--env KEY=VALUE`** (repeatable) → inject into the plist `EnvironmentVariables`
  dict (currently only PATH/HOME, lines 153-159). Used to set `MAX_RUNTIME_SECS`
  high for the drive job **without** weakening the home job's 4 h watchdog.
- **`--log PATH`** → per-job log file (currently hard-coded `LOG`, line 51), so the
  drive job logs separately from the home job.
- **`--at HOUR`** → an explicit daily calendar hour (the current loop only fires at
  multiples of `--every` from 0, lines 135-139), so the drive job can sit at 02:00
  and not collide with the home job's midnight tick.

### 3. The drive job (documented + run once to install)
Reuses the FDA runner, present-only, separate log, raised watchdog:
```sh
./scripts/install-schedule.sh \
  --label com.zuruck.backup-drive --at 2 \
  --log ~/Library/Logs/zuruck-backup-drive.log \
  --env MAX_RUNTIME_SECS=86400 \
  -- --optional-mount F2EC3016-2007-3356-BDA0-6876935EDFC6 \
     --no-excludes --forget --tag lbbackup01 /Volumes/lbbackup01
```
Daily at 02:00, only acts when the drive is attached, snapshots tagged `lbbackup01`.

### 4. Initial seed procedure (one-time, resumable) + cost note — `docs/runbook.md`
- Run the drive backup **manually**, drive attached, on the best link available,
  with the watchdog effectively off for the seed:
  `MAX_RUNTIME_SECS=0 ./scripts/backup.sh --no-excludes --tag lbbackup01 /Volumes/lbbackup01`
  (caffeinate already keeps the Mac awake). restic **resumes** from its cache +
  already-uploaded packs, so an interrupted seed just continues on rerun — it can
  span multiple sessions. Then install the scheduled job (step 3) for fast incrementals.
- Document the S3 cost/lifecycle (Standard→Glacier 90 d→Deep Archive 365 d),
  Object-Lock interaction (1.4 TB locked ~30 d), and that **restore from cold
  storage needs staging first** via [restore.sh stage](../../scripts/restore.sh).

### 5. Docs
- `docs/client-setup-guide.md` — new "External / removable drives" section (register
  a drive by UUID, the install command, present-only behavior).
- `docs/backup-strategy.md` — the cost/lifecycle note for large cold datasets.
- [README.md](../../README.md) — a command row for the drive job.

## Reuse (don't rebuild)
- **FDA runner** ([zuruck-runner.c](../../scripts/zuruck-runner.c)) — argv forwarding; same binary, same grant.
- **backup.sh hardening** — `caffeinate -imsw` (long-seed friendly), `run_with_timeout`,
  `restic unlock`, exit-3 tolerance, `--one-file-system`.
- **restic retention grouping** (`forget --group-by host,paths`) — drive snapshots
  retain independently; no `--group-by` change needed.
- **restore.sh / status.sh / recovery UI** — no changes; the `lbbackup01`-tagged
  snapshots appear automatically (tag shown in the UI and status list).

## Explicitly NOT in scope
- No change to the home backup job or its schedule.
- No new FDA wrapper / no new Full Disk Access grant.
- No CDK/cloud changes (same bucket, same lifecycle).
- Windows parity (a present-only + volume-GUID guard in `backup.ps1`) — noted as a
  future parallel, not built here.

## Verification
- **Static:** `bash -n` on both scripts.
- **Present-only:** run the drive command with the drive **ejected** →
  exits 0, logs "not attached", creates no snapshot. Re-attach → it proceeds.
- **FDA on the removable volume (canary):** run through the runner against a small
  path on the drive and confirm files are **read, not "operation not permitted"**
  (this proves the FDA grant covers `/Volumes`, like the earlier Documents canary).
  If removable access is separately gated on this macOS build, note the one-time
  "Removable Volumes" grant.
- **As-is:** `--dry-run` shows cruft (`System Volume Information`, `Autorun.inf`) is
  included; a normal run without `--no-excludes` would have skipped `.Spotlight-V100`.
- **Small end-to-end first:** seed just one subfolder to validate tag + snapshot +
  appearance in `status.sh`/recovery UI and a `restore.sh dump` round-trip, before
  committing to the full 1.4 TB seed.
- **Scheduled job:** install (step 3), `launchctl kickstart`, confirm a
  `lbbackup01`-tagged snapshot, `last exit 0`, and the separate log file.
- **Retention grouping:** `restic snapshots --group-by paths` shows the drive as its
  own group; `forget` on the drive group doesn't touch home snapshots.
