param(
  [string]$Version = $(if ($env:HERMESLINK_VERSION) { $env:HERMESLINK_VERSION } else { "" }),
  [string]$ServerBaseUrl = $(if ($env:HERMESLINK_SERVER_BASE_URL) { $env:HERMESLINK_SERVER_BASE_URL } else { "https://hermes-server.clawpilot.me" }),
  [string]$ReleaseChannel = $(if ($env:HERMESLINK_RELEASE_CHANNEL) { $env:HERMESLINK_RELEASE_CHANNEL } else { "stable" }),
  [switch]$UpdateUserPath,
  [switch]$NoPathPrompt,
  [switch]$SkipRestart,
  [switch]$RequireRestartVerify,
  [switch]$SkipDoctor
)

$ErrorActionPreference = "Stop"

function Write-Step {
  param([string]$Message)
  Write-Host "=> $Message"
}

function Write-Warn {
  param([string]$Message)
  Write-Warning $Message
}

function Test-Command {
  param([string]$Command)
  return [bool](Get-Command $Command -ErrorAction SilentlyContinue)
}

function Get-NodeMajorVersion {
  try {
    $version = node -p "Number(process.versions.node.split('.')[0])"
    return [int]$version
  } catch {
    return $null
  }
}

function Add-UserPath {
  param([string]$Directory)
  $current = [Environment]::GetEnvironmentVariable("Path", "User")
  $entries = @()
  if ($current) {
    $entries = $current -split ";"
  }
  if ($entries | Where-Object { $_.TrimEnd("\") -ieq $Directory.TrimEnd("\") }) {
    Write-Step "User Path already contains $Directory"
    return
  }
  $next = if ($current) { "$current;$Directory" } else { $Directory }
  [Environment]::SetEnvironmentVariable("Path", $next, "User")
  $env:Path = "$env:Path;$Directory"
  Write-Step "Added npm global directory to the user Path: $Directory"
  Write-Warn "Open a new terminal after this script finishes."
}

function Confirm-UserPathUpdate {
  param([string]$Directory)
  if ($UpdateUserPath) {
    return $true
  }
  if ($NoPathPrompt -or [Console]::IsInputRedirected -or [Console]::IsOutputRedirected) {
    return $false
  }
  $answer = Read-Host "Add npm global directory to your user Path so new terminals can run hermeslink? [$Directory] (y/N)"
  return $answer -match '^(y|yes)$'
}

function Test-NpmNetwork {
  param([string]$PackageSpec)
  $registry = try { (npm config get registry).Trim() } catch { "unknown" }
  Write-Step "npm registry: $registry"
  $pingOk = $false
  try {
    npm ping --silent *> $null
    $pingOk = $true
  } catch {
    $pingOk = $false
  }
  if (-not $pingOk) {
    Write-Warn "npm registry ping failed. If install fails, check proxy, VPN, firewall, DNS, or npm registry config."
    Write-Warn "Current npm registry: $registry"
  }
  try {
    npm view $PackageSpec version --silent *> $null
  } catch {
    Write-Warn "npm could not read metadata for $PackageSpec before install."
    Write-Warn "This usually means the package/version is unavailable from the configured registry, or the network/proxy is blocking npm."
    Write-Warn "Try: npm view $PackageSpec version --registry=https://registry.npmjs.org/"
  }
}

function Test-DirectoryWritable {
  param([string]$Directory)
  $current = $Directory
  while (-not (Test-Path $current)) {
    $parent = Split-Path -Parent $current
    if ([string]::IsNullOrWhiteSpace($parent) -or $parent -eq $current) {
      return $false
    }
    $current = $parent
  }
  if (-not (Test-Path $current)) {
    return $false
  }
  $probe = [System.IO.Path]::Combine($current, ".hermespilot-write-test-" + [Guid]::NewGuid().ToString("N"))
  try {
    Set-Content -LiteralPath $probe -Value "" -NoNewline -Encoding utf8
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    return $true
  } catch {
    Remove-Item -LiteralPath $probe -Force -ErrorAction SilentlyContinue
    return $false
  }
}

function Test-NpmGlobalInstallPermissions {
  param([string]$NpmPrefix)
  $target = Join-Path $NpmPrefix "bin"
  if (-not (Test-Path $target)) {
    $target = $NpmPrefix
  }
  if (Test-DirectoryWritable $target) {
    return $true
  }

  Write-Warn "npm global install target is not writable: $target"
  Write-Warn "This usually means the current user cannot write to npm's global prefix."
  Write-Warn "Fix it by using a user-owned Node installation (nvm, volta, asdf), or by configuring npm to use a user-writable prefix."
  Write-Warn "Example:"
  Write-Warn "  npm config set prefix $HOME/.npm-global"
  Write-Warn "  `$env:Path = `"$HOME\.npm-global\bin;`$env:Path`""
  Write-Warn "Then rerun this installer."
  return $false
}

function Resolve-LinkVersion {
  if ($Version) {
    Write-Step "Using explicit Hermes Link version from HERMESLINK_VERSION/-Version: $Version"
    return $Version
  }
  try {
    $builder = [System.UriBuilder]::new($ServerBaseUrl)
    $builder.Path = "/api/v1/link/releases/current"
    $builder.Query = "channel=$([Uri]::EscapeDataString($ReleaseChannel))&lang=en"
    $url = $builder.Uri.AbsoluteUri
    $response = Invoke-RestMethod -Uri $url -Headers @{
      Accept = "application/json"
      "User-Agent" = "HermesPilot-Link-Installer"
    } -TimeoutSec 5
    $current = $response.policy.current_version
    if (-not $current) {
      $current = $response.policy.currentVersion
    }
    if (-not $current) {
      $current = $response.release.version
    }
    if (-not $current) {
      throw "response did not include policy.current_version"
    }
    Write-Step "HermesPilot Server current Link version: $current"
    return [string]$current
  } catch {
    Write-Warn "Could not read current Hermes Link version from HermesPilot Server."
    Write-Warn "Server: $ServerBaseUrl"
    Write-Warn "Channel: $ReleaseChannel"
    Write-Warn "Reason: $($_.Exception.Message)"
    Write-Warn "Falling back to npm latest."
    return "latest"
  }
}

function Write-CommandResolutionFailure {
  param([string]$NpmPrefix)
  Write-Warn "Hermes Link was installed by npm, but this script could not find the hermeslink command."
  Write-Warn "Current Path: $env:Path"
  if ($NpmPrefix) {
    $expected = Join-Path $NpmPrefix "hermeslink.cmd"
    Write-Warn "npm global prefix: $NpmPrefix"
    Write-Warn "expected command path: $expected"
    if (Test-Path $expected) {
      Write-Warn "The expected command exists but could not be resolved from Path."
      Get-Item $expected | Format-List FullName,Length,Mode | Out-String | Write-Warning
    } else {
      Write-Warn "The expected command file does not exist. npm did not create the global command shim."
    }
  } else {
    Write-Warn "npm prefix -g returned an empty value, so the npm global install location is unknown."
  }
  Write-Warn "Try this diagnostic command and share its output if the problem continues:"
  Write-Warn "  npx --yes @hermespilot/link doctor --install"
}

function Get-InstalledLinkVersion {
  param([string]$CommandPath)
  try {
    $raw = (& $CommandPath --version 2>$null | Out-String).Trim()
    $match = [regex]::Match($raw, "(\d+\.\d+\.\d+)")
    if ($match.Success) {
      return $match.Groups[1].Value
    }
  } catch {}
  return $null
}

function Get-LinkStatusJson {
  param([string]$CommandPath)
  try {
    return & $CommandPath status --json 2>$null | Out-String | ConvertFrom-Json
  } catch {
    return $null
  }
}

function Get-RunningLinkVersion {
  param([string]$CommandPath)
  $status = Get-LinkStatusJson $CommandPath
  $port = if ($status -and $status.port) { [int]$status.port } else { 52379 }
  try {
    $response = Invoke-RestMethod -Uri "http://127.0.0.1:$port/api/v1/bootstrap" -Headers @{
      Accept = "application/json"
    } -TimeoutSec 1
    if ($response.api_version -eq 1 -and $response.version) {
      return [string]$response.version
    }
  } catch {}
  return $null
}

function Test-InstallDiagnosticSupport {
  param([string]$CommandPath)
  try {
    $help = (& $CommandPath doctor --help 2>$null | Out-String)
    return $help -match '--install'
  } catch {
    return $false
  }
}

function Restart-AndVerifyLink {
  param(
    [string]$CommandPath,
    [string]$ExpectedVersion
  )
  $strictVerify = $RequireRestartVerify -or $env:HERMESLINK_REQUIRE_RESTART_VERIFY -eq "1"
  if ($SkipRestart) {
    Write-Warn "restart skipped because -SkipRestart was provided."
    if ($strictVerify) {
      throw "Hermes Link restart verification is required but restart was skipped."
    }
    return
  }

  $installedVersion = Get-InstalledLinkVersion $CommandPath
  Write-Step "Restarting Hermes Link"
  try {
    & $CommandPath restart
  } catch {
    Write-Warn "Hermes Link restart failed. Run this manually:"
    Write-Warn "  & `"$CommandPath`" restart"
    if ($strictVerify) {
      throw "Hermes Link restart failed."
    }
    return
  }

  for ($i = 0; $i -lt 10; $i += 1) {
    $runningVersion = Get-RunningLinkVersion $CommandPath
    if ($runningVersion) {
      Write-Step "Running Hermes Link version: $runningVersion"
      if ($ExpectedVersion -ne "latest" -and $runningVersion -ne $ExpectedVersion) {
        Write-Warn "Hermes Link restarted, but the running service is $runningVersion instead of Server current version $ExpectedVersion."
        Write-Warn "Run: & `"$CommandPath`" restart"
        if ($strictVerify) {
          throw "Running Hermes Link version $runningVersion does not match expected version $ExpectedVersion."
        }
      } elseif ($installedVersion -and $runningVersion -ne $installedVersion) {
        Write-Warn "Hermes Link restarted, but running service $runningVersion does not match installed CLI $installedVersion."
        if ($strictVerify) {
          throw "Running Hermes Link version $runningVersion does not match installed CLI $installedVersion."
        }
      } else {
        Write-Step "Hermes Link restart verified"
      }
      return
    }
    Start-Sleep -Seconds 1
  }

  Write-Warn "Hermes Link restart was requested, but the local service did not become reachable on loopback."
  Write-Warn "Run this diagnostic command if it does not recover: & `"$CommandPath`" status"
  if ($strictVerify) {
    throw "Hermes Link restart verification failed because the local service was not reachable."
  }
}

Write-Step "Installing HermesPilot Link"

if (-not (Test-Command node)) {
  throw "Node.js is required. Install Node.js 20+ first, then rerun this script."
}
if (-not (Test-Command npm)) {
  throw "npm is required. Install Node.js 20+ with npm, then rerun this script."
}

$nodeMajor = Get-NodeMajorVersion
if (-not $nodeMajor -or $nodeMajor -lt 20) {
  $nodeVersion = try { node --version } catch { "unknown" }
  throw "Node.js 20+ is required. Current version: $nodeVersion"
}

$resolvedVersion = Resolve-LinkVersion
$npmPrefix = (npm prefix -g).Trim()
if ($npmPrefix) {
  if (-not (Test-NpmGlobalInstallPermissions $npmPrefix)) {
    exit 1
  }
}

$packageSpec = "@hermespilot/link@$resolvedVersion"
Write-Step "Installing $packageSpec from npm"
Test-NpmNetwork $packageSpec
try {
  npm install -g $packageSpec
} catch {
  Write-Warn "npm install failed for $packageSpec."
  Write-Warn "Useful diagnostics:"
  Write-Warn "  npm config get registry"
  Write-Warn "  npm ping"
  Write-Warn "  npm view $packageSpec version --registry=https://registry.npmjs.org/"
  Write-Warn "  npm config get proxy; npm config get https-proxy"
  throw
}

$hermeslinkCmd = Join-Path $npmPrefix "hermeslink.cmd"
$hermeslink = Get-Command hermeslink -ErrorAction SilentlyContinue

if (-not $hermeslink -and (Test-Path $hermeslinkCmd)) {
  if (Confirm-UserPathUpdate $npmPrefix) {
    Add-UserPath $npmPrefix
    $hermeslink = Get-Command hermeslink -ErrorAction SilentlyContinue
  } else {
    Write-Warn "hermeslink is installed but npm's global directory is not on Path: $npmPrefix"
    Write-Warn "Rerun with -UpdateUserPath, or add that directory to your user Path manually."
  }
}

$commandPath = if ($hermeslink) { $hermeslink.Source } elseif (Test-Path $hermeslinkCmd) { $hermeslinkCmd } else { $null }
if (-not $commandPath) {
  Write-CommandResolutionFailure $npmPrefix
  exit 1
}

Write-Step "Hermes Link command: $commandPath"
& $commandPath --version

if (-not $SkipDoctor) {
  if (Test-InstallDiagnosticSupport $commandPath) {
    Write-Step "Running install diagnostics"
    try {
      & $commandPath doctor --install
    } catch {
      Write-Warn "install diagnostics failed: $($_.Exception.Message)"
    }
  } else {
    Write-Warn "Install-only diagnostics are not available in this Hermes Link version; continuing with full diagnostics."
  }
  Write-Step "Running Hermes Link diagnostics"
  try {
    & $commandPath doctor
  } catch {
    Write-Warn "full diagnostics reported issues: $($_.Exception.Message)"
  }
}

Restart-AndVerifyLink -CommandPath $commandPath -ExpectedVersion $resolvedVersion

if (Get-Command hermeslink -ErrorAction SilentlyContinue) {
  Write-Step "Done. Run 'hermeslink pair' to connect this computer with HermesPilot App."
} else {
  Write-Step "Done. The current shell still cannot find 'hermeslink' by name."
  Write-Warn "Use this command now, or open a new terminal after updating Path:"
  Write-Host "   & `"$commandPath`" pair"
}
