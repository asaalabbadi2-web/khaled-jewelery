"""update-prod.ps1 deploys only a rehearsed release, and never half of one.

The script runs on the production machine (Windows PowerShell 5.1). These tests
run it under PowerShell 7 against a fake `docker` and a fake `curl` that record
every call and answer as the test says, in a scratch folder standing in for
C:\\Projects\\khaledjewels -- so each rule is proven without touching Docker:

- no -Rehearsed, no deploy; the same tag twice, no deploy
- a missing image stops everything before anything changes
- IMAGE_TAG is written and read back (on 29 Sep 2026 an edit that was never
  saved redeployed the old version while looking like a deploy)
- a failed migration puts the old tag back and restarts nothing
- a release that does not verify (401 / 200, image tags) is reported, not hidden
- -DryRun changes nothing; -Rollback needs no rehearsal
- -Backup dumps with the database server's own pg_dump and prints the
  rehearsal command
- a deploy reads its compose file and its own script from the commit it
  deploys: a checkout behind it stops before anything changes, and says
  «git pull» (the owner, 18 Nov 2026: the media volume missed on 18 Nov
  because the checkout was fetched before the push)

Skipped where pwsh is not installed.

Run:
    python -m pytest tests/test_update_prod_script.py -v
"""
import os
import pathlib
import shutil
import stat
import subprocess
import textwrap

import pytest

SCRIPT = pathlib.Path(__file__).resolve().parents[2] / 'update-prod.ps1'
PWSH = shutil.which('pwsh')
pytestmark = pytest.mark.skipif(PWSH is None, reason='PowerShell (pwsh) is not installed')

FAKE_DOCKER = textwrap.dedent(r'''
    #!/bin/bash
    echo "$*" >> "$FAKE_LOG"
    args="$*"
    case "$args" in
      info)
        # Docker Desktop stopped: down until it is started (the fake desktop leaves its mark)
        if [ -n "$FAKE_DOCKER_DOWN" ] && [ ! -f "$FAKE_LOG.desktop" ]; then exit 1; fi
        exit 0 ;;
      "manifest inspect "*)
        tag="${args##*:}"
        for t in $FAKE_TAGS; do [ "$t" = "$tag" ] && exit 0; done
        exit 1 ;;
      *" pull backend scheduler nginx") [ -n "$FAKE_PULL_OUTPUT" ] && echo "$FAKE_PULL_OUTPUT"; exit "${FAKE_PULL_EXIT:-0}" ;;
      *"alembic upgrade head"*) [ -n "$FAKE_MIGRATE_OUTPUT" ] && echo "$FAKE_MIGRATE_OUTPUT"; exit "${FAKE_MIGRATE_EXIT:-0}" ;;
      *"alembic current"*) echo "20260925_settlement_reason_limits (head)"; exit 0 ;;
      *" up -d --force-recreate backend scheduler nginx") exit "${FAKE_UP_EXIT:-0}" ;;
      *" images --format json")
        tag=$(grep '^IMAGE_TAG=' .env.production | cut -d= -f2)
        echo "[{\"ContainerName\":\"yasargold-backend\",\"Tag\":\"$tag\"},{\"ContainerName\":\"yasargold-scheduler\",\"Tag\":\"$tag\"},{\"ContainerName\":\"yasargold-nginx\",\"Tag\":\"$tag\"}]"
        exit 0 ;;
      "exec yasargold-db printenv POSTGRES_USER") echo "yasargold"; exit 0 ;;
      "exec yasargold-db printenv POSTGRES_DB") echo "yasargold_db"; exit 0 ;;
      "exec yasargold-db pg_dump "*) exit 0 ;;
      "cp yasargold-db:"*) printf "${FAKE_DUMP_BYTES:-PGDMP-fake}" > "$3"; exit 0 ;;
      "exec yasargold-db rm "*) exit 0 ;;
      "logs "*) echo "scheduler started"; exit 0 ;;
    esac
    echo "fake docker: unexpected call: $args" >&2
    exit 97
''').lstrip()

FAKE_CURL = textwrap.dedent(r'''
    #!/bin/bash
    url="${@: -1}"
    case "$url" in
      */api/auth/check-setup)
        # a backend still booting: nginx answers 502 for the first FAKE_BOOT_CALLS calls
        n=$(( $(cat "$FAKE_LOG.curl" 2>/dev/null || echo 0) + 1 )); echo "$n" > "$FAKE_LOG.curl"
        if [ "$n" -le "${FAKE_BOOT_CALLS:-0}" ]; then printf "502"; else printf "${FAKE_SETUP_CODE:-200}"; fi ;;
      */api/invoices)
        # a connection dropped while the containers settle: 000 for the first FAKE_ANON_DROPS calls
        m=$(( $(cat "$FAKE_LOG.anon" 2>/dev/null || echo 0) + 1 )); echo "$m" > "$FAKE_LOG.anon"
        if [ "$m" -le "${FAKE_ANON_DROPS:-0}" ]; then printf "000"; else printf "${FAKE_ANON_CODE:-401}"; fi ;;
      *) printf "404" ;;
    esac
''').lstrip()


FAKE_GIT = textwrap.dedent(r'''
    #!/bin/bash
    echo "$*" >> "$FAKE_LOG.git"
    case "$1" in
      fetch) exit "${FAKE_GIT_FETCH_EXIT:-0}" ;;
      pull) exit "${FAKE_GIT_PULL_EXIT:-0}" ;;
      cat-file) [ "${FAKE_GIT_HAS_COMMIT:-1}" = "1" ] && exit 0 || exit 1 ;;
      diff)
        if [ "${FAKE_GIT_DIFFERS:-}" != "" ]; then
          case "$*" in *--name-only*) printf "%s\n" $FAKE_GIT_DIFFERS; exit 0 ;; esac
          exit 1
        fi
        exit 0 ;;
    esac
    echo "fake git: unexpected call: $*" >&2
    exit 97
''').lstrip()


@pytest.fixture
def prod(tmp_path):
    root = tmp_path / 'khaledjewels'
    root.mkdir()
    (root / 'docker-compose.prod.gitlab.yml').write_text('services: {}\n')
    (root / '.env.production').write_text('POSTGRES_USER=yasargold\nIMAGE_TAG=98ea5220\nJWT_SECRET_KEY=x\n')
    bin_dir = tmp_path / 'bin'
    bin_dir.mkdir()
    for name, body in (('docker', FAKE_DOCKER), ('curl', FAKE_CURL), ('git', FAKE_GIT)):
        path = bin_dir / name
        path.write_text(body)
        path.chmod(path.stat().st_mode | stat.S_IEXEC)
    log = tmp_path / 'docker.log'
    log.write_text('')
    recovery = tmp_path / 'recovery'   # stands in for the external drive, D:\\yasargold-recovery
    recovery.mkdir()

    def run(*args, **env):
        environ = dict(os.environ, PATH=f'{bin_dir}{os.pathsep}{os.environ["PATH"]}', FAKE_LOG=str(log),
                       FAKE_TAGS='98ea5220 99e86008 11111111')
        environ.update(env)  # a test may override any of the above, FAKE_TAGS included
        if '-BackupDir' not in args:
            args = (*args, '-BackupDir', str(recovery))
        result = subprocess.run([PWSH, '-NoProfile', '-File', str(SCRIPT), *args, '-Root', str(root),
                                 '-BaseUrl', 'http://prod.test', '-SettleSeconds', '8'],
                                capture_output=True, text=True, env=environ, timeout=120)
        calls = [line for line in log.read_text().splitlines() if line]
        return result, calls

    def tag():
        return next(line.split('=', 1)[1] for line in (root / '.env.production').read_text().splitlines()
                    if line.startswith('IMAGE_TAG='))

    def git_calls():
        path = pathlib.Path(f'{log}.git')
        return [line for line in path.read_text().splitlines() if line] if path.exists() else []

    run.root, run.tag, run.recovery, run.git = root, tag, recovery, git_calls
    return run


def test_a_release_is_not_deployed_without_a_rehearsal(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy')
    assert result.returncode != 0 and 'rehearsal' in result.stdout
    assert prod.tag() == '98ea5220' and calls == []


def test_the_same_tag_twice_is_refused(prod):
    result, calls = prod('-Tag', '98ea5220', '-Deploy', '-Rehearsed')
    assert result.returncode != 0 and 'already runs' in result.stdout
    assert calls == []


def test_a_malformed_tag_is_refused(prod):
    result, _ = prod('-Tag', 'latest', '-Deploy', '-Rehearsed')
    assert result.returncode != 0
    assert prod.tag() == '98ea5220'


def test_a_rehearsed_release_deploys_in_order_and_verifies(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed')
    assert result.returncode == 0, result.stdout + result.stderr
    assert prod.tag() == '99e86008'
    assert (prod.root / '.previous-image-tag').read_text().strip() == '98ea5220'
    env = (prod.root / '.env.production').read_text()
    assert 'POSTGRES_USER=yasargold' in env and 'JWT_SECRET_KEY=x' in env, 'other lines must survive'
    order = [next(k for k, c in enumerate(calls) if key in c) for key in (
        'manifest inspect registry.gitlab.com/sasalabbadi/khaledjewels/backend:99e86008',
        ' pull backend scheduler nginx', 'alembic upgrade head', 'up -d --force-recreate backend scheduler nginx',
        'images --format json')]
    assert order == sorted(order), calls
    assert 'production now runs 99e86008' in result.stdout
    assert '-Tag 98ea5220 -Deploy -Rollback' in result.stdout


def test_a_missing_image_stops_everything_before_anything_changes(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_TAGS='98ea5220')
    assert result.returncode != 0 and 'not found' in result.stdout
    assert prod.tag() == '98ea5220'
    assert not any(' pull ' in c or 'up -d' in c for c in calls)


def test_a_failed_migration_puts_the_old_tag_back_and_restarts_nothing(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_MIGRATE_EXIT='1')
    assert result.returncode != 0 and 'migration failed' in result.stdout
    assert prod.tag() == '98ea5220'
    assert not any('up -d' in c for c in calls)


def test_a_migration_that_prints_and_succeeds_is_a_success(prod):
    """A migration that writes to stdout -- CHART-002's print the roles they map
    -- and exits 0 is a success. Run-Docker returned docker's output with its
    exit code, so `(Run-Docker ...) -ne 0` held an array of the printed lines and
    a successful migration was reported failed: on 15 Oct 2026 f2c5c806's
    deploy ABORTED after migrating, IMAGE_TAG put back, «always lately»."""
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed',
                         FAKE_MIGRATE_OUTPUT='[gold_roles] roles mapped [\'gold_inventory_new\']',
                         FAKE_PULL_OUTPUT='Pulled backend')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'migration failed' not in result.stdout
    assert '[gold_roles] roles mapped' in result.stdout, 'what docker prints is still shown'
    assert prod.tag() == '99e86008'
    assert any('up -d --force-recreate' in c for c in calls)


def test_a_migration_that_prints_and_fails_is_still_a_failure(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed',
                         FAKE_MIGRATE_OUTPUT='Traceback (most recent call last):', FAKE_MIGRATE_EXIT='1')
    assert result.returncode != 0 and 'migration failed' in result.stdout
    assert prod.tag() == '98ea5220'
    assert not any('up -d' in c for c in calls)


def test_a_release_that_does_not_verify_is_reported(prod):
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_ANON_CODE='200')
    assert result.returncode != 0 and 'did not verify' in result.stdout


def test_a_dry_run_changes_nothing(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', '-DryRun')
    assert result.returncode == 0, result.stdout + result.stderr
    assert prod.tag() == '98ea5220' and calls == []
    assert not (prod.root / '.previous-image-tag').exists()
    assert 'not checked' in result.stdout and ' exist' not in result.stdout, \
        'a dry run checks no image, so it must not say they exist'


def test_every_command_it_prints_goes_through_the_bat_wrapper(prod):
    """A stock Windows client refuses to run a .ps1 directly (execution policy
    Restricted); update-prod.bat passes -ExecutionPolicy Bypass. The commands the
    script prints are pasted as they are -- a rollback under pressure among them --
    so each must be the form that runs. On 29 Sep 2026 the first real backup
    printed `.\\update-prod.ps1 -Tag 2d0b1e37 -Deploy -Rehearsed`."""
    backup, _ = prod('-Tag', '99e86008', '-Backup')
    refused, _ = prod('-Tag', '99e86008', '-Deploy')
    down, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_UP_EXIT='1')
    prod.root.joinpath('.env.production').write_text('IMAGE_TAG=98ea5220\n')
    deployed, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed')
    printed = backup.stdout + refused.stdout + down.stdout + deployed.stdout
    assert '.\\update-prod.ps1' not in printed, printed
    assert '.\\update-prod.bat -Tag 99e86008 -Deploy -Rehearsed' in backup.stdout
    assert '.\\update-prod.bat -Tag 99e86008 -Backup' in refused.stdout
    assert '.\\update-prod.bat -Tag 98ea5220 -Deploy -Rollback' in down.stdout, down.stdout
    assert '.\\update-prod.bat -Tag 98ea5220 -Deploy -Rollback' in deployed.stdout


def test_a_rollback_needs_no_rehearsal(prod):
    result, _ = prod('-Tag', '11111111', '-Deploy', '-Rollback')
    assert result.returncode == 0, result.stdout + result.stderr
    assert prod.tag() == '11111111'


def test_a_backup_uses_the_servers_own_pg_dump_and_prints_the_rehearsal(prod):
    result, calls = prod('-Tag', '99e86008', '-Backup')
    assert result.returncode == 0, result.stdout + result.stderr
    assert any(c.startswith('exec yasargold-db pg_dump -U yasargold -Fc') and c.endswith('yasargold_db')
               for c in calls), calls
    dumps = list(prod.recovery.glob('pre-99e86008-*.dump'))
    assert len(dumps) == 1 and dumps[0].read_bytes().startswith(b'PGDMP')
    assert not (prod.root / 'backups').exists(), 'backups go to the external drive, not the production folder'
    assert '--baseline 98ea5220 --release 99e86008' in result.stdout
    assert prod.tag() == '98ea5220', 'a backup never changes the running tag'


def test_a_deploy_never_pulls_or_restarts_the_database(prod):
    """The database changes only on purpose, never as a side effect of an app
    deploy: `postgres:16` is a moving tag, so pulling every image could replace
    the server with a build nobody rehearsed. (The recreation seen on 29 Sep
    2026 had a second cause, the database reading IMAGE_TAG through env_file --
    tests/test_production_compose.py.)"""
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed')
    assert result.returncode == 0, result.stdout + result.stderr
    moves = [c for c in calls if ' pull' in c or ' up ' in c]
    assert moves and all(c.endswith('backend scheduler nginx') for c in moves), moves


def test_verification_waits_for_a_backend_that_is_still_booting(prod):
    """No healthcheck guards the backend: right after a restart nginx answers 502
    until gunicorn is up. A fixed 5-second wait reported a sound release as broken
    -- an invitation to roll back for nothing. It retries until 200 or the limit."""
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_BOOT_CALLS='3')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'check-setup -> 200' in result.stdout


def test_a_dropped_connection_on_the_second_check_is_retried(prod):
    """1 Oct 2026, f7980c20: check-setup answered 200, then /api/invoices answered
    000 -- a connection dropped while the containers settled -- and the script,
    which asked it once, reported a sound release as unverified. It retries that
    check too, until it answers or the limit passes."""
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_ANON_DROPS='2')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'invoices without a session -> 401' in result.stdout


def test_a_backend_that_never_comes_up_is_reported(prod):
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_BOOT_CALLS='999')
    assert result.returncode != 0 and 'did not verify' in result.stdout
    assert 'check-setup -> 502' in result.stdout


def test_a_backup_with_the_external_drive_missing_stops_before_dumping(prod, tmp_path):
    """Backups go to the external drive (D:\\yasargold-recovery, the owner's
    choice, 29 Sep 2026). Unplugged, the script says so and dumps nothing --
    it never falls back to the production disk."""
    result, calls = prod('-Tag', '99e86008', '-Backup', '-BackupDir', str(tmp_path / 'unplugged'))
    assert result.returncode != 0 and 'external drive' in result.stdout
    assert not any('pg_dump' in c for c in calls)


def test_a_copy_that_is_not_a_postgres_dump_is_refused(prod):
    result, _ = prod('-Tag', '99e86008', '-Backup', FAKE_DUMP_BYTES='garbage')
    assert result.returncode != 0 and 'not a PostgreSQL dump' in result.stdout


# ── the deploy files are the commit's (the owner, 18 Nov 2026) ─────────────

DEPLOY_FILES = ('docker-compose.prod.gitlab.yml', 'update-prod.ps1', 'update-prod.bat')


def test_a_deploy_reads_its_files_from_the_commit_it_deploys(prod):
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed')
    assert result.returncode == 0, result.stdout + result.stderr
    git = prod.git()
    assert git[0].startswith('fetch'), git
    assert any(c.startswith('diff --quiet 99e86008 --') and all(f in c for f in DEPLOY_FILES) for c in git), git
    assert 'deploy files are 99e86008' in result.stdout


def test_a_checkout_behind_the_release_stops_before_anything_changes(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed',
                         FAKE_GIT_DIFFERS='docker-compose.prod.gitlab.yml')
    assert result.returncode != 0
    assert 'git pull' in result.stdout and 'docker-compose.prod.gitlab.yml' in result.stdout, result.stdout
    assert prod.tag() == '98ea5220' and calls == [], 'not even the images were asked'


def test_a_release_whose_commit_is_not_fetched_is_refused(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_GIT_HAS_COMMIT='0')
    assert result.returncode != 0 and '99e86008' in result.stdout and 'git pull' in result.stdout
    assert prod.tag() == '98ea5220' and calls == []


def test_a_fetch_that_fails_is_refused(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', FAKE_GIT_FETCH_EXIT='128')
    assert result.returncode != 0 and 'git fetch' in result.stdout
    assert prod.tag() == '98ea5220' and calls == []


def test_a_rollback_is_never_held_by_the_checkout(prod):
    """A rollback goes back to an older release: the checkout is newer than it by design."""
    result, _ = prod('-Tag', '11111111', '-Deploy', '-Rollback', FAKE_GIT_DIFFERS='update-prod.ps1')
    assert result.returncode == 0, result.stdout + result.stderr
    assert prod.git() == []


def test_a_dry_run_says_the_check_and_fetches_nothing(prod):
    result, _ = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', '-DryRun')
    assert result.returncode == 0, result.stdout + result.stderr
    assert prod.git() == [] and 'deploy files not checked (dry run)' in result.stdout


# ── one press (the owner, 14 Dec 2026: «ابني سكربت الضغطه الواحده») ─────────
# deploy-release.bat, double-clicked: deploy-release.ps1 asks the tag and the rehearsal, pulls the
# release's files, then runs update-prod.ps1 in a new process -- the pulled one. update-prod.ps1 checks
# Docker first and starts Docker Desktop when it is stopped (an earlier deploy failed at its pull on a
# stopped engine), and takes a backup of its own just before it migrates.

RELEASE = pathlib.Path(__file__).resolve().parents[2] / 'deploy-release.ps1'
RELEASE_BAT = pathlib.Path(__file__).resolve().parents[2] / 'deploy-release.bat'


def _desktop(tmp_path, log):
    """A stand-in for Docker Desktop: started, it leaves its mark and the engine answers."""
    path = tmp_path / 'docker-desktop'
    path.write_text(f'#!/bin/bash\ntouch "{log}.desktop"\n')
    path.chmod(path.stat().st_mode | stat.S_IEXEC)
    return path


def test_docker_stopped_is_started_and_the_deploy_goes_on(prod, tmp_path):
    desktop = _desktop(tmp_path, tmp_path / 'docker.log')
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', '-DockerDesktop', str(desktop),
                         '-DockerWaitSeconds', '20', FAKE_DOCKER_DOWN='1')
    assert result.returncode == 0, result.stdout + result.stderr
    assert 'starting Docker Desktop' in result.stdout
    assert prod.tag() == '99e86008'


def test_docker_stopped_and_not_started_changes_nothing(prod, tmp_path):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', '-DockerDesktop',
                         str(tmp_path / 'no-such-desktop'), FAKE_DOCKER_DOWN='1')
    assert result.returncode != 0 and 'Docker is not running' in result.stdout
    assert prod.tag() == '98ea5220'
    assert not any('manifest' in c or ' pull' in c or 'pg_dump' in c for c in calls), calls


def test_a_deploy_backs_up_just_before_it_migrates(prod):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed')
    assert result.returncode == 0, result.stdout + result.stderr
    dumps = list(prod.recovery.glob('pre-99e86008-*.dump'))
    assert len(dumps) == 1 and dumps[0].read_bytes().startswith(b'PGDMP')
    dump = next(k for k, c in enumerate(calls) if 'pg_dump' in c)
    migrate = next(k for k, c in enumerate(calls) if 'alembic upgrade head' in c)
    written = next(k for k, c in enumerate(calls) if ' pull backend' in c)
    assert dump < written < migrate, calls


def test_a_deploy_with_the_external_drive_unplugged_changes_nothing(prod, tmp_path):
    result, calls = prod('-Tag', '99e86008', '-Deploy', '-Rehearsed', '-BackupDir', str(tmp_path / 'unplugged'))
    assert result.returncode != 0 and 'external drive' in result.stdout
    assert prod.tag() == '98ea5220'
    assert not any(' pull' in c or 'alembic' in c for c in calls), calls


def test_a_rollback_takes_no_backup(prod):
    result, calls = prod('-Tag', '11111111', '-Deploy', '-Rollback')
    assert result.returncode == 0, result.stdout + result.stderr
    assert not any('pg_dump' in c for c in calls)


def _press(prod, tmp_path, *args, **env):
    """deploy-release.ps1 as the double click runs it, the release's update-prod.ps1 in the folder."""
    shutil.copy(SCRIPT, prod.root / 'update-prod.ps1')
    log = tmp_path / 'docker.log'
    environ = dict(os.environ, PATH=f'{tmp_path / "bin"}{os.pathsep}{os.environ["PATH"]}', FAKE_LOG=str(log),
                   FAKE_TAGS='98ea5220 99e86008 11111111')
    environ.update(env)
    result = subprocess.run([PWSH, '-NoProfile', '-File', str(RELEASE), *args, '-Root', str(prod.root),
                             f'BackupDir={prod.recovery}', 'BaseUrl=http://prod.test', 'SettleSeconds=8'],
                            capture_output=True, text=True, env=environ, timeout=180)
    return result, [line for line in log.read_text().splitlines() if line]


def test_one_press_pulls_the_release_then_deploys_it(prod, tmp_path):
    result, calls = _press(prod, tmp_path, '-Tag', '99e86008', '-Yes')
    assert result.returncode == 0, result.stdout + result.stderr
    git = prod.git()
    assert git and git[0] == 'pull --ff-only', git
    assert prod.tag() == '99e86008'
    assert 'production now runs 99e86008' in result.stdout


def test_one_press_without_the_rehearsal_said_deploys_nothing(prod, tmp_path):
    result, calls = _press(prod, tmp_path, '-Tag', '99e86008', '-Answer', 'no')
    assert result.returncode != 0 and 'rehears' in result.stdout
    assert prod.tag() == '98ea5220' and prod.git() == [] and calls == []


def test_one_press_whose_pull_fails_deploys_nothing(prod, tmp_path):
    result, calls = _press(prod, tmp_path, '-Tag', '99e86008', '-Yes', FAKE_GIT_PULL_EXIT='1')
    assert result.returncode != 0 and 'git pull' in result.stdout
    assert prod.tag() == '98ea5220' and calls == []


def test_one_press_refuses_a_malformed_tag(prod, tmp_path):
    result, calls = _press(prod, tmp_path, '-Tag', 'latest', '-Yes')
    assert result.returncode != 0
    assert prod.tag() == '98ea5220' and prod.git() == [] and calls == []


def test_the_double_click_is_one_line_and_waits_to_be_read():
    """cmd reads a batch file as it runs it: a pull that changes it mid-run would run half of two files.
    One line is read whole before it runs; «pause» keeps the window to be read."""
    lines = [l for l in RELEASE_BAT.read_text().splitlines()
             if l.strip() and not l.lstrip().lstrip('@').upper().startswith('REM')]
    assert len(lines) == 1, lines
    assert 'deploy-release.ps1' in lines[0] and '-ExecutionPolicy Bypass' in lines[0] and 'pause' in lines[0]


def test_the_scripts_code_is_ascii_for_windows_powershell_5():
    """Windows PowerShell 5.1 reads a script with no BOM in the machine's code page: a letter outside
    ASCII in its code -- «نعم», a «» -- comes out as other characters, and some of those are quotes to
    it. Words in comments are read and skipped; the code itself stays ASCII."""
    import re
    found = []
    for path in (SCRIPT, RELEASE):
        text = re.sub(r'<#.*?#>', lambda m: '\n' * m.group(0).count('\n'), path.read_text(encoding='utf-8'), flags=re.S)
        for n, line in enumerate(text.split('\n'), 1):
            code = '' if line.strip().startswith('#') else line.split(' #')[0]
            if any(ord(c) > 127 for c in code):
                found.append(f'{path.name}:{n}: {code.strip()}')
    assert not found, '\n'.join(found)
