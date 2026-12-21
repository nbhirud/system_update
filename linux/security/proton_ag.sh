#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
#  proton_ag.sh -- install, update and configure every Proton tool that exists for
#  a Linux PC, on Fedora.  Intended location: <code base>/linux/security/proton_ag.sh
#
#  Tools (pick any combination).  Every tool has its own name; nothing is shared:
#    vpn            --vpn           Proton VPN GUI + CLI   (dnf repository)
#    mail           --mail          Proton Mail desktop    (includes Calendar; signed RPM)
#    pass           --pass          Proton Pass desktop app (RPM)
#    authenticator  --authenticator Proton Authenticator   (RPM)
#    meet           --meet          Proton Meet            (RPM)
#    lumo           --lumo          Lumo Desktop (AI)      (RPM)
#    lumocode       --lumo-code     Lumo Code, terminal coding agent (official installer;
#                                   asks for a typed y/N confirmation first)
#    drivecli       --drive-cli     Proton Drive command-line tool  (single binary)
#    passcli        --pass-cli      Proton Pass command-line tool   (single binary)
#    bridge         --bridge        Proton Mail Bridge     (IMAP/SMTP for Thunderbird; signed RPM)
#  --drive is RESERVED for the Proton Drive desktop app.  Proton has announced it
#  for Linux but has not released it, so --drive currently stops with an
#  explanation; it will get its own installer when the app exists.
#  Not available from Proton for Linux: Drive desktop app, Wallet; Calendar is part
#  of the Mail app.
#
#  Presets (--setup-type).  The tool lists are plain variables near the top of this
#  file (LIGHT_TOOLS, FULL_TOOLS) and can be replaced per run:
#    light  (default, alias minimal)  LIGHT_TOOLS   --light-tools a,b
#    full                             FULL_TOOLS    --full-tools a,b
#    none                             empty start (then add tools with flags)
#
#  How selection works
#    --setup-type light --meet   -> the light tools PLUS meet
#    --mail                      -> ONLY mail (no --setup-type given)
#    --setup-type none --mail    -> ONLY mail, even when a calling script always
#                                   passes --setup-type
#    --all                       -> every tool, including bridge
#    --except a,b                -> remove tools from whatever was selected
#    --update                    -> look at EVERY tool, update only those that are
#                                   installed.  --setup-type is ignored in update
#                                   mode; tool flags / --except narrow it down.
#
#  Modes
#    (default)       install the selection, then configure it; tools already at the
#                    latest version are skipped without downloading anything.
#    --update        update only what is installed.
#    --configure     apply the configuration below to installed tools (no installs).
#    --status        read-only table: installed version vs latest available.
#    --verify-setup  run only the verification checks (no changes at all).
#    --diagnose      time every external step (DNS, HTTPS, getters, rpm, gpg, dnf
#                    lock, sudo) so a "stuck" run can be pinned down in seconds.
#    --force         reinstall even when the installed version is current.
#
#  Configuration (every item is optional and has a default; empty = leave alone).
#  Set the variables near the top of this file, or pass  --config key=value
#  (repeatable).  Booleans accept yes/no.
#    key                       default  what it does
#    vpn.dns                   (empty)  Custom DNS inside the VPN (IPv4 list, e.g. your
#                                       NextDNS addresses); NetShield is switched off
#    vpn.tray-servers          (empty)  server names in the tray's right-click menu
#    vpn.disable-telemetry     yes      usage statistics + crash reports off
#    bridge.disable-telemetry  yes      Bridge's daily usage heartbeat off
#    bridge.disable-autoupdate yes      Bridge's self-updater off (this script updates it)
#    passcli.disable-telemetry yes      PROTON_PASS_DISABLE_TELEMETRY=1 for the CLI
#    passcli.key-provider      (empty)  keyring | fs | kernel | env  (CLI session key storage)
#    passcli.default-vault     (empty)  `pass-cli settings set default-vault`
#    passcli.default-format    (empty)  human | json
#    passcli.log-level         (empty)  trace|debug|info|warn|error|off
#    lumocode.harden-dir       yes      ~/.lumo made private (chmod 700)
#    lumocode.model            (empty)  default model written to ~/.lumo/config.json
#    lumocode.mouse-selection  (empty)  "classic" lets the terminal handle selection
#    autostart                 (empty)  tools to start at login, e.g. vpn,pass
#  Shortcuts: --nextdns-ips A,B   --vpn-tray-servers a,b,c
#  Read-only audit (always): Lumo Desktop's shell / file-write permissions are
#  reported by --verify-setup (their key names are not documented, so they are
#  not changed automatically).
#
#  Exit status: 0 = everything requested succeeded, 1 = at least one failure,
#  2 = usage / environment problem before anything was attempted.
#
#  ---- Run from the code base root --------------------------------------------
#    bash linux/security/proton_ag.sh --setup-type full --except meet
#    bash linux/security/proton_ag.sh --status
#
#  ---- Sample call (a): all options, from another script ----------------------
#    PROTON_SCRIPT="$SECURITY_DIR/proton_ag.sh"
#    proton_rc=0
#    bash "$PROTON_SCRIPT" \
#      --setup-type "$SETUP_TYPE" --lumo-code --bridge --except meet \
#      --light-tools vpn,mail --full-tools vpn,mail,pass,drive-cli \
#      --desktop "$DESKTOP" \
#      --filename-timestamp "$FILENAME_TIMESTAMP" \
#      --real-user "$REAL_USER" --home-dir "$HOME_DIR" \
#      --script-data-dir "$SCRIPT_DATA_DIR" \
#      --sysupdate-code-base-dir "$SYSUPDATE_CODE_BASE_DIR" \
#      --channel stable --min-rollout 0.1 --min-age-days 0 \
#      --vpn-key-fingerprint "$VPN_FPR" --mailto-handler org.mozilla.Thunderbird.desktop \
#      --nextdns-ips "$NEXTDNS_IP1,$NEXTDNS_IP2" --vpn-tray-servers "$SRV1,$SRV2,$SRV3" \
#      --config bridge.disable-autoupdate=yes --config autostart=vpn,pass \
#      --ntfy-url "$NTFY_URL" --force --no-scan --dry-run --skip-install --debug \
#      || proton_rc=$?
#    case "$proton_rc" in
#      0) log_success "Proton setup finished with no failures." ;;
#      1) log_warn "Proton setup finished, but some tools failed. See failed.txt and run.log in the log directory." ;;
#      *) log_error "Proton setup did not start (exit $proton_rc): bad option or environment problem." ;;
#    esac
#
#  ---- Sample call (b): mandatory only (everything has a default) --------------
#    bash "$PROTON_SCRIPT"                       # light
#    bash "$PROTON_SCRIPT" --setup-type full     # FULL_TOOLS
#    bash "$PROTON_SCRIPT" --vpn --pass-cli      # exactly these two
#
#  ---- Sample call (c): verification / status / update / diagnostics -----------
#    bash "$PROTON_SCRIPT" --verify-setup
#    bash "$PROTON_SCRIPT" --status
#    bash "$PROTON_SCRIPT" --update
#    bash "$PROTON_SCRIPT" --configure
#    bash "$PROTON_SCRIPT" --diagnose
#
#  Both "--opt value" and "--opt=value" are accepted.
#
#  Failure policy
#    One tool failing (manifest missing, download error, hash mismatch, dnf
#    error ...) NEVER stops the others.  The summary lists successes and failures.
#
#  Why there is no `set -e`
#    errexit is silently switched off inside `if f; then` / `f || g` contexts, so
#    it gives a false sense of safety, and it contradicts "keep going when one tool
#    fails".  Every step is checked explicitly and reports a reason via fail().
#    `set -u` (typos in variable names become errors) and `pipefail` (a failing
#    curl in `curl | grep` is not hidden) ARE used.  `set -x` is only available
#    through --debug and goes to a private file, never to the terminal or log.
#
#  Downloads are never deleted by this script: every run keeps its own directory
#  (RPMs, binaries, manifests, installers) under the script-data downloads folder.
##################################################################################

set -u
set -o pipefail
# Everything this script creates (downloads, logs, backups) is private to its
# owner.  Privileged commands get a normal umask through ROOT_CMD (see Helpers),
# otherwise rpm/dnf could create root-owned files with unusable modes.
umask 077

# Fail early with a clear message on an ancient bash (associative arrays need 4+).
if ((BASH_VERSINFO[0] < 4)); then
  echo "bash 4 or newer is required (found $BASH_VERSION)" >&2
  exit 2
fi


##################################################################################
# Colors and logging
##################################################################################
# Colors only when stdout is a terminal and NO_COLOR is not set (so journald and
# log files stay clean).
if [[ -t 1 && -z "${NO_COLOR:-}" ]]; then
  readonly GREEN=$'\033[0;32m' YELLOW=$'\033[1;33m' RED=$'\033[0;31m'
  readonly BLUE=$'\033[0;34m' CYAN=$'\033[0;36m' NC=$'\033[0m'
else
  readonly GREEN='' YELLOW='' RED='' BLUE='' CYAN='' NC=''
fi

LOG_FILE=""   # set once the log directory exists; every message is mirrored there

# Append a plain-text (no colour) copy of a message to the log file.
_to_log() { [[ -n "$LOG_FILE" ]] && printf '%s %s\n' "$(date '+%F %T')" "$*" >>"$LOG_FILE"; return 0; }

log_step()    { printf '\n%s== %s ==%s\n' "$CYAN" "$*" "$NC"; _to_log "== $* =="; }
log_info()    { printf '%s[INFO]%s %s\n' "$BLUE" "$NC" "$*"; _to_log "[INFO] $*"; }
log_success() { printf '%s[✓]%s %s\n' "$GREEN" "$NC" "$*"; _to_log "[OK] $*"; }
log_warn()    { printf '%s[!]%s %s\n' "$YELLOW" "$NC" "$*"; _to_log "[WARN] $*"; }
log_error()   { printf '%s[✗]%s %s\n' "$RED" "$NC" "$*" >&2; _to_log "[ERROR] $*"; }
# User data is always printed through %s (never inside the format string), so a
# '%' or backslash in a message cannot be misinterpreted by printf.
die()         { log_error "$*"; exit 2; }

# Per-tool failure plumbing.  fail() records WHY, logs it, and returns 1 so
# callers can write:   something || { fail "reason"; return 1; }
CURRENT_NAME=""; FAIL_REASON=""; LAST_OK_DETAIL=""
fail() { FAIL_REASON="$*"; log_error "$CURRENT_NAME: $*"; return 1; }

declare -a SUCCEEDED=() FAILED=() SKIPPED=() STATUS_ROWS=()

# run_step "Display name" function args...
# Runs one tool installer in isolation and files the result.
run_step() {
  CURRENT_NAME="$1"; shift
  FAIL_REASON=""; LAST_OK_DETAIL=""
  if "$@"; then
    # A detail starting with "~" marks "nothing to do" (tool not installed in
    # update mode); those are reported on one line instead of as successes.
    if [[ "${LAST_OK_DETAIL:-}" == "~"* ]]; then SKIPPED+=("${LAST_OK_DETAIL#\~}")
    else SUCCEEDED+=("${LAST_OK_DETAIL:-$CURRENT_NAME}"); fi
  else
    FAILED+=("$CURRENT_NAME -- ${FAIL_REASON:-unknown reason (see $LOG_FILE)}")
  fi
}


##################################################################################
# User defined variables (defaults; every one can be overridden by an option)
##################################################################################
REAL_USER=""
HOME_DIR=""
SCRIPT_DATA_DIR=""
SYSUPDATE_CODE_BASE_DIR=""
DESKTOP=""
FILENAME_TIMESTAMP=""

SETUP_TYPE="light"        # light|minimal|full|none  (see Overview)
SETUP_TYPE_GIVEN=0        # 1 when --setup-type was passed explicitly

# What the presets install.  Space- or comma-separated tool keys (vpn mail pass
# authenticator meet lumo lumocode drivecli passcli bridge).  Edit here for a permanent change,
# or pass --light-tools / --full-tools for a single run.
LIGHT_TOOLS="vpn mail"
FULL_TOOLS="vpn mail pass authenticator meet lumo lumocode drivecli passcli"

# ---- Proton VPN settings written into ~/.config/Proton/VPN (see vpn config) ----
# DNS servers to use INSIDE the VPN (Custom DNS; NetShield is switched off because
# Proton treats the two as mutually exclusive).  Fill in the IPv4 addresses of the
# NextDNS configuration of this device, comma separated, for example
# "A.B.C.D,E.F.G.H".  Empty = leave the VPN's DNS settings alone.
NEXTDNS_IPS=""
# Server names for the tray icon's right-click menu ("Pinned tray connections"),
# comma separated, for example "CH#10,SE#25,NL#40".  Empty = leave unchanged.
VPN_TRAY_SERVERS=""
VPN_DISABLE_TELEMETRY=1   # 1 = turn off anonymous usage statistics and crash reports

# ---- Optional configuration of the other tools (defaults are sensible; every ----
# ---- value can also be passed as  --config key=value) --------------------------
BRIDGE_DISABLE_TELEMETRY=1    # Bridge sends a daily usage heartbeat; 1 = disable it
BRIDGE_DISABLE_AUTOUPDATE=1   # Bridge downloads its own builds and runs them instead of
                              # the installed RPM; 1 = off, this script updates it instead
PASSCLI_DISABLE_TELEMETRY=1   # sets PROTON_PASS_DISABLE_TELEMETRY=1 for the Pass CLI
PASSCLI_KEY_PROVIDER=""       # keyring (default) | fs | kernel | env -- see Notes 20
PASSCLI_DEFAULT_VAULT=""      # vault name used when --vault-name is omitted
PASSCLI_DEFAULT_FORMAT=""     # human | json
PASSCLI_LOG_LEVEL=""          # trace | debug | info | warn | error | off
LUMOCODE_HARDEN_DIR=1         # ~/.lumo keeps session history as plain text: 1 = chmod 700
LUMOCODE_MODEL=""             # default model, e.g. lumo-max (empty = Lumo Code's default)
LUMOCODE_MOUSE_SELECTION=""   # "classic" = the terminal handles selecting/copying
AUTOSTART_TOOLS=""            # tools started at login, e.g. "vpn,pass"; empty = none
CHANNEL="stable"          # stable | beta | earlyaccess | alpha
# MIN_ROLLOUT="1"         # fraction 0..1: only builds rolled out to everybody
MIN_ROLLOUT="0.1"         # accept builds already at >= 10 % rollout (see Notes 3)
MIN_AGE_DAYS=0            # ignore releases younger than N days (soak period, Notes 7)
DRY_RUN=0                 # 1 = resolve and print only; no download/install
SKIP_INSTALL=0            # 1 = download + verify, but do not run dnf
SCAN_MODE="auto"          # auto = use ClamAV if installed | no
VPN_KEY_FINGERPRINT=""    # optional pin for the Proton VPN repo signing key
MAILTO_HANDLER=""         # desktop-file id to make the default mail client (optional)
NTFY_URL=""               # optional ntfy topic URL for a one-line result notification
FORCE=0
UPDATE_MODE=0
STATUS_MODE=0
VERIFY_ONLY=0
UNATTENDED=0              # set by the systemd timer: root, no sudo, no desktop integration
CONFIGURE_ONLY=0
DIAGNOSE=0
DEBUG=0

HEARTBEAT_SECS=20         # a "still running" line is printed this often during long steps

# Download URLs must be https and on one of these hosts (extended regex).
# Edit this if Proton ever serves files from a new domain.
PROTON_ALLOWED_URL_REGEX='^https://([a-z0-9-]+\.)*(proton\.me|protonvpn\.com|protondownload\.com)/'

# Lumo Code is installed with Proton's own installer script (see install_lumocode).
LUMOCODE_INSTALLER_URL="https://lumo.protondownload.com/code/latest/install.sh"
LUMOCODE_RELEASE_URL="https://lumo.protondownload.com/code/latest/release.txt"

# Paths of the optional unattended-update service (all root-owned, see Security).
AUTOUPDATE_NAME="proton-ag-update"
AUTOUPDATE_LIBEXEC_DIR="/usr/local/libexec/proton-ag"
AUTOUPDATE_UNIT_DIR="/etc/systemd/system"

# Fingerprints of the Proton VPN repository signing key, as published by Proton on
# https://protonvpn.com/support/official-linux-vpn-fedora (checked Dec 2026).
# The key is DIFFERENT for every Fedora release, so the table is keyed by release.
# A release that is not listed is only logged for manual comparison.
declare -A KNOWN_VPN_KEY_FPR=(
  [45]="D3AA11B3B1BFB96DF3CA26A2D59CE240EB3EE0B0"
)


##################################################################################
# Tool catalogue
##################################################################################
# Install order matters only for readability of the summary.
ALL_TOOLS=(vpn mail pass authenticator meet lumo lumocode drivecli passcli bridge)

declare -A TOOL_NAME=(
  [vpn]="Proton VPN"            [mail]="Proton Mail"      [pass]="Proton Pass"
  [authenticator]="Proton Authenticator" [meet]="Proton Meet"
  [lumo]="Lumo Desktop"         [bridge]="Proton Mail Bridge"
  [drivecli]="Proton Drive CLI" [passcli]="Proton Pass CLI"
  [lumocode]="Lumo Code"
)

# How each tool is delivered:
#   repo = dnf repository (VPN)   rpm = RPM named in a manifest
#   bin  = single executable named in a manifest
#   script = Proton's own installer script, run only after an explicit y/N
declare -A TOOL_KIND=(
  [vpn]=repo [mail]=rpm [pass]=rpm [authenticator]=rpm [meet]=rpm [lumo]=rpm
  [bridge]=rpm [drivecli]=bin [passcli]=bin [lumocode]=script
)

# Lower-case regex that identifies the installed RPM of each RPM tool.  Names are
# matched case-insensitively (the candidate is lower-cased first).  Package names
# that turn out differently are learned automatically after the first install
# (see learn_pkg_name) so a wrong guess here never breaks --update.
declare -A TOOL_PKG_RE=(
  [vpn]='^proton-vpn-(gnome-desktop|gtk-app)$'
  [mail]='^proton-?mail(-desktop)?$'
  [pass]='^proton-?pass(-desktop)?$'
  [authenticator]='^proton-?authenticator(-desktop)?$'
  [meet]='^proton-?meet(-desktop)?$'
  [lumo]='^(proton-?)?lumo(-desktop)?$'
  [bridge]='^(protonmail-bridge|proton-?mail-bridge)$'
)

# Where single-binary tools are installed (root-owned, so the root update timer
# can replace them and a user-level process cannot tamper with them).
declare -A TOOL_BIN_PATH=(
  [drivecli]="/usr/local/bin/proton-drive"
  [passcli]="/usr/local/bin/pass-cli"
  [lumocode]=""      # user-level (~/.local/bin/lumo); filled in by resolve_settings
)

# Tools that are updated by this script (everything that is not in a dnf repo).
MANIFEST_TOOLS=(mail pass authenticator meet lumo bridge drivecli passcli)

# RPM signature policy.  Value = URL of Proton's public key.  The policy decides
# what a missing/failed verification means:
#   require       the RPM must verify, otherwise nothing is installed
#   since:X.Y.Z   Proton signs releases from version X.Y.Z on; those must verify,
#                 older ones only produce a warning
declare -A TOOL_SIG_KEY_URL=(
  [bridge]="https://proton.me/download/bridge/bridge_pubkey.gpg"
  [mail]="https://proton.me/download/mail/linux/RPM-GPG-KEY-proton-mail"
)
declare -A TOOL_SIG_POLICY=(
  [bridge]="require"
  [mail]="since:1.16.0"
)

# Manifest candidates per tool.  Every candidate is queried and the highest
# version wins; candidates that 404 are skipped silently (see Notes 4).
manifest_urls_for() {
  case "$1" in
    authenticator) printf '%s\n' "https://proton.me/download/authenticator/linux/version.json" ;;
    pass)          printf '%s\n' \
                     "https://proton.me/download/PassDesktop/linux/x64/version.json" \
                     "https://proton.me/download/pass/linux/x64/version.json" \
                     "https://proton.me/download/pass/linux/version.json" ;;
    mail)          printf '%s\n' "https://proton.me/download/mail/linux/version.json" ;;
    meet)          printf '%s\n' "https://proton.me/download/meet/linux/version.json" ;;
    lumo)          printf '%s\n' \
                     "https://proton.me/download/lumo/linux/version.json" \
                     "https://proton.me/download/lumo/linux/x64/version.json" ;;
    bridge)        printf '%s\n' \
                     "https://proton.me/download/bridge/version_linux.json" \
                     "https://proton.me/download/bridge/current_version_linux.json" ;;
    drivecli)      printf '%s\n' "https://proton.me/download/drive/cli/version.json" ;;
    passcli)       # the beta channel has its own manifest file
                   [[ "$CHANNEL" == stable ]] || printf '%s\n' "https://proton.me/download/pass-cli/versions.beta.json"
                   printf '%s\n' "https://proton.me/download/pass-cli/versions.json" ;;
    *) return 1 ;;
  esac
}
# Manifest shape: "releases" = Proton's Releases[]/File[] format, "flat" = one
# record with a Version and an rpm file name (Bridge's older format).
tool_manifest_kind() { [[ "$1" == bridge ]] && printf flat || printf releases; }

# Regex that picks the right file for this machine out of a binary manifest.
bin_url_regex() {
  local m; m="$(uname -m)"
  case "$1:$m" in
    drivecli:x86_64)  printf '%s' '/linux-x64/proton-drive$' ;;
    drivecli:aarch64) printf '%s' '/linux-arm64/proton-drive$' ;;
    passcli:x86_64)  printf '%s' 'linux-x86_64([^/]*)?$' ;;
    passcli:aarch64) printf '%s' 'linux-aarch64([^/]*)?$' ;;
    *) return 1 ;;
  esac
}

# The name "drive" is reserved for the Proton Drive DESKTOP app (not released for
# Linux yet).  It never silently maps to the command-line tool.
check_reserved_tool() {
  case "${1,,}" in
    drive|drive-app|proton-drive-app)
      die "'drive' is reserved for the Proton Drive desktop app, which Proton has not released for Linux yet. For the command-line tool use --drive-cli (key: drivecli)." ;;
  esac
}

canon_tool() {
  case "${1,,}" in
    vpn|protonvpn|proton-vpn)            printf vpn ;;
    mail|protonmail|proton-mail)         printf mail ;;
    pass|protonpass|proton-pass)         printf pass ;;
    auth|authenticator|proton-authenticator) printf authenticator ;;
    meet|protonmeet|proton-meet)         printf meet ;;
    lumo|lumo-desktop)                   printf lumo ;;
    lumo-code|lumocode)                  printf lumocode ;;
    bridge|mail-bridge|protonmail-bridge) printf bridge ;;
    drive-cli|drivecli|proton-drive-cli) printf drivecli ;;
    pass-cli|passcli|pass_cli|proton-pass-cli) printf passcli ;;
    *) return 1 ;;
  esac
}

# --config key  ->  the variable it sets.  Only these keys exist.
declare -A CONFIG_VARS=(
  [vpn.dns]=NEXTDNS_IPS                       [vpn.tray-servers]=VPN_TRAY_SERVERS
  [vpn.disable-telemetry]=VPN_DISABLE_TELEMETRY
  [bridge.disable-telemetry]=BRIDGE_DISABLE_TELEMETRY
  [bridge.disable-autoupdate]=BRIDGE_DISABLE_AUTOUPDATE
  [passcli.disable-telemetry]=PASSCLI_DISABLE_TELEMETRY
  [passcli.key-provider]=PASSCLI_KEY_PROVIDER [passcli.default-vault]=PASSCLI_DEFAULT_VAULT
  [passcli.default-format]=PASSCLI_DEFAULT_FORMAT [passcli.log-level]=PASSCLI_LOG_LEVEL
  [lumocode.harden-dir]=LUMOCODE_HARDEN_DIR   [lumocode.model]=LUMOCODE_MODEL
  [lumocode.mouse-selection]=LUMOCODE_MOUSE_SELECTION
  [autostart]=AUTOSTART_TOOLS
)
CONFIG_BOOL_VARS=(VPN_DISABLE_TELEMETRY BRIDGE_DISABLE_TELEMETRY BRIDGE_DISABLE_AUTOUPDATE
                  PASSCLI_DISABLE_TELEMETRY LUMOCODE_HARDEN_DIR)


##################################################################################
# Named Options processing
##################################################################################
usage() {
  cat <<'USAGE'
Usage: bash linux/security/proton_ag.sh [options]

Tool selection (see the Overview at the top of the script):
  -t, --setup-type TYPE         light|minimal (default) | full | none
      --light-tools a,b         replace the tools installed by "light"
      --full-tools a,b          replace the tools installed by "full"
      --vpn --mail --pass --authenticator --meet --lumo --bridge
      --lumo-code               Lumo Code terminal agent (asks y/N first)
      --drive-cli --pass-cli    the two command-line tools
      --all                     every tool, including bridge
      --tools a,b,c             same as the flags above, as a comma list
      --except a,b              remove tools from the selection
  Tool keys: vpn mail pass authenticator meet lumo lumocode drivecli passcli bridge
  (--drive is reserved for the future Proton Drive desktop app)

Modes:
      --update                  update ONLY tools that are installed (ignores
                                --setup-type; tool flags / --except narrow it)
      --configure               apply the configuration to installed tools only
      --status                  show installed vs latest versions; change nothing
      --verify-setup            run the verification checks only
      --diagnose                time every external step to find what hangs
      --force                   reinstall even if the version is current
      --dry-run                 resolve versions/URLs only; change nothing
      --skip-install            download and verify, but do not install

Configuration (all optional; see the Overview for keys and defaults):
      --config KEY=VALUE        repeatable, for example
                                  --config bridge.disable-autoupdate=no
                                  --config autostart=vpn,pass
      --nextdns-ips A,B         shortcut for --config vpn.dns=A,B
      --vpn-tray-servers a,b,c  shortcut for --config vpn.tray-servers=a,b,c
      --vpn-config              same as --configure --vpn

Environment (all optional; auto-detected):
  -d, --desktop NAME            kde|gnome|...
      --filename-timestamp TS   shared suffix for run directories (default: now)
      --real-user USER          must be the invoking user (default: current)
      --home-dir PATH
      --script-data-dir PATH    default: ~/nb/nb_script_data
      --sysupdate-code-base-dir P  default: derived from this script's location

Policy:
      --channel CH              stable|beta|earlyaccess|alpha (default stable)
      --min-rollout N           0..1 (1 = only builds rolled out to everybody)
      --min-age-days N          ignore releases younger than N days (default 0)
      --vpn-key-fingerprint F   require this fingerprint for the VPN repo key
      --no-scan                 skip the ClamAV scan even if ClamAV exists
      --mailto-handler ID       desktop-file id to set as default mail client
      --ntfy-url URL            POST a one-line result to this ntfy topic
      --debug                   write a shell trace to a private file in the log dir
      --unattended              used by the systemd timer (root, no sudo)
  -h, --help
USAGE
}

declare -a EXPLICIT_TOOLS=() EXCLUDED_TOOLS=()
ALL_FLAG=0

add_tool_list() {   # add_tool_list "a,b,c" ARRAYNAME
  local list="$1" name="$2" item canon
  local -n dest_list="$name"
  # Accept "a,b c" (commas and/or spaces).
  read -r -a _items <<<"${list//,/ }"
  for item in "${_items[@]}"; do
    [[ -n "$item" ]] || continue
    check_reserved_tool "$item"
    canon="$(canon_tool "$item")" || die "Unknown tool '$item' (valid: ${ALL_TOOLS[*]})"
    dest_list+=("$canon")
  done
}

# --config key=value : sets the variable behind the key (fixed table, no eval).
set_config_pair() {
  local pair="$1" key val
  [[ "$pair" == *=* ]] || die "--config needs key=value (valid keys: ${!CONFIG_VARS[*]})"
  key="${pair%%=*}"; val="${pair#*=}"
  [[ -n "${CONFIG_VARS[$key]:-}" ]] || die "Unknown config key '$key' (valid: ${!CONFIG_VARS[*]})"
  printf -v "${CONFIG_VARS[$key]}" '%s' "$val"
}

parse_args() {
  # Split "--opt=value" into "--opt" "value" so both styles work.
  local -a args=(); local a
  for a in "$@"; do
    if [[ "$a" == --*=* ]]; then args+=("${a%%=*}" "${a#*=}"); else args+=("$a"); fi
  done
  set -- "${args[@]}"

  while (($#)); do
    # --- flags (no value) ---
    case "$1" in
      -h|--help)      usage; exit 0 ;;
      --dry-run)      DRY_RUN=1; shift; continue ;;
      --skip-install) SKIP_INSTALL=1; shift; continue ;;
      --no-scan)      SCAN_MODE="no"; shift; continue ;;
      --force)        FORCE=1; shift; continue ;;
      --update)       UPDATE_MODE=1; shift; continue ;;
      --status)       STATUS_MODE=1; shift; continue ;;
      --verify-setup) VERIFY_ONLY=1; shift; continue ;;
      --configure)    CONFIGURE_ONLY=1; shift; continue ;;
      --vpn-config)   CONFIGURE_ONLY=1; EXPLICIT_TOOLS+=(vpn); shift; continue ;;
      --drive|--drive-app)
        check_reserved_tool "${1#--}" ;;
      --diagnose)     DIAGNOSE=1; shift; continue ;;
      --unattended)   UNATTENDED=1; shift; continue ;;
      --debug)        DEBUG=1; shift; continue ;;
      --all)          ALL_FLAG=1; shift; continue ;;
      --vpn|--mail|--pass|--authenticator|--auth|--meet|--lumo|--bridge|\
      --lumo-code|--lumocode|--drive-cli|--drivecli|--pass-cli|--passcli)
        EXPLICIT_TOOLS+=("$(canon_tool "${1#--}")"); shift; continue ;;
    esac
    # --- options with a value ---
    # An EMPTY value is allowed on purpose: a calling script may pass
    # --desktop "$DESKTOP" with DESKTOP unset, which must mean "auto-detect".
    case "$1" in
      -t|--setup-type|-d|--desktop|--filename-timestamp|--real-user|--home-dir|\
      --script-data-dir|--sysupdate-code-base-dir|--channel|--min-rollout|\
      --min-age-days|--vpn-key-fingerprint|--mailto-handler|--ntfy-url|\
      --tools|--except|--light-tools|--full-tools|--nextdns-ips|--vpn-tray-servers|--config) ;;
      *) die "Unknown option: $1 (see --help)" ;;
    esac
    (($# >= 2)) || die "Option $1 needs a value (see --help)"
    case "$1" in
      -t|--setup-type)            SETUP_TYPE="$2"; SETUP_TYPE_GIVEN=1 ;;
      -d|--desktop)               DESKTOP="$2" ;;
      --filename-timestamp)       FILENAME_TIMESTAMP="$2" ;;
      --real-user)                REAL_USER="$2" ;;
      --home-dir)                 HOME_DIR="$2" ;;
      --script-data-dir)          SCRIPT_DATA_DIR="$2" ;;
      --sysupdate-code-base-dir)  SYSUPDATE_CODE_BASE_DIR="$2" ;;
      --channel)                  CHANNEL="$2" ;;
      --min-rollout)              MIN_ROLLOUT="$2" ;;
      --min-age-days)             MIN_AGE_DAYS="$2" ;;
      --vpn-key-fingerprint)      VPN_KEY_FINGERPRINT="$2" ;;
      --mailto-handler)           MAILTO_HANDLER="$2" ;;
      --ntfy-url)                 NTFY_URL="$2" ;;
      --config)                   set_config_pair "$2" ;;
      --light-tools)              LIGHT_TOOLS="$2" ;;
      --full-tools)               FULL_TOOLS="$2" ;;
      --nextdns-ips)              NEXTDNS_IPS="$2" ;;
      --vpn-tray-servers)         VPN_TRAY_SERVERS="$2" ;;
      --tools)                    add_tool_list "$2" EXPLICIT_TOOLS ;;
      --except)                   add_tool_list "$2" EXCLUDED_TOOLS ;;
      *) die "Unknown option: $1 (see --help)" ;;
    esac
    shift 2
  done
}

# Turn presets + flags into the final ordered list in SELECTED_TOOLS.
declare -a SELECTED_TOOLS=()
compute_selection() {
  local -A sel=()
  local t item canon

  # Preset lists are validated here, so a typo in LIGHT_TOOLS/FULL_TOOLS is caught
  # no matter whether the list came from the variable or from an option.
  preset_add() {   # preset_add "list as text"
    read -r -a _p <<<"${1//,/ }"
    for item in "${_p[@]}"; do
      [[ -n "$item" ]] || continue
      check_reserved_tool "$item"
      canon="$(canon_tool "$item")" || die "Unknown tool '$item' in a preset list (valid: ${ALL_TOOLS[*]})"
      sel[$canon]=1
    done
  }

  if ((UPDATE_MODE || STATUS_MODE || VERIFY_ONLY || CONFIGURE_ONLY)); then
    # These modes only LOOK at tools that already exist, so a preset would just
    # hide installed tools from them.  Start from everything; explicit tool flags
    # (and --except) narrow it down.  A calling script that always passes
    # --setup-type therefore still updates every installed tool.
    ((SETUP_TYPE_GIVEN)) && log_info "--setup-type is ignored in update/status/verify/configure mode (all installed tools are considered)"
    if ((${#EXPLICIT_TOOLS[@]} == 0 || ALL_FLAG)); then
      for t in "${ALL_TOOLS[@]}"; do sel[$t]=1; done
    fi
  elif ((SETUP_TYPE_GIVEN)); then
    case "$SETUP_TYPE" in
      light|minimal|min) preset_add "$LIGHT_TOOLS" ;;
      full)              preset_add "$FULL_TOOLS" ;;
      all)               ALL_FLAG=1 ;;
      none)              ;;
      *) die "--setup-type must be light (alias minimal), full, all or none" ;;
    esac
  elif ((${#EXPLICIT_TOOLS[@]} == 0 && ALL_FLAG == 0)); then
    # Nothing chosen at all: the light preset is the default.
    preset_add "$LIGHT_TOOLS"
  fi

  ((ALL_FLAG)) && for t in "${ALL_TOOLS[@]}"; do sel[$t]=1; done
  for t in "${EXPLICIT_TOOLS[@]}"; do sel[$t]=1; done
  for t in "${EXCLUDED_TOOLS[@]}"; do unset "sel[$t]"; done

  for t in "${ALL_TOOLS[@]}"; do [[ -n "${sel[$t]:-}" ]] && SELECTED_TOOLS+=("$t"); done
  ((${#SELECTED_TOOLS[@]})) || die "No tool selected (use --setup-type, a tool flag such as --vpn, or --all)."
}

tool_selected() { local t; for t in "${SELECTED_TOOLS[@]}"; do [[ "$t" == "$1" ]] && return 0; done; return 1; }


##################################################################################
# Inferred variables (dynamically identified)
##################################################################################
RPM_INVENTORY=""        # cached "name<TAB>version" lines of installed RPMs
ROOT=()                 # command prefix that runs something as root (set below)

resolve_settings() {
  # Normal runs must NOT be root (downloads/logs would end up root-owned).  The
  # systemd timer is the one exception: it runs as root on purpose, from a
  # root-owned copy of this script, and keeps its data under /var/lib.
  if [[ "$(id -u)" -eq 0 ]]; then
    ((UNATTENDED)) || die "Do not run as root or with sudo; the script calls sudo only where needed (a root run would also put downloads/logs under root's ownership)."
    ROOT=(bash -c 'umask 022; exec "$@"' _)
  else
    ((! UNATTENDED)) || die "--unattended is for the root systemd service only."
    ROOT=(sudo bash -c 'umask 022; exec "$@"' _)
  fi

  SETUP_TYPE="${SETUP_TYPE,,}"; : "${SETUP_TYPE:=light}"
  CHANNEL="${CHANNEL,,}";       : "${CHANNEL:=stable}"
  : "${MIN_ROLLOUT:=1}"; : "${MIN_AGE_DAYS:=0}"

  case "$CHANNEL" in stable|beta|earlyaccess|alpha) ;; *) die "--channel must be stable|beta|earlyaccess|alpha" ;; esac
  [[ "$MIN_ROLLOUT" =~ ^[0-9]+(\.[0-9]+)?$ ]] || die "--min-rollout must be a number such as 1 or 0.5"
  [[ "$MIN_AGE_DAYS" =~ ^[0-9]+$ ]] || die "--min-age-days must be a whole number"
  VPN_KEY_FINGERPRINT="${VPN_KEY_FINGERPRINT^^}"; VPN_KEY_FINGERPRINT="${VPN_KEY_FINGERPRINT// /}"
  if [[ -n "$VPN_KEY_FINGERPRINT" && ! "$VPN_KEY_FINGERPRINT" =~ ^[0-9A-F]{40}$ ]]; then
    die "--vpn-key-fingerprint must be 40 hex characters"
  fi
  [[ -z "$MAILTO_HANDLER" || "$MAILTO_HANDLER" =~ ^[A-Za-z0-9._-]+\.desktop$ ]] || die "--mailto-handler must look like org.mozilla.Thunderbird.desktop"
  [[ -z "$NTFY_URL" || "$NTFY_URL" =~ ^https://[^[:space:]]+$ ]] || die "--ntfy-url must be an https URL"
  validate_vpn_settings
  validate_config

  # --status is "--update --dry-run" with a table at the end.
  if ((STATUS_MODE)); then UPDATE_MODE=1; DRY_RUN=1; fi
  # --verify-setup never changes anything.
  if ((VERIFY_ONLY)); then DRY_RUN=1; fi

  if ((UNATTENDED)); then
    # Root service: no home directory, no desktop.  State lives under /var/lib.
    REAL_USER="root"; HOME_DIR="/root"
    : "${SCRIPT_DATA_DIR:=${STATE_DIRECTORY:-/var/lib/proton-ag}}"
    : "${FILENAME_TIMESTAMP:=$(date +%Y-%m-%d_%H-%M-%S)}"
    UPDATE_MODE=1
  else
    local me; me="$(id -un)"
    : "${REAL_USER:=$me}"
    [[ "$REAL_USER" == "$me" ]] || die "--real-user ($REAL_USER) differs from the invoking user ($me). Run the script as that user instead."
    if [[ -z "$HOME_DIR" ]]; then HOME_DIR="$(getent passwd "$REAL_USER" | cut -d: -f6)"; fi
    [[ -n "$HOME_DIR" && -d "$HOME_DIR" ]] || die "Could not determine home directory for $REAL_USER"
    NBDIR="$HOME_DIR/nb"
    : "${SCRIPT_DATA_DIR:=$NBDIR/nb_script_data}"
    # The code base root is two levels above this script when it lives in
    # <root>/linux/security/ (the intended location), so it works from any
    # working directory and with relative invocations such as
    # `bash linux/security/proton_ag.sh`.  Otherwise fall back to the standard path.
    TOOL_BIN_PATH[lumocode]="$HOME_DIR/.local/bin/lumo"
    if [[ -z "$SYSUPDATE_CODE_BASE_DIR" ]]; then
      local here; here="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"
      if [[ "$here" == */linux/security ]]; then SYSUPDATE_CODE_BASE_DIR="${here%/linux/security}"
      else SYSUPDATE_CODE_BASE_DIR="$NBDIR/CodeProjects/system_update"; fi
    fi
    : "${FILENAME_TIMESTAMP:=$(date +%Y-%m-%d_%H-%M-%S)}"
  fi

  [[ "$FILENAME_TIMESTAMP" =~ ^[A-Za-z0-9._-]+$ ]] || die "--filename-timestamp may contain only letters, digits, . _ -"
  [[ "$SCRIPT_DATA_DIR" == /* ]] || die "--script-data-dir must be an absolute path"

  # Per-package directories: <base>/<package> and <base>/<package>_<timestamp>.
  PROTON_DOWNLOAD_DIR_BASE="$SCRIPT_DATA_DIR/downloads/proton_ag"
  PROTON_CURRENT_DOWNLOAD_DIR="$PROTON_DOWNLOAD_DIR_BASE/proton_ag_${FILENAME_TIMESTAMP}"
  PROTON_BACKUP_DIR_BASE="$SCRIPT_DATA_DIR/backups/proton_ag"
  PROTON_CURRENT_BACKUP_DIR="$PROTON_BACKUP_DIR_BASE/proton_ag_${FILENAME_TIMESTAMP}"
  PROTON_LOG_DIR_BASE="$SCRIPT_DATA_DIR/logs/proton_ag"
  PROTON_CURRENT_LOG_DIR="$PROTON_LOG_DIR_BASE/proton_ag_${FILENAME_TIMESTAMP}"
  PROTON_STATE_DIR="$SCRIPT_DATA_DIR/state/proton_ag"
  MANIFEST_DIR="$PROTON_CURRENT_DOWNLOAD_DIR/manifests"
  GETTER_DIR="${SYSUPDATE_CODE_BASE_DIR:-}/linux/commong"
}

# Normalise and validate every configuration value (booleans, enumerations, lists).
normalise_bool() {   # normalise_bool VARNAME : yes/no/true/false/on/off/1/0 -> 1 or 0
  local -n _v="$1"
  case "${_v,,}" in
    1|yes|y|true|on)  _v=1 ;;
    0|no|n|false|off) _v=0 ;;
    *) die "'${_v}' is not a valid yes/no value for $1" ;;
  esac
}
validate_config() {
  local v t item
  for v in "${CONFIG_BOOL_VARS[@]}"; do normalise_bool "$v"; done
  case "${PASSCLI_KEY_PROVIDER,,}" in ""|keyring|fs|kernel|env) PASSCLI_KEY_PROVIDER="${PASSCLI_KEY_PROVIDER,,}" ;;
    *) die "passcli.key-provider must be keyring, fs, kernel or env" ;; esac
  case "${PASSCLI_DEFAULT_FORMAT,,}" in ""|human|json) PASSCLI_DEFAULT_FORMAT="${PASSCLI_DEFAULT_FORMAT,,}" ;;
    *) die "passcli.default-format must be human or json" ;; esac
  case "${PASSCLI_LOG_LEVEL,,}" in ""|trace|debug|info|warn|error|off) PASSCLI_LOG_LEVEL="${PASSCLI_LOG_LEVEL,,}" ;;
    *) die "passcli.log-level must be trace, debug, info, warn, error or off" ;; esac
  [[ "$LUMOCODE_MOUSE_SELECTION" == "" || "$LUMOCODE_MOUSE_SELECTION" == classic ]] \
    || die "lumocode.mouse-selection must be 'classic' (or empty)"
  [[ -z "$LUMOCODE_MODEL" || "$LUMOCODE_MODEL" =~ ^[A-Za-z0-9._:/-]+$ ]] || die "lumocode.model contains unexpected characters"
  [[ -z "$PASSCLI_DEFAULT_VAULT" || "$PASSCLI_DEFAULT_VAULT" =~ ^[^[:cntrl:]]+$ ]] || die "passcli.default-vault contains control characters"
  # autostart: only tools that have a desktop launcher
  AUTOSTART_LIST=()
  if [[ -n "$AUTOSTART_TOOLS" ]]; then
    read -r -a _a <<<"${AUTOSTART_TOOLS//,/ }"
    for item in "${_a[@]}"; do
      check_reserved_tool "$item"
      t="$(canon_tool "$item")" || die "autostart: unknown tool '$item'"
      case "$t" in vpn|mail|pass|authenticator|meet|lumo|bridge) AUTOSTART_LIST+=("$t") ;;
        *) die "autostart: '$t' has no desktop launcher (valid: vpn mail pass authenticator meet lumo bridge)" ;; esac
    done
  fi
}
declare -a AUTOSTART_LIST=()

# Normalised VPN settings (filled by validate_vpn_settings).
declare -a VPN_DNS_LIST=() VPN_TRAY_LIST=()
validate_vpn_settings() {
  local ip oct item; local -a parts=()
  VPN_DNS_LIST=(); VPN_TRAY_LIST=()
  if [[ -n "$NEXTDNS_IPS" ]]; then
    read -r -a parts <<<"${NEXTDNS_IPS//,/ }"
    for ip in "${parts[@]}"; do
      [[ "$ip" =~ ^([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})\.([0-9]{1,3})$ ]] \
        || die "DNS address '$ip' is not an IPv4 address (Proton's custom DNS list takes IPv4)"
      for oct in "${BASH_REMATCH[@]:1}"; do ((10#$oct <= 255)) || die "DNS address '$ip' has an octet above 255"; done
      VPN_DNS_LIST+=("$ip")
    done
  fi
  if [[ -n "$VPN_TRAY_SERVERS" ]]; then
    read -r -a parts <<<"${VPN_TRAY_SERVERS//,/ }"
    for item in "${parts[@]}"; do
      item="${item^^}"
      # Server names look like CH#10, US-NY#25, CH-US#3 (Secure Core), SE-FREE#1.
      [[ "$item" =~ ^[A-Z]{2}(-[A-Z]+){0,2}#[0-9]+$ ]] \
        || die "Server name '$item' does not look like CH#10 / US-NY#25 / CH-US#3"
      VPN_TRAY_LIST+=("$item")
    done
  fi
}

normalise_desktop() {
  case "${1,,}" in
    *kde*|*plasma*) printf kde ;;
    *gnome*)        printf gnome ;;
    '')             printf unknown ;;
    *)              printf '%s' "${1,,}" ;;
  esac
}

detect_desktop() {
  ((UNATTENDED)) && { DESKTOP="none"; return 0; }
  local raw="$DESKTOP" getter="$GETTER_DIR/get_desktop_env.sh"
  # 1) value from caller  2) getter script  3) the session's own variables
  if [[ -z "$raw" && -r "$getter" ]]; then raw="$(timeout 10 bash "$getter" </dev/null 2>/dev/null | head -n1)"; fi
  [[ -n "$raw" ]] || raw="${XDG_CURRENT_DESKTOP:-${XDG_SESSION_DESKTOP:-}}"
  DESKTOP="$(normalise_desktop "$raw")"
}

detect_fedora_version() {
  # Only Fedora is supported: the packages are RPMs and the VPN repository is
  # published per Fedora release.
  local id=""
  [[ -r /etc/os-release ]] && id="$(. /etc/os-release; printf '%s' "${ID:-}")"
  [[ "$id" == fedora ]] || die "This script supports Fedora only (found ID='${id:-unknown}')."

  # `rpm -E %fedora` is canonical and immune to /etc/fedora-release wording
  # (e.g. "Fedora Asahi Remix release 43" breaks `cut -d' ' -f3`).
  local from_rpm from_getter getter="$GETTER_DIR/get_fedora_release_version.sh"
  from_rpm="$(rpm -E %fedora 2>/dev/null)"
  [[ "$from_rpm" =~ ^[0-9]+$ ]] || from_rpm=""
  from_getter=""
  [[ -r "$getter" ]] && from_getter="$(timeout 10 sh "$getter" </dev/null 2>/dev/null | head -n1)"
  [[ "$from_getter" =~ ^[0-9]+$ ]] || from_getter=""
  if [[ -n "$from_rpm" && -n "$from_getter" && "$from_rpm" != "$from_getter" ]]; then
    log_warn "The getter script says Fedora $from_getter but rpm says $from_rpm; trusting rpm."
  fi
  FEDORA_RELEASE_VERSION="${from_rpm:-$from_getter}"
  [[ -n "$FEDORA_RELEASE_VERSION" ]] || die "Could not determine the Fedora release number"
}

require_tools() {
  local t missing=0
  for t in curl rpm dnf sha512sum sort sed grep tee mktemp cut head tail uname getent timeout awk; do
    command -v "$t" >/dev/null 2>&1 || { log_error "Required command not found: $t"; missing=1; }
  done
  ((UNATTENDED)) || command -v sudo >/dev/null 2>&1 || { log_error "Required command not found: sudo"; missing=1; }
  ((missing == 0)) || die "Install the missing tools and re-run."
}


##################################################################################
# Helpers
##################################################################################

# ---- long-running commands that can never hang silently ----------------------
# run_logged "what this does" MAX_SECONDS command args...
# Shows the command's output AND appends it to the log, returns ITS exit status
# (not tee's), enforces a time limit (exit 124 = timed out) and prints a
# "still running" line every HEARTBEAT_SECS so a slow step (ClamAV loading its
# signatures, a locked dnf, a stalled download) is visible instead of looking
# like a freeze.  The command runs in the background with stdin closed, so
# nothing can sit waiting for keyboard input unnoticed.
run_logged() {
  local desc="$1" secs="$2"; shift 2
  local start=$SECONDS next=$HEARTBEAT_SECS pid rc
  _to_log "RUN ($desc, limit ${secs}s): $*"
  # --foreground: without it `timeout` moves the command into a background process
  # group, and anything that touches the terminal (a sudo password prompt) would be
  # stopped by the kernel (SIGTTIN) and look like a hang.
  ( timeout --foreground -k 15 "$((secs + ${RUN_SLACK:-0}))" "$@" 2>&1 | tee -a "$LOG_FILE"; exit "${PIPESTATUS[0]}" ) </dev/null &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    sleep 1
    if ((SECONDS - start >= next)); then
      log_info "still running: $desc ($((SECONDS - start))s elapsed, limit ${secs}s)"
      next=$((next + HEARTBEAT_SECS))
    fi
  done
  wait "$pid"; rc=$?
  ((rc == 124)) && log_error "$desc: timed out after ${secs}s"
  return "$rc"
}

# as_root_logged "what" MAX_SECONDS command args...   (privileged run_logged)
# The time limit is applied INSIDE the privileged process (root's `timeout`), so
# the limit still works even though sudo itself cannot be killed by a user.
as_root_logged() {
  local desc="$1" secs="$2"; shift 2
  [[ "${1:-}" == dnf ]] && warn_if_pkg_busy
  # RUN_SLACK gives the outer (user-side) timer 30 s more than root's inner one,
  # so the inner timeout fires first and reports the real exit code.
  RUN_SLACK=30 run_logged "$desc" "$secs" "${ROOT[@]}" timeout -k 15 "$secs" "$@"
}

# Keep the sudo credential fresh for the whole run.  Without this the 5-minute
# sudo timeout can expire in the middle of a long scan or download and the next
# dnf step would stop at a password prompt that is easy to miss.
SUDO_KEEPALIVE_PID=""
start_sudo_keepalive() {
  ((UNATTENDED)) && return 0
  [[ -z "$SUDO_KEEPALIVE_PID" ]] || return 0      # already running
  sudo -v || die "sudo authentication failed; nothing was changed."
  # The helper's output streams are closed on purpose.  If it kept the caller's
  # stdout, a leftover `sleep` would hold the pipe open after this script exits and
  # a calling script doing `bash proton_ag.sh | tee log` would wait for it.
  ( exec >/dev/null 2>&1 </dev/null
    while kill -0 "$$" 2>/dev/null; do sleep 45 & wait $!; sudo -n -v 2>/dev/null || exit 0; done ) &
  SUDO_KEEPALIVE_PID=$!
}
stop_sudo_keepalive() {
  [[ -n "$SUDO_KEEPALIVE_PID" ]] || return 0
  pkill -P "$SUDO_KEEPALIVE_PID" 2>/dev/null     # its current sleep
  kill "$SUDO_KEEPALIVE_PID" 2>/dev/null
  SUDO_KEEPALIVE_PID=""
  return 0
}

# ---- network + verification primitives --------------------------------------
# fetch URL DEST MAX_SECONDS
# HTTPS only (also across redirects), TLS >= 1.2, retries on transient errors
# (not on 404, so probing candidate URLs stays fast).  Written to DEST.part and
# renamed on success so a half-finished download never looks complete.
# FETCH_RC keeps curl's exit status so callers can tell "the file does not exist"
# (22, an HTTP error) from "the network is broken" (6 DNS, 7 connect, 28 timeout,
# 35/60 TLS).  FETCH_RETRIES (default 3) lowers the retry count for probing.
FETCH_RC=0
fetch() {
  local url="$1" dest="$2" max="$3"
  curl --proto '=https' --proto-redir '=https' --tlsv1.2 \
       --fail --silent --show-error --location \
       --retry "${FETCH_RETRIES:-3}" --retry-delay 2 --connect-timeout 15 --max-time "$max" \
       --output "$dest.part" "$url" 2>>"${LOG_FILE:-/dev/null}"
  FETCH_RC=$?
  if ((FETCH_RC == 0)); then
    mv -f -- "$dest.part" "$dest"
  else
    rm -f -- "$dest.part"; return 1
  fi
}

# Human-readable meaning of the curl exit codes that matter here.
curl_rc_text() {
  case "$1" in
    6)  printf 'could not resolve the host name (DNS)' ;;
    7)  printf 'could not connect (blocked, offline, or IPv6/IPv4 routing problem)' ;;
    22) printf 'the server answered with an HTTP error (for example 404 not found)' ;;
    28) printf 'timed out' ;;
    35|60|77) printf 'TLS/certificate problem' ;;
    *)  printf 'curl exit code %s' "$1" ;;
  esac
}

# Scratch directories live on tmpfs ($XDG_RUNTIME_DIR, else /tmp) and not in the
# download directory: that directory may be watched by an on-access virus scanner,
# and a throw-away rpm or gpg database inside it makes every tiny file operation
# wait for a scan.  All of them are removed on exit, even after an error.
declare -a SCRATCH_DIRS=()
make_scratch() {
  local d
  d="$(mktemp -d "${XDG_RUNTIME_DIR:-/tmp}/proton_ag.XXXXXX")" || return 1
  SCRATCH_DIRS+=("$d"); printf '%s' "$d"
}
cleanup_scratch() { local d; for d in "${SCRATCH_DIRS[@]}"; do rm -rf -- "$d"; done; return 0; }

# If another package manager is running, dnf waits for it (silently when its
# output is piped).  Say so before starting, so a wait is not mistaken for a hang.
warn_if_pkg_busy() {
  local busy
  busy="$(pgrep -a -x 'dnf|dnf5|dnf-3|yum|rpm|packagekitd|PackageKit|dnf-automatic|dnf5daemon-server' 2>/dev/null | head -n3)"
  [[ -z "$busy" ]] || log_warn "another package-management process is running; dnf may wait for it: $(tr '\n' ';' <<<"$busy")"
  return 0
}

url_is_allowed() { [[ "$1" =~ $PROTON_ALLOWED_URL_REGEX ]]; }

# Print the safe local file name for a URL, or fail.  Query strings are
# stripped, and only a plain name ending in .rpm is accepted (no path tricks).
rpm_filename_from_url() {
  local n="${1%%[?#]*}"; n="${n##*/}"
  [[ "$n" =~ ^[A-Za-z0-9._+-]+\.rpm$ ]] || return 1
  printf '%s' "$n"
}

# verify_hash FILE EXPECTED : the algorithm follows the digest length
# (64 hex = SHA-256, 128 hex = SHA-512).  A mismatch quarantines the file.
verify_hash() {
  local file="$1" expected="$2" actual algo
  case "${#expected}" in
    64)  algo="SHA-256"; actual="$(sha256sum "$file" | cut -d' ' -f1)" ;;
    128) algo="SHA-512"; actual="$(sha512sum "$file" | cut -d' ' -f1)" ;;
    *)   fail "unsupported digest length ${#expected}"; return 1 ;;
  esac
  if [[ "$actual" == "$expected" ]]; then
    log_success "$CURRENT_NAME: $algo verified"
    return 0
  fi
  log_error "expected: $expected"
  log_error "actual:   $actual"
  # Rename so the bad file can never be installed by accident.
  mv -f -- "$file" "$file.REJECTED"
  fail "$algo mismatch (file quarantined as $(basename "$file").REJECTED)"
  return 1
}
verify_sha512() { verify_hash "$@"; }   # kept for older callers

# Basic sanity of a downloaded RPM before root touches it.  Prints nothing;
# sets INSPECTED_NAME / INSPECTED_VERSION for the caller.
INSPECTED_NAME=""; INSPECTED_VERSION=""
inspect_rpm() {
  local f="$1" arch
  INSPECTED_NAME="$(rpm -qp --qf '%{NAME}' "$f" 2>/dev/null)" || { fail "file is not a readable RPM"; return 1; }
  INSPECTED_VERSION="$(rpm -qp --qf '%{VERSION}' "$f" 2>/dev/null)"
  arch="$(rpm -qp --qf '%{ARCH}' "$f" 2>/dev/null)"
  case "$arch" in
    noarch|"$(uname -m)") ;;
    *) fail "RPM architecture '$arch' does not match this machine ($(uname -m))"; return 1 ;;
  esac
  log_info "$CURRENT_NAME: package '$INSPECTED_NAME' $INSPECTED_VERSION, arch $arch"
  # Informational only: many Proton app RPMs are unsigned or signed with a key
  # that is not in the keyring, so NOKEY here is expected and not an error.
  log_info "$CURRENT_NAME: rpm signature status: $(rpm --checksig "$f" 2>&1 | tail -n1)"
}

# verify_rpm_signature KEY_FILE RPM_FILE
# Imports KEY_FILE into a THROWAWAY rpm database (the system keyring stays
# untouched) and checks the RPM against it.
#   return 0 = signature valid, 1 = signature BAD, 2 = could not be verified
verify_rpm_signature() {
  local key="$1" rpmf="$2" scratch out rc=2
  scratch="$(make_scratch)" || return 2
  if timeout 60 rpm --dbpath "$scratch" --import "$key" >>"$LOG_FILE" 2>&1; then
    out="$(timeout 60 rpm --dbpath "$scratch" --checksig "$rpmf" 2>&1)"
    # "digests signatures OK" = signed and valid.  "digests OK" alone means the
    # file is unsigned; "SIGNATURES NOT OK" / BAD means it fails the key.
    if   grep -q 'signatures OK' <<<"$out";       then rc=0; log_success "$CURRENT_NAME: RPM signature OK ($out)"
    elif grep -qiE 'NOT OK|BAD' <<<"$out";        then rc=1; log_error "$CURRENT_NAME: RPM signature check FAILED: $out"
    else rc=2; log_warn "$CURRENT_NAME: RPM could not be verified against the key: $out"; fi
  else
    log_warn "$CURRENT_NAME: could not import the key into a scratch rpm db"
  fi
  rm -rf -- "$scratch"
  return "$rc"
}

# Optional ClamAV scan.  Infected = failure.  Scanner errors (for example a
# missing signature database on a fresh install) only warn, because a broken
# scanner must not block installs; the SHA-512 check already passed.
#
# Order: the running clamd daemon first (instant, its signatures are already in
# memory, --fdpass hands it the open file so permissions do not matter), then
# clamscan as a fallback (loads millions of signatures on every start: 30 s to
# several minutes on an older CPU, which is why it is wrapped in run_logged).
scan_file() {
  local f="$1" rc
  [[ "$SCAN_MODE" == "no" ]] && return 0
  if command -v clamdscan >/dev/null 2>&1 && timeout 10 clamdscan --ping 1:1 >/dev/null 2>&1; then
    log_info "$CURRENT_NAME: scanning with ClamAV daemon (clamd)"
    as_root_logged "ClamAV clamd scan" 300 clamdscan --fdpass --no-summary --infected "$f"; rc=$?
    case $rc in
      0) log_success "$CURRENT_NAME: ClamAV found nothing"; return 0 ;;
      1) fail "ClamAV reports the file as INFECTED"; return 1 ;;
      *) log_warn "$CURRENT_NAME: clamdscan failed (exit $rc); trying clamscan" ;;
    esac
  fi
  if ! command -v clamscan >/dev/null 2>&1; then
    log_info "$CURRENT_NAME: ClamAV not installed; skipping AV scan"
    return 0
  fi
  log_info "$CURRENT_NAME: scanning with clamscan (loading signatures can take minutes on older CPUs)"
  as_root_logged "ClamAV clamscan" 900 clamscan --no-summary --infected "$f"; rc=$?
  case $rc in
    0) log_success "$CURRENT_NAME: ClamAV found nothing"; return 0 ;;
    1) fail "ClamAV reports the file as INFECTED"; return 1 ;;
    *) log_warn "$CURRENT_NAME: clamscan could not run properly (exit $rc); continuing"; return 0 ;;
  esac
}

# ---- versions and the installed-package inventory ---------------------------
# Normalise "1.0.0-beta_2" style strings so `sort -V` compares them sensibly.
norm_ver() { local v="${1,,}"; printf '%s' "${v//[_~-]/.}"; }
# version_ge A B : succeeds when A >= B
version_ge() {
  local a b top
  a="$(norm_ver "$1")"; b="$(norm_ver "$2")"
  top="$(printf '%s\n%s\n' "$a" "$b" | sort -V | tail -n1)"
  [[ "$top" == "$a" ]]
}

refresh_inventory() {
  RPM_INVENTORY="$(rpm -qa --qf '%{NAME}\t%{VERSION}\n' 2>/dev/null)"
}

# Package names learned from real downloads (one "key name" pair per line).
learn_pkg_name() {   # learn_pkg_name KEY NAME
  mkdir -p "$PROTON_STATE_DIR" 2>/dev/null || return 0
  grep -qx "$1 $2" "$PROTON_STATE_DIR/pkgnames" 2>/dev/null || printf '%s %s\n' "$1" "$2" >>"$PROTON_STATE_DIR/pkgnames"
}

# installed_info KEY -> sets INSTALLED_NAME / INSTALLED_VERSION ("" when absent)
INSTALLED_NAME=""; INSTALLED_VERSION=""
installed_info() {
  local key="$1" re="${TOOL_PKG_RE[$1]:-}" n v lc learned
  INSTALLED_NAME=""; INSTALLED_VERSION=""
  if [[ "${TOOL_KIND[$key]}" == bin || "${TOOL_KIND[$key]}" == script ]]; then bin_installed_info "$key"; return; fi
  [[ -n "$RPM_INVENTORY" ]] || refresh_inventory
  learned="$(awk -v k="$key" '$1==k {print $2}' "$PROTON_STATE_DIR/pkgnames" 2>/dev/null)"
  while IFS=$'\t' read -r n v; do
    [[ -n "$n" ]] || continue
    lc="${n,,}"
    if [[ "$lc" =~ $re ]] || grep -qxF "$n" <<<"$learned"; then
      # Several matches (GUI + CLI): keep the highest version.
      if [[ -z "$INSTALLED_VERSION" ]] || ! version_ge "$INSTALLED_VERSION" "$v"; then
        INSTALLED_NAME="$n"; INSTALLED_VERSION="$v"
      fi
    fi
  done <<<"$RPM_INVENTORY"
  [[ -n "$INSTALLED_NAME" ]]
}

# Single-binary tools: the version is remembered in a state file when the script
# installs the binary.  A binary installed by hand is asked for its version, but
# never by the root timer (it does not execute a program just to read a number).
bin_installed_info() {
  local key="$1" path="${TOOL_BIN_PATH[$1]:-}" v=""
  INSTALLED_NAME=""; INSTALLED_VERSION=""
  [[ -n "$path" && -x "$path" ]] || return 1
  INSTALLED_NAME="$path"
  [[ -r "$PROTON_STATE_DIR/bin_$key.version" ]] && v="$(head -n1 "$PROTON_STATE_DIR/bin_$key.version")"
  if [[ -z "$v" && "$(id -u)" -ne 0 ]]; then
    v="$(timeout 10 "$path" --version </dev/null 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -n1)"
  fi
  INSTALLED_VERSION="${v:-0.0.0}"
  return 0
}

# ---- manifest handling -------------------------------------------------------
# select_rpm_rows MANIFEST -> "version<TAB>url<TAB>sha512" for EVERY File entry
# that satisfies all of:
#   * CategoryName equals $CHANNEL (case-insensitive)
#   * rollout >= $MIN_ROLLOUT  (RolloutPercentage, else RolloutProportion,
#     else 1 when neither exists; unparseable counts as 0)
#   * the release is at least $MIN_AGE_DAYS old (ReleaseDate; missing = old enough)
#   * Url is https and ends in .rpm, and Identifier (if present) mentions rpm
#   * architecture suits this machine (x86_64 hosts skip arm builds)
#   * Sha512CheckSum is a valid 128-hex digest
# Url and hash are read from the same File object -- Notes 2.
select_rpm_rows() {
  jq -r --arg chan "$CHANNEL" --arg min "$MIN_ROLLOUT" --arg arch "$(uname -m)" \
        --argjson minage "$MIN_AGE_DAYS" '
    def roll:
      (.RolloutPercentage // .RolloutProportion) as $r
      | if $r == null then 1 else ($r | try tonumber catch 0) end;
    def oldenough:
      if $minage == 0 then true
      else ((.ReleaseDate // "") | if . == "" then true
            else ((try fromdateiso8601 catch 0) <= (now - $minage * 86400)) end)
      end;
    def isrpm:
      ((.Url // "") | test("\\.rpm([?#].*)?$"; "i"))
      and (((.Identifier // "rpm") | test("rpm"; "i")));
    def archok:
      (.Url // "") as $u
      | if   $arch == "x86_64"  then ($u | test("aarch64|arm64|armv[0-9]"; "i") | not)
        elif $arch == "aarch64" then ($u | test("aarch64|arm64"; "i"))
        else true end;

    .Releases[]?
    | select(((.CategoryName // "") | ascii_downcase) == $chan)
    | select(roll >= ($min | tonumber))
    | select(oldenough)
    | . as $rel
    | ($rel.File // [])[]
    | select(isrpm and archok)
    | select((.Url // "") | test("^https://"; "i"))
    | select((.Sha512CheckSum // "") | test("^[A-Fa-f0-9]{128}$"))
    | [ (($rel.Version // "") | tostring), .Url, (.Sha512CheckSum | ascii_downcase) ]
    | @tsv
  ' "$1"
}

# select_flat_rows MANIFEST BASE_URL -> same columns, for the "one record" format
# ({"Version": "...", "RpmFile": "...rpm"}).  The hash column is "-" because that
# format carries none; such tools MUST pass a GPG signature check instead.
select_flat_rows() {
  jq -r --arg base "$2" '
    (.Version // .version // "" | tostring) as $v
    | ([ .. | strings | select(test("\\.rpm$"; "i")) ] | .[0]) as $f
    | select($f != null)
    | (if $v != "" then $v else ($f | (try capture("(?<x>[0-9]+(\\.[0-9]+)+)").x catch "")) end) as $ver
    | select($ver != "")
    | [ $ver, (if ($f | test("^https?://")) then $f else ($base + "/" + $f) end), "-" ]
    | @tsv
  ' "$1"
}

# When no usable row is found, say WHY in the log (shape of the manifest).
explain_manifest() {
  jq -r --arg chan "$CHANNEL" '
    "manifest summary: releases=\((.Releases // []) | length)"
    + " in-channel(\($chan))=\([(.Releases // [])[] | select(((.CategoryName // "") | ascii_downcase) == $chan)] | length)"
    + " rpm-files=\([(.Releases // [])[].File[]? | select((.Url // "") | test("\\.rpm"; "i"))] | length)"
    + " rpm-with-sha512=\([(.Releases // [])[].File[]? | select((.Url // "") | test("\\.rpm"; "i")) | select((.Sha512CheckSum // "") | test("^[A-Fa-f0-9]{128}$"))] | length)"
  ' "$1" 2>/dev/null | while IFS= read -r l; do log_info "$CURRENT_NAME: $l"; done
}

# resolve_latest_rpm KEY
# Downloads every candidate manifest, collects all qualifying rows and keeps the
# highest version (sort -V).  Results go to globals so log messages cannot be
# swallowed by $(...) command substitution.
RESOLVED_VERSION=""; RESOLVED_URL=""; RESOLVED_SHA=""
resolve_latest_rpm() {
  local key="$1" kind url mf rows all="" best i=0 base
  local -a urls
  RESOLVED_VERSION=""; RESOLVED_URL=""; RESOLVED_SHA=""
  kind="$(tool_manifest_kind "$key")"
  mapfile -t urls < <(manifest_urls_for "$key")

  for url in "${urls[@]}"; do
    i=$((i + 1))
    mf="$MANIFEST_DIR/${key}_version_${i}.json"
    if ! fetch "$url" "$mf" 120; then
      log_info "$CURRENT_NAME: manifest not available at $url"
      continue
    fi
    if ! jq -e . "$mf" >/dev/null 2>&1; then
      log_warn "$CURRENT_NAME: $url is not valid JSON; ignoring"
      continue
    fi
    if [[ "$kind" == flat ]]; then
      base="${url%/*}"
      rows="$(select_flat_rows "$mf" "$base")" || { log_warn "$CURRENT_NAME: could not parse $mf; ignoring"; continue; }
    else
      jq -e '(.Releases | type == "array") and (.Releases | length > 0)' "$mf" >/dev/null 2>&1 \
        || { log_warn "$CURRENT_NAME: $url has no Releases array; ignoring"; continue; }
      rows="$(select_rpm_rows "$mf")" || { log_warn "$CURRENT_NAME: could not parse $mf; ignoring"; continue; }
    fi
    if [[ -n "$rows" ]]; then all+="$rows"$'\n'; else explain_manifest "$mf"; fi
    log_info "$CURRENT_NAME: manifest ok: $url"
  done

  best="$(printf '%s' "$all" | sed '/^$/d' | sort -V -t $'\t' -k1,1 | tail -n1)"
  [[ -n "$best" ]] || return 1
  IFS=$'\t' read -r RESOLVED_VERSION RESOLVED_URL RESOLVED_SHA <<<"$best"
  [[ -n "$RESOLVED_VERSION" && -n "$RESOLVED_URL" && -n "$RESOLVED_SHA" ]]
}

record_status() {   # record_status KEY INSTALLED LATEST STATE
  STATUS_ROWS+=("$(printf '%-24s %-14s %-14s %s' "${TOOL_NAME[$1]}" "${2:--}" "${3:--}" "$4")")
}

# ---- small utilities ---------------------------------------------------------
# Is a Proton repository file or key present that no RPM owns?  (left over from
# an older manual setup)
orphan_proton_files() {
  local f
  shopt -s nullglob
  for f in /etc/yum.repos.d/*[Pp]roton*.repo /etc/pki/rpm-gpg/*[Pp]roton*; do
    rpm -qf "$f" >/dev/null 2>&1 || printf '%s\n' "$f"
  done
  shopt -u nullglob
}

# Release number the installed Proton VPN repo file points at ("" = uses $releasever).
vpn_repo_release() {
  grep -hoE 'fedora-[0-9]+-(stable|unstable)' /etc/yum.repos.d/*[Pp]roton*.repo 2>/dev/null \
    | head -n1 | sed -E 's/^fedora-([0-9]+)-.*/\1/'
}


# ---- binary manifests ---------------------------------------------------------
# select_bin_rows MANIFEST URL_REGEX -> "version<TAB>url<TAB>digest"
# Two manifest shapes are understood:
#   * Releases[] / File[] (Proton Drive CLI): release channel = $CHANNEL
#   * anything else (Pass CLI): one current version; every object that carries a
#     "url" matching URL_REGEX is a candidate
# The digest is the first 64- or 128-hex string in the SAME object as the url, so
# url and hash can never come from different entries.
select_bin_rows() {
  jq -r --arg chan "$CHANNEL" --arg re "$2" '
    def hashof:
      [ to_entries[] | select(.value | type == "string")
        | select(.value | test("^[A-Fa-f0-9]{64}([A-Fa-f0-9]{64})?$")) | .value ] | .[0] // "";
    def urlof: (.Url // .url // "") | tostring;
    def verfrom($u): ($u | (try capture("/(?<v>[0-9]+(\\.[0-9]+)+)/").v catch ""));

    ( [ (.Releases // [])[] | select(((.CategoryName // "") | ascii_downcase) == $chan) ] ) as $rels
    | if ($rels | length) > 0 then
        $rels[] | . as $r | ($r.File // [])[]
        | select(urlof | test($re)) | select(urlof | test("^https://"))
        | [ (($r.Version // "") | tostring), urlof, (hashof | ascii_downcase) ]
      else
        ((.version // .Version // "") | tostring) as $top
        | [ .. | objects | select(has("url") or has("Url")) | select(urlof | test($re)) | select(urlof | test("^https://")) ] | .[]
        | [ (if $top != "" then $top else verfrom(urlof) end), urlof, (hashof | ascii_downcase) ]
      end
    | select(.[0] != "" and .[2] != "")
    | @tsv
  ' "$1"
}

# On failure, log the shape of the manifest (key paths only) so an unexpected
# layout can be understood from the log without opening the file.
explain_bin_manifest() {
  jq -r '[paths(scalars) | map(tostring) | join(".")] | .[:40] | join("  ")' "$1" 2>/dev/null \
    | while IFS= read -r l; do log_info "$CURRENT_NAME: manifest key paths: $l"; done
}

# resolve_latest_bin KEY -> RESOLVED_VERSION / RESOLVED_URL / RESOLVED_SHA
resolve_latest_bin() {
  local key="$1" re url mf rows all="" best i=0
  local -a urls
  RESOLVED_VERSION=""; RESOLVED_URL=""; RESOLVED_SHA=""
  re="$(bin_url_regex "$key")" || { log_warn "$CURRENT_NAME: no build for this CPU ($(uname -m))"; return 1; }
  mapfile -t urls < <(manifest_urls_for "$key")
  for url in "${urls[@]}"; do
    i=$((i + 1)); mf="$MANIFEST_DIR/${key}_version_${i}.json"
    if ! fetch "$url" "$mf" 120; then log_info "$CURRENT_NAME: manifest not available at $url ($(curl_rc_text "$FETCH_RC"))"; continue; fi
    jq -e . "$mf" >/dev/null 2>&1 || { log_warn "$CURRENT_NAME: $url is not valid JSON; ignoring"; continue; }
    rows="$(select_bin_rows "$mf" "$re")" || { log_warn "$CURRENT_NAME: could not parse $mf; ignoring"; continue; }
    if [[ -n "$rows" ]]; then all+="$rows"$'\n'; else explain_bin_manifest "$mf"; fi
    log_info "$CURRENT_NAME: manifest ok: $url"
  done
  best="$(printf '%s' "$all" | sed '/^$/d' | sort -V -t $'\t' -k1,1 | tail -n1)"
  [[ -n "$best" ]] || return 1
  IFS=$'\t' read -r RESOLVED_VERSION RESOLVED_URL RESOLVED_SHA <<<"$best"
  [[ -n "$RESOLVED_VERSION" && -n "$RESOLVED_URL" && -n "$RESOLVED_SHA" ]]
}

# ---- diagnostics (--diagnose) -------------------------------------------------
# probe "label" MAX_SECONDS command args... : run, time and report one step.
probe() {
  local label="$1" secs="$2" start=$SECONDS rc out; shift 2
  out="$(timeout "$secs" "$@" </dev/null 2>&1)"; rc=$?
  if ((rc == 0)); then log_success "$(printf '%-34s ok   %ss' "$label" "$((SECONDS - start))")"
  elif ((rc == 124)); then log_error "$(printf '%-34s TIMED OUT after %ss  <-- this is what hangs' "$label" "$secs")"
  else log_warn "$(printf '%-34s failed (exit %s) after %ss: %s' "$label" "$rc" "$((SECONDS - start))" "$(head -c 160 <<<"$out" | tr '\n' ' ')")"; fi
  return 0
}

run_diagnose() {
  log_step "Diagnostics (each step is limited to 20 s)"
  local h t scratch url
  for h in repo.protonvpn.com proton.me; do
    probe "DNS lookup $h" 20 getent ahosts "$h"
    probe "HTTPS $h (default route)" 20 curl -sS -o /dev/null --fail --max-time 15 "https://$h/"
    probe "HTTPS $h over IPv4 only" 20 curl -4 -sS -o /dev/null --fail --max-time 15 "https://$h/"
    probe "HTTPS $h over IPv6 only" 20 curl -6 -sS -o /dev/null --fail --max-time 15 "https://$h/"
  done
  probe "Proton VPN repo index (Fedora ${FEDORA_RELEASE_VERSION:-?})" 20 curl -sS -o /dev/null --fail --max-time 15 \
        "https://repo.protonvpn.com/fedora-${FEDORA_RELEASE_VERSION:-45}-stable/protonvpn-stable-release/"
  for t in "${SELECTED_TOOLS[@]}"; do
    [[ "${TOOL_KIND[$t]}" == repo ]] && continue
    while IFS= read -r url; do
      probe "manifest $t: ${url#https://proton.me/download/}" 20 curl -sS -o /dev/null --fail --max-time 15 "$url"
    done < <(manifest_urls_for "$t")
  done
  tool_selected lumocode && probe "Lumo Code installer URL" 20 curl -sS -o /dev/null --fail --max-time 15 "$LUMOCODE_INSTALLER_URL"
  probe "rpm -E %fedora" 20 rpm -E %fedora
  scratch="$(make_scratch)"
  probe "rpm scratch database (init)" 20 rpm --dbpath "$scratch" --initdb
  probe "gpg --version" 20 gpg --version
  probe "jq --version" 20 jq --version
  probe "dnf --version" 20 dnf --version
  if ((UNATTENDED)); then :; else probe "sudo credentials cached (sudo -n)" 20 sudo -n true; fi
  command -v clamdscan >/dev/null 2>&1 && probe "clamd answers (ping)" 20 clamdscan --ping 1:1
  local g
  for g in get_desktop_env.sh get_distro_name.sh; do
    [[ -r "$GETTER_DIR/$g" ]] && probe "getter $g" 20 bash "$GETTER_DIR/$g"
  done
  local busy; busy="$(pgrep -a -x 'dnf|dnf5|yum|rpm|packagekitd|PackageKit' 2>/dev/null)"
  if [[ -n "$busy" ]]; then log_warn "package-management processes running right now (dnf waits for these):"; printf '%s\n' "$busy"
  else log_success "no other package manager is running"; fi
  log_info "If every line above is ok, run the script with --debug and read <log dir>/xtrace.log, or while it is stuck run:  ps -ef --forest | grep -B2 -A6 proton_ag"
}

# ---- asking the user -----------------------------------------------------------
# ask_confirm "question text"
#   returns 0 = yes, 1 = no (or just Enter), 2 = no terminal to ask on,
#   3 = the extra key named in ASK_EXTRA was typed (used for "v = view first").
# The question is written to, and the answer read from, the controlling terminal
# (/dev/tty), so it works even when the script's output is piped through tee.
# There is deliberately no "assume yes" switch: it needs a person typing "y".
ASK_EXTRA=""
ask_confirm() {
  local ans
  ( : </dev/tty ) 2>/dev/null || return 2
  while true; do
    printf '%s' "$1" >/dev/tty
    IFS= read -r ans </dev/tty || return 1
    case "${ans,,}" in
      y|yes)  return 0 ;;
      n|no|"") return 1 ;;
    esac
    [[ -n "$ASK_EXTRA" && "${ans,,}" == "$ASK_EXTRA" ]] && return 3
    printf 'Please type y or n.\n' >/dev/tty
  done
}


##################################################################################
# Backup (before anything is modified)
##################################################################################
# Copies every file this script may touch or replace (repo definitions/keys,
# timer units, the BleachBit cleaner, MIME defaults) and records the package
# inventory, so a half-broken previous setup can be inspected or restored.
backup_existing_state() {
  log_step "Backing up existing Proton state"
  mkdir -p "$PROTON_CURRENT_BACKUP_DIR"
  local f found=0
  shopt -s nullglob
  for f in /etc/yum.repos.d/*[Pp]roton*.repo /etc/pki/rpm-gpg/*[Pp]roton* \
           "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME".service "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME".timer \
           "$AUTOUPDATE_LIBEXEC_DIR"/* \
           "${HOME_DIR:-/nonexistent}/.config/bleachbit/cleaners/proton_ag.xml" \
           "${HOME_DIR:-/nonexistent}/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners/proton_ag.xml" \
           "${HOME_DIR:-/nonexistent}/.config/mimeapps.list" \
           "${HOME_DIR:-/nonexistent}/.config/Proton/VPN/settings.json" \
           "${HOME_DIR:-/nonexistent}/.config/Proton/VPN/app-config.json" \
           "${HOME_DIR:-/nonexistent}/.config/environment.d/60-proton-pass-cli.conf" \
           "${HOME_DIR:-/nonexistent}/.lumo/config.json" \
           "${HOME_DIR:-/nonexistent}/.config/me.proton.lumo-app/settings.json"; do
    # cp -a keeps modes/timestamps; --parents keeps the original directory layout
    # so files with the same name from different places cannot collide.
    if cp -a --parents -- "$f" "$PROTON_CURRENT_BACKUP_DIR/" 2>/dev/null; then
      log_info "backed up $f"; found=1
    fi
  done
  shopt -u nullglob
  ((found)) || log_info "no existing Proton repo/key/timer files found (fresh system?)"
  rpm -qa --qf '%{NAME}-%{VERSION}-%{RELEASE}.%{ARCH}\n' 2>/dev/null | grep -iE 'proton|lumo' | sort \
    >"$PROTON_CURRENT_BACKUP_DIR/installed_proton_packages.txt"
  log_info "package inventory: $PROTON_CURRENT_BACKUP_DIR/installed_proton_packages.txt"
  # Has the installed repo package been tampered with / hand-edited?
  local pkg=protonvpn-stable-release
  if rpm -q "$pkg" >/dev/null 2>&1 && ! rpm -V "$pkg" >/dev/null 2>&1; then
    log_warn "$pkg is installed but its files differ from the package (hand-edited?). Originals are saved in $PROTON_CURRENT_BACKUP_DIR; inspect with: rpm -V $pkg"
  fi
}


##################################################################################
# Reset (delete leftovers of older setups; the backup above already holds them)
##################################################################################
# Repo definitions and keys that no RPM owns come from an older manual setup.
# They are removed so the repository package installs a clean, known state.
# Files owned by an RPM are left alone: rpm itself manages (and verifies) those.
reset_vpn_leftovers() {
  local f n=0
  while IFS= read -r f; do
    [[ -n "$f" ]] || continue
    log_info "removing unowned leftover: $f"
    "${ROOT[@]}" rm -f -- "$f" && n=$((n + 1))
  done < <(orphan_proton_files)
  ((n)) && log_info "removed $n leftover file(s); previous copies are in the backup directory"
  return 0
}


##################################################################################
# Setup: Proton VPN (dnf repository method)
##################################################################################
# ensure_vpn_repo: make sure the Proton VPN repository package is present, current,
# unmodified and pointing at the right Fedora release.  Skips every download when
# nothing needs doing.
ensure_vpn_repo() {
  local v="$FEDORA_RELEASE_VERSION" root="" base="" found_v="" rpm_name latest_ver
  local index="$MANIFEST_DIR/protonvpn_index.html"

  # Fallback loop: try the current Fedora release down to 40 if Proton has not
  # published a repository for a brand-new release yet.  ONLY an HTTP error (the
  # directory does not exist, curl exit 22) moves on to an older release.  A network
  # problem (DNS, connect, timeout, TLS) stops immediately with an explanation:
  # trying older releases cannot fix it, and every attempt would just wait for
  # another timeout in silence.
  while ((v >= 40)); do
    root="https://repo.protonvpn.com/fedora-${v}-stable"
    base="$root/protonvpn-stable-release"
    log_info "$CURRENT_NAME: looking for the repository package at $base/"
    if FETCH_RETRIES=1 fetch "$base/" "$index" 30; then
      found_v="$v"
      if ((found_v != FEDORA_RELEASE_VERSION)); then
        log_warn "Proton repo for Fedora $FEDORA_RELEASE_VERSION not published yet; using Fedora $found_v fallback."
      fi
      break
    fi
    if ((FETCH_RC != 22)); then
      fail "cannot reach repo.protonvpn.com: $(curl_rc_text "$FETCH_RC"). Run with --diagnose to see which part of the network path fails."
      return 1
    fi
    log_info "$CURRENT_NAME: no repository for Fedora $v ($(curl_rc_text "$FETCH_RC")); trying the previous release"
    v=$((v - 1))
  done

  [[ -n "$found_v" ]] || { fail "cannot read Proton repository index for Fedora $FEDORA_RELEASE_VERSION or recent fallbacks"; return 1; }

  # The index is an Apache directory listing.  Extract *.rpm name tokens (no HTML
  # parsing) and let `sort -V` pick the highest version (Notes 5).
  rpm_name="$(grep -oE 'protonvpn-stable-release-[0-9][0-9.]*-[0-9]+\.noarch\.rpm' "$index" | sort -Vu | tail -n1)"
  [[ -n "$rpm_name" ]] || { fail "no protonvpn-stable-release RPM found in the repo index"; return 1; }
  latest_ver="$(sed -E 's/^protonvpn-stable-release-([0-9][0-9.]*)-[0-9]+\.noarch\.rpm$/\1/' <<<"$rpm_name")"
  log_info "bootstrap package: $rpm_name"

  # Already good?  (installed >= latest, unmodified, pointing at the right release)
  local inst_ver repo_rel verb=install
  inst_ver="$(rpm -q --qf '%{VERSION}' protonvpn-stable-release 2>/dev/null)" || inst_ver=""
  repo_rel="$(vpn_repo_release)"
  if [[ -n "$inst_ver" ]]; then
    if version_ge "$inst_ver" "$latest_ver" && [[ -z "$repo_rel" || "$repo_rel" == "$found_v" ]] \
       && rpm -V protonvpn-stable-release >/dev/null 2>&1 && ((!FORCE)); then
      log_info "Proton VPN repository package $inst_ver is current; nothing to download"
      return 0
    fi
    [[ -n "$repo_rel" && "$repo_rel" != "$found_v" ]] && log_warn "repo file points at Fedora $repo_rel but this system needs Fedora $found_v; refreshing the repository package"
    # Same version but modified or forced: reinstall; newer version: plain install.
    version_ge "$inst_ver" "$latest_ver" && verb=reinstall
  fi

  if ((DRY_RUN)); then log_info "dry-run: would $verb $rpm_name"; return 0; fi

  local rpm_file="$PROTON_CURRENT_DOWNLOAD_DIR/$rpm_name" key_file="$PROTON_CURRENT_DOWNLOAD_DIR/protonvpn_public_key.asc"
  fetch "$base/$rpm_name" "$rpm_file" 300 || { fail "download of $rpm_name failed"; return 1; }
  inspect_rpm "$rpm_file" || return 1

  # --- repository signing key ------------------------------------------------
  # The bootstrap RPM ships the repo definition + key, so it is the trust anchor.
  # Fetching the key from the same host adds little by itself; what DOES add
  # value is comparing its fingerprint with the one Proton publishes on its
  # support site (a different site).  That comparison is automatic when a
  # fingerprint is pinned (--vpn-key-fingerprint) or known for this release.
  if fetch "$root/public_key.asc" "$key_file" 60; then
    local fpr="" known="${KNOWN_VPN_KEY_FPR[$found_v]:-}" gh
    if command -v gpg >/dev/null 2>&1; then
      # A throwaway GNUPGHOME keeps the user's real keyring and agent untouched.
      gh="$(make_scratch)"
      fpr="$(GNUPGHOME="$gh" timeout 30 gpg --batch --no-tty --show-keys --with-colons "$key_file" </dev/null 2>/dev/null \
             | sed -n 's/^fpr:::::::::\([0-9A-F]*\):$/\1/p' | head -n1)"
    fi
    if [[ -n "$fpr" ]]; then
      log_info "repo signing key fingerprint: $fpr"
      if [[ -n "$VPN_KEY_FINGERPRINT" ]]; then
        [[ "$fpr" == "$VPN_KEY_FINGERPRINT" ]] || { fail "repo key fingerprint $fpr does not match the pinned $VPN_KEY_FINGERPRINT"; return 1; }
        log_success "$CURRENT_NAME: key fingerprint matches the pinned value"
      elif [[ -n "$known" ]]; then
        if [[ "$fpr" == "$known" ]]; then
          log_success "$CURRENT_NAME: key fingerprint matches the one Proton publishes for Fedora $found_v"
        else
          fail "repo key fingerprint $fpr differs from the one Proton published for Fedora $found_v ($known). Compare at https://protonvpn.com/support/official-linux-vpn-fedora ; if Proton rotated the key, re-run with --vpn-key-fingerprint $fpr"
          return 1
        fi
      else
        log_info "no published fingerprint on file for Fedora $found_v; compare manually: https://protonvpn.com/support/official-linux-vpn-fedora"
      fi
    elif [[ -n "$VPN_KEY_FINGERPRINT" || -n "$known" ]]; then
      fail "a fingerprint check is required but the key fingerprint could not be read (install gnupg2)"; return 1
    fi

    # 0 = valid, 1 = BAD (abort), 2 = could not be verified (warn and go on: the
    # fingerprint check above and dnf's own key handling still apply).
    verify_rpm_signature "$key_file" "$rpm_file"
    [[ $? -ne 1 ]] || { fail "bootstrap RPM signature check FAILED"; return 1; }
  else
    [[ -z "$VPN_KEY_FINGERPRINT" ]] || { fail "could not fetch the repo key to check the pinned fingerprint"; return 1; }
    log_warn "could not fetch $root/public_key.asc; skipping key checks"
  fi

  scan_file "$rpm_file" || return 1
  if ((SKIP_INSTALL)); then log_info "skip-install: repository package downloaded and verified only"; return 0; fi

  # dnf auto-imports the repo key (-y) the first time the repo is used.  On a
  # stricter system run once without -y and compare the fingerprint it prints.
  as_root_logged "dnf $verb Proton VPN repository package" 600 dnf "$verb" -y "$rpm_file" \
    || { fail "installing the repository package failed"; return 1; }
  return 0
}

install_proton_vpn() {
  local name="${TOOL_NAME[vpn]}" old new
  installed_info vpn; old="$INSTALLED_VERSION"
  [[ "$CHANNEL" == "stable" ]] || log_info "$name: --channel only applies to manifest apps; the VPN repo is the stable one (beta: toggle 'Beta access' inside the app)"

  if ((UPDATE_MODE)) && [[ -z "$INSTALLED_NAME" ]]; then
    log_info "$name: not installed; skipping (--update only touches installed tools)"
    record_status vpn "" "(see dnf)" "not installed"; LAST_OK_DETAIL="~$name"; return 0
  fi

  ensure_vpn_repo || return 1
  if ((DRY_RUN || SKIP_INSTALL)); then
    local latest; latest="$(timeout 120 dnf -q repoquery --latest-limit=1 --queryformat '%{version}\n' proton-vpn-gnome-desktop 2>/dev/null | head -n1)"
    local st="not installed"; [[ -n "$old" ]] && st="installed"
    [[ -n "$old" && -n "$latest" ]] && { version_ge "$old" "$latest" && st="up to date" || st="update available"; }
    record_status vpn "$old" "${latest:-?}" "$st"
    LAST_OK_DETAIL="$name: $st (dry-run/skip-install, nothing changed)"; return 0
  fi

  if [[ -n "$old" ]]; then
    as_root_logged "dnf upgrade $name" 1800 dnf upgrade -y --refresh proton-vpn-gnome-desktop \
      || { fail "dnf upgrade of proton-vpn-gnome-desktop failed"; return 1; }
  else
    as_root_logged "dnf install $name" 1800 dnf install -y proton-vpn-gnome-desktop \
      || { fail "installing proton-vpn-gnome-desktop failed"; return 1; }
    # Tray icon support.  Proton officially supports only GNOME; the GUI is GTK.
    case "$DESKTOP" in
      gnome)
        as_root_logged "tray icon packages" 600 dnf install -y libappindicator-gtk3 gnome-shell-extension-appindicator gnome-extensions-app \
          || log_warn "tray-icon packages failed to install (non-fatal)"
        log_warn "GNOME: enable 'AppIndicator and KStatusNotifierItem Support' in the Extensions app before opening Proton VPN."
        ;;
      *)
        # Plasma supports StatusNotifierItem natively.  libappindicator-gtk3 is a
        # small precaution for GTK apps; failure is harmless.
        as_root_logged "tray icon package" 600 dnf install -y libappindicator-gtk3 \
          || log_warn "libappindicator-gtk3 not installed (non-fatal)"
        ;;
    esac
  fi
  refresh_inventory; installed_info vpn; new="$INSTALLED_VERSION"
  [[ -n "$new" ]] || { fail "package proton-vpn-gnome-desktop is not installed after dnf finished"; return 1; }
  record_status vpn "$old" "$new" "ok"
  if [[ -z "$old" ]]; then LAST_OK_DETAIL="$name $new"
  elif [[ "$old" == "$new" ]]; then LAST_OK_DETAIL="$name $new (already current)"
  else LAST_OK_DETAIL="$name $old -> $new"; fi
  log_warn "$name: the GUI app and the CLI cannot run at the same time. DNS inside the tunnel is Proton's, so DNS-level filtering (NextDNS profile) does not apply while connected unless Custom DNS is set in the app."
}


##################################################################################
# Setup: apps that publish a manifest (mail pass authenticator meet lumo bridge)
##################################################################################
# install_manifest_tool KEY
install_manifest_tool() {
  local key="$1" name="${TOOL_NAME[$1]}" dest rpm_name url sha version
  local inst_ver inst_name state verb=install
  installed_info "$key"; inst_ver="$INSTALLED_VERSION"; inst_name="$INSTALLED_NAME"

  # --update touches installed tools only.  --status still looks up the latest
  # version of tools that are not installed (read-only) so the table is useful.
  if ((UPDATE_MODE && ! STATUS_MODE)) && [[ -z "$inst_name" ]]; then
    log_info "$name: not installed; skipping (--update only touches installed tools)"
    record_status "$key" "" "" "not installed"; LAST_OK_DETAIL="~$name"; return 0
  fi

  # Read-only status of a tool that is not installed: a missing manifest is just
  # information (the table says so), not a failure.
  if ((STATUS_MODE)) && [[ -z "$inst_name" ]] && ! resolve_latest_rpm "$key"; then
    record_status "$key" "" "?" "no manifest found"; log_warn "$name: no usable manifest found"
    LAST_OK_DETAIL="~$name"; return 0
  fi
  resolve_latest_rpm "$key" \
    || { record_status "$key" "$inst_ver" "?" "manifest unusable"
         fail "no usable manifest, or no '$CHANNEL' RPM with rollout >= $MIN_ROLLOUT and age >= $MIN_AGE_DAYS days in any of them (see the log; --min-rollout 0 also allows partially rolled-out builds)"; return 1; }
  version="$RESOLVED_VERSION"; url="$RESOLVED_URL"; sha="$RESOLVED_SHA"

  url_is_allowed "$url" || { fail "download URL is not on an allowed Proton host: $url"; return 1; }
  rpm_name="$(rpm_filename_from_url "$url")" || { fail "unexpected file name in URL: $url"; return 1; }
  log_info "latest $name: $version   installed: ${inst_ver:-none}"
  log_info "  url:    $url"
  [[ "$sha" == "-" ]] || log_info "  sha512: $sha"

  # Same version already installed: nothing to download, scan or install.
  if [[ -n "$inst_ver" ]] && version_ge "$inst_ver" "$version" && ((!FORCE)); then
    record_status "$key" "$inst_ver" "$version" "up to date"
    LAST_OK_DETAIL="$name $inst_ver (already current)"
    log_success "$name $inst_ver is already current"
    return 0
  fi
  if [[ -n "$inst_ver" ]]; then
    state="update available"
    version_ge "$inst_ver" "$version" && verb=reinstall   # only reached with --force
  else
    state="not installed"
  fi
  record_status "$key" "$inst_ver" "$version" "$state"

  if ((DRY_RUN)); then
    LAST_OK_DETAIL="$name $version ($state; dry-run, nothing downloaded)"
    return 0
  fi

  dest="$PROTON_CURRENT_DOWNLOAD_DIR/$rpm_name"
  fetch "$url" "$dest" 900 || { fail "download failed: $url"; return 1; }
  [[ "$sha" == "-" ]] || verify_hash "$dest" "$sha" || return 1
  inspect_rpm "$dest" || return 1
  [[ "${INSPECTED_NAME,,}" =~ ${TOOL_PKG_RE[$key]} ]] \
    || log_warn "$name: package name '$INSPECTED_NAME' is not what was expected; it will be remembered for future updates"

  # GPG signature, when Proton publishes a key for this tool (policy: see the
  # TOOL_SIG_POLICY table).  A BAD signature always stops the install; a missing
  # one stops it only where the policy says signatures are mandatory.
  if [[ -n "${TOOL_SIG_KEY_URL[$key]:-}" ]]; then
    local keyf="$PROTON_CURRENT_DOWNLOAD_DIR/${key}_pubkey.gpg" policy="${TOOL_SIG_POLICY[$key]:-require}" must=0 sigrc
    case "$policy" in
      require) must=1 ;;
      since:*) version_ge "$version" "${policy#since:}" && must=1 ;;
    esac
    url_is_allowed "${TOOL_SIG_KEY_URL[$key]}" || { fail "signature key URL is not on an allowed host"; return 1; }
    if fetch "${TOOL_SIG_KEY_URL[$key]}" "$keyf" 60; then
      verify_rpm_signature "$keyf" "$dest"; sigrc=$?
      case $sigrc in
        0) ;;
        1) fail "GPG signature of the RPM is BAD; not installing"; return 1 ;;
        *) if ((must)); then fail "the RPM must be GPG-signed (version $version) but could not be verified; not installing"; return 1
           else log_warn "$name: RPM not signed or not verifiable (acceptable for this version)"; fi ;;
      esac
    else
      if ((must)); then fail "could not download the signing key ${TOOL_SIG_KEY_URL[$key]} ($(curl_rc_text "$FETCH_RC"))"; return 1
      else log_warn "$name: signing key not downloadable; continuing on the SHA-512 check"; fi
    fi
  elif [[ "$sha" == "-" ]]; then
    fail "manifest has no checksum and no signing key is configured; refusing to install"; return 1
  fi
  scan_file "$dest" || return 1

  if ((SKIP_INSTALL)); then
    LAST_OK_DETAIL="$name $version downloaded and verified (skip-install): $dest"
    return 0
  fi

  # dnf (not bare rpm) so dependencies are resolved from Fedora's repos.  Local
  # files are not GPG-checked by dnf by default, which is why the SHA-512 /
  # signature / scan steps above happen first.
  as_root_logged "dnf $verb $name" 1800 dnf "$verb" -y "$dest" || { fail "dnf $verb failed (see log)"; return 1; }

  refresh_inventory
  learn_pkg_name "$key" "$INSPECTED_NAME"
  installed_info "$key"
  if [[ -z "$INSTALLED_VERSION" ]] || ! version_ge "$INSTALLED_VERSION" "$INSPECTED_VERSION"; then
    fail "after dnf finished, $INSPECTED_NAME is ${INSTALLED_VERSION:-not installed} instead of $INSPECTED_VERSION"; return 1
  fi
  record_status "$key" "$inst_ver" "$INSTALLED_VERSION" "ok"
  if [[ -z "$inst_ver" ]]; then LAST_OK_DETAIL="$name $INSTALLED_VERSION"
  else LAST_OK_DETAIL="$name $inst_ver -> $INSTALLED_VERSION"; fi

  integrate_desktop "$key"
  case "$key" in
    lumo)   log_warn "Lumo Desktop can read/write files and run shell commands through 'Connectors'. Keep every tool on 'ask' or 'disabled' unless you want it unattended." ;;
    bridge) log_info "Bridge: sign in once, then use the IMAP/SMTP credentials Bridge shows (not your Proton password) in Thunderbird. It needs a paid Proton plan." ;;
  esac
}

STEP_IDX=0; STEP_TOTAL=0
install_tool() {   # install_tool KEY  (called through run_step)
  log_step "(${STEP_IDX}/${STEP_TOTAL}) ${TOOL_NAME[$1]}"
  case "${TOOL_KIND[$1]}" in
    repo) install_proton_vpn ;;
    bin)  install_binary_tool "$1" ;;
    script) install_lumocode ;;
    *)    install_manifest_tool "$1" ;;
  esac
}


##################################################################################
# Setup: single-binary tools (drivecli passcli)
##################################################################################
# Proton publishes these as one executable plus a digest in a manifest; there is no
# package.  The binary is verified, scanned and installed root-owned into
# /usr/local/bin (atomically: copy to a temporary name, then rename).
install_binary_tool() {
  local key="$1" name="${TOOL_NAME[$1]}" target="${TOOL_BIN_PATH[$1]}"
  local inst_ver inst_name state version url sha file magic size
  installed_info "$key"; inst_ver="$INSTALLED_VERSION"; inst_name="$INSTALLED_NAME"

  if ((UPDATE_MODE && ! STATUS_MODE)) && [[ -z "$inst_name" ]]; then
    log_info "$name: not installed; skipping (--update only touches installed tools)"
    record_status "$key" "" "" "not installed"; LAST_OK_DETAIL="~$name"; return 0
  fi
  if ((STATUS_MODE)) && [[ -z "$inst_name" ]] && ! resolve_latest_bin "$key"; then
    record_status "$key" "" "?" "no manifest found"; log_warn "$name: no usable manifest found"
    LAST_OK_DETAIL="~$name"; return 0
  fi
  resolve_latest_bin "$key" \
    || { record_status "$key" "$inst_ver" "?" "manifest unusable"
         fail "no usable manifest or no build for $(uname -m) (see the log for the manifest's key paths)"; return 1; }
  version="$RESOLVED_VERSION"; url="$RESOLVED_URL"; sha="$RESOLVED_SHA"
  url_is_allowed "$url" || { fail "download URL is not on an allowed Proton host: $url"; return 1; }
  log_info "latest $name: $version   installed: ${inst_ver:-none}"
  log_info "  url:    $url"
  log_info "  digest: $sha"

  if [[ -n "$inst_name" ]] && version_ge "$inst_ver" "$version" && ((!FORCE)); then
    record_status "$key" "$inst_ver" "$version" "up to date"
    LAST_OK_DETAIL="$name $inst_ver (already current)"; log_success "$name $inst_ver is already current"; return 0
  fi
  if [[ -n "$inst_name" ]]; then state="update available"; else state="not installed"; fi
  record_status "$key" "$inst_ver" "$version" "$state"
  if ((DRY_RUN)); then LAST_OK_DETAIL="$name $version ($state; dry-run, nothing downloaded)"; return 0; fi

  file="$PROTON_CURRENT_DOWNLOAD_DIR/${key}_${version}_$(basename "$target")"
  fetch "$url" "$file" 900 || { fail "download failed: $url ($(curl_rc_text "$FETCH_RC"))"; return 1; }
  verify_hash "$file" "$sha" || return 1
  # Sanity: a real Linux executable of plausible size, not an HTML error page.
  magic="$(head -c4 "$file" | od -An -tx1 | tr -d ' \n')"
  size="$(stat -c %s "$file")"
  [[ "$magic" == "7f454c46" ]] || { fail "downloaded file is not a Linux executable (ELF) -- magic $magic"; return 1; }
  ((size > 1000000)) || { fail "downloaded file is suspiciously small ($size bytes)"; return 1; }
  scan_file "$file" || return 1
  if ((SKIP_INSTALL)); then LAST_OK_DETAIL="$name $version downloaded and verified (skip-install): $file"; return 0; fi

  "${ROOT[@]}" install -m 0755 -o root -g root "$file" "$target.new" \
    && "${ROOT[@]}" mv -f "$target.new" "$target" \
    || { "${ROOT[@]}" rm -f "$target.new"; fail "could not install $target"; return 1; }
  command -v restorecon >/dev/null 2>&1 && "${ROOT[@]}" restorecon "$target" >/dev/null 2>&1
  printf '%s\n' "$version" >"$PROTON_STATE_DIR/bin_$key.version"
  record_status "$key" "$inst_ver" "$version" "ok"
  if [[ -z "$inst_name" ]]; then LAST_OK_DETAIL="$name $version"; else LAST_OK_DETAIL="$name $inst_ver -> $version"; fi

  # Both CLIs keep their login session in the desktop's secret store (Secret
  # Service API: KWallet on Plasma, GNOME Keyring on GNOME) through libsecret.
  if ! rpm -q libsecret >/dev/null 2>&1; then
    as_root_logged "dnf install libsecret" 600 dnf install -y libsecret || log_warn "$name: libsecret could not be installed; login may fail"
  fi
  if (($(id -u) != 0)); then
    local got; got="$(timeout 10 "$target" --version </dev/null 2>/dev/null | grep -oE '[0-9]+(\.[0-9]+)+' | head -n1)"
    if [[ "$got" == "$version" ]]; then log_success "$name reports version $got"
    else log_warn "$name reports version '${got:-?}' (expected $version)"; fi
  fi
  case "$key" in
    drivecli) log_info "Drive CLI: sign in once with:  proton-drive auth login   (opens a browser)" ;;
    passcli) log_info "Pass CLI: sign in once with:  pass-cli login   (opens a browser)" ;;
  esac
}


##################################################################################
# Proton VPN settings (custom DNS, tray servers, telemetry)
##################################################################################
# The Proton VPN GUI and CLI keep their settings in ~/.config/Proton/VPN:
#   settings.json    custom_dns.{enabled,ip_list}, features.netshield, telemetry,
#                    anonymous_crash_reports, ...
#   app-config.json  GUI preferences, including tray_pinned_servers (what the
#                    "Pinned tray connections" field in Settings -> General writes)
# Rules this function follows (the same ones the app itself enforces):
#   * the files are only edited while the GUI is NOT running (it caches settings
#     in memory and would overwrite the change on exit);
#   * custom DNS and NetShield are mutually exclusive, so NetShield is set to 0;
#   * only the keys below are changed, every other key is preserved;
#   * a missing file means the app has not been started/signed in yet: nothing is
#     created (an incomplete file could confuse the app), re-run with --vpn-config;
#   * a malformed file is reported and never overwritten;
#   * every write is atomic (temp file + rename) and the originals are backed up.
vpn_config_dir() { printf '%s' "${XDG_CONFIG_HOME:-$HOME_DIR/.config}/Proton/VPN"; }
vpn_gui_running() { pgrep -u "$(id -u)" -f 'protonvpn-app|proton-vpn-gtk-app' >/dev/null 2>&1; }

JSON_EDIT_RESULT=""
# json_edit FILE FILTER [jq options...]  -> JSON_EDIT_RESULT = changed|unchanged|missing|malformed|error
json_edit() {
  local f="$1" filter="$2" tmp; shift 2
  JSON_EDIT_RESULT=error
  [[ -f "$f" ]] || { JSON_EDIT_RESULT=missing; return 1; }
  jq -e . "$f" >/dev/null 2>&1 || { JSON_EDIT_RESULT=malformed; return 1; }
  tmp="$(mktemp "$f.XXXXXX")" || return 1
  if ! jq "$@" "$filter" "$f" >"$tmp" 2>>"${LOG_FILE:-/dev/null}"; then rm -f "$tmp"; return 1; fi
  if [[ "$(jq -cS . "$f")" == "$(jq -cS . "$tmp")" ]]; then rm -f "$tmp"; JSON_EDIT_RESULT=unchanged; return 0; fi
  chmod --reference="$f" "$tmp" 2>/dev/null
  mv -f -- "$tmp" "$f" || { rm -f "$tmp"; return 1; }
  JSON_EDIT_RESULT=changed
}

configure_vpn_settings() {
  local dir settings app dns_json srv_json tele=false rc=0
  dir="$(vpn_config_dir)"; settings="$dir/settings.json"; app="$dir/app-config.json"
  ((VPN_DISABLE_TELEMETRY)) && tele=true
  if ((${#VPN_DNS_LIST[@]} == 0 && ${#VPN_TRAY_LIST[@]} == 0)) && [[ "$tele" == false ]]; then
    log_info "No Proton VPN settings requested (set NEXTDNS_IPS / VPN_TRAY_SERVERS or use the options)"; return 0
  fi
  log_step "Proton VPN settings"
  if ((DRY_RUN)); then
    log_info "dry-run: would set DNS=[${VPN_DNS_LIST[*]}] tray=[${VPN_TRAY_LIST[*]}] telemetry-off=$tele in $dir"; return 0
  fi
  installed_info vpn || { log_info "Proton VPN is not installed; settings not applied"; return 0; }
  if vpn_gui_running; then
    log_warn "Proton VPN is running; it keeps its settings in memory and would overwrite the change. Quit it (tray icon -> Quit), then run:  proton_ag.sh --vpn-config"
    return 0
  fi

  dns_json="$(jq -cn '$ARGS.positional' --args "${VPN_DNS_LIST[@]}")"
  srv_json="$(jq -cn '$ARGS.positional' --args "${VPN_TRAY_LIST[@]}")"

  # --- settings.json: custom DNS (+ NetShield off), telemetry off ---
  json_edit "$settings" '
      (if ($dns | length) > 0
         then .custom_dns = ((.custom_dns // {}) + {enabled: true, ip_list: $dns})
              | .features = ((.features // {}) + {netshield: 0})
         else . end)
    | (if $tele then .telemetry = false | .anonymous_crash_reports = false else . end)' \
    --argjson dns "$dns_json" --argjson tele "$tele"
  case "$JSON_EDIT_RESULT" in
    changed)   log_success "settings.json updated (custom DNS: ${VPN_DNS_LIST[*]:-unchanged}; telemetry off: $tele)" ;;
    unchanged) log_info "settings.json already up to date" ;;
    missing)   log_warn "$settings does not exist yet: start Proton VPN once and sign in, quit it, then run:  proton_ag.sh --vpn-config" ;;
    malformed) fail "$settings is not valid JSON; left untouched"; rc=1 ;;
    *)         fail "could not update $settings"; rc=1 ;;
  esac
  ((${#VPN_DNS_LIST[@]})) && [[ "$JSON_EDIT_RESULT" != missing ]] \
    && log_info "Custom DNS is a paid-plan feature and replaces NetShield; it applies from the next connection"

  # --- app-config.json: pinned tray servers ---
  if ((${#VPN_TRAY_LIST[@]})); then
    json_edit "$app" '.tray_pinned_servers = $srv' --argjson srv "$srv_json"
    case "$JSON_EDIT_RESULT" in
      changed)   log_success "app-config.json updated (tray servers: ${VPN_TRAY_LIST[*]})" ;;
      unchanged) log_info "app-config.json already up to date" ;;
      missing)   log_warn "$app does not exist yet: start Proton VPN once, quit it, then run:  proton_ag.sh --vpn-config" ;;
      malformed) fail "$app is not valid JSON; left untouched"; rc=1 ;;
      *)         fail "could not update $app"; rc=1 ;;
    esac
  fi
  return "$rc"
}

##################################################################################
# Desktop integration (MIME defaults, BleachBit)
##################################################################################
# For every URL scheme a freshly installed Proton app registers (for example the
# sign-in return link of Lumo), make that app the default handler if nothing is
# set yet.  An existing default is never overridden.  mailto: is special: a
# Proton app must not silently take over as the default mail client.
integrate_desktop() {
  local key="$1" f id m cur
  ((UNATTENDED || DRY_RUN)) && return 0
  command -v xdg-mime >/dev/null 2>&1 || return 0
  installed_info "$key" || return 0
  local -a pkgs=("$INSTALLED_NAME"); [[ "$key" == vpn ]] && pkgs+=(proton-vpn-gtk-app)
  while IFS= read -r f; do
    [[ -f "$f" ]] || continue
    id="$(basename "$f")"
    while IFS= read -r m; do
      case "$m" in
        x-scheme-handler/mailto)
          cur="$(xdg-mime query default x-scheme-handler/mailto 2>/dev/null)"
          [[ "$cur" == "$id" && -z "$MAILTO_HANDLER" ]] && log_warn "$id is the default mail client. Set another with --mailto-handler (for example org.mozilla.Thunderbird.desktop)." ;;
        x-scheme-handler/http|x-scheme-handler/https) ;;   # never touch the web browser default
        x-scheme-handler/*)
          if [[ -z "$(xdg-mime query default "$m" 2>/dev/null)" ]]; then
            xdg-mime default "$id" "$m" && log_info "MIME: $m -> $id"
          fi ;;
      esac
    done < <(grep -E '^MimeType=' "$f" | cut -d= -f2- | tr ';' '\n')
  done < <(rpm -ql "${pkgs[@]}" 2>/dev/null | grep -E '/applications/.*\.desktop$')
}

apply_mailto_handler() {
  [[ -n "$MAILTO_HANDLER" ]] || return 0
  ((UNATTENDED || DRY_RUN)) && return 0
  command -v xdg-mime >/dev/null 2>&1 || return 0
  xdg-mime default "$MAILTO_HANDLER" x-scheme-handler/mailto \
    && log_success "default mail client set to $MAILTO_HANDLER"
}

# BleachBit custom cleaner: deletes only caches/logs that are safe to remove
# (never sessions or settings).  The rpm and the Flatpak build of BleachBit read
# custom cleaners from different directories, so each installed variant gets one.
# Paths that do not exist are simply skipped by BleachBit; preview in its GUI first.
setup_bleachbit_cleaner() {
  ((UNATTENDED || DRY_RUN)) && return 0
  local -a dirs=() 
  rpm -q bleachbit >/dev/null 2>&1 && dirs+=("$HOME_DIR/.config/bleachbit/cleaners")
  if command -v flatpak >/dev/null 2>&1 && flatpak info org.bleachbit.BleachBit >/dev/null 2>&1; then
    dirs+=("$HOME_DIR/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners")
  fi
  ((${#dirs[@]})) || { log_info "BleachBit not installed; no cleaner written"; return 0; }
  local d
  for d in "${dirs[@]}"; do
    mkdir -p "$d" && cat >"$d/proton_ag.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<!-- Written by proton_ag.sh.  Cache and log folders of Proton apps only; the
     sign-in data and settings of the apps are not touched. -->
<cleaner id="proton_ag">
  <label>Proton apps</label>
  <description>Caches and logs of the Proton desktop apps</description>
  <option id="logs">
    <label>Logs</label>
    <description>Delete Proton VPN log files</description>
    <action command="delete" search="walk.all" path="~/.cache/Proton/VPN/logs"/>
  </option>
  <option id="lumo_cache">
    <label>Lumo cache</label>
    <description>Delete the web cache of Lumo Desktop</description>
    <action command="delete" search="walk.all" path="~/.cache/me.proton.lumo-app"/>
  </option>
</cleaner>
XML
    log_info "BleachBit cleaner written: $d/proton_ag.xml"
  done
}


##################################################################################
# Security: unattended updates through a hardened systemd timer
##################################################################################
# Apps that are not in a dnf repository never update by themselves.  This installs
# a systemd timer (preferred over cron) that runs `proton_ag.sh --update` weekly.
#
# Design points:
#  * The service runs as root, so it must NOT execute a script that a normal user
#    can edit (that would be a privilege escalation).  A root-owned copy is
#    installed into AUTOUPDATE_LIBEXEC_DIR and the unit points at that copy.
#  * It keeps its data under /var/lib/proton-ag, never touching any home directory
#    (ProtectHome=yes).
#  * It applies stricter gates than a manual run: only fully rolled-out builds
#    (min-rollout 1) that are at least 3 days old, so a bad release has time to be
#    noticed and pulled before it reaches this machine.
#  * The VPN is skipped: it comes from a dnf repository and is updated by dnf
#    (dnf-automatic or a normal `dnf upgrade`).
setup_auto_update_timer() {
  ((UNATTENDED)) && return 0
  local t any=0
  for t in "${MANIFEST_TOOLS[@]}"; do installed_info "$t" && any=1; done
  ((any)) || { log_info "No manifest-based Proton app installed; auto-update timer not needed"; return 0; }
  if ((DRY_RUN)); then log_info "dry-run: would install the $AUTOUPDATE_NAME.timer"; return 0; fi
  [[ -d /run/systemd/system ]] || { log_warn "systemd is not running; skipping the auto-update timer (use --update manually)"; return 0; }

  local self age tmp exec_line
  self="$(readlink -f "${BASH_SOURCE[0]}")"
  [[ -r "$self" ]] || { log_warn "cannot locate this script; auto-update timer skipped"; return 0; }
  age=$((MIN_AGE_DAYS > 3 ? MIN_AGE_DAYS : 3))
  exec_line="$AUTOUPDATE_LIBEXEC_DIR/proton_ag.sh --update --unattended --channel $CHANNEL --min-rollout 1 --min-age-days $age"
  [[ -n "$NTFY_URL" ]] && exec_line+=" --ntfy-url ${NTFY_URL//%/%%}"

  log_step "Auto-update timer ($AUTOUPDATE_NAME)"
  # Reset: stop and remove any older version of the timer first (already backed up).
  "${ROOT[@]}" systemctl disable --now "$AUTOUPDATE_NAME.timer" >/dev/null 2>&1 || true
  "${ROOT[@]}" rm -f -- "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME.service" "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME.timer"

  "${ROOT[@]}" install -d -m 0755 -o root -g root "$AUTOUPDATE_LIBEXEC_DIR" \
    && "${ROOT[@]}" install -m 0755 -o root -g root "$self" "$AUTOUPDATE_LIBEXEC_DIR/proton_ag.sh" \
    || { log_warn "could not install the root-owned script copy; timer skipped"; return 0; }
  # Give the copy the SELinux label of other system scripts.
  command -v restorecon >/dev/null 2>&1 && "${ROOT[@]}" restorecon -R "$AUTOUPDATE_LIBEXEC_DIR" >/dev/null 2>&1

  tmp="$(mktemp -d "$PROTON_CURRENT_DOWNLOAD_DIR/units.XXXXXX")"
  cat >"$tmp/$AUTOUPDATE_NAME.service" <<UNIT
[Unit]
Description=Update Proton desktop apps that are not in a dnf repository
Documentation=file:$AUTOUPDATE_LIBEXEC_DIR/proton_ag.sh
Wants=network-online.target
After=network-online.target

[Service]
Type=oneshot
ExecStart=$exec_line
StateDirectory=proton-ag
StateDirectoryMode=0700
LogsDirectory=proton-ag
TimeoutStartSec=1h
Nice=10
IOSchedulingClass=idle
# Sandboxing.  dnf/rpm must write under /usr and /var, so ProtectSystem stays off;
# everything that is not needed for installing packages is closed.
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectControlGroups=yes
ProtectClock=yes
RestrictRealtime=yes
LockPersonality=yes
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK
UNIT
  cat >"$tmp/$AUTOUPDATE_NAME.timer" <<UNIT
[Unit]
Description=Weekly check for Proton desktop app updates

[Timer]
OnCalendar=weekly
RandomizedDelaySec=6h
Persistent=true
AccuracySec=1h

[Install]
WantedBy=timers.target
UNIT
  "${ROOT[@]}" install -m 0644 -o root -g root "$tmp/$AUTOUPDATE_NAME.service" "$tmp/$AUTOUPDATE_NAME.timer" "$AUTOUPDATE_UNIT_DIR/" \
    || { log_warn "could not install the unit files; timer skipped"; rm -rf -- "$tmp"; return 0; }
  rm -rf -- "$tmp"
  command -v restorecon >/dev/null 2>&1 && "${ROOT[@]}" restorecon "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME".service "$AUTOUPDATE_UNIT_DIR/$AUTOUPDATE_NAME".timer >/dev/null 2>&1
  "${ROOT[@]}" systemctl daemon-reload
  "${ROOT[@]}" systemctl enable --now "$AUTOUPDATE_NAME.timer" >>"$LOG_FILE" 2>&1 \
    && log_success "auto-update timer enabled (weekly, min age ${age} days, only fully rolled-out builds)" \
    || log_warn "could not enable $AUTOUPDATE_NAME.timer (see: systemctl status $AUTOUPDATE_NAME.timer)"
}


##################################################################################
# Setup: Lumo Code (Proton's installer script, behind a typed confirmation)
##################################################################################
# Lumo Code is only distributed through an installer script that Proton publishes
# (the official command is `curl ... | sh`).  This function does NOT pipe it into
# a shell.  Instead it:
#   1. explains what is about to happen and asks for a typed "y" (default: no;
#      "v" shows the installer first);
#   2. downloads the installer to the run's download directory (kept, like every
#      other download), scans it with ClamAV and prints its SHA-256;
#   3. runs it as the normal user (no root, installs into ~/.local/bin);
#   4. checks that `lumo --version` works.
# The installer itself downloads the build for this CPU and verifies its checksum.
# Updates use Lumo Code's own `lumo update`.  The prompt needs a terminal: without
# one (cron, systemd, a pipe with no tty) nothing is installed.
lumocode_latest_version() {   # prints the version from release.txt, or nothing
  local rf="$MANIFEST_DIR/lumocode_release.txt"
  FETCH_RETRIES=1 fetch "$LUMOCODE_RELEASE_URL" "$rf" 30 || return 0
  awk '$1 == "version" { print $2; exit }' "$rf" | grep -oE '[0-9]+(\.[0-9]+)+' | head -n1
}

install_lumocode() {
  local name="${TOOL_NAME[lumocode]}" bin="${TOOL_BIN_PATH[lumocode]}" dir inst_ver inst_name latest state
  local installer sha size rc
  dir="$(dirname "$bin")"

  if ((UNATTENDED)); then LAST_OK_DETAIL="~$name (user-level tool; the root timer does not touch it)"; return 0; fi
  installed_info lumocode; inst_ver="$INSTALLED_VERSION"; inst_name="$INSTALLED_NAME"
  if ((UPDATE_MODE && ! STATUS_MODE)) && [[ -z "$inst_name" ]]; then
    log_info "$name: not installed; skipping (--update only touches installed tools)"
    record_status lumocode "" "" "not installed"; LAST_OK_DETAIL="~$name"; return 0
  fi

  latest="$(lumocode_latest_version)"
  log_info "latest $name: ${latest:-unknown}   installed: ${inst_ver:-none}"
  if [[ -n "$inst_name" && -n "$latest" ]] && version_ge "$inst_ver" "$latest" && ((!FORCE)); then
    record_status lumocode "$inst_ver" "$latest" "up to date"
    LAST_OK_DETAIL="$name $inst_ver (already current)"; log_success "$name $inst_ver is already current"; return 0
  fi
  if [[ -n "$inst_name" ]]; then state="update available"; else state="not installed"; fi
  record_status lumocode "$inst_ver" "${latest:-?}" "$state"
  if ((DRY_RUN)); then LAST_OK_DETAIL="$name ${latest:-?} ($state; dry-run, nothing downloaded)"; return 0; fi

  # --- already installed: use Lumo Code's own updater (it verifies its download) ---
  if [[ -n "$inst_name" ]]; then
    log_info "$name: running its own updater (lumo update)"
    if timeout 600 "$bin" update 2>&1 | tee -a "$LOG_FILE"; [[ "${PIPESTATUS[0]}" -eq 0 ]]; then
      installed_info lumocode
      LAST_OK_DETAIL="$name $inst_ver -> ${INSTALLED_VERSION:-?}"; return 0
    fi
    fail "'lumo update' failed; run it by hand to see the prompt: $bin update"; return 1
  fi

  # --- fresh install: warn, then ask ---
  log_step "Lumo Code: confirmation required"
  log_warn "Lumo Code is a terminal AI agent from Proton. Read this before continuing:"
  log_warn "  * Proton ships it only as an installer SCRIPT ($LUMOCODE_INSTALLER_URL)."
  log_warn "    The script itself is not signed; it downloads a build for this CPU and checks its SHA-256."
  log_warn "  * This script will NOT pipe it into a shell: it downloads it first, scans it with ClamAV,"
  log_warn "    shows its SHA-256, and runs it as $REAL_USER (no root) to install 'lumo' into $dir."
  log_warn "  * Lumo Code can read and write files and run commands inside the folder you start it in."
  log_warn "    It asks before acting unless you change its permission mode."
  log_warn "  * It needs a Proton plan with the Lumo API, or your own API key for another provider."
  log_warn "    With another provider your prompts leave Proton's encryption (turn on its privacy mode)."
  log_warn "  * Session history is kept as plain text in ~/.lumo (this script makes the folder private)."
  installer="$PROTON_CURRENT_DOWNLOAD_DIR/lumo-code-install.sh"
  fetch "$LUMOCODE_INSTALLER_URL" "$installer" 120 || { fail "could not download the installer ($(curl_rc_text "$FETCH_RC"))"; return 1; }
  size="$(stat -c %s "$installer")"; sha="$(sha256sum "$installer" | cut -d' ' -f1)"
  [[ "$(head -c2 "$installer")" == '#!' ]] || { fail "the downloaded installer does not start with a shebang; not running it"; return 1; }
  ((size < 400000)) || { fail "the installer is unexpectedly large ($size bytes); not running it"; return 1; }
  scan_file "$installer" || return 1
  log_info "installer saved as $installer ($size bytes)"
  log_info "installer SHA-256: $sha"

  ASK_EXTRA=v
  while true; do
    ask_confirm "Install Lumo Code now? [y/N, v = view the installer first] "; rc=$?
    case $rc in
      0) break ;;
      3) "${PAGER:-less}" "$installer" </dev/tty >/dev/tty 2>&1 || cat "$installer" ;;
      2) ASK_EXTRA=""; fail "installing Lumo Code needs a typed confirmation, but no terminal is available. Run this script from a terminal; nothing was installed."; return 1 ;;
      *) ASK_EXTRA=""; log_info "Lumo Code not installed (you answered no)."; LAST_OK_DETAIL="~$name (declined)"; return 0 ;;
    esac
  done
  ASK_EXTRA=""
  log_info "confirmed by the user"

  if ((SKIP_INSTALL)); then LAST_OK_DETAIL="$name installer downloaded and checked (skip-install): $installer"; return 0; fi
  mkdir -p "$dir"
  run_logged "Lumo Code installer" 900 env LUMO_INSTALL_DIR="$dir" sh "$installer" \
    || { fail "the Lumo Code installer failed (see the log)"; return 1; }
  [[ -x "$bin" ]] || { fail "$bin does not exist after the installer finished"; return 1; }
  installed_info lumocode
  LAST_OK_DETAIL="$name ${INSTALLED_VERSION:-installed}"
  record_status lumocode "" "${INSTALLED_VERSION:-?}" "ok"
  log_success "$name installed: ${INSTALLED_VERSION:-version unknown}"
  case ":$PATH:" in *":$dir:"*) ;; *) log_warn "$dir is not on PATH; add it to your shell profile (for example: export PATH=\"$dir:\$PATH\")" ;; esac
  log_info "Lumo Code: start it inside a project folder with:  lumo   (sign-in happens in the browser on first run)"
}


##################################################################################
# Configuration of installed tools
##################################################################################
# Each function configures ONE tool, changes only what is listed in the Overview,
# does nothing for empty settings, and can be re-run any number of times.  Which
# tools are configured: after an install, the tools just installed; with
# --configure, every installed tool in the selection.

# ---- Proton Mail Bridge: telemetry heartbeat + self-updater -------------------
# Bridge keeps its settings in an encrypted vault, so they cannot be edited as a
# file; its own command-line mode is used instead (`bridge --cli`, commands
# "telemetry disable" and "updates autoupdates disable").  Bridge must not be
# running while it is used.  Its self-updater would download builds and start them
# instead of the installed RPM, bypassing the verification done here.
configure_bridge() {
  local bin cmds="" out rc
  ((BRIDGE_DISABLE_TELEMETRY || BRIDGE_DISABLE_AUTOUPDATE)) || { log_info "Bridge: no settings requested"; return 0; }
  bin="$(command -v protonmail-bridge 2>/dev/null || command -v bridge 2>/dev/null || true)"
  [[ -n "$bin" ]] || { log_warn "Bridge: launcher not found; settings not applied"; return 0; }
  if ((DRY_RUN)); then log_info "dry-run: would run '$bin --cli' with telemetry=$BRIDGE_DISABLE_TELEMETRY autoupdate-off=$BRIDGE_DISABLE_AUTOUPDATE"; return 0; fi
  if pgrep -u "$(id -u)" -x 'bridge|bridge-gui|protonmail-bridge' >/dev/null 2>&1; then
    log_warn "Bridge is running; quit it, then run:  proton_ag.sh --configure --bridge"; return 0
  fi
  ((BRIDGE_DISABLE_TELEMETRY))  && cmds+=$'telemetry disable\n'
  ((BRIDGE_DISABLE_AUTOUPDATE)) && cmds+=$'updates autoupdates disable\n'
  cmds+=$'exit\n'
  log_step "Proton Mail Bridge settings"
  out="$(printf '%s' "$cmds" | timeout 90 "$bin" --cli 2>&1)"; rc=$?
  _to_log "bridge --cli output: $(tr '\n' ' ' <<<"$out" | head -c 600)"
  if ((rc == 124)); then log_warn "Bridge: its command-line mode did not answer in 90 s; set the options by hand: run '$bin --cli' and type: telemetry disable / updates autoupdates disable"; return 0; fi
  if grep -qiE 'unknown command|invalid|error' <<<"$out"; then
    log_warn "Bridge: the command-line mode reported a problem (see the log). Set by hand in '$bin --cli': telemetry disable, updates autoupdates disable"
  else
    log_success "Bridge: telemetry disabled=$BRIDGE_DISABLE_TELEMETRY, automatic updates off=$BRIDGE_DISABLE_AUTOUPDATE (verify: '$bin --cli', then 'telemetry' / 'updates')"
  fi
  return 0
}

# ---- Proton Pass CLI: environment + persistent settings -----------------------
# Environment variables go into a systemd user-environment drop-in
# (~/.config/environment.d), which every program started from the desktop session
# inherits (shells, terminals, scripts).  They take effect at the next login.
passcli_env_file() { printf '%s' "${XDG_CONFIG_HOME:-$HOME_DIR/.config}/environment.d/60-proton-pass-cli.conf"; }

configure_passcli() {
  local f bin="${TOOL_BIN_PATH[passcli]}" content="" rc
  f="$(passcli_env_file)"
  ((PASSCLI_DISABLE_TELEMETRY)) && content+="PROTON_PASS_DISABLE_TELEMETRY=1"$'\n'
  [[ -n "$PASSCLI_KEY_PROVIDER" ]] && content+="PROTON_PASS_KEY_PROVIDER=$PASSCLI_KEY_PROVIDER"$'\n'
  [[ -n "$PASSCLI_LOG_LEVEL" ]] && content+="PASS_LOG_LEVEL=$PASSCLI_LOG_LEVEL"$'\n'
  log_step "Proton Pass CLI settings"
  if ((DRY_RUN)); then log_info "dry-run: would write $f and apply pass-cli settings"; return 0; fi
  if [[ -n "$content" ]]; then
    content="# Written by proton_ag.sh (Proton Pass CLI).  Applies from the next login."$'\n'"$content"
    if [[ -f "$f" && "$(cat "$f")" == "${content%$'\n'}" ]]; then log_info "$f already up to date"
    else
      mkdir -p "$(dirname "$f")" && printf '%s' "$content" >"$f" && chmod 600 "$f" \
        && log_success "environment written: $f (applies from the next login)" || { fail "could not write $f"; return 1; }
    fi
  elif [[ -f "$f" ]] && grep -q 'Written by proton_ag.sh' "$f"; then
    rm -f "$f" && log_info "removed $f (no environment settings requested)"
  fi
  # Persistent CLI settings (stored by pass-cli itself).
  if [[ -n "$PASSCLI_DEFAULT_FORMAT" ]]; then
    run_logged "pass-cli default-format" 60 "$bin" settings set default-format "$PASSCLI_DEFAULT_FORMAT" \
      && log_success "pass-cli default-format = $PASSCLI_DEFAULT_FORMAT" || log_warn "could not set default-format (try: $bin settings set default-format $PASSCLI_DEFAULT_FORMAT)"
  fi
  if [[ -n "$PASSCLI_DEFAULT_VAULT" ]]; then
    run_logged "pass-cli default-vault" 60 "$bin" settings set default-vault --vault-name "$PASSCLI_DEFAULT_VAULT" \
      && log_success "pass-cli default-vault = $PASSCLI_DEFAULT_VAULT" \
      || log_warn "could not set default-vault (needs a signed-in session: run '$bin login', then proton_ag.sh --configure --pass-cli)"
  fi
  return 0
}

# ---- Lumo Code: ~/.lumo ---------------------------------------------------------
# ~/.lumo holds credentials and plain-text session history, and is created with
# group/other read permission by Lumo Code itself, so it is made private.
# config.json is a small documented JSON file ("model", "mouse_selection"); it is
# created when missing and edited key by key otherwise.
configure_lumocode() {
  local dir="$HOME_DIR/.lumo" cfg="$HOME_DIR/.lumo/config.json" rc=0
  [[ "$LUMOCODE_HARDEN_DIR" == 1 || -n "$LUMOCODE_MODEL" || -n "$LUMOCODE_MOUSE_SELECTION" ]] || { log_info "Lumo Code: no settings requested"; return 0; }
  log_step "Lumo Code settings"
  if ((DRY_RUN)); then log_info "dry-run: would configure $dir"; return 0; fi
  if ((LUMOCODE_HARDEN_DIR)); then
    mkdir -p "$dir" && chmod 700 "$dir" && log_success "$dir is now private (mode 700)" || { fail "could not restrict $dir"; return 1; }
  fi
  if [[ -n "$LUMOCODE_MODEL" || -n "$LUMOCODE_MOUSE_SELECTION" ]]; then
    mkdir -p "$dir"
    [[ -f "$cfg" ]] || { printf '{}\n' >"$cfg" && chmod 600 "$cfg"; }
    json_edit "$cfg" '(if $m != "" then .model = $m else . end) | (if $ms != "" then .mouse_selection = $ms else . end)' \
      --arg m "$LUMOCODE_MODEL" --arg ms "$LUMOCODE_MOUSE_SELECTION"
    case "$JSON_EDIT_RESULT" in
      changed)   log_success "$cfg updated (model=${LUMOCODE_MODEL:-unchanged}, mouse_selection=${LUMOCODE_MOUSE_SELECTION:-unchanged})" ;;
      unchanged) log_info "$cfg already up to date" ;;
      malformed) fail "$cfg is not valid JSON; left untouched"; rc=1 ;;
      *)         fail "could not update $cfg"; rc=1 ;;
    esac
  fi
  return "$rc"
}

# ---- Autostart at login (any tool with a desktop launcher) ----------------------
# Writes a copy of the tool's own launcher into ~/.config/autostart (the XDG
# standard honoured by Plasma and GNOME).  Entries created here are recorded, and
# removed again when a tool is dropped from the list, so the list is always the
# complete truth.  Nothing else in the autostart folder is touched.
# True when there is something to do: a requested list, or earlier entries to remove.
autostart_needed() { ((${#AUTOSTART_LIST[@]})) || [[ -s "$PROTON_STATE_DIR/autostart.list" ]]; }

configure_autostart() {
  local dir="${XDG_CONFIG_HOME:-$HOME_DIR/.config}/autostart" st="$PROTON_STATE_DIR/autostart.list" f t d id
  ((DRY_RUN)) && { log_info "dry-run: autostart would be set to: ${AUTOSTART_LIST[*]:-none}"; return 0; }
  # Reset: remove what an earlier run created.
  if [[ -r "$st" ]]; then while IFS= read -r f; do [[ -n "$f" && "$f" == "$dir/"* ]] && rm -f -- "$f"; done <"$st"; fi
  : >"$st"
  ((${#AUTOSTART_LIST[@]})) || { log_info "autostart: none requested"; return 0; }
  log_step "Autostart at login"
  mkdir -p "$dir"
  for t in "${AUTOSTART_LIST[@]}"; do
    installed_info "$t" || { log_warn "autostart: ${TOOL_NAME[$t]} is not installed; skipped"; continue; }
    local -a pk=("$INSTALLED_NAME"); [[ "$t" == vpn ]] && pk+=(proton-vpn-gtk-app)
    d="$(rpm -ql "${pk[@]}" 2>/dev/null | grep -E '/applications/.*\.desktop$' | head -n1)"
    [[ -f "$d" ]] || { log_warn "autostart: no desktop launcher found for ${TOOL_NAME[$t]}"; continue; }
    id="$(basename "$d")"
    if cp -f -- "$d" "$dir/$id" && chmod 644 "$dir/$id"; then
      grep -q '^X-GNOME-Autostart-enabled=' "$dir/$id" || printf 'X-GNOME-Autostart-enabled=true\n' >>"$dir/$id"
      printf '%s\n' "$dir/$id" >>"$st"; log_success "autostart: ${TOOL_NAME[$t]} ($id)"
    fi
  done
  return 0
}

# ---- Lumo Desktop: read-only audit ----------------------------------------------
# Lumo Desktop keeps per-account switches for file access, write access and shell
# commands in ~/.config/me.proton.lumo-app/accounts/<id>/settings.json.  Proton
# documents the files but not the key names, so nothing is changed automatically.
# The audit prints every setting whose name mentions shell, write, root, startup
# or launch, and warns when one of them is true.
audit_lumo_desktop() {
  local base="${XDG_CONFIG_HOME:-$HOME_DIR/.config}/me.proton.lumo-app" f out hot
  [[ -d "$base" ]] || return 0
  command -v jq >/dev/null 2>&1 || return 0
  shopt -s nullglob
  for f in "$base/settings.json" "$base"/accounts/*/settings.json; do
    [[ -f "$f" ]] || continue
    out="$(jq -c 'with_entries(select(.key | test("shell|write|root|filesystem|startup|launch"; "i")))' "$f" 2>/dev/null)" || continue
    [[ -n "$out" && "$out" != "{}" ]] || continue
    log_info "Lumo Desktop audit: ${f#"$HOME_DIR"/}: $out"
    hot="$(jq -r 'to_entries[] | select((.key | test("shell|write"; "i")) and .value == true) | .key' "$f" 2>/dev/null | tr '\n' ' ')"
    [[ -z "$hot" ]] || log_warn "Lumo Desktop: enabled in ${f##*/}: $hot- shell commands run WITHOUT a sandbox. Review: Lumo Desktop -> Settings -> Connectors / Desktop."
  done
  shopt -u nullglob
}

# One entry point: configure_tool KEY (called through run_step).
configure_tool() {
  case "$1" in
    vpn)      configure_vpn_settings ;;
    bridge)   configure_bridge ;;
    passcli)  configure_passcli ;;
    lumocode) configure_lumocode ;;
    *)        return 0 ;;
  esac
}


##################################################################################
# Verification
##################################################################################
# vcheck_ok / vcheck_bad record one verification result.  A bad result is also
# added to FAILED so the exit status reflects it.
vcheck_ok()  { log_success "verify: $*"; }
vcheck_bad() { log_error "verify: $*"; FAILED+=("verify -- $*"); }

run_verification() {
  log_step "Verification"
  local key name f desktop rc
  refresh_inventory
  for key in "${SELECTED_TOOLS[@]}"; do
    name="${TOOL_NAME[$key]}"
    if ! installed_info "$key"; then
      # Not installed is only an error when an install was expected and nothing has
      # explained it: a tool the user declined, or one that already failed (and was
      # reported as such), is not reported a second time.
      if ((UPDATE_MODE || VERIFY_ONLY || CONFIGURE_ONLY)); then log_info "verify: $name is not installed (skipped)"
      elif [[ " ${SKIPPED[*]} " == *"$name"* ]]; then log_info "verify: $name was skipped"
      elif grep -qF "$name --" < <(printf '%s\n' "${FAILED[@]}"); then log_info "verify: $name failed to install (see above)"
      else vcheck_bad "$name is not installed"; fi
      continue
    fi
    vcheck_ok "$name installed: $INSTALLED_NAME $INSTALLED_VERSION"

    # A desktop launcher should exist for every GUI tool.
    # Command-line tools (drivecli, passcli, lumocode) have no launcher by design.
    if [[ "${TOOL_KIND[$key]}" == rpm || "${TOOL_KIND[$key]}" == repo ]]; then
      desktop="$(rpm -ql "$INSTALLED_NAME" 2>/dev/null | grep -cE '/applications/.*\.desktop$')"
      if [[ "$key" == vpn ]]; then desktop="$(rpm -ql proton-vpn-gtk-app 2>/dev/null | grep -cE '/applications/.*\.desktop$')"; fi
      ((desktop > 0)) && vcheck_ok "$name has a desktop launcher" || log_warn "verify: $name has no desktop launcher"
    fi

    # rpm -V compares installed files with the package database (modified files,
    # missing files).  Configuration changes are normal, so this only warns.
    if [[ "${TOOL_KIND[$key]}" == rpm || "${TOOL_KIND[$key]}" == repo ]]; then
      if timeout 180 rpm -V "$INSTALLED_NAME" >/dev/null 2>&1; then vcheck_ok "$name files match the package"
      else log_warn "verify: rpm -V reports differences for $INSTALLED_NAME (inspect: rpm -V $INSTALLED_NAME)"; fi
    fi
  done

  if tool_selected vpn; then
    local repo_rel; repo_rel="$(vpn_repo_release)"
    if installed_info vpn || rpm -q protonvpn-stable-release >/dev/null 2>&1; then
      if [[ -z "$repo_rel" || "$repo_rel" == "$FEDORA_RELEASE_VERSION" ]]; then vcheck_ok "VPN repository matches Fedora $FEDORA_RELEASE_VERSION"
      else log_warn "verify: VPN repository points at Fedora $repo_rel but this is Fedora $FEDORA_RELEASE_VERSION (a --update run refreshes it)"; fi
    fi
    # Kill-switch connections left behind by an uninstalled VPN block networking.
    if ! installed_info vpn && command -v nmcli >/dev/null 2>&1 \
       && grep -q '^pvpn-' < <(nmcli -t -f NAME connection show 2>/dev/null); then
      log_warn "verify: Proton VPN is not installed but NetworkManager still has pvpn-* connections (kill switch). Remove: nmcli connection delete pvpn-killswitch (see Troubleshooting)"
    fi
  fi

  if ! ((UNATTENDED)); then
    # Lumo Desktop: report its shell / write permissions (read-only audit).
    installed_info lumo && audit_lumo_desktop
    # Lumo Code: the folder with credentials and plain-text history must be private.
    if tool_selected lumocode && installed_info lumocode && [[ -d "$HOME_DIR/.lumo" ]]; then
      if [[ "$(stat -c %a "$HOME_DIR/.lumo")" == 700 ]]; then vcheck_ok "the .lumo folder is private (mode 700)"
      else log_warn "verify: the .lumo folder is readable by others (mode $(stat -c %a "$HOME_DIR/.lumo")); run --configure"; fi
    fi
  fi
  if tool_selected vpn && ! ((UNATTENDED)) && installed_info vpn; then
    local sf; sf="$(vpn_config_dir)/settings.json"
    if ((${#VPN_DNS_LIST[@]})) && [[ -f "$sf" ]]; then
      if jq -e --argjson dns "$(jq -cn '$ARGS.positional' --args "${VPN_DNS_LIST[@]}")" \
           '.custom_dns.enabled == true and .custom_dns.ip_list == $dns' "$sf" >/dev/null 2>&1
      then vcheck_ok "Proton VPN custom DNS is set to ${VPN_DNS_LIST[*]}"
      else log_warn "verify: Proton VPN custom DNS is not set to ${VPN_DNS_LIST[*]} (run --vpn-config with the GUI closed)"; fi
    fi
    if ((${#VPN_TRAY_LIST[@]})) && [[ -f "$(vpn_config_dir)/app-config.json" ]]; then
      if jq -e --argjson s "$(jq -cn '$ARGS.positional' --args "${VPN_TRAY_LIST[@]}")" '.tray_pinned_servers == $s' \
           "$(vpn_config_dir)/app-config.json" >/dev/null 2>&1
      then vcheck_ok "Proton VPN tray servers: ${VPN_TRAY_LIST[*]}"
      else log_warn "verify: Proton VPN tray servers differ from ${VPN_TRAY_LIST[*]}"; fi
    fi
  fi

  if ! ((UNATTENDED)); then
    local t any=0
    for t in "${MANIFEST_TOOLS[@]}"; do installed_info "$t" && any=1; done
    if ((any)); then
      if systemctl is-enabled "$AUTOUPDATE_NAME.timer" >/dev/null 2>&1; then vcheck_ok "auto-update timer is enabled"
      else log_warn "verify: $AUTOUPDATE_NAME.timer is not enabled (an install run sets it up)"; fi
    fi
    command -v xdg-mime >/dev/null 2>&1 && {
      local cur; cur="$(xdg-mime query default x-scheme-handler/mailto 2>/dev/null)"
      case "${cur,,}" in *proton*) log_warn "verify: a Proton app is the default mail client ($cur)" ;; esac
    }
  fi
}


##################################################################################
# Reporting
##################################################################################
print_status_table() {
  log_step "Status"
  printf '%-24s %-14s %-14s %s\n' "Tool" "Installed" "Latest" "State"
  local r
  for r in "${STATUS_ROWS[@]}"; do printf '%s\n' "$r"; _to_log "$r"; done
}

notify_ntfy() {   # notify_ntfy "message"
  [[ -n "$NTFY_URL" ]] || return 0
  curl --proto '=https' --tlsv1.2 -fsS --max-time 20 -H "Title: Proton apps" -d "$1" "$NTFY_URL" >/dev/null 2>&1 \
    || log_warn "could not send the ntfy notification"
}


##################################################################################
# Main
##################################################################################
cleanup_on_exit() { stop_sudo_keepalive; cleanup_scratch; }

main() {
  trap cleanup_on_exit EXIT
  parse_args "$@"
  resolve_settings
  require_tools
  compute_selection
  ((UNATTENDED)) || { detect_desktop; }
  detect_fedora_version

  # Fresh run directories; the log file is created first so everything after this
  # point is recorded.  Nothing in these directories is ever deleted by the script.
  mkdir -p "$PROTON_CURRENT_DOWNLOAD_DIR" "$MANIFEST_DIR" "$PROTON_CURRENT_LOG_DIR" "$PROTON_STATE_DIR" \
    || die "Cannot create the run directories under $SCRIPT_DATA_DIR"
  LOG_FILE="$PROTON_CURRENT_LOG_DIR/run.log"
  : >"$LOG_FILE"

  if ((DEBUG)); then
    # Shell trace goes to its own private file with timestamps, never to the
    # terminal or run.log (a trace can contain URLs and paths).
    exec {XTRACE_FD}>"$PROTON_CURRENT_LOG_DIR/xtrace.log"
    BASH_XTRACEFD="$XTRACE_FD"; PS4='+ $(date +%T.%N) ${FUNCNAME[0]:-main}:${LINENO}: '
    set -x
    log_info "debug trace: $PROTON_CURRENT_LOG_DIR/xtrace.log"
  fi

  local mode="install"
  ((UPDATE_MODE)) && mode="update"; ((STATUS_MODE)) && mode="status"; ((VERIFY_ONLY)) && mode="verify"
  ((CONFIGURE_ONLY)) && mode="configure"; ((DIAGNOSE)) && mode="diagnose"
  log_info "mode=$mode tools=${SELECTED_TOOLS[*]} user=$REAL_USER desktop=${DESKTOP:-n/a} fedora=$FEDORA_RELEASE_VERSION channel=$CHANNEL min-rollout=$MIN_ROLLOUT min-age=${MIN_AGE_DAYS}d dry-run=$DRY_RUN force=$FORCE"
  log_info "script: $(readlink -f "${BASH_SOURCE[0]}")   code base: ${SYSUPDATE_CODE_BASE_DIR:-n/a}"
  log_info "log directory: $PROTON_CURRENT_LOG_DIR"
  log_info "download directory: $PROTON_CURRENT_DOWNLOAD_DIR"

  if ((DIAGNOSE)); then run_diagnose; summary_and_exit; fi

  if ((VERIFY_ONLY)); then
    run_verification
    summary_and_exit
  fi

  # jq parses the manifests and edits the Proton VPN settings.  Dry runs must not
  # change the system, so they only report when it is missing.
  if ! command -v jq >/dev/null 2>&1; then
    ((DRY_RUN)) && die "jq is required (sudo dnf install jq)"
    log_warn "jq not found; installing it from Fedora's repositories"
    start_sudo_keepalive
    as_root_logged "dnf install jq" 600 dnf install -y jq || die "Could not install jq"
  fi

  if ((CONFIGURE_ONLY)); then
    # Configuration lives in the user's home: no sudo, no downloads.
    backup_existing_state
    local k
    for k in "${SELECTED_TOOLS[@]}"; do
      case "$k" in vpn|bridge|passcli|lumocode) ;; *) continue ;; esac
      if installed_info "$k"; then run_step "${TOOL_NAME[$k]} configuration" configure_tool "$k"
      else log_info "${TOOL_NAME[$k]} is not installed; nothing to configure"; fi
    done
    autostart_needed && run_step "Autostart" configure_autostart
    run_verification
    summary_and_exit
  fi

  if ! ((DRY_RUN)); then
    start_sudo_keepalive
    # The weekly unattended run changes no configuration files, so it takes no backup.
    ((UNATTENDED)) || backup_existing_state
    # Install mode starts from a clean repository state (Reset section); update
    # mode never deletes anything.
    if ((! UPDATE_MODE)) && tool_selected vpn; then reset_vpn_leftovers; fi
  fi

  refresh_inventory
  local key
  STEP_TOTAL=${#SELECTED_TOOLS[@]}
  for key in "${SELECTED_TOOLS[@]}"; do
    STEP_IDX=$((STEP_IDX + 1))
    # Unattended runs skip the VPN: dnf already updates it from its repository.
    if ((UNATTENDED)) && [[ "$key" == vpn ]]; then continue; fi
    run_step "${TOOL_NAME[$key]}" install_tool "$key"
  done

  # Configuration is applied after an install run, not during --update (an update
  # must not change anybody's settings; use --configure for that).
  if ((! UPDATE_MODE && ! DRY_RUN && ! UNATTENDED)); then
    refresh_inventory
    for key in "${SELECTED_TOOLS[@]}"; do
      case "$key" in vpn|bridge|passcli|lumocode) ;; *) continue ;; esac
      installed_info "$key" && run_step "${TOOL_NAME[$key]} configuration" configure_tool "$key"
    done
    autostart_needed && run_step "Autostart" configure_autostart
  fi

  if ((! DRY_RUN && ! UNATTENDED)); then
    refresh_inventory
    setup_bleachbit_cleaner
    apply_mailto_handler
    setup_auto_update_timer
  fi

  ((STATUS_MODE)) && print_status_table
  if ((! DRY_RUN && ! UNATTENDED)); then run_verification; fi
  summary_and_exit
}

summary_and_exit() {
  log_step "Summary"
  local item
  : >"$PROTON_CURRENT_LOG_DIR/success.txt"; : >"$PROTON_CURRENT_LOG_DIR/failed.txt"
  if ((STATUS_MODE)); then
    : # the status table above is the result; only failures are listed below
  elif ((${#SUCCEEDED[@]})); then
    log_success "Succeeded (${#SUCCEEDED[@]}):"
    for item in "${SUCCEEDED[@]}"; do
      log_success "  $item"; printf '%s\n' "$item" >>"$PROTON_CURRENT_LOG_DIR/success.txt"
    done
  fi
  if ((${#SKIPPED[@]})); then
    log_info "Skipped, nothing changed (${#SKIPPED[@]}): ${SKIPPED[*]}"
  fi
  if ((${#FAILED[@]})); then
    log_error "Failed (${#FAILED[@]}):"
    for item in "${FAILED[@]}"; do
      log_error "  $item"; printf '%s\n' "$item" >>"$PROTON_CURRENT_LOG_DIR/failed.txt"
    done
  fi
  log_info "Full log:   $LOG_FILE"
  log_info "Downloads/manifests kept in: $PROTON_CURRENT_DOWNLOAD_DIR"
  if ((! VERIFY_ONLY && ! STATUS_MODE && ! UPDATE_MODE && ! CONFIGURE_ONLY && ! DIAGNOSE && ! DRY_RUN && ! UNATTENDED)); then
    log_info "Post-install checklist: Proton VPN telemetry is handled by this script; in Mail, Pass, Authenticator, Meet and Lumo turn off crash reports / usage statistics in each app's Settings."
  fi

  # Notify only when something changed or broke (not on every quiet weekly check).
  local changed=0
  for item in "${SUCCEEDED[@]}"; do [[ "$item" == *"->"* ]] && changed=1; done
  if ((${#FAILED[@]})); then notify_ntfy "Proton update: ${#FAILED[@]} problem(s). See $LOG_FILE"
  elif ((changed && UNATTENDED)); then notify_ntfy "Proton apps updated: $(printf '%s; ' "${SUCCEEDED[@]}")"; fi

  # Exit status contract: 0 = no failure, 1 = at least one failure.
  if ((${#FAILED[@]})); then exit 1; fi
  exit 0
}

# Run main only when executed, not when sourced (lets functions be tested).
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi


##################################################################################
# Notes
##################################################################################
#  1. version.json shape:
#       { "Releases": [ { "CategoryName": "Stable",   <- Stable|EarlyAccess|Beta|Alpha
#                         "Version": "1.42.0",
#                         "ReleaseDate": "2026-10-07T10:26:40Z",
#                         "RolloutPercentage": 1,       <- or "RolloutProportion" (Mail), or absent
#                         "File": [ { "Identifier": ".rpm (Fedora/RHEL)",
#                                     "Url": "...", "Sha512CheckSum": "..." } ] } ] }
#     Both rollout spellings occur, and Identifier is absent in older records.
#     Both cases are handled.
#
#  2. THE CRITICAL RULE: Url and Sha512CheckSum always come from the SAME File
#     object, in one jq pass.  Never pair a "generic latest" URL (for example
#     .../ProtonPass.rpm) with a hash looked up elsewhere: the CDN lags behind the
#     manifest during staged rollouts, which caused the old "checksum failed"
#     errors (the hash of the 5 % build was checked against the file of the 95 %
#     build).  Mismatch is structurally impossible this way.
#
#  3. Rollout gate.  Rollout values are fractions (0.05 = 5 %, 1 = 100 %).  A
#     missing field means "fully available".  MIN_ROLLOUT=1 installs only builds
#     Proton has rolled out to everybody; if the newest stable build is only at
#     20 %, the newest build that IS at 100 % is taken.  The default here is 0.1
#     (accept builds at 10 % or more); the unattended timer always uses 1.
#     --min-rollout 0 takes the newest build regardless.  A present but
#     unparseable value counts as 0.
#
#  4. Manifest URL candidates.  Proton has moved download paths before (Pass was
#     under /PassDesktop/linux/x64/, and the deb URLs now live under /pass/linux/x64/).
#     For Pass, Lumo and Bridge every candidate is queried and the highest version
#     across all of them wins, so a stale-but-still-served old manifest can never
#     win.  Candidates that 404 are skipped silently.  Confirmed from public
#     sources: Mail, Meet (third-party updaters use it), Pass, Authenticator.
#     Lumo's directory layout (/download/lumo/linux/<version>/...) is confirmed,
#     the manifest file name follows the same convention but was not seen directly.
#     Bridge's manifest name is inferred from the Bridge source (per-OS
#     version_<os>.json with a signature) and may differ; a miss fails cleanly and
#     says why.  Run --status once to see which tools resolve.
#
#  5. Proton VPN has no version.json.  The repository exposes an Apache directory
#     listing; *.rpm name tokens are extracted (no HTML parsing) and `sort -V`
#     picks the highest.  The first version of this script used `grep .rpm`, which
#     assumed exactly one file in the directory and broke when the directory
#     held three.  The repository is published PER FEDORA RELEASE
#     (fedora-45-stable) and so is its signing key, so a Fedora upgrade needs the
#     repository package refreshed; --update and the verification detect this.
#
#  6. What the SHA-512 does and does not give.  Hash and URL both come from
#     proton.me over TLS, so the check catches corruption, truncated downloads
#     and CDN/rollout mismatches.  It does NOT protect against a compromised
#     proton.me (the attacker controls both).  Most app RPMs carry no separate
#     signature checkable against an independently obtained key; Proton Mail
#     Bridge is the exception (its RPM is GPG-signed and is required to verify).
#     Extra layers: HTTPS-only with TLS 1.2+, a host allow-list for download
#     URLs, an RPM sanity/architecture check, ClamAV, a rollout gate, an optional
#     soak period (7), and for the VPN the key-fingerprint comparison.
#
#  7. --min-age-days (soak period).  A release younger than N days is ignored.
#     Compromised or broken releases are usually pulled within days; waiting a few
#     days costs little.  The timer enforces at least 3 days.  ReleaseDate comes
#     from the manifest; when it is missing the release counts as old enough.
#
#  8. "Already current" check.  Before downloading anything the installed version
#     (from rpm) is compared with the manifest version.  Nothing is downloaded,
#     scanned or installed when the installed version is the same or newer.
#     This replaces an earlier TODO about wasteful download/scan/install cycles.
#     --force bypasses it.  Package names are matched by regex and also learned
#     from the first RPM that is installed (state file), so a wrong guess in
#     TOOL_PKG_RE cannot break --update.
#
#  9. Why scans no longer look "stuck".  clamscan loads every signature on every
#     start (tens of seconds to minutes on an older CPU) and prints nothing until
#     it ends, once per downloaded file.  The script now asks the running clamd
#     first (instant), and every long step goes through run_logged, which prints a
#     "still running" line, closes stdin and enforces a time limit.  sudo is kept
#     alive for the whole run so a mid-run password prompt cannot appear.
#
# 10. Selection model.  Presets are only a convenient default; the per-tool flags
#     are the real interface.  Tool flags add to an explicit --setup-type, and are
#     the whole selection when no --setup-type is given.  Bridge is not in any
#     preset (paid plan only, and useful only with a third-party mail client).
#
# 11. Auto-update design: see the comment block above setup_auto_update_timer.
#     The root-owned copy is refreshed on every install/update run from the
#     invoking user's copy, so a script fix reaches the timer on the next manual run.
#
# 12. Things deliberately NOT automated
#     * Proton Drive desktop app: none exists for Linux yet (Proton says a full
#       client with sync is on its way).  The name --drive is RESERVED for it; the
#       official CLI is --drive-cli.  Community clients are not installed here.
#     * Crash-report / usage-statistics switches of Mail, Pass, Authenticator, Meet
#       and Lumo Desktop live in each app's own (undocumented) settings, so they
#       are not touched; the VPN, Bridge and Pass CLI expose them and are handled
#       (see 15 and 20).
#     * Lumo Desktop's Connectors can run shell commands and edit files.  Consider
#       an OpenSnitch rule per binary and keep each connector tool on "ask".
#     * The VPN interface is managed by NetworkManager; assign it to a firewalld
#       zone via the connection's zone setting if the default zone is not wanted.
#
# 15. Proton VPN settings files (configure_vpn_settings)
#     ~/.config/Proton/VPN/settings.json holds custom_dns.{enabled,ip_list},
#     features.netshield, telemetry and anonymous_crash_reports;
#     ~/.config/Proton/VPN/app-config.json holds tray_pinned_servers (the field
#     "Settings -> General -> Pinned tray connections").  Key names come from
#     Proton's own libraries as documented by third-party tools that edit the same
#     files; Proton does not publish a schema, so a future release may rename keys.
#     The function therefore only touches these keys, keeps all others, refuses to
#     write while the GUI is running, never creates a missing file and never
#     overwrites a malformed one.  Custom DNS replaces NetShield (the app treats them
#     as mutually exclusive) and is a paid-plan feature.  Whether NextDNS applies
#     the right profile inside the tunnel depends on how the addresses are
#     authorised: addresses tied to a linked public IP do not work from a VPN exit,
#     per-configuration addresses do.  Pinned entries must be SERVER names (CH#10);
#     the app's own description of the field says "server names".
#
# 16. Single-binary tools (drivecli, passcli).  Manifests: drive/cli/version.json
#     (Releases[]/File[] with SHA-512) and pass-cli/versions.json (one current
#     version with SHA-256).  Proton signs neither the manifests nor the binaries,
#     so trust is TLS to proton.me plus the digest.  The Pass CLI manifest layout
#     is only partly documented; if no row matches, the log lists the manifest's
#     key paths.  Both CLIs store their login in the Secret Service (libsecret).
#     The Pass CLI also has its own `pass-cli update`; this script installs it
#     root-owned in /usr/local/bin, so update it with this script instead.
#
# 17. Why the old script could look "stuck" with ClamAV and sudo ruled out.
#     (a) The repository lookup tried Fedora N, N-1 ... 40 and every attempt could
#         wait for a timeout (30 s x 4 tries) without printing anything; a network
#         problem now stops at once and says why, only a real 404 moves on.
#     (b) dnf writing into a pipe buffers its output, so a wait for the package
#         lock (PackageKit, Discover, dnf-automatic) printed nothing; the script now
#         names running package managers first and prints a heartbeat.
#     (c) The throw-away rpm/gpg databases were created inside the download folder;
#         where an on-access scanner watches that folder every tiny file operation
#         can wait for a scan.  They now live on tmpfs.
#     (d) The automatic jq install sent all output to the log file.
#     None of these could be proven from the outside, which is why --diagnose
#     exists: it times each external step and names the one that hangs.
#
# 18. Option model (names are never shared between tools: --pass is the desktop
#     app and --pass-cli the CLI; --lumo is Lumo Desktop and --lumo-code the agent;
#     --drive is reserved, --drive-cli is the CLI).  Presets are replaceable lists (LIGHT_TOOLS, FULL_TOOLS or
#     --light-tools / --full-tools); tool flags add to an explicit --setup-type
#     and are the whole selection without one; --update/--status/--verify-setup
#     ignore the preset and look at everything that is installed.  Bridge is in no
#     preset, but is included by --all.
#
# 19. Nothing in the download, log or backup directories is ever deleted by this
#     script.  Each run has its own proton_ag_<timestamp> directory.
#
# 20. What can be configured, per tool (researched Dec 2026; "script" = this script
#     does it, "app" = only inside the application)
#     Proton VPN      script: custom DNS, NetShield off, tray servers, telemetry and
#                     crash reports (settings.json / app-config.json).  Kill switch,
#                     protocol, auto-connect, IPv6 also live there but their value
#                     encodings are not documented, so they are left to the app.
#     Mail, Pass, Authenticator, Meet   app: no documented config file (Electron/Tauri
#                     apps keep settings in the app and on the account).  Only
#                     autostart at login is handled generically (XDG autostart).
#     Lumo Desktop    files documented (~/.config/me.proton.lumo-app/: settings.json,
#                     accounts/<id>/settings.json, connector_state.json) but key
#                     names are not; read-only audit of its shell/write switches.
#     Lumo Code       script: ~/.lumo private, config.json "model" and
#                     "mouse_selection".  Also documented but not set: providers.json,
#                     permissions, privacy mode (turn on with /privacy or --privacy).
#     Bridge          script, through its own CLI: telemetry disable, updates
#                     autoupdates disable.  Ports, split mode, TLS: `bridge --cli`.
#     Pass CLI        script: PROTON_PASS_DISABLE_TELEMETRY, PROTON_PASS_KEY_PROVIDER
#                     (keyring | fs | kernel | env; fs/env store the key less safely,
#                     use them only where no Secret Service exists), PASS_LOG_LEVEL,
#                     and `pass-cli settings set default-vault|default-format`.
#     Drive CLI       nothing to configure (no settings; login in the Secret Service).
#
# 21. Lumo Code installer: official command is `curl -fsSL <url>/install.sh | sh`.
#     The script is not signed; it verifies the build it downloads (SHA-256).  Here
#     it is downloaded first, scanned, hashed, optionally viewed (v), confirmed by a
#     typed y, and run as the user.  Installation needs a terminal because the
#     confirmation cannot be given any other way; there is no switch to skip it.
#     Environment options of the installer: LUMO_VERSION, LUMO_INSTALL_DIR.
#
# 14. Version comparison uses `sort -V` after normalising - _ ~ to dots.  Plain
#     numeric versions (1.9.0 < 1.10.0) compare correctly.  A pre-release suffix
#     such as 1.0.0-beta.2 sorts AFTER 1.0.0 (a real RPM comparison would put it
#     before), so a machine running a beta build may skip the matching final
#     release; use --force once to move to it.  Proton publishes plain numeric
#     versions on the Stable channel, so this only matters for beta/alpha users.
#
# 13. History of replaced approaches (older versions of this file kept the code as
#     comments; the ideas are summarised here instead):
#     a) First version: one wget per app from a generic URL plus a separate helper
#        script that printed the SHA of Releases[0].  It failed whenever Releases[0]
#        was not the Stable/100 % build, which is exactly what notes 2 and 3 fix.
#     b) Second version: json parsing with a loop over File[] and string surgery
#        on quotes.  Replaced by a single jq expression (select_rpm_rows).
#     c) Third version: a catalogue (key|kind|url) read from a here-document.  The
#        catalogue now lives in the TOOL_* tables and manifest_urls_for.
#     d) Proton VPN used to be resolved from the directory listing with one grep
#        (see note 5) and installed without checking the repository key; it is now
#        compared with Proton's published fingerprint.
#     e) Earlier error handling used `set -e` and exited on the first failed app;
#        now every tool runs in isolation (run_step) and a summary lists results.
#     f) The tray-icon TODO (GNOME needs the AppIndicator extension) is handled in
#        install_proton_vpn: packages are installed and a reminder is printed.
#     g) The exit status used to be lost (the final status line was commented out);
#        summary_and_exit now guarantees 0 / 1 / 2 as documented.
#     h) Proton Calendar has no separate Linux app: its download page delivers the
#        Proton Mail app, which contains the calendar.


##################################################################################
# Useful Links
##################################################################################
#  Proton VPN on Fedora (official, incl. per-release key fingerprint, kill switch removal):
#    https://protonvpn.com/support/official-linux-vpn-fedora
#  Proton VPN Linux CLI on Fedora:                 https://protonvpn.com/support/cli-fedora
#  Lumo Desktop download / source (Tauri, GPL-3.0): https://proton.me/lumo/download
#                                                   https://github.com/ProtonLumo/lumo-desktop
#  Lumo Desktop launch post:                       https://proton.me/blog/lumo-desktop-features
#  Lumo Code install / update:                     https://proton.me/support/how-to-install-lumo-code
#  Lumo Code reference (config, providers, permissions): https://developer.proton.me/lumo-code/guides/get-started
#                                                  https://developer.proton.me/lumo-code/reference/models-and-providers
#  Lumo Desktop config files:                      https://github.com/ProtonLumo/lumo-desktop
#  Pass CLI configuration:                         https://protonpass.github.io/pass-cli/get-started/configuration
#  Bridge CLI (telemetry / updates commands):      https://github.com/ProtonMail/proton-bridge
#  Proton Mail Bridge, RPM install and verification:
#    https://proton.me/support/install-bridge-linux-rpm-file
#    https://proton.me/support/verifying-bridge-package
#  Proton Drive CLI (official):                    https://proton.me/blog/proton-drive-cli
#    manifest: https://proton.me/download/drive/cli/version.json   index: https://proton.me/download/drive/cli/index.html
#  Proton Pass CLI manifest and docs:              https://proton.me/download/pass-cli/versions.json
#                                                  https://github.com/protonpass/pass-cli
#  Proton Mail desktop RPM verification (GPG, v1.16+): https://proton.me/support/set-up-proton-mail-linux
#  Proton VPN GUI: pinned tray connections:        https://protonvpn.com/support/use-linux-gui
#  Third-party tool documenting settings.json keys: https://github.com/Dude-BTW/proton-net-optimizer
#  All Proton apps (what exists for Linux):        https://protonapps.com/
#  Third-party updater that confirms the Meet manifest:
#    https://github.com/badenpiland/proton-apps-updater
#  curl options (--proto, --retry):                https://curl.se/docs/manpage.html
#  systemd sandboxing options:                     https://www.freedesktop.org/software/systemd/man/latest/systemd.exec.html
#  systemd.timer:                                  https://www.freedesktop.org/software/systemd/man/latest/systemd.timer.html
#  ClamAV clamdscan --fdpass:                      https://docs.clamav.net/manual/Usage/Scanning.html
#  GNU timeout --foreground:                       https://www.gnu.org/software/coreutils/manual/html_node/timeout-invocation.html
#  BleachBit custom cleaners:                      https://docs.bleachbit.org/doc/cleanerml.html
#  rpm --checksig / --import:                      https://rpm-software-management.github.io/rpm/manual/


##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
#  See what would happen without changing anything:
#    proton_ag.sh --status                      # table: installed vs latest
#    proton_ag.sh --setup-type full --dry-run   # resolve URLs and versions
#    proton_ag.sh --verify-setup
#
#  A step looks stuck:
#    * The terminal prints "still running: <step>" every 20 s.  If the last line is
#      a dnf step, another package job may hold the lock:
#        ps aux | grep -E 'dnf|packagekit|rpm'      sudo systemctl status packagekit
#    * Read the live log in another terminal:  tail -f <log dir>/run.log
#    * Full shell trace (private file):          proton_ag.sh --debug ...
#    * Skip the AV step to test:                 --no-scan
#
#  A tool fails with "no usable manifest":
#    The log shows "manifest summary: releases=N in-channel=N rpm-files=N rpm-with-sha512=N".
#    in-channel=0  -> try --channel beta / earlyaccess.
#    rpm-files=0   -> Proton has not published an RPM there.
#    Look at the raw file: <download dir>/manifests/<tool>_version_*.json
#    Lower the gates:  --min-rollout 0 --min-age-days 0
#
#  Find out what is slow or hanging:
#    bash linux/security/proton_ag.sh --diagnose
#    ps -ef --forest | grep -B2 -A6 proton_ag      # while it appears stuck
#  Apply only the configuration of installed tools (apps closed):
#    bash linux/security/proton_ag.sh --configure
#    bash linux/security/proton_ag.sh --vpn-config --nextdns-ips A.B.C.D,E.F.G.H --vpn-tray-servers CH#10,SE#25,NL#40
#    bash linux/security/proton_ag.sh --configure --bridge --config bridge.disable-autoupdate=no
#  What Bridge currently has:   protonmail-bridge --cli   then:  telemetry  /  updates
#  Lumo Code:   lumo update --check      ls -ld ~/.lumo      cat ~/.lumo/config.json
#    cat ~/.config/Proton/VPN/settings.json | jq '.custom_dns, .features, .telemetry'
#  Disk use of kept downloads (never deleted by the script):
#    du -sh <script data dir>/downloads/proton_ag/*
#
#  Version / package checks:
#    rpm -qa | grep -iE 'proton|lumo'
#    rpm -qi <package>            rpm -V <package>        rpm -ql <package> | grep desktop
#    dnf repoquery --latest-limit=1 --queryformat '%{version}\n' proton-vpn-gnome-desktop
#
#  Proton VPN repository / key:
#    cat /etc/yum.repos.d/*proton*.repo
#    rpm -qa gpg-pubkey* --qf '%{NAME}-%{VERSION} %{SUMMARY}\n' | grep -i proton
#    After a Fedora upgrade:  proton_ag.sh --update   (refreshes the repo package)
#
#  Kill switch left behind after removing the VPN (no network):
#    nmcli connection show | grep pvpn-
#    nmcli connection delete pvpn-killswitch    # also pvpn-ipv6leak-protection, pvpn-routed-killswitch
#
#  Auto-update timer:
#    systemctl list-timers | grep proton-ag
#    systemctl status proton-ag-update.timer proton-ag-update.service
#    sudo systemctl start proton-ag-update.service       # run it now
#    journalctl -u proton-ag-update.service -b
#    systemd-analyze security proton-ag-update.service   # review the sandbox score
#    Disable:  sudo systemctl disable --now proton-ag-update.timer
#    SELinux denials:  sudo ausearch -m avc -ts recent | audit2why
#
#  Default applications:
#    xdg-mime query default x-scheme-handler/mailto
#    xdg-mime default org.mozilla.Thunderbird.desktop x-scheme-handler/mailto
#    (proton-lumo:// sign-in links need an installed desktop entry; never run the bare binary)
#
#  Uninstall:
#    sudo dnf remove proton-vpn-gnome-desktop 'protonvpn-*-release'   # then delete pvpn-* connections
#    sudo dnf remove <package from: rpm -qa | grep -iE 'proton|lumo'>