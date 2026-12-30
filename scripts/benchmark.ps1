param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Project,
    [string]$BenchDir = "",
    [string]$Skipbuild = "",
    [string]$Generator = "Ninja",
    [string]$Config = "Release",
    [string[]]$CMakeArgs = @()
)

$ErrorActionPreference = "Stop"

$projectPath = (Resolve-Path -LiteralPath $Project).Path

if (-not $Skipbuild) {
    $cmd = Get-Command skipbuild -ErrorAction SilentlyContinue
    if (-not $cmd) {
        throw "skipbuild was not found on PATH. Pass -Skipbuild <path> or install it first."
    }
    $Skipbuild = $cmd.Source
} else {
    $Skipbuild = (Resolve-Path -LiteralPath $Skipbuild).Path
}

if (-not $BenchDir) {
    $BenchDir = Join-Path ([System.IO.Path]::GetTempPath()) ("skipbuild-benchmark-" + [System.Guid]::NewGuid().ToString("N").Substring(0, 8))
}
if (Test-Path -LiteralPath $BenchDir) {
    throw "Bench directory already exists: $BenchDir. Choose a fresh -BenchDir."
}
New-Item -ItemType Directory -Path $BenchDir | Out-Null

$baselineDir = Join-Path $BenchDir "baseline"
$skipDir = Join-Path $BenchDir "skipbuild"
$cacheDir = Join-Path $BenchDir "cache"
$env:SKIPBUILD_DIR = $cacheDir

function Invoke-BenchConfigure {
    param([string]$BuildDir, [bool]$UseSkipbuild, [string]$LogName)

    $configureArgs = @(
        "-S", $projectPath,
        "-B", $BuildDir,
        "-G", $Generator,
        "-DCMAKE_BUILD_TYPE=$Config"
    )
    if ($UseSkipbuild) {
        $configureArgs += "-DCMAKE_C_COMPILER_LAUNCHER=$Skipbuild"
        $configureArgs += "-DCMAKE_CXX_COMPILER_LAUNCHER=$Skipbuild"
    }
    $configureArgs += $CMakeArgs

    $log = Join-Path $BenchDir "$LogName-configure.log"
    & cmake @configureArgs *> $log
    if ($LASTEXITCODE -ne 0) {
        Get-Content -LiteralPath $log -ErrorAction SilentlyContinue | Write-Host
        throw "CMake configure failed for $BuildDir (log: $log)"
    }
}

function Measure-CleanBuild {
    param([string]$BuildDir, [string]$Name)

    $log = Join-Path $BenchDir "$Name.log"
    $watch = [System.Diagnostics.Stopwatch]::StartNew()
    & cmake --build $BuildDir --config $Config --clean-first --parallel |
        Tee-Object -FilePath $log | Out-Host
    $exitCode = $LASTEXITCODE
    $watch.Stop()
    if ($exitCode -ne 0) {
        throw "Build failed for $Name (exit $exitCode, log: $log)"
    }

    $hits = 0
    if (Select-String -Path $log -Pattern '\[skipbuild\].*HIT' -Quiet) {
        $hits = (Select-String -Path $log -Pattern '\[skipbuild\].*HIT').Count
    }

    [pscustomobject]@{
        Scenario = $Name
        Seconds  = [math]::Round($watch.Elapsed.TotalSeconds, 1)
        Hits     = $hits
        Log      = $log
    }
}

Write-Host "Project:   $projectPath"
Write-Host "Bench dir: $BenchDir"
Write-Host "Launcher:  $Skipbuild"
Write-Host ""

Invoke-BenchConfigure -BuildDir $baselineDir -UseSkipbuild $false -LogName "baseline"
Invoke-BenchConfigure -BuildDir $skipDir -UseSkipbuild $true -LogName "skipbuild"

$results = @()
$results += Measure-CleanBuild -BuildDir $baselineDir -Name "baseline-clean"
$results += Measure-CleanBuild -BuildDir $skipDir -Name "skipbuild-first-empty-cache"
$results += Measure-CleanBuild -BuildDir $skipDir -Name "skipbuild-clean-rebuild-warm-cache"

$baseline = $results[0].Seconds
$warm = $results[2].Seconds
$speedup = if ($warm -gt 0) { [math]::Round($baseline / $warm, 1) } else { 0 }
if ($results[2].Hits -lt 1) {
    Write-Warning "No '[skipbuild] ... HIT' lines were found in the warm rebuild log. The cache may not have been used."
}

Write-Host ""
$results | Format-Table -AutoSize | Out-String | Write-Host
Write-Host ("Clean-rebuild speedup: {0}x (baseline {1}s -> warm cache {2}s)" -f $speedup, $baseline, $warm)

$summary = [pscustomobject]@{
    Project      = $projectPath
    Generator    = $Generator
    Config       = $Config
    Skipbuild    = $Skipbuild
    Baseline     = $results[0]
    FirstBuild   = $results[1]
    WarmRebuild  = $results[2]
    Speedup      = $speedup
}
$summary | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath (Join-Path $BenchDir "results.json") -Encoding UTF8
Write-Host ("Results JSON: {0}" -f (Join-Path $BenchDir "results.json"))
