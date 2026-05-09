#!/usr/bin/env bash
set -euo pipefail

PACKAGE_NAME="${HERMESLINK_PACKAGE:-@hermespilot/link}"
PACKAGE_VERSION="${HERMESLINK_VERSION:-}"
SERVER_BASE_URL="${HERMESLINK_SERVER_BASE_URL:-https://hermes-server.clawpilot.me}"
RELEASE_CHANNEL="${HERMESLINK_RELEASE_CHANNEL:-stable}"
NO_PROFILE_EDIT="${HERMESLINK_NO_PROFILE_EDIT:-0}"
SKIP_DOCTOR="${HERMESLINK_SKIP_DOCTOR:-0}"
SKIP_RESTART="${HERMESLINK_SKIP_RESTART:-0}"
REQUIRE_RESTART_VERIFY="${HERMESLINK_REQUIRE_RESTART_VERIFY:-0}"
YES="${HERMESLINK_YES:-0}"

log() {
  printf '%s\n' "=> $*"
}

warn() {
  printf '%s\n' "warning: $*" >&2
}

fail() {
  printf '%s\n' "error: $*" >&2
  exit 1
}

command_exists() {
  command -v "$1" >/dev/null 2>&1
}

is_wsl() {
  [ -n "${WSL_DISTRO_NAME:-}" ] || [ -n "${WSL_INTEROP:-}" ] || grep -qiE 'microsoft|wsl' /proc/version 2>/dev/null
}

is_container() {
  [ -f /.dockerenv ] || [ -n "${container:-}" ] || [ -n "${CONTAINER:-}" ] || grep -qiE 'docker|containerd|kubepods|libpod|podman' /proc/1/cgroup 2>/dev/null
}

node_major_version() {
  node -p 'Number(process.versions.node.split(".")[0])' 2>/dev/null || true
}

is_interactive() {
  [ -t 0 ] && [ -t 1 ]
}

confirm() {
  local prompt="$1"
  if [ "$YES" = "1" ]; then
    return 0
  fi
  if ! is_interactive; then
    return 1
  fi
  local answer
  printf '%s [y/N] ' "$prompt"
  read -r answer
  case "$answer" in
    y|Y|yes|YES|Yes) return 0 ;;
    *) return 1 ;;
  esac
}

detect_shell_name() {
  if [ -n "${SHELL:-}" ]; then
    basename "$SHELL"
    return 0
  fi
  ps -p "$$" -o comm= 2>/dev/null | sed 's/^-//' | awk '{print $1}'
}

detect_profile_candidates() {
  if [ -n "${HERMESLINK_PROFILE:-}" ]; then
    printf '%s\n' "$HERMESLINK_PROFILE"
    return 0
  fi
  local shell_name
  shell_name="$(detect_shell_name)"
  case "$shell_name" in
    zsh)
      printf '%s\n' "$HOME/.zshrc"
      printf '%s\n' "$HOME/.zprofile"
      ;;
    bash)
      printf '%s\n' "$HOME/.bashrc"
      printf '%s\n' "$HOME/.bash_profile"
      printf '%s\n' "$HOME/.profile"
      ;;
    fish)
      printf '%s\n' "$HOME/.config/fish/conf.d/hermespilot-link.fish"
      ;;
    *)
      printf '%s\n' "$HOME/.profile"
      ;;
  esac
}

select_profile_file() {
  local first=""
  local existing=""
  while IFS= read -r candidate; do
    [ -n "$candidate" ] || continue
    [ -n "$first" ] || first="$candidate"
    if [ -f "$candidate" ] && [ -z "$existing" ]; then
      existing="$candidate"
    fi
  done <<EOF
$(detect_profile_candidates)
EOF
  printf '%s\n' "${existing:-$first}"
}

add_path_to_profile() {
  local bin_dir="$1"
  local profile_file
  profile_file="$(select_profile_file)"
  if [ "$NO_PROFILE_EDIT" = "1" ]; then
    warn "profile editing disabled; add this manually: export PATH=\"$bin_dir:\$PATH\""
    return 0
  fi
  if ! confirm "Add npm global bin to $profile_file so new terminals can run hermeslink?"; then
    warn "Skipped profile update. Add this manually if needed: export PATH=\"$bin_dir:\$PATH\""
    return 0
  fi
  mkdir -p "$(dirname "$profile_file")"
  touch "$profile_file"
  if grep -Fq "$bin_dir" "$profile_file"; then
    log "PATH entry already exists in $profile_file"
    return 0
  fi
  {
    printf '\n'
    printf '# HermesPilot Link\n'
    if [ "$(basename "$profile_file")" = "hermespilot-link.fish" ]; then
      printf 'fish_add_path "%s"\n' "$bin_dir"
    else
      printf 'export PATH="%s:$PATH"\n' "$bin_dir"
    fi
  } >>"$profile_file"
  log "Added npm global bin to $profile_file"
  warn "Open a new terminal, or run: export PATH=\"$bin_dir:\$PATH\""
}

diagnose_npm_network() {
  local registry package_spec
  registry="$(npm config get registry 2>/dev/null || true)"
  package_spec="$PACKAGE_NAME@$PACKAGE_VERSION"
  log "npm registry: ${registry:-unknown}"
  if ! npm ping --silent >/dev/null 2>&1; then
    warn "npm registry ping failed. If install fails, check your proxy, VPN, firewall, DNS, or npm registry config."
    warn "Current npm registry: ${registry:-unknown}"
  fi
  if ! npm view "$package_spec" version --silent >/dev/null 2>&1; then
    warn "npm could not read metadata for $package_spec before install."
    warn "This usually means the package/version is unavailable from the configured registry, or the network/proxy is blocking npm."
    warn "Try: npm view $package_spec version --registry=https://registry.npmjs.org/"
  fi
}

resolve_package_version() {
  if [ -n "$PACKAGE_VERSION" ]; then
    printf '%s\n' "=> Using explicit Hermes Link version from HERMESLINK_VERSION: $PACKAGE_VERSION" >&2
    printf '%s\n' "$PACKAGE_VERSION"
    return 0
  fi

  local version
  version="$(
    HERMESLINK_SERVER_BASE_URL="$SERVER_BASE_URL" \
      HERMESLINK_RELEASE_CHANNEL="$RELEASE_CHANNEL" \
      node --input-type=module <<'NODE'
const baseUrl = process.env.HERMESLINK_SERVER_BASE_URL || 'https://hermes-server.clawpilot.me';
const channel = process.env.HERMESLINK_RELEASE_CHANNEL || 'stable';
const url = new URL('/api/v1/link/releases/current', baseUrl);
url.searchParams.set('channel', channel);
url.searchParams.set('lang', 'en');
const controller = new AbortController();
const timer = setTimeout(() => controller.abort(), 5000);
try {
  const response = await fetch(url, {
    headers: {
      accept: 'application/json',
      'user-agent': 'HermesPilot-Link-Installer',
    },
    signal: controller.signal,
  });
  if (!response.ok) {
    throw new Error(`HTTP ${response.status}`);
  }
  const payload = await response.json();
  const version = payload?.policy?.current_version ?? payload?.policy?.currentVersion ?? payload?.release?.version;
  if (!version || typeof version !== 'string') {
    throw new Error('response did not include policy.current_version');
  }
  console.log(version.trim());
} catch (error) {
  console.error(error instanceof Error ? error.message : String(error));
  process.exitCode = 1;
} finally {
  clearTimeout(timer);
}
NODE
  )"
  local status=$?
  if [ "$status" -eq 0 ] && [ -n "$version" ]; then
    printf '%s\n' "=> HermesPilot Server current Link version: $version" >&2
    printf '%s\n' "$version"
    return 0
  fi

  warn "Could not read current Hermes Link version from HermesPilot Server."
  warn "Server: $SERVER_BASE_URL"
  warn "Channel: $RELEASE_CHANNEL"
  warn "Falling back to npm latest."
  printf '%s\n' "latest"
}

check_writable_path() {
  local target="$1"
  HERMESLINK_CHECK_PATH="$target" node --input-type=module <<'NODE'
import fs from 'node:fs'
import path from 'node:path'

const target = process.env.HERMESLINK_CHECK_PATH
if (!target) {
  process.exitCode = 1
  return
}
let current = target
while (!fs.existsSync(current)) {
  const parent = path.dirname(current)
  if (parent === current) {
    process.exitCode = 1
    return
  }
  current = parent
}
try {
  fs.accessSync(current, fs.constants.W_OK)
} catch {
  process.exitCode = 1
}
NODE
}

check_npm_global_install_permissions() {
  local prefix="$1"
  local bin_dir="$2"
  local writable_target="$prefix"
  if [ -d "$bin_dir" ]; then
    writable_target="$bin_dir"
  fi
  if check_writable_path "$writable_target"; then
    return 0
  fi

  warn "npm global install target is not writable: $writable_target"
  warn "This usually means the current user cannot write to npm's global prefix."
  warn "Fix it by using a user-owned Node installation (nvm, volta, asdf), or by configuring npm to use a user-writable prefix."
  warn "Example:"
  warn "  npm config set prefix \"$HOME/.npm-global\""
  warn "  export PATH=\"$HOME/.npm-global/bin:\$PATH\""
  warn "Then rerun this installer."
  return 1
}

resolve_hermeslink() {
  if command_exists hermeslink; then
    command -v hermeslink
    return 0
  fi
  local prefix bin_path
  prefix="$(npm prefix -g 2>/dev/null || true)"
  if [ -n "$prefix" ]; then
    bin_path="$prefix/bin/hermeslink"
    if [ -x "$bin_path" ]; then
      printf '%s\n' "$bin_path"
      return 0
    fi
  fi
  return 1
}

print_command_resolution_failure() {
  local prefix="$1"
  local expected=""
  warn "Hermes Link was installed by npm, but this script could not find the hermeslink command."
  warn "Current PATH: ${PATH:-<empty>}"
  if [ -n "$prefix" ]; then
    expected="$prefix/bin/hermeslink"
    warn "npm global prefix: $prefix"
    warn "expected command path: $expected"
    if [ -e "$expected" ]; then
      warn "The expected command exists but is not executable. Check file permissions."
      ls -l "$expected" >&2 || true
    else
      warn "The expected command file does not exist. npm did not create the global bin shim."
    fi
    if is_wsl && printf '%s' "$prefix" | grep -q '^/mnt/c/'; then
      warn "This looks like Windows Node/npm being used from WSL. Install Linux Node.js inside WSL, or run both Hermes Agent and Hermes Link on Windows."
    fi
  else
    warn "npm prefix -g returned an empty value, so the npm global install location is unknown."
  fi
  warn "Try this diagnostic command and share its output if the problem continues:"
  warn "  npx --yes @hermespilot/link doctor --install"
}

quote_shell() {
  printf "'%s'" "$(printf '%s' "$1" | sed "s/'/'\\\\''/g")"
}

extract_status_field() {
  local field="$1"
  HERMESLINK_STATUS_FIELD="$field" node --input-type=module -e '
const field = process.env.HERMESLINK_STATUS_FIELD;
let raw = '';
for await (const chunk of process.stdin) {
  raw += chunk;
}
try {
  const payload = JSON.parse(raw);
  const value = payload?.[field];
  if (typeof value === 'string' && value.trim()) {
    console.log(value.trim());
  } else if (typeof value === 'number' && Number.isFinite(value)) {
    console.log(String(value));
  }
} catch {
  process.exitCode = 1;
}
'
}

read_link_status_json() {
  "$HERMESLINK_BIN" status --json 2>/dev/null || true
}

read_installed_link_version() {
  local raw
  raw="$("$HERMESLINK_BIN" --version 2>/dev/null || true)"
  printf '%s\n' "$raw" | sed -nE 's/.*([0-9]+\.[0-9]+\.[0-9]+).*/\1/p' | head -n 1
}

supports_install_diagnostics() {
  "$HERMESLINK_BIN" doctor --help 2>/dev/null | grep -q -- '--install'
}

read_running_link_version() {
  local bootstrap_version status_json port
  status_json="$(read_link_status_json)"
  port="$(printf '%s' "$status_json" | extract_status_field port 2>/dev/null || true)"
  [ -n "$port" ] || port="52379"
  if bootstrap_version="$(HERMESLINK_STATUS_PORT="$port" node --input-type=module <<'NODE'
const port = process.env.HERMESLINK_STATUS_PORT || '52379';
const controller = new AbortController();
const timer = setTimeout(() => controller.abort(), 1000);
try {
  const response = await fetch(`http://127.0.0.1:${port}/api/v1/bootstrap`, {
    headers: { accept: 'application/json' },
    signal: controller.signal,
  });
  if (!response.ok) {
    throw new Error(`HTTP ${response.status}`);
  }
  const payload = await response.json();
  if (payload?.api_version !== 1 || typeof payload?.version !== 'string') {
    throw new Error('invalid bootstrap response');
  }
  console.log(payload.version.trim());
} catch {
  process.exitCode = 1;
} finally {
  clearTimeout(timer);
}
NODE
  )"; then
    printf '%s\n' "$bootstrap_version"
    return 0
  fi
  return 1
}

restart_and_verify_link() {
  if [ "$SKIP_RESTART" = "1" ]; then
    warn "restart skipped because HERMESLINK_SKIP_RESTART=1"
    if [ "$REQUIRE_RESTART_VERIFY" = "1" ]; then
      return 1
    fi
    return 0
  fi

  local installed_version running_version
  installed_version="$(read_installed_link_version)"
  log "Restarting Hermes Link"
  if ! "$HERMESLINK_BIN" restart; then
    warn "Hermes Link restart failed. Run this manually: $(quote_shell "$HERMESLINK_BIN") restart"
    if [ "$REQUIRE_RESTART_VERIFY" = "1" ]; then
      return 1
    fi
    return 0
  fi

  for _ in 1 2 3 4 5 6 7 8 9 10; do
    running_version="$(read_running_link_version || true)"
    if [ -n "$running_version" ]; then
      log "Running Hermes Link version: $running_version"
      if [ "$PACKAGE_VERSION" != "latest" ] && [ "$running_version" != "$PACKAGE_VERSION" ]; then
        warn "Hermes Link restarted, but the running service is $running_version instead of Server current version $PACKAGE_VERSION."
        warn "Run: $(quote_shell "$HERMESLINK_BIN") restart"
        if [ "$REQUIRE_RESTART_VERIFY" = "1" ]; then
          return 1
        fi
      elif [ -n "$installed_version" ] && [ "$running_version" != "$installed_version" ]; then
        warn "Hermes Link restarted, but running service $running_version does not match installed CLI $installed_version."
        if [ "$REQUIRE_RESTART_VERIFY" = "1" ]; then
          return 1
        fi
      else
        log "Hermes Link restart verified"
      fi
      return 0
    fi
    sleep 1
  done

  warn "Hermes Link restart was requested, but the local service did not become reachable on loopback."
  warn "Run this diagnostic command if it does not recover: $(quote_shell "$HERMESLINK_BIN") status"
  if [ "$REQUIRE_RESTART_VERIFY" = "1" ]; then
    return 1
  fi
}

log "Installing HermesPilot Link"

case "$(uname -s 2>/dev/null || printf unknown)" in
  Darwin) log "Detected macOS" ;;
  Linux) log "Detected Linux" ;;
  *) warn "Unsupported or untested system: $(uname -s 2>/dev/null || printf unknown)" ;;
esac

if is_wsl; then
  warn "Detected WSL. Prefer Linux Node.js inside WSL, not Windows Node/npm from /mnt/c."
fi

if is_container; then
  warn "Detected a container. This script cannot expose Docker ports or edit host networking."
fi

command_exists node || fail "Node.js is required. Install Node.js 20+ first, then rerun this script."
command_exists npm || fail "npm is required. Install Node.js 20+ with npm, then rerun this script."

NODE_MAJOR="$(node_major_version)"
if [ -z "$NODE_MAJOR" ] || [ "$NODE_MAJOR" -lt 20 ]; then
  fail "Node.js 20+ is required. Current version: $(node --version 2>/dev/null || printf unknown)"
fi

NPM_PREFIX="$(npm prefix -g 2>/dev/null || true)"
if [ -n "$NPM_PREFIX" ] && is_wsl && printf '%s' "$NPM_PREFIX" | grep -q '^/mnt/c/'; then
  warn "npm global prefix is under /mnt/c: $NPM_PREFIX"
  warn "This usually means Windows npm is being called from WSL. Install Linux Node.js inside WSL or run Link on Windows."
fi

if [ -n "$NPM_PREFIX" ]; then
  if ! check_npm_global_install_permissions "$NPM_PREFIX" "$NPM_PREFIX/bin"; then
    exit 1
  fi
fi

PACKAGE_VERSION="$(resolve_package_version)"
log "Installing $PACKAGE_NAME@$PACKAGE_VERSION from npm"
diagnose_npm_network
if ! npm install -g "$PACKAGE_NAME@$PACKAGE_VERSION"; then
  warn "npm install failed for $PACKAGE_NAME@$PACKAGE_VERSION."
  warn "Useful diagnostics:"
  warn "  npm config get registry"
  warn "  npm ping"
  warn "  npm view $PACKAGE_NAME@$PACKAGE_VERSION version --registry=https://registry.npmjs.org/"
  warn "  npm config get proxy && npm config get https-proxy"
  exit 1
fi

HERMESLINK_BIN="$(resolve_hermeslink || true)"
if [ -z "$HERMESLINK_BIN" ]; then
  NPM_PREFIX="$(npm prefix -g 2>/dev/null || true)"
  if [ -n "$NPM_PREFIX" ]; then
    add_path_to_profile "$NPM_PREFIX/bin"
    HERMESLINK_BIN="$NPM_PREFIX/bin/hermeslink"
  fi
fi

if [ -z "$HERMESLINK_BIN" ]; then
  print_command_resolution_failure "$NPM_PREFIX"
  exit 1
fi

log "Hermes Link command: $HERMESLINK_BIN"
"$HERMESLINK_BIN" --version

if [ "$SKIP_DOCTOR" != "1" ]; then
  if supports_install_diagnostics; then
    log "Running install diagnostics"
    "$HERMESLINK_BIN" doctor --install || warn "install diagnostics failed"
  else
    warn "Install-only diagnostics are not available in this Hermes Link version; continuing with full diagnostics."
  fi
  log "Running Hermes Link diagnostics"
  "$HERMESLINK_BIN" doctor || warn "full diagnostics reported issues; follow the messages above"
fi

restart_and_verify_link

if command_exists hermeslink; then
  log "Done. Run 'hermeslink pair' to connect this computer with HermesPilot App."
else
  log "Done. The current shell still cannot find 'hermeslink' by name."
  warn "Use this command now, or open a new terminal after updating PATH:"
  printf '   %s pair\n' "$(quote_shell "$HERMESLINK_BIN")"
fi
