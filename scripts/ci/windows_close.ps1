# Copyright © 2026 & onwards, Alessandro Di Ronza <ales.drnz@gmail.com>.
# All rights reserved.
# Use of this source code is governed by BSD 3-Clause license that can be found in the LICENSE file.
#
# Closes a Windows app built from test_app/lib/windows_close_entry.dart by
# its window and reads its exit code: a crash of a plugin while the engine
# goes is silent to the user, and to `flutter test`, which ends the app
# without closing it. Once with nothing used of the package, once while a
# track plays with the media session on, once while an entry waits for the
# network.
#
#   pwsh scripts/ci/windows_close.ps1 <app.exe> <track>
param(
  [Parameter(Mandatory)][string]$App,
  [Parameter(Mandatory)][string]$Track
)
$ErrorActionPreference = 'Stop'
$App = (Resolve-Path $App).Path
$Track = (Resolve-Path $Track).Path
$failed = 0

function Test-Close([string[]]$More) {
  $ready = Join-Path ([IO.Path]::GetTempPath()) "mak_close_$([guid]::NewGuid()).txt"
  $app = Start-Process -FilePath $App -PassThru -ArgumentList (
    @($ready) + $More | ForEach-Object { "`"$_`"" })
  $null = $app.Handle  # without it ExitCode stays empty
  try {
    $until = (Get-Date).AddSeconds(60)
    while (-not $app.HasExited -and (Get-Date) -lt $until) {
      $app.Refresh()
      if ((Test-Path $ready) -and (Get-Item $ready).Length -gt 0 -and
          $app.MainWindowHandle -ne 0) { break }
      Start-Sleep -Milliseconds 100
    }
    $state = if (Test-Path $ready) { Get-Content -Raw $ready } else { 'never ready' }
    if ($app.HasExited) { return "the app ended before it was closed, $state" }
    if ($state -ne 'ready') { return "the app did not start: $state" }
    if (-not $app.CloseMainWindow()) { return 'the window took no close' }
    if (-not $app.WaitForExit(30000)) { return 'still running 30 s after the close' }
    if ($app.ExitCode -ne 0) { return 'exit code 0x{0:x8}' -f $app.ExitCode }
    return $null
  } finally {
    if (-not $app.HasExited) { $app.Kill() }
    Remove-Item -Force -ErrorAction SilentlyContinue $ready
  }
}

$cases = [ordered]@{
  'closed with nothing used' = @()
  'closed while it plays, with the media session on' = @($Track)
  # Port 1 of the loopback refuses the connection at once.
  'closed while it waits for the network' = @('http://127.0.0.1:1/a.flac')
}
foreach ($name in $cases.Keys) {
  $problem = Test-Close $cases[$name]
  if ($problem) {
    Write-Output "::error title=Windows close::${name}: $problem"
    $failed++
  } else {
    Write-Output "ok   $name"
  }
}
exit $failed
