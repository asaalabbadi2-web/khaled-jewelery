# Runbook — Release rehearsal: prove a release on a copy of production before it ships

**Applies to:** every ERP production release (`docker-compose.prod.gitlab.yml`, pinned `IMAGE_TAG`)
**Tool:** `backend/tools/rehearse_release.py` (+ `backend/tools/rehearse_probe.py`) · judgement pinned by `backend/tests/test_rehearse_release.py`
**Rule:** nothing is tried on production. A release ships only with a GREEN rehearsal made on the backup taken just before the deploy.
**See also:** `local-staging.md` (synthetic seeded scenarios for the commerce↔ERP seam — a different job), `disaster-recovery.md`

---

## When

After CI has built the images for the commit to ship, and right after the pre-deploy backup is taken — before `IMAGE_TAG` changes on the server.

## Run

```bash
python backend/tools/rehearse_release.py \
  --backup  ~/Downloads/yasargold-backup-<timestamp>.zip \
  --baseline <IMAGE_TAG production runs now> \
  --release  <commit to ship> \
  --report   rehearsal-<commit>.md
```

`--release WORKTREE` rehearses uncommitted work; a path rehearses any backend directory. About five minutes on the 28 Sep 2026 data. Exit status: 0 green, 1 red, 2 could not run.

- `--user <username>` signs the sweeps in as that person on both sides. Use it when the release changes someone's type: `--role` picks the first account of a type, and after ADR-110's migration no «manager» is left.
- `--rollback-downgrade <revision>` rehearses the rollback the release documents. A copy of the migrated database is downgraded to `<revision>` with the release's code, and then the baseline boots on it; the nights stay on the migrated copy. Use it only for a release in the table below.

## Deploy — `update-prod.ps1` on the server

Once: copy `update-prod.ps1` and `update-prod.bat` into `C:\Projects\khaledjewels`, and run `docker login registry.gitlab.com` (the credentials are then stored; the script holds no token).

```powershell
cd C:\Projects\khaledjewels
.\update-prod.bat -Tag <8-char tag> -Backup              # images exist? then a backup with the server's own pg_dump
# the dump lands on the external drive: D:\yasargold-recovery\pre-<tag>-<time>.dump
# copy it to the Mac and run the rehearsal the script prints
.\update-prod.bat -Tag <8-char tag> -Deploy -Rehearsed   # only on GREEN
.\update-prod.bat -Tag <previous tag> -Deploy -Rollback  # if ever needed; the script prints it
```

`-Deploy` refuses without `-Rehearsed`, refuses the tag already running, stops before any change if an image is missing, writes `IMAGE_TAG` and reads it back, migrates before anything restarts (a failed migration puts the old tag back and restarts nothing), then checks the running image tags, `401` for an anonymous `/api/invoices` and `200` for `/api/auth/check-setup`. `-DryRun` prints every step and changes nothing. Backups go to the external drive `D:\yasargold-recovery` (`-BackupDir`; the owner's choice, 29 Sep 2026), never the production disk: if the drive is not connected the script stops before dumping, and a copy that does not start with `PGDMP` is refused. Proven against a fake `docker` by `backend/tests/test_update_prod_script.py` (16 tests; the rehearsal gate, the tag restore and the boot wait witnessed red by breaking them). Every command it prints is the `.bat` form: a stock Windows client refuses to run a `.ps1` directly. It pulls and restarts `backend`, `scheduler` and `nginx` only — never the database: `postgres:16` is a moving tag. The database was still recreated by both deploys of 29 Sep 2026 — it read `.env.production` whole, so each new `IMAGE_TAG` changed its environment; `db` and `nginx` no longer read that file (`tests/test_production_compose.py`). Verification waits for the backend (up to `-SettleSeconds`, default 90) instead of a fixed pause.

**The deploy files are the release's (the owner, 18 Nov 2026).**
- `-Deploy -Rehearsed` starts with `git fetch`, then compares this folder's `docker-compose.prod.gitlab.yml`, `update-prod.ps1` and `update-prod.bat` with those of the commit it deploys.
- If they differ, or the commit is not there, it stops before anything changes and says `git pull`.
- The 18 Nov deploy missed the photos' volume because the checkout was fetched before the release was pushed.
- `-Rollback` is not held: it goes back to an older release, so the checkout is newer than it by design.
- `-DryRun` says the check and fetches nothing.
- Proven against a fake `git` in the same test file; the real `git` commands were checked in a scratch repository.

**Releases whose rollback needs a downgrade first.** The old code cannot read what their migration writes, so going back means: downgrade, then `-Rollback`.

| Release (first tag that carries it) | Why | Before `-Deploy -Rollback` to an older tag |
|---|---|---|
| ADR-110 user types (`a71b8e5c`, migration `20261204_owner_type`) | «saleh» becomes `owner`, a type the old code does not know: rolled back unmigrated, he is refused on 179 routes (rehearsal of 4 Dec 2026) | while the new tag still runs (its image holds the migration): `docker compose -f docker-compose.prod.gitlab.yml --env-file .env.production run --rm backend bash -c "cd /app/backend && alembic downgrade 20261203_safe_row_voucher"` -- he is a manager again and the numbering column is gone; rehearsed: the old code then answers him exactly as before the migration. Without it, `admin` still holds everything in the old code and can set him back by hand. |
| Receiving turned on in 2026 (ADR-087 amendment of 7 Dec 2026; migration `20261207_receiving_pause_days`) | the old code still receives (it reads `settings.receiving_from`) but has no switch to turn it off, no pause from 24 Dec, and no guard at the close: a receipt waiting for its invoice on 31 Dec would stay in 2026's archive with no way to its cash, and nothing would say so | nothing to downgrade: the migration adds one column with its default, which the old code does not name (not rehearsed on the old code). Before rolling back, list the receipts waiting: `docker compose -f docker-compose.prod.gitlab.yml --env-file .env.production run --rm -v "${PWD}\scripts:/sql:ro" backend bash -c 'PGPASSWORD=$POSTGRES_PASSWORD psql -h db -U $POSTGRES_USER -d $POSTGRES_DB -v ON_ERROR_STOP=1 -f /sql/receipts_waiting.sql'`; complete each, or cancel its receipt, while this release runs. To turn receiving off on the old code: `docker compose -f docker-compose.prod.gitlab.yml --env-file .env.production run --rm -v "${PWD}\scripts:/sql:ro" backend bash -c 'PGPASSWORD=$POSTGRES_PASSWORD psql -h db -U $POSTGRES_USER -d $POSTGRES_DB -v ON_ERROR_STOP=1 -f /sql/receiving_off.sql'` -- it writes nothing (`UPDATE 0`) while one waits. Both rehearsed on a copy of 7 Dec 2026. The 2027 transition is run only from a tag that carries this release. |

The CI job `deploy-production` is manual only: a runner registered one day must not turn a push into a deploy.

### One press — `deploy-release.bat` (14 Dec 2026)

The owner asked for this on 14 Dec 2026: «ابني سكربت الضغطه الواحده». The automatic runner was not brought back. A deploy stays a human step, taken after a GREEN rehearsal.

**After a GREEN rehearsal:** double-click `deploy-release.bat` in `C:\Projects\khaledjewels`. It:
1. asks the release's tag (the 8 characters given after the rehearsal);
2. asks whether it was rehearsed GREEN — `yes`, or it stops and changes nothing;
3. runs `git pull --ff-only`, which brings the release's own files. A file changed by hand here stops it, and nothing is deployed;
4. runs the pulled `update-prod.ps1` in a new process, with `-Deploy -Rehearsed`.

The window stays open until a key is pressed, so the result can be read.

**What `update-prod.ps1` does more (for every deploy and backup):**
- **Docker first.** If it is stopped, Docker Desktop is started and waited for (up to 3 minutes). If it never comes up, nothing is changed. An earlier deploy failed at its pull on a stopped engine.
- **A backup of its own** to the external drive, just before the migration. The rehearsal's backup may be hours old. With the drive unplugged, the deploy stops before anything changes. A rollback takes none.

**Once, before the first press:** run `git pull` in `C:\Projects\khaledjewels`, so the folder has `deploy-release.bat` and `deploy-release.ps1`. From then on, every press pulls them too.

**Why one line in the `.bat`:** cmd reads a batch file while it runs it, and the pull may change it. One line is read whole before it runs.

**Why the scripts' code is ASCII:** Windows PowerShell 5.1 reads them in the machine's code page. Words in other letters stay in comments.

**Proof:** `backend/tests/test_update_prod_script.py`. It covers:
- Docker started, or nothing changed;
- the backup taken before the migration, the drive unplugged, and a rollback taking none;
- the press pulling then deploying, refusing an unrehearsed release, a failed pull and a malformed tag;
- the `.bat` kept to one line;
- the code kept ASCII.

The 8 new tests were red before the change.

## Restart policy — every container comes back on its own

`docker-compose.prod.gitlab.yml` gives every service `restart: unless-stopped` (RESTART-001). Containers created before that carry no policy; apply it once, without recreating anything:

```powershell
docker update --restart unless-stopped yasargold-db yasargold-backend yasargold-scheduler yasargold-nginx
docker inspect -f "{{.Name}} {{.HostConfig.RestartPolicy.Name}}" yasargold-db yasargold-backend yasargold-scheduler yasargold-nginx
```

It only helps if Docker Desktop itself starts: *Settings → General → Start Docker Desktop when you sign in*, and the machine signs in after a reboot.

## Automatic backups — `copy-backups.ps1` on the server

The app writes `yasargold-backup-<UTC stamp>.zip` every night at 02:00 (Asia/Riyadh) into the Docker volume behind `/data/backups` and keeps the last 7. A Windows scheduled task copies each one to the external drive:

```powershell
# once (as the user Docker Desktop runs under):
powershell -NoProfile -ExecutionPolicy Bypass -File C:\Projects\khaledjewels\copy-backups.ps1 -Install
Start-ScheduledTask -TaskName yasargold-backup-copy          # run it now
Get-ScheduledTaskInfo -TaskName yasargold-backup-copy        # LastTaskResult 0 = success
Get-Content C:\Projects\khaledjewels\logs\backup-copy.log -Tail 20
```

Daily at 03:15 into `D:\yasargold-recovery\auto`: each copy is checked (a zip whose `database.dump` starts with `PGDMP`) before it takes its name; 30 days are kept, never fewer than the newest 7. The run fails — `LastTaskResult` 1 and a `PROBLEM:` line in the log — if the drive is missing, Docker is unreachable, an archive is broken, or the newest backup is more than 26 hours old. `backend/tests/test_copy_backups_script.py` (7).

## What it does — all on the Mac, hermetic

1. Restores the backup into scratch databases (the oldest `pg_restore` that can read it), then `ANALYZE` — production has planner statistics, a fresh restore does not.
2. Exports both versions with `git archive` (never checks out over the working tree) and runs them with no `.env`, `BYPASS_AUTH_FOR_DEVELOPMENT=0`, and outbound HTTP pointed at a closed port: no price fetched, nothing uploaded, nobody called.
3. **Control:** the baseline answers every `/api` GET, as the shop's manager, on two identical copies. Routes that answer differently there are noise (clock, database name) and are named and set aside.
4. **Release:** `alembic upgrade head` on the second copy exactly as the deploy does, boot, the same requests. Every status change is named.
5. **Security:** every `/api` route must refuse an anonymous request unless listed in `api_auth_guard.PUBLIC_API_ROUTES`.
6. **Rollback:** the baseline must boot on the migrated copy and answer as before — rolling back is then just the previous tag.
7. **Nights:** the nightly jobs (`safebox_reconciliation`, `books_invariants`) run twice; the financial tables are fingerprinted around each night. After the first night nothing may change.

## Reading the report

- **GREEN** → deploy the same tag, unchanged.
- **RED** → no deploy. Each reason is named: a route whose status changed, an open route, a failed migration or boot, a job that is not idempotent.
- A status change the release *intends* (a route that used to fail now answers) is accepted only by name: `--accept /api/route` — and the report says so.
- **Body changes on a stable route** are not red; they are the review list. Read them before deciding.
- **Slowest routes** are listed; on 28 Sep 2026 `/api/journal-entries/posted` took ~40 s.

## Limits

- It cannot click through the app; the Flutter tests and `tests/test_frontend_sends_session.py` cover the client.
- It cannot see what production writes after the backup was taken.
- It sweeps GET only: writes are exercised by the nightly jobs and by the test suite, not here.

## Known issues

- **Duration varies — from about 5 minutes to about an hour.** In the slow runs each probe process spent 7–15 minutes *outside* its requests (the routes themselves summed to about 60 s). No lock wait was seen and the machine was not busy; the cause is not found yet. The report now prints each sweep's split (import / sign-in / requests) so the next slow run shows where the time goes. The verdict is unaffected: it is made from the recorded answers, not from time.
- **Fixed:** the control and the rollback sweeps wrote to the same file (`label=` now keeps them apart). Comparisons were never affected — each sweep was read as soon as it was written.

## Traps it already handles (learned 2026-09-28)

| Trap | What went wrong | What the tool does |
|---|---|---|
| `backend/.env` sets `BYPASS_AUTH_FOR_DEVELOPMENT=1` | tokenless requests served as admin — every 401 check lies | runs every version without `.env`, bypass off |
| Copied data trips the idle-session timeout | every token rejected with `session_expired` | refreshes `session_activity` in the scratch copies only |
| A per-request `signal.alarm` | cannot cancel a query already on the server; it kept running and stalled the rest (33 min instead of 5) | `PGOPTIONS=-c statement_timeout` — Postgres cancels cleanly |
| Live gold-price fetches | answers differ between identical runs | hermetic proxy + the control sweep |
| A 17-written archive vs a 16 server | `transaction_timeout` errors | picks the reader, treats only that error as benign |

## First runs — 2026-09-28, backup `lastBUp.dump`

| Rehearsal | Result |
|---|---|
| production (`98ea522`) against itself | 🟢 GREEN — 0 status changes (noise check) |
| `98ea522` → working tree (books invariants + deny-by-default guard) | 🟢 GREEN — schema `20260925_settlement_reason_limits` → `20260928_rf_subject`, 0 open routes, 0 status changes, both nights left the financial tables unchanged |
| a planted fault (`GET /api/suppliers` raises) | 🔴 RED — `/api/suppliers: 200 → 500` |
