# Run in the same disposable Windows runner as the NSIS packaging step.
param([string]$MesaDir)
$ErrorActionPreference = "Stop"
if ($env:GITHUB_ACTIONS -ne "true" -or $env:RUNNER_ENVIRONMENT -ne "github-hosted") {
    throw "Run the installer and clipboard checks only on a disposable hosted runner."
}
Set-Location (Join-Path $PSScriptRoot "..")
$installer = (Resolve-Path "dist/Now-Playing-Windows-x64.exe").Path
$base = Join-Path $env:LOCALAPPDATA "Programs\Now Playing"
$app = Join-Path $base "now-playing.exe"
$uninstall = Join-Path $base "Uninstall Now Playing.exe"
$key = "HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\io.github.dp3000.nowplaying"
$shortcut = Join-Path ([Environment]::GetFolderPath("Programs")) "Now Playing.lnk"
$state = Join-Path $env:LOCALAPPDATA "io.github.dp3000.nowplaying"
$history = Join-Path $state "history.json"
$version = (Select-String -Path Cargo.toml -Pattern '^version = "([^"]+)"').Matches[0].Groups[1].Value
foreach ($path in @($base, $key, $shortcut, $state)) {
    if (Test-Path -LiteralPath $path) { throw "Use a clean runner. Already exists: $path" }
}

function Invoke-Setup([string]$Path) {
    $setup = Start-Process -FilePath $Path -ArgumentList '/S' -PassThru
    if (!$setup.WaitForExit(90000)) { throw "Setup timed out: $Path" }
    if ($setup.ExitCode -ne 0) { throw "Setup failed with code $($setup.ExitCode): $Path" }
}

function Confirm-Installation([string]$Expected) {
    if ((Get-ItemProperty -LiteralPath $key).DisplayVersion -ne $Expected) {
        throw "Incorrect installed version, expected $Expected"
    }
    foreach ($path in @($app, $uninstall, $shortcut, "$base\Now-Playing-notices.txt")) {
        if (!(Test-Path -LiteralPath $path)) { throw "Missing $path" }
    }
    if ((Get-FileHash $app).Hash -ne (Get-FileHash "target/release/now-playing.exe").Hash) {
        throw "Installed app differs from the build"
    }
}

function Test-Window {
    # Hosted VMs have no modern GPU. Supply Mesa only while testing the installed app.
    $drivers = @()
    if ($MesaDir) {
        $drivers = @(Get-ChildItem -LiteralPath $MesaDir -Filter "*.dll")
        if (!(Test-Path "$MesaDir\opengl32.dll")) { throw "Missing Mesa opengl32.dll" }
        foreach ($driver in $drivers) { Copy-Item $driver.FullName -Destination $base }
        $env:GALLIUM_DRIVER = "llvmpipe"
    }
    $timestamp = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()
    $track = @{ player="spotify"; artist="Demo"; title="Demo" }
    $data = @{ plays=@(
        @{ track=$track; seconds=40; qualified_at=1 }
        @{ track=$track; seconds=40; qualified_at=$timestamp }
    ); shared_through=0 }
    $data | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $history -Encoding utf8NoBOM
    $window = Start-Process -FilePath $app -WorkingDirectory $base -PassThru
    try {
        for ($i = 0; $i -lt 100; $i++) {
            Start-Sleep -Milliseconds 300
            $window.Refresh()
            if ($window.HasExited) { throw "Early app exit: $($window.ExitCode)" }
            # A Win32 window can accept messages before the title is set.
            # Wait for every readiness check in the same refresh cycle.
            if ($window.MainWindowHandle -ne 0 -and $window.MainWindowTitle -like "*Now Playing*" -and $window.Responding -and
                (Get-Content $history -Raw | ConvertFrom-Json).plays.Count -eq 1) { break }
        }
        $saved = Get-Content $history -Raw | ConvertFrom-Json
        if ($saved.plays.Count -ne 1 -or $saved.plays[0].qualified_at -ne $timestamp) {
            throw "First render did not prune the expired fixture"
        }
        if ($window.MainWindowTitle -notlike "*Now Playing*" -or !$window.Responding) {
            throw "Window not ready after 30s. Handle=$($window.MainWindowHandle), title='$($window.MainWindowTitle)', responding=$($window.Responding)"
        }
        if (!$window.CloseMainWindow() -or !$window.WaitForExit(15000) -or $window.ExitCode -ne 0) {
            throw "Now Playing did not exit cleanly on window close"
        }
        Write-Host "Now Playing $version rendered, pruned history and closed on request."
    } finally {
        if (!$window.HasExited) { $window.Kill(); $window.WaitForExit() }
        foreach ($driver in $drivers) { Remove-Item -LiteralPath (Join-Path $base $driver.Name) }
    }
}

function Test-Release {
    Confirm-Installation $version
    Test-Window
    Invoke-Setup $uninstall
    # The NSIS uninstaller runs a second copy from TEMP to remove itself.
    for ($i = 0; $i -lt 100; $i++) {
        if (!(Test-Path $base) -and !(Test-Path $key)) { break }
        Start-Sleep -Milliseconds 200
    }
    if ((Test-Path $base) -or (Test-Path $shortcut) -or (Test-Path $key)) {
        throw "Uninstaller left application files or registration behind"
    }
    if (!(Test-Path $history)) { throw "Uninstall removed user history" }
}

New-Item -Path $state -ItemType Directory | Out-Null
Invoke-Setup $installer
Test-Release
# Use the current binary with synthetic prior metadata for the first Windows upgrade test.
$prior = Join-Path $env:RUNNER_TEMP "Now-Playing-Prior.exe"
$compiler = "${env:ProgramFiles(x86)}\NSIS\makensis.exe"
& $compiler "/DAppVersion=0.1.0" "/DInstallerPath=$prior" packaging/windows.nsi
if ($LASTEXITCODE -ne 0) { throw "Could not build upgrade fixture" }
Invoke-Setup $prior
Confirm-Installation "0.1.0"
$before = (Get-FileHash $history).Hash
Invoke-Setup $installer
if ((Get-FileHash $history).Hash -ne $before) { throw "Upgrade changed user history" }
Test-Release
cargo +stable test --locked clipboard_fixture -- --ignored --nocapture
if ($LASTEXITCODE -ne 0) { throw "Native clipboard round trip failed" }
