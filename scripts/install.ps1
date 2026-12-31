<#PSScriptInfo
.VERSION 1.0
.GUID 00000000-0000-0000-0000-000000000000
.AUTHOR rayyan0x
.COMPANYNAME
.COPYRIGHT
.TAGS skipbuild, install
.LICENSEURI
.PROJECTURI https://github.com/rayyan0x/skipbuild
.ICONURI
.EXTERNALMODULEDEPENDENCIES
.REQUIREDSCRIPTS
.EXTERNALSCRIPTDEPENDENCIES
.RELEASENOTES
#>

<#
.SYNOPSIS
    Install skipbuild on Windows.

.DESCRIPTION
    Downloads the latest skipbuild release and installs it to %LOCALAPPDATA%\skipbuild\bin.

.EXAMPLE
    irm https://raw.githubusercontent.com/rayyan0x/skipbuild/main/scripts/install.ps1 | iex

.EXAMPLE
    . .\install.ps1 -Version 0.7.2   # dot-source to update PATH in the current window

.PARAMETER Version
    Version tag to install (default: latest)

.PARAMETER InstallDir
    Installation directory (default: $env:LOCALAPPDATA\skipbuild\bin)
#>

param(
    [Parameter(Mandatory=$false)]
    [string]$Version = "latest",

    [Parameter(Mandatory=$false)]
    [string]$InstallDir = "$env:LOCALAPPDATA\skipbuild\bin"
)

$ErrorActionPreference = 'Stop'

# Windows PowerShell 5.1 can default to TLS 1.0, which GitHub rejects.
if ($PSVersionTable.PSVersion.Major -lt 6) {
    try {
        [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
    } catch { }
}

function Invoke-Download([string]$Uri, [string]$OutFile) {
    # Windows PowerShell 5.1 renders a progress bar for every chunk of an
    # Invoke-WebRequest download, which makes the download dramatically slower.
    # Assigning here keeps the preference scoped to this function.
    $ProgressPreference = 'SilentlyContinue'
    $attempts = 3
    for ($i = 1; $i -le $attempts; $i++) {
        try {
            Invoke-WebRequest -Uri $Uri -OutFile $OutFile -UseBasicParsing -ErrorAction Stop
            return
        } catch {
            if ($i -eq $attempts) { throw }
            Write-Host "Download failed (attempt $i/$attempts), retrying..." -ForegroundColor Yellow
            Start-Sleep -Seconds (2 * $i)
        }
    }
}

function Get-LatestVersion([string]$Repo) {
    $attempts = 3
    for ($i = 1; $i -le $attempts; $i++) {
        try {
            $request = [System.Net.HttpWebRequest]::Create("https://github.com/$Repo/releases/latest")
            $request.AllowAutoRedirect = $false
            $request.Method = "HEAD"
            $request.UserAgent = "skipbuild-installer"
            try {
                $response = $request.GetResponse()
            } catch [System.Net.WebException] {
                $response = $_.Exception.Response
                if (-not $response) { throw }
            }
            try {
                $location = $response.Headers["Location"]
            } finally {
                $response.Close()
            }
            if ($location -match '/releases/tag/v([^/]+)/?$') { return $Matches[1] }
            throw "Release redirect did not include a version tag"
        } catch {
            if ($i -eq $attempts) { throw "Failed to determine latest version: $_" }
            Start-Sleep -Seconds (2 * $i)
        }
    }
}

$Repo = "rayyan0x/skipbuild"

# Detect the real OS architecture. A 32-bit PowerShell on 64-bit Windows reports
# x86 in PROCESSOR_ARCHITECTURE, so prefer PROCESSOR_ARCHITEW6432.
$arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
switch ($arch) {
    'AMD64' { $Arch = 'x64' }
    'ARM64' { $Arch = 'arm64' }
    default { throw "Unsupported architecture: $arch" }
}
$Asset = "skipbuild-windows-$Arch.exe"

# Resolve version
if ($Version -eq "latest") {
    $Version = Get-LatestVersion $Repo
}

$Url = "https://github.com/rayyan0x/skipbuild/releases/download/v$Version/$Asset"
$SumsUrl = "https://github.com/rayyan0x/skipbuild/releases/download/v$Version/SHA256SUMS"

Write-Host "Installing skipbuild v$Version to $InstallDir"

# Exact PATH-entry comparison (a wildcard match breaks on usernames containing
# bracket characters).
function Test-PathContains([string]$PathValue, [string]$Dir) {
    if ([string]::IsNullOrEmpty($PathValue)) { return $false }
    $target = $Dir.TrimEnd('\')
    foreach ($entry in $PathValue -split ';') {
        if ($entry.TrimEnd('\') -ieq $target) { return $true }
    }
    return $false
}

# Create install directory
if (-not (Test-Path $InstallDir)) {
    New-Item -ItemType Directory -Path $InstallDir -Force | Out-Null
}

# Download binary
$TempFile = [IO.Path]::GetTempFileName()
$SumFile = "$TempFile.sums"
try {
    Write-Host "Downloading from $Url"
    Invoke-Download $Url $TempFile

    # Verification is mandatory: a missing sums file or an unlisted asset must
    # not silently install an unverified binary.
    Invoke-Download $SumsUrl $SumFile
    $expected = Get-Content $SumFile | ForEach-Object {
        $parts = $_ -split '\s+', 2
        if ($parts.Count -eq 2 -and $parts[1].TrimStart('*') -eq $Asset) { $parts[0] }
    } | Select-Object -First 1
    if (-not $expected) {
        throw "Asset $Asset is not listed in SHA256SUMS; refusing to install an unverified binary."
    }
    $actual = (Get-FileHash -Path $TempFile -Algorithm SHA256).Hash.ToLower()
    if ($expected -ne $actual) {
        throw "Checksum mismatch for $Asset (expected $expected, got $actual)!"
    }
    Write-Host "Checksum verified"

    # Install
    $dest = Join-Path $InstallDir "skipbuild.exe"
    Move-Item -Path $TempFile -Destination $dest -Force
    Write-Host "Installed skipbuild.exe to $dest"

    # Make it usable in THIS window immediately
    if (-not (Test-PathContains $env:PATH $InstallDir)) {
        $env:PATH = "$InstallDir;$env:PATH"
    }

    # Persist for future terminals
    $userPath = [Environment]::GetEnvironmentVariable("Path", "User")
    if (-not (Test-PathContains $userPath $InstallDir)) {
        $newPath = if ([string]::IsNullOrEmpty($userPath)) { $InstallDir } else { $userPath + ";" + $InstallDir }
        [Environment]::SetEnvironmentVariable("Path", $newPath, "User")
        Write-Host "Added $InstallDir to your user PATH (applies to new terminals)."
    }

    Write-Host ""
    Write-Host "skipbuild is ready." -ForegroundColor Green
    Write-Host "  Verify:  skipbuild --version"
    Write-Host "  Next:    cd <your-project>; skipbuild --init"
    Write-Host "  Build:   cmake -S . -B build -G Ninja; cmake --build build"

    $hasCl = Get-Command cl.exe -ErrorAction SilentlyContinue
    $hasNinja = Get-Command ninja.exe -ErrorAction SilentlyContinue
    if (-not $hasCl -or -not $hasNinja) {
        Write-Host ""
        Write-Host "  Tip: for CMake builds on Windows, use the 'x64 Native Tools Command Prompt for VS'" -ForegroundColor Yellow
        Write-Host "  or 'Developer PowerShell for VS'. They provide cl.exe and ninja.exe on PATH." -ForegroundColor Yellow
    }

} finally {
    if (Test-Path $TempFile) { Remove-Item -Force $TempFile }
    if (Test-Path $SumFile) { Remove-Item -Force $SumFile }
}