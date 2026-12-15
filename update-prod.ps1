<#
.SYNOPSIS
  Deploy one pinned, rehearsed release of the ERP to production -- or take the
  backup the rehearsal needs first.

.DESCRIPTION
  Production is C:\Projects\khaledjewels (docker-compose.prod.gitlab.yml +
  .env.production). A release is the 8-character tag GitLab CI builds for a
  commit on main (backend:<tag>, web:<tag>).

  Run it through update-prod.bat, next to it: a stock Windows client refuses to
  run a .ps1 directly (execution policy Restricted), and the wrapper passes
  -ExecutionPolicy Bypass. Every command this script prints is in that form.

  The protocol (docs/runbooks/release-rehearsal.md):
    1.  .\update-prod.bat -Tag <tag> -Backup
          checks both images exist, takes a backup with the database server's own
          pg_dump, and prints the rehearsal command to run on the Mac.
    2.  rehearse there; deploy only on GREEN.
    3.  .\update-prod.bat -Tag <tag> -Deploy -Rehearsed
          writes IMAGE_TAG and reads it back, pulls, migrates (a failed migration
          puts the old tag back and restarts nothing), restarts, verifies, and
          prints the rollback command.
    Rollback:  .\update-prod.bat -Tag <previous tag> -Deploy -Rollback

  A deploy reads its compose file and this script from the commit it deploys:
  it fetches, and stops before anything changes when the checkout's copies are
  not that commit's -- «git pull», then run again. A rollback is not held.

  Docker is asked first: stopped, Docker Desktop is started and waited for
  (-DockerWaitSeconds); not started, nothing changes. A deploy takes a backup of
  its own just before it migrates -- the rehearsal's may be hours old.

  One press: deploy-release.bat, next to it, asks the tag and the rehearsal,
  pulls the release's files and runs this script -- the pulled one.

  -DryRun prints every step and changes nothing.

  Written for Windows PowerShell 5.1: no syntax newer than that.
#>
param(
    [Parameter(Mandatory = $true)]
    [ValidatePattern('^[0-9a-f]{8}$')]
    [string]$Tag,
    [switch]$Backup,
    [switch]$Deploy,
    [switch]$Rehearsed,
    [switch]$Rollback,
    [switch]$DryRun,
    [string]$Root = 'C:\Projects\khaledjewels',
    [string]$BaseUrl = 'http://localhost',
    [string]$BackupDir = 'D:\yasargold-recovery',
    [int]$SettleSeconds = 90,
    [string]$DockerDesktop = 'C:\Program Files\Docker\Docker\Docker Desktop.exe',
    [int]$DockerWaitSeconds = 180
)

$ErrorActionPreference = 'Stop'
$Registry = 'registry.gitlab.com/sasalabbadi/khaledjewels'
$ComposeFile = 'docker-compose.prod.gitlab.yml'
$EnvFile = '.env.production'
$Compose = @('compose', '-f', $ComposeFile, '--env-file', $EnvFile)
# The only services a release changes. A deploy never pulls or restarts the
# database on purpose; it was also recreated by accident, because it read
# .env.production (IMAGE_TAG) -- fixed in docker-compose.prod.gitlab.yml.
$AppServices = @('backend', 'scheduler', 'nginx')
$OnWindows = ($env:OS -eq 'Windows_NT')
$Curl = 'curl'
$NullDevice = '/dev/null'
if ($OnWindows) { $Curl = 'curl.exe'; $NullDevice = 'NUL' }

function Say([string]$text) { Write-Host $text }
function Fail([string]$text) { Write-Host "ABORTED: $text" -ForegroundColor Red; exit 1 }

function Run-Docker([string[]]$arguments) {
    if ($DryRun) { Say ("  [dry-run] docker " + ($arguments -join ' ')); return 0 }
    # Shown, never returned: whatever a PowerShell function writes is part of its
    # return value, so docker's own output joined the exit code, and
    # `(Run-Docker ...) -ne 0` held the printed lines -- a migration that printed
    # (CHART-002's do) and succeeded was reported failed (15 Oct 2026, f2c5c806).
    & docker @arguments | Out-Host
    return $LASTEXITCODE
}

function Current-Tag {
    $line = Get-Content -Path $EnvFile | Where-Object { $_ -match '^IMAGE_TAG=' } | Select-Object -First 1
    if (-not $line) { return '' }
    return ($line -replace '^IMAGE_TAG=', '').Trim()
}

function Write-Tag([string]$newTag) {
    $path = (Resolve-Path $EnvFile).Path
    $text = [System.IO.File]::ReadAllText($path)
    if ($text -match '(?m)^IMAGE_TAG=.*$') {
        $text = [regex]::Replace($text, '(?m)^IMAGE_TAG=.*$', "IMAGE_TAG=$newTag")
    } else {
        $text = $text.TrimEnd("`r", "`n") + [Environment]::NewLine + "IMAGE_TAG=$newTag" + [Environment]::NewLine
    }
    if ($DryRun) { Say "  [dry-run] would set IMAGE_TAG=$newTag in $EnvFile"; return }
    [System.IO.File]::WriteAllText($path, $text, (New-Object System.Text.UTF8Encoding $false))
    $written = Current-Tag
    if ($written -ne $newTag) { Fail "$EnvFile reads IMAGE_TAG=$written after writing $newTag" }
}

function Images-Exist([string]$t) {
    if ($DryRun) {
        foreach ($name in @('backend', 'web')) { Say "  [dry-run] docker manifest inspect ${Registry}/${name}:$t" }
        Say "  images not checked (dry run)"
        return
    }
    foreach ($name in @('backend', 'web')) {
        & docker manifest inspect "${Registry}/${name}:$t" *> $null
        if ($LASTEXITCODE -ne 0) {
            Fail "image ${Registry}/${name}:$t not found. Has CI finished building it? (docker login registry.gitlab.com once if you are not logged in)"
        }
    }
    Say "  images ${Registry}/{backend,web}:$t exist"
}

# The files a deploy reads from this folder, not from the images: they must be
# the release's own (the owner, 18 Nov 2026 -- the media volume was missed
# because the checkout was fetched before the release was pushed).
$DeployFiles = @($ComposeFile, 'update-prod.ps1', 'update-prod.bat', 'deploy-release.ps1', 'deploy-release.bat')

function Deploy-Files-Are([string]$t) {
    if ($DryRun) {
        Say "  [dry-run] git fetch; git diff --quiet $t -- $($DeployFiles -join ' ')"
        Say "  deploy files not checked (dry run)"
        return
    }
    & git fetch --quiet
    if ($LASTEXITCODE -ne 0) { Fail "git fetch failed in $Root -- the release's files cannot be checked. Check the connection, then run again." }
    # stderr not redirected: in Windows PowerShell 5.1 a redirected native stderr
    # under ErrorActionPreference Stop is a terminating error, before Fail says why
    & git cat-file -e "$t^{commit}"
    if ($LASTEXITCODE -ne 0) { Fail "commit $t is not in this checkout. Has it been pushed? Run:  git pull   then run again." }
    & git diff --quiet $t -- @DeployFiles
    if ($LASTEXITCODE -ne 0) {
        $differ = (& git diff --name-only $t -- @DeployFiles) -join ', '
        Fail "these files here are not $t's: $differ`n  Run:  git pull   then run again."
    }
    Say "  deploy files are ${t}'s ($($DeployFiles -join ', '))"
}

function Docker-Ready {
    if ($DryRun) { Say '  [dry-run] docker info'; Say '  docker not checked (dry run)'; return }
    # its stderr said, never a stop: a stopped engine writes there (Windows PowerShell 5.1)
    $saved = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        & docker info *> $null
        if ($LASTEXITCODE -eq 0) { Say '  docker is running'; return }
        # a deploy once failed at its pull on a stopped engine (the owner pasted «Docker Desktop
        # engine not running»): started here and waited for, once
        if ($DockerDesktop -and (Test-Path -LiteralPath $DockerDesktop)) {
            Say "  docker is not running -- starting Docker Desktop, waiting up to $DockerWaitSeconds s..."
            Start-Process -FilePath $DockerDesktop | Out-Null
            $deadline = (Get-Date).AddSeconds($DockerWaitSeconds)
            while ((Get-Date) -lt $deadline) {
                Start-Sleep -Seconds 2
                & docker info *> $null
                if ($LASTEXITCODE -eq 0) { Say '  docker is running'; return }
            }
        }
    } finally {
        $ErrorActionPreference = $saved
    }
    Fail "Docker is not running. Start Docker Desktop, wait for 'Engine running', then run again. Nothing was changed."
}

function Take-Backup([string]$t) {
    # Backups go to the external drive (the owner's choice, 29 Sep 2026), never
    # the production disk: if it is not connected, stop -- do not fall back.
    if (-not (Test-Path -LiteralPath $BackupDir -PathType Container)) {
        Fail "backup folder $BackupDir not found -- is the external drive connected? Nothing was dumped."
    }
    $stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
    $name = "pre-$t-$stamp.dump"
    $db = 'yasargold-db'
    if ($DryRun) {
        Say "  [dry-run] docker exec $db pg_dump -Fc -f /tmp/$name  ->  $(Join-Path $BackupDir $name)"
        return $name
    }
    $user = (& docker exec $db printenv POSTGRES_USER).Trim()
    $dbname = (& docker exec $db printenv POSTGRES_DB).Trim()
    if (-not $user -or -not $dbname) { Fail "could not read POSTGRES_USER / POSTGRES_DB from $db" }
    & docker exec $db pg_dump -U $user -Fc -f "/tmp/$name" $dbname | Out-Host
    if ($LASTEXITCODE -ne 0) { Fail 'pg_dump failed' }
    $target = Join-Path $BackupDir $name
    & docker cp "${db}:/tmp/$name" $target | Out-Host
    if ($LASTEXITCODE -ne 0) { Fail 'copying the dump out of the container failed' }
    & docker exec $db rm -f "/tmp/$name" | Out-Null
    $file = Get-Item -LiteralPath $target
    $head = New-Object byte[] 5
    $stream = [System.IO.File]::OpenRead($file.FullName)
    try { [void]$stream.Read($head, 0, 5) } finally { $stream.Close() }
    if ([System.Text.Encoding]::ASCII.GetString($head) -ne 'PGDMP') {
        Fail "$target is not a PostgreSQL dump -- do not rehearse or deploy on it"
    }
    Say ("  backup: {0} ({1:N1} MB)" -f $file.FullName, ($file.Length / 1MB))
    return $name
}

function Http-Status([string]$url) {
    $code = & $Curl -s -o $NullDevice -w '%{http_code}' $url
    return "$code".Trim()
}

# ----------------------------------------------------------------------
if (-not (Test-Path $Root)) { Fail "production folder $Root not found" }
Set-Location $Root
if (-not (Test-Path $ComposeFile)) { Fail "$ComposeFile not found in $Root" }
if (-not (Test-Path $EnvFile)) { Fail "$EnvFile not found in $Root" }
if ($Backup -eq $Deploy) { Fail 'choose exactly one of -Backup or -Deploy' }

$current = Current-Tag
Say "production runs: $current    requested: $Tag"

if ($Backup) {
    Say '[0/2] checking docker...'
    Docker-Ready
    Say '[1/2] checking the release images...'
    Images-Exist $Tag
    Say '[2/2] backing up with the database server''s own pg_dump...'
    $name = Take-Backup $Tag
    if ($DryRun) { exit 0 }
    Say ''
    Say 'Next -- on the Mac, with this file copied to ~/Downloads:'
    Say "  python backend/tools/rehearse_release.py --backup ~/Downloads/$name --baseline $current --release $Tag"
    Say 'Only if the report is GREEN:'
    Say "  .\update-prod.bat -Tag $Tag -Deploy -Rehearsed"
    exit 0
}

# ---------------------------------------------------------------- deploy
if (-not ($Rehearsed -or $Rollback)) {
    Fail "a release is deployed only after a GREEN rehearsal on a fresh backup:`n  .\update-prod.bat -Tag $Tag -Backup   (then rehearse on the Mac)`n  .\update-prod.bat -Tag $Tag -Deploy -Rehearsed"
}
if ($Tag -eq $current) { Fail "production already runs $Tag" }

if (-not $Rollback) {
    Say "[0/8] checking this folder's deploy files against $Tag..."
    Deploy-Files-Are $Tag
}

Say '[1/8] checking docker...'
Docker-Ready

Say '[2/8] checking the release images...'
Images-Exist $Tag

if (-not $Rollback) {
    # the database as it is just before this release migrates it -- the rehearsal's backup may be hours old
    Say '[3/8] backing up before migrating (the external drive)...'
    [void](Take-Backup $Tag)
}

Say "[4/8] writing IMAGE_TAG=$Tag (and reading it back)..."
Write-Tag $Tag
if (-not $DryRun) { Set-Content -Path '.previous-image-tag' -Value $current }

Say '[5/8] pulling the app images (never the database)...'
if ((Run-Docker ($Compose + @('pull') + $AppServices)) -ne 0) {
    Write-Tag $current
    Fail "pull failed -- IMAGE_TAG put back to $current, nothing restarted"
}

Say '[6/8] migrating the database before anything restarts...'
if ((Run-Docker ($Compose + @('run', '--rm', 'backend', 'bash', '-c', 'cd /app/backend && alembic upgrade head'))) -ne 0) {
    Write-Tag $current
    Fail "migration failed -- IMAGE_TAG put back to $current; the previous version is still running. Read the error above."
}
Run-Docker ($Compose + @('run', '--rm', 'backend', 'bash', '-c', 'cd /app/backend && alembic current')) | Out-Null

Say '[7/8] restarting the app services on the new images (the database keeps running)...'
if ((Run-Docker ($Compose + @('up', '-d', '--force-recreate') + $AppServices)) -ne 0) {
    Fail "services did not start. Roll back with:  .\update-prod.bat -Tag $current -Deploy -Rollback"
}

Say '[8/8] verifying...'
if ($DryRun) { Say '  [dry-run] would check the running image tags, then the /api answers'; exit 0 }
# No healthcheck guards the backend: nginx answers 502 until gunicorn is up.
# Wait for it (up to -SettleSeconds) rather than guess how long a boot takes.
$deadline = (Get-Date).AddSeconds($SettleSeconds)
$setup = Http-Status "$BaseUrl/api/auth/check-setup"
while ($setup -ne '200' -and (Get-Date) -lt $deadline) {
    Start-Sleep -Seconds 1
    $setup = Http-Status "$BaseUrl/api/auth/check-setup"
}
$running = & docker @($Compose + @('images', '--format', 'json')) | Out-String
$ok = $true
foreach ($svc in @('yasargold-backend', 'yasargold-scheduler', 'yasargold-nginx')) {
    if ($running -notmatch ('"ContainerName"\s*:\s*"' + $svc + '"[^}]*"Tag"\s*:\s*"' + $Tag + '"')) {
        Say "  $svc is NOT on $Tag"; $ok = $false
    }
}
# Asked again while it gets no answer (000) or a booting backend (502): on
# 1 Oct 2026 check-setup answered 200 and this, asked once, a dropped 000 --
# a sound release reported as unverified. A real answer is never retried: a 200
# here means /api is open without a session, and is reported at once.
$anon = Http-Status "$BaseUrl/api/invoices"
while (@('000', '502') -contains $anon -and (Get-Date) -lt $deadline.AddSeconds($SettleSeconds)) {
    Start-Sleep -Seconds 1
    $anon = Http-Status "$BaseUrl/api/invoices"
}
Say "  /api/auth/check-setup -> $setup (expect 200)"
Say "  /api/invoices without a session -> $anon (expect 401)"
if ($setup -ne '200' -or $anon -ne '401') { $ok = $false }
& docker logs yasargold-scheduler --tail 10

Say ''
Say "rollback, if ever needed:  .\update-prod.bat -Tag $current -Deploy -Rollback"
if (-not $ok) { Fail "the release is running but did not verify -- read the lines above; roll back if in doubt" }
Say "production now runs $Tag. Reload the app in every browser (Ctrl+Shift+R)."
exit 0
