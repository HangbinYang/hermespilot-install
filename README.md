# HermesPilot Link Installer

This directory is the private source of the public `hermespilot-install` repository.
Only the files in this directory should be published to the public installer repo.

## Public usage

macOS, Linux, and WSL:

```bash
curl -fsSL https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.sh | bash
```

Windows PowerShell:

```powershell
irm https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.ps1 | iex
```

Safer two-step usage:

```bash
curl -fsSLO https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.sh
bash install.sh
```

## Options

Install a specific Hermes Link version:

```bash
HERMESLINK_VERSION=0.5.1 bash install.sh
```

PowerShell:

```powershell
.\install.ps1 -Version 0.5.1
```

By default, the scripts ask HermesPilot Server for the current public Hermes Link
version:

```text
GET https://hermes-server.clawpilot.me/api/v1/link/releases/current?channel=stable&lang=en
```

They install `@hermespilot/link@<current_version>`. If the Server release check
fails, they fall back to `@hermespilot/link@latest`.

Override the release Server or channel:

```bash
HERMESLINK_SERVER_BASE_URL=https://example.com HERMESLINK_RELEASE_CHANNEL=stable bash install.sh
```

PowerShell:

```powershell
.\install.ps1 -ServerBaseUrl https://example.com -ReleaseChannel stable
```

The scripts install `@hermespilot/link` from npm, check whether `hermeslink` is
visible, and run install diagnostics. They do not change firewall rules, WSL
portproxy rules, Docker networking, or other system-level exposure settings.
