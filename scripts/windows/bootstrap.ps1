# Errand on Windows: check the tools, test the Rust core, build errand_ffi.dll, test the C# binding
# and the C# app code.
#
#   powershell -ExecutionPolicy Bypass -File scripts\windows\bootstrap.ps1
#
# Windows PowerShell 5.1 compatible. No administrator rights, no system settings changed: everything it
# writes is under core\target and apps\windows\{.tools,Generated,TestResults,*\bin,*\obj} (all ignored by
# git), plus the usual per-user cargo, rustup and NuGet caches.
# This file is ASCII only on purpose: PowerShell 5.1 reads files without a BOM in the system code page.

$ErrorActionPreference = 'Continue'

$Root = (Resolve-Path (Join-Path $PSScriptRoot '..\..')).Path
$Core = Join-Path $Root 'core'
$Win = Join-Path $Root 'apps\windows'
$Target = Join-Path $Core 'target'
$Logs = Join-Path $Target 'bootstrap-logs'
$Dll = Join-Path $Target 'debug\errand_ffi.dll'
$Generated = Join-Path $Win 'Generated'
$Results = Join-Path $Win 'TestResults'
# Keep in step with scripts/csharp-binding-smoke.sh.
$BindgenTag = 'v0.11.1+v0.31.0'
$BindgenCs = Join-Path $Win '.tools\bin\uniffi-bindgen-cs.exe'

$TestProjects = @('Errand.Core.Tests', 'Errand.App.Tests')

$script:Steps = @()
$script:Info = @()
$script:Failures = @()

function Add-Step([string]$Name, [string]$Status, [string]$Detail) {
    $script:Steps += ('{0,-5} {1,-24} {2}' -f $Status, $Name, $Detail)
}

# Runs a program, shows its output and keeps it in a log. Returns the exit code.
function Invoke-Logged([string]$Log, [string]$Dir, [string]$Exe, [string[]]$Arguments) {
    Write-Host ''
    Write-Host "==> $Exe $($Arguments -join ' ')"
    $path = Join-Path $Logs $Log
    Push-Location $Dir
    try {
        $global:LASTEXITCODE = -1
        & $Exe @Arguments 2>&1 | ForEach-Object { "$_" } | Tee-Object -FilePath $path | Out-Host
        return $global:LASTEXITCODE
    } finally {
        Pop-Location
    }
}

# First line a program prints, or $null when it is missing or fails.
function Get-Version([string]$Exe, [string[]]$Arguments) {
    if (-not (Get-Command $Exe -ErrorAction SilentlyContinue)) { return $null }
    $global:LASTEXITCODE = -1
    $out = @(& $Exe @Arguments 2>$null)
    if ($global:LASTEXITCODE -ne 0 -or $out.Count -eq 0) { return $null }
    return "$($out[0])".Trim()
}

# Runs one C# test project and adds its own step to the summary.
# Directory.Build.props already points ErrandNativeDir at core\target\debug.
# Counts come from the .trx file: the console summary is translated on a Chinese Windows.
function Invoke-DotnetTest([string]$Project) {
    $step = "dotnet $Project"
    $log = "dotnet-$Project.log"
    $trx = Join-Path $Results "$Project.trx"
    if (Test-Path $trx) { Remove-Item $trx -Force }
    $code = Invoke-Logged $log $Win 'dotnet' @('test', $Project, '--results-directory', $Results, '--logger', "trx;LogFileName=$Project.trx")
    if (-not (Test-Path $trx)) {
        Add-Step $step 'FAIL' "no test results, see $log (exit $code)"
        return
    }
    $run = ([xml](Get-Content $trx -Raw -Encoding UTF8)).TestRun
    $counters = $run.ResultSummary.Counters
    foreach ($r in @($run.Results.UnitTestResult)) {
        if ($r.outcome -eq 'Failed') { $script:Failures += "${step}: $($r.testName)" }
    }
    $status = 'FAIL'
    if ($code -eq 0 -and [int]$counters.passed -gt 0) { $status = 'OK' }
    Add-Step $step $status "$($counters.passed) passed, $($counters.failed) failed, $($counters.total) total (exit $code)"
}

function Invoke-Bootstrap {
    $missing = @()

    # ---- tools ----
    $os = (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion')
    $script:Info += "Windows     $($os.DisplayVersion) build $($os.CurrentBuildNumber).$($os.UBR) $env:PROCESSOR_ARCHITECTURE"
    $script:Info += "PowerShell  $($PSVersionTable.PSVersion)"

    $git = Get-Version 'git' @('--version')
    if ($git) {
        $commit = Get-Version 'git' @('-C', $Root, 'log', '-1', '--format=%h %cd', '--date=short')
        $script:Info += "Git         $git (repo at $commit)"
    } else { $missing += 'Git for Windows: https://git-scm.com/download/win' }

    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    $vc = $null
    $net = $null
    if (Test-Path $vswhere) {
        $vcTools = 'Microsoft.VisualStudio.Component.VC.Tools.x86.x64'
        if ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64') { $vcTools = 'Microsoft.VisualStudio.Component.VC.Tools.ARM64' }
        $vc = Get-Version $vswhere @('-latest', '-products', '*', '-requires', $vcTools, '-property', 'catalog_productDisplayVersion')
        $net = Get-Version $vswhere @('-latest', '-products', '*', '-requiresAny', '-requires', 'Microsoft.VisualStudio.Workload.ManagedDesktop', 'Microsoft.VisualStudio.Workload.ManagedDesktopBuildTools', '-property', 'catalog_productDisplayVersion')
    }
    if ($vc) { $script:Info += "VS C++      $vc" }
    else { $missing += 'Visual Studio 2022 with the workload "Desktop development with C++"' }
    # The tests below run without it; the WinUI app will need it.
    if ($net) { $script:Info += "VS .NET     $net" }
    else { $script:Info += 'VS .NET     NOT FOUND: add the workload ".NET desktop development" (needed later, not by this script)' }

    if (Get-Command rustup -ErrorAction SilentlyContinue) {
        Write-Host '==> rustup: installing the toolchain pinned in core\rust-toolchain.toml if it is missing'
        Push-Location $Core
        try {
            & rustup show active-toolchain 2>&1 | ForEach-Object { "$_" } | Out-Host
            $rustc = Get-Version 'rustc' @('--version')
            $toolchain = Get-Version 'rustup' @('show', 'active-toolchain')
        } finally { Pop-Location }
        if ($rustc) { $script:Info += "Rust        $rustc [$toolchain]" }
        else { $missing += 'Rust: rustup is there but "rustc --version" fails inside core (network?)' }
        if ($toolchain -and $toolchain -notmatch 'windows-msvc') {
            $missing += "Rust with the MSVC toolchain (this one is $toolchain): rustup set default-host x86_64-pc-windows-msvc"
        }
    } else { $missing += 'Rust: https://rustup.rs (default options)' }

    $sdk = $null
    if (Get-Command dotnet -ErrorAction SilentlyContinue) {
        $sdk = @(& dotnet --list-sdks 2>$null) | Where-Object { $_ -match '^11\.' } | Select-Object -Last 1
    }
    if ($sdk) { $script:Info += ".NET SDK    $sdk" }
    else { $missing += '.NET 11 SDK: https://dotnet.microsoft.com/download/dotnet/11.0' }

    if ($missing.Count -gt 0) {
        Add-Step 'tools' 'FAIL' "$($missing.Count) missing, nothing was built"
        foreach ($m in $missing) { $script:Failures += "missing: $m" }
        return
    }
    Add-Step 'tools' 'OK' ''

    # ---- cargo test ----
    $code = Invoke-Logged 'cargo-test.log' $Core 'cargo' @('test', '--workspace', '--no-fail-fast')
    $passed = 0; $failed = 0; $ignored = 0
    foreach ($line in (Get-Content (Join-Path $Logs 'cargo-test.log'))) {
        if ($line -match '^test result: .* (\d+) passed; (\d+) failed; (\d+) ignored') {
            $passed += [int]$Matches[1]; $failed += [int]$Matches[2]; $ignored += [int]$Matches[3]
        } elseif ($line -match '^test .* FAILED$' -or $line -match '^error') {
            $script:Failures += "cargo: $line"
        }
    }
    $status = 'FAIL'
    if ($code -eq 0 -and $passed -gt 0) { $status = 'OK' }
    Add-Step 'cargo test' $status "$passed passed, $failed failed, $ignored ignored (exit $code)"

    # ---- errand_ffi.dll ----
    # A leftover from an earlier run must not pass for this build.
    if (Test-Path $Dll) { Remove-Item $Dll -Force }
    $code = Invoke-Logged 'cargo-build.log' $Core 'cargo' @('build', '-p', 'errand-ffi')
    if ($code -ne 0 -or -not (Test-Path $Dll)) {
        Add-Step 'errand_ffi.dll' 'FAIL' "exit $code, looked for $Dll"
        Add-Step 'C# bindings' 'SKIP' ''
        foreach ($p in $TestProjects) { Add-Step "dotnet $p" 'SKIP' '' }
        return
    }
    Add-Step 'errand_ffi.dll' 'OK' "$([math]::Round((Get-Item $Dll).Length / 1MB, 1)) MB"

    # ---- C# bindings (generated, not in git) ----
    $have = $null
    if (Test-Path $BindgenCs) { $have = Get-Version $BindgenCs @('--version') }
    if (-not $have -or -not $have.Contains($BindgenTag.Substring(1))) {
        $code = Invoke-Logged 'bindgen-install.log' $Core 'cargo' @('install', '--locked', '--force', '--root', (Join-Path $Win '.tools'),
            '--git', 'https://github.com/NordSecurity/uniffi-bindgen-cs', '--tag', $BindgenTag, 'uniffi-bindgen-cs')
    }
    if (Test-Path $Generated) { Remove-Item $Generated -Recurse -Force }
    New-Item -ItemType Directory -Force $Generated | Out-Null
    $code = -1
    if (Test-Path $BindgenCs) {
        $code = Invoke-Logged 'bindgen.log' $Core $BindgenCs @('--library', $Dll, '--config', (Join-Path $Win 'uniffi.toml'), '--out-dir', $Generated)
    }
    if (-not (Test-Path (Join-Path $Generated 'errand_ffi.cs'))) {
        Add-Step 'C# bindings' 'FAIL' "errand_ffi.cs was not generated (exit $code)"
        foreach ($p in $TestProjects) { Add-Step "dotnet $p" 'SKIP' '' }
        return
    }
    Add-Step 'C# bindings' 'OK' "uniffi-bindgen-cs $BindgenTag"

    # ---- dotnet test, one line per project ----
    foreach ($p in $TestProjects) { Invoke-DotnetTest $p }
}

# Only for this run; put back at the end, the PowerShell window may stay open.
$oldEncoding = [Console]::OutputEncoding
$oldTarget = $env:CARGO_TARGET_DIR
$oldColor = $env:CARGO_TERM_COLOR
try {
    # A console that refuses UTF-8 only garbles Chinese test names.
    try { [Console]::OutputEncoding = New-Object System.Text.UTF8Encoding $false } catch { }
    $env:CARGO_TARGET_DIR = $Target
    $env:CARGO_TERM_COLOR = 'never'
    New-Item -ItemType Directory -Force $Logs | Out-Null
    Invoke-Bootstrap
} catch {
    Add-Step 'script' 'FAIL' "$_"
    $script:Failures += "$($_.ScriptStackTrace)"
} finally {
    try { [Console]::OutputEncoding = $oldEncoding } catch { }
    $env:CARGO_TARGET_DIR = $oldTarget
    $env:CARGO_TERM_COLOR = $oldColor
}

$bad = @($script:Steps | Where-Object { $_ -notmatch '^OK' }).Count
Write-Host ''
Write-Host '===== ERRAND BOOTSTRAP SUMMARY: copy from here ====='
$script:Info | ForEach-Object { Write-Host $_ }
Write-Host ''
$script:Steps | ForEach-Object { Write-Host $_ }
if ($script:Failures.Count -gt 0) {
    Write-Host ''
    $script:Failures | Select-Object -First 60 | ForEach-Object { Write-Host "  $_" }
    if ($script:Failures.Count -gt 60) { Write-Host "  ... $($script:Failures.Count - 60) more, see the logs" }
}
Write-Host ''
Write-Host "Logs: $Logs"
if ($bad -eq 0) { Write-Host 'RESULT: OK' } else { Write-Host 'RESULT: FAIL' }
Write-Host '===== to here ====='
if ($bad -eq 0) { exit 0 } else { exit 1 }
