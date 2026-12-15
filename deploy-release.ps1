<#
.SYNOPSIS
  One press: deploy a rehearsed release of the ERP to production.

.DESCRIPTION
  The owner, 14 Dec 2026: «ابني سكربت الضغطه الواحده». Double-click
  deploy-release.bat in C:\Projects\khaledjewels. It:

    1. asks the release's tag -- the 8 characters given after its rehearsal --
       and whether it was rehearsed GREEN on a copy of production;
    2. pulls the release's files into this folder (fast-forward only: a folder
       changed by hand stops here, nothing deployed);
    3. runs update-prod.ps1 -- the one just pulled, in a new process -- with
       -Deploy -Rehearsed: docker checked (started when stopped), images
       checked, a backup to the external drive, IMAGE_TAG written, pulled,
       migrated, restarted, verified; the rollback command printed.

  The rehearsal stays the human gate: nothing here deploys a release no one
  said was rehearsed. A rollback stays update-prod.bat -Tag <previous> -Deploy
  -Rollback.

  -Tag and -Yes (or -Answer) answer the questions without asking -- the tests'.
  What follows the named arguments is forwarded to update-prod.ps1, each
  'Name=value' or 'Switch' without its dash (BackupDir=E:\recovery).

  Written for Windows PowerShell 5.1: no syntax newer than that.
#>
# named only: what is left over goes to update-prod.ps1, never into -Answer or -Root by its place
[CmdletBinding(PositionalBinding = $false)]
param(
    [string]$Tag = '',
    [switch]$Yes,
    [string]$Answer = '',
    [string]$Root = 'C:\Projects\khaledjewels',
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Pass = @()
)

$ErrorActionPreference = 'Stop'

function Say([string]$text) { Write-Host $text }
function Fail([string]$text) { Write-Host "ABORTED: $text" -ForegroundColor Red; exit 1 }

Say '=== Deploy a rehearsed release ==='
if (-not (Test-Path $Root)) { Fail "production folder $Root not found" }
Set-Location $Root

if (-not $Tag) { $Tag = (Read-Host 'Release tag (the 8 characters given after its rehearsal)') }
$Tag = "$Tag".Trim().ToLower()
if ($Tag -notmatch '^[0-9a-f]{8}$') { Fail "'$Tag' is not a release tag: 8 characters, 0-9 and a-f" }

if (-not $Yes) {
    if (-not $Answer) { $Answer = (Read-Host "Was $Tag rehearsed GREEN on a copy of production? (yes/no)") }
    if (@('yes', 'y') -notcontains "$Answer".Trim().ToLower()) {
        Fail "deploy only a release rehearsed GREEN on a fresh backup -- nothing was changed"
    }
}

Say "[pull] the release's files into $Root..."
# its stderr said, never a stop (Windows PowerShell 5.1)
$saved = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
& git pull --ff-only
$pulled = $LASTEXITCODE
$ErrorActionPreference = $saved
if ($pulled -ne 0) {
    Fail "git pull failed -- read the lines above (a file here changed by hand?). Nothing was deployed."
}

# the pulled update-prod.ps1, in a new process: this one may be older than the release
$shell = (Get-Process -Id $PID).Path
$forward = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', (Join-Path $Root 'update-prod.ps1'),
             '-Tag', $Tag, '-Deploy', '-Rehearsed', '-Root', $Root)
foreach ($p in $Pass) {
    # 'Name=value' or 'Switch' -- given without its dash: with -File a value starting «-» is read as a parameter
    if ($p -match '^([A-Za-z]+)=(.*)$') { $forward += @("-$($Matches[1])", $Matches[2]) } else { $forward += "-$p" }
}
& $shell @forward
exit $LASTEXITCODE
