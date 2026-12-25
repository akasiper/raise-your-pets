$ErrorActionPreference = "Stop"
$Root = Split-Path -Parent $MyInvocation.MyCommand.Path
Write-Host "== Java -> Luau =="
& (Join-Path $Root "Java/compile.ps1")
Write-Host "== Luau -> Luau =="
& (Join-Path $Root "Luau/compile.ps1")
Write-Host "Merged into game/output without overwriting sibling language files."
Write-Host "Python is Open Cloud / Discord ops and does not compile into game/output."
