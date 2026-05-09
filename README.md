# HermesPilot Link Installer

Installer scripts for Hermes Link, the local companion service used by
HermesPilot App to connect to your Hermes Agent.

The installer:

- checks that Node.js 20+ and npm are available
- asks HermesPilot Server for the current public Hermes Link version
- installs `@hermespilot/link@<current_version>` from npm
- checks whether the `hermeslink` command is visible in your shell
- runs `hermeslink doctor --install` and `hermeslink doctor`
- restarts Hermes Link and verifies the running local service version when possible
- prints the exact command to run if your current shell cannot find `hermeslink`

It does not install Node.js, change firewall rules, configure WSL portproxy, or
modify Docker networking.

## Install

macOS, Linux, and WSL:

```bash
curl -fsSL https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.sh | bash
```

Windows PowerShell:

```powershell
Invoke-RestMethod https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.ps1 | Invoke-Expression
```

Safer two-step usage:

```bash
curl -fsSLO https://raw.githubusercontent.com/HangbinYang/hermespilot-install/main/install.sh
bash install.sh
```

Requirements:

- Node.js 20 or newer
- npm
- a Hermes Agent installation in the same system environment where Hermes Link
  will run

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

Skip diagnostics:

```bash
HERMESLINK_SKIP_DOCTOR=1 bash install.sh
```

PowerShell:

```powershell
.\install.ps1 -SkipDoctor
```

Skip the automatic restart:

```bash
HERMESLINK_SKIP_RESTART=1 bash install.sh
```

PowerShell:

```powershell
.\install.ps1 -SkipRestart
```

Disable shell profile editing on macOS/Linux/WSL:

```bash
HERMESLINK_NO_PROFILE_EDIT=1 bash install.sh
```

On Windows, the script asks before adding npm's global directory to your user
`Path`. You can opt in directly:

```powershell
.\install.ps1 -UpdateUserPath
```

## Troubleshooting

If installation succeeds but your terminal still says `hermeslink: command not
found`, open a new terminal first. If it still fails, run:

```bash
npx --yes @hermespilot/link doctor --install
```

In WSL, avoid using Windows Node/npm from `/mnt/c/...`. Install Linux Node.js
inside WSL, or run both Hermes Agent and Hermes Link on the Windows host.

In Docker, the script can install Hermes Link inside the container, but it cannot
publish ports or change host networking. Make sure the container also has the
`hermes` CLI available, and set `HERMES_BIN` if Hermes is installed in a custom
path.
