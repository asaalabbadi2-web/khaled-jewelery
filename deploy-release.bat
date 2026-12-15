@REM One press: double-click to deploy a rehearsed release (deploy-release.ps1 asks the tag). Kept to one line: cmd reads a batch file as it runs it, and the pull may change this one.
@powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0deploy-release.ps1" %* & pause
