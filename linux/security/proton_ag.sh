#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
#  proton_ag.sh -- install, update and verify Proton desktop apps on Fedora.
#
#  Tools (pick any combination):
#    vpn            Proton VPN GUI + CLI  (official dnf repository; dnf keeps it updated)
#    mail           Proton Mail desktop   (RPM from Proton's version.json manifest)
#    pass           Proton Pass           (manifest RPM)
#    authenticator  Proton Authenticator  (manifest RPM)
#    meet           Proton Meet           (manifest RPM)
#    lumo           Lumo Desktop (AI)     (manifest RPM)
#    bridge         Proton Mail Bridge    (IMAP/SMTP for Thunderbird; GPG-signed RPM)
#
#  Presets (--setup-type):
#    light  (default, alias: minimal)  = vpn + mail
#    full                              = vpn mail pass authenticator meet lumo
#    none                              = start from an empty selection
#    Bridge is never part of a preset (needs a paid Proton plan and is only useful
#    with a third-party mail client); add it with --bridge or --all.
#
#  How selection works
#    * Tool flags (--vpn --mail --pass --authenticator --meet --lumo --bridge),
#      --tools a,b,c and --all ADD to the preset.
#    * If no --setup-type is given, tool flags are the whole selection
#      ("--lumo" alone installs only Lumo).
#    * --except a,b removes tools from whatever was selected.
#    * In --update / --status mode with no selection at all, every tool is a
#      candidate and only the ones that are already installed are touched.
#
#  Modes
#    (default)       install the selection; tools already at the latest version
#                    are skipped without downloading anything.
#    --update        check and update ONLY tools that are already installed.
#    --status        read-only table: installed version vs latest available.
#    --verify-setup  run only the verification checks (no changes at all).
#    --force         reinstall even when the installed version is current.
#
#  Exit status: 0 = everything requested succeeded, 1 = at least one failure,
#  2 = usage / environment problem before anything was attempted.
#
#  ---- Sample call (a): all options -------------------------------------------
#    PROTON_SCRIPT="$SYSUPDATE_CODE_BASE_DIR/linux/fedora/proton_ag.sh"
#    proton_rc=0
#    bash "$PROTON_SCRIPT" \
#      --setup-type "$SETUP_TYPE" --lumo --bridge --except meet \
#      --desktop "$DESKTOP" \
#      --filename-timestamp "$FILENAME_TIMESTAMP" \
#      --real-user "$REAL_USER" --home-dir "$HOME_DIR" \
#      --script-data-dir "$SCRIPT_DATA_DIR" \
#      --sysupdate-code-base-dir "$SYSUPDATE_CODE_BASE_DIR" \
#      --channel stable --min-rollout 0.1 --min-age-days 0 \
#      --vpn-key-fingerprint "$VPN_FPR" --mailto-handler org.mozilla.Thunderbird.desktop \
#      --ntfy-url "$NTFY_URL" --force --no-scan --dry-run --skip-install --debug \
#      || proton_rc=$?
#    case "$proton_rc" in
#      0) log_success "Proton setup finished with no failures." ;;
#      1) log_warn "Proton setup finished, but some tools failed. See failed.txt and run.log in the log directory." ;;
#      *) log_error "Proton setup did not start (exit $proton_rc): bad option or environment problem." ;;
#    esac
#
#  ---- Sample call (b): mandatory only (everything has a default) --------------
#    bash "$PROTON_SCRIPT"                       # light: vpn + mail
#    bash "$PROTON_SCRIPT" --setup-type full     # everything except bridge
#    bash "$PROTON_SCRIPT" --vpn --pass          # exactly these two
#
#  ---- Sample call (c): verification / status / update --------------------------
#    bash "$PROTON_SCRIPT" --verify-setup
#    bash "$PROTON_SCRIPT" --status
#    bash "$PROTON_SCRIPT" --update              # update what is installed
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
DEBUG=0

KEEP_DOWNLOAD_RUNS=2     # newest download directories kept (they hold large RPMs)
KEEP_LOG_RUNS=30          # newest log and backup directories kept
HEARTBEAT_SECS=20         # a "still running" line is printed this often during long steps

# Download URLs must be https and on one of these hosts (extended regex).
# Edit this if Proton ever serves files from a new domain.
PROTON_ALLOWED_URL_REGEX='^https://([a-z0-9-]+\.)*(proton\.me|protonvpn\.com)/'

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
ALL_TOOLS=(vpn mail pass authenticator meet lumo bridge)
PRESET_LIGHT=(vpn mail)
PRESET_FULL=(vpn mail pass authenticator meet lumo)

declare -A TOOL_NAME=(
  [vpn]="Proton VPN"            [mail]="Proton Mail"      [pass]="Proton Pass"
  [authenticator]="Proton Authenticator" [meet]="Proton Meet"
  [lumo]="Lumo Desktop"         [bridge]="Proton Mail Bridge"
)

# Lower-case regex that identifies the installed RPM of each tool.  Names are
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

# Tools installed from an RPM that Proton publishes outside any dnf repository.
# These are the ones that need an updater (the VPN is handled by dnf itself).
MANIFEST_TOOLS=(mail pass authenticator meet lumo bridge)

# Tools whose RPM must carry a valid GPG signature (value = URL of the public key).
declare -A TOOL_SIG_KEY_URL=(
  [bridge]="https://proton.me/download/bridge/bridge_pubkey.gpg"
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
    *) return 1 ;;
  esac
}
# Manifest shape: "releases" = Proton's Releases[]/File[] format, "flat" = one
# record with a Version and an rpm file name (Bridge's older format).
tool_manifest_kind() { [[ "$1" == bridge ]] && printf flat || printf releases; }

canon_tool() {
  case "${1,,}" in
    vpn|protonvpn|proton-vpn)            printf vpn ;;
    mail|protonmail|proton-mail)         printf mail ;;
    pass|protonpass|proton-pass)         printf pass ;;
    auth|authenticator|proton-authenticator) printf authenticator ;;
    meet|protonmeet|proton-meet)         printf meet ;;
    lumo|lumo-desktop)                   printf lumo ;;
    bridge|mail-bridge|protonmail-bridge) printf bridge ;;
    *) return 1 ;;
  esac
}


##################################################################################
# Named Options processing
##################################################################################
usage() {
  cat <<'USAGE'
Usage: proton_ag.sh [options]

Tool selection (see the Overview at the top of the script):
  -t, --setup-type TYPE         light|minimal (vpn+mail, default) | full | none
      --vpn --mail --pass --authenticator --meet --lumo --bridge
                                add the tool to the selection
      --all                     every tool, including bridge
      --tools a,b,c             same as the flags above, as a comma list
      --except a,b              remove tools from the selection

Modes:
      --update                  check and update ONLY tools that are installed
      --status                  show installed vs latest versions; change nothing
      --verify-setup            run the verification checks only
      --force                   reinstall even if the version is current
      --dry-run                 resolve versions/URLs only; change nothing
      --skip-install            download and verify, but do not install

Environment (all optional; auto-detected):
  -d, --desktop NAME            kde|gnome|...
      --filename-timestamp TS   shared suffix for run directories (default: now)
      --real-user USER          must be the invoking user (default: current)
      --home-dir PATH
      --script-data-dir PATH    default: ~/nb/nb_script_data
      --sysupdate-code-base-dir P  default: ~/nb/CodeProjects/system_update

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
  local -n target="$name"
  IFS=',' read -r -a _items <<<"$list"
  for item in "${_items[@]}"; do
    [[ -n "$item" ]] || continue
    canon="$(canon_tool "$item")" || die "Unknown tool '$item' (valid: ${ALL_TOOLS[*]})"
    target+=("$canon")
  done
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
      --unattended)   UNATTENDED=1; shift; continue ;;
      --debug)        DEBUG=1; shift; continue ;;
      --all)          ALL_FLAG=1; shift; continue ;;
      --vpn|--mail|--pass|--authenticator|--auth|--meet|--lumo|--bridge)
        EXPLICIT_TOOLS+=("$(canon_tool "${1#--}")"); shift; continue ;;
    esac
    # --- options with a value ---
    # An EMPTY value is allowed on purpose: a calling script may pass
    # --desktop "$DESKTOP" with DESKTOP unset, which must mean "auto-detect".
    case "$1" in
      -t|--setup-type|-d|--desktop|--filename-timestamp|--real-user|--home-dir|\
      --script-data-dir|--sysupdate-code-base-dir|--channel|--min-rollout|\
      --min-age-days|--vpn-key-fingerprint|--mailto-handler|--ntfy-url|\
      --tools|--except) ;;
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
  local t

  if ((SETUP_TYPE_GIVEN)); then
    case "$SETUP_TYPE" in
      light|minimal|min) for t in "${PRESET_LIGHT[@]}"; do sel[$t]=1; done ;;
      full)              for t in "${PRESET_FULL[@]}";  do sel[$t]=1; done ;;
      all)               ALL_FLAG=1 ;;
      none)              ;;
      *) die "--setup-type must be light (alias minimal), full, all or none" ;;
    esac
  elif ((${#EXPLICIT_TOOLS[@]} == 0 && ALL_FLAG == 0)); then
    # Nothing chosen at all.  Install mode falls back to the light preset;
    # update/status/verify look at everything that might be installed.
    if ((UPDATE_MODE || STATUS_MODE || VERIFY_ONLY)); then
      for t in "${ALL_TOOLS[@]}"; do sel[$t]=1; done
    else
      for t in "${PRESET_LIGHT[@]}"; do sel[$t]=1; done
    fi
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
    : "${SYSUPDATE_CODE_BASE_DIR:=$NBDIR/CodeProjects/system_update}"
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
  if [[ -z "$raw" && -r "$getter" ]]; then raw="$(bash "$getter" 2>/dev/null | head -n1)"; fi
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
  [[ -r "$getter" ]] && from_getter="$(sh "$getter" 2>/dev/null | head -n1)"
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
  sudo -v || die "sudo authentication failed; nothing was changed."
  ( while kill -0 "$$" 2>/dev/null; do sleep 45; sudo -n -v 2>/dev/null || exit 0; done ) &
  SUDO_KEEPALIVE_PID=$!
}
stop_sudo_keepalive() { [[ -n "$SUDO_KEEPALIVE_PID" ]] && kill "$SUDO_KEEPALIVE_PID" 2>/dev/null; return 0; }

# ---- network + verification primitives --------------------------------------
# fetch URL DEST MAX_SECONDS
# HTTPS only (also across redirects), TLS >= 1.2, retries on transient errors
# (not on 404, so probing candidate URLs stays fast).  Written to DEST.part and
# renamed on success so a half-finished download never looks complete.
fetch() {
  local url="$1" dest="$2" max="$3"
  if curl --proto '=https' --proto-redir '=https' --tlsv1.2 \
          --fail --silent --show-error --location \
          --retry 3 --retry-delay 2 --connect-timeout 15 --max-time "$max" \
          --output "$dest.part" "$url" 2>>"${LOG_FILE:-/dev/null}"; then
    mv -f -- "$dest.part" "$dest"
  else
    rm -f -- "$dest.part"; return 1
  fi
}

url_is_allowed() { [[ "$1" =~ $PROTON_ALLOWED_URL_REGEX ]]; }

# Print the safe local file name for a URL, or fail.  Query strings are
# stripped, and only a plain name ending in .rpm is accepted (no path tricks).
rpm_filename_from_url() {
  local n="${1%%[?#]*}"; n="${n##*/}"
  [[ "$n" =~ ^[A-Za-z0-9._+-]+\.rpm$ ]] || return 1
  printf '%s' "$n"
}

verify_sha512() {
  local file="$1" expected="$2" actual
  actual="$(sha512sum "$file" | cut -d' ' -f1)"
  if [[ "$actual" == "$expected" ]]; then
    log_success "$CURRENT_NAME: SHA-512 verified"
    return 0
  fi
  log_error "expected: $expected"
  log_error "actual:   $actual"
  # Rename so the bad file can never be installed by accident.
  mv -f -- "$file" "$file.REJECTED"
  fail "SHA-512 mismatch (file quarantined as $(basename "$file").REJECTED)"
  return 1
}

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
  scratch="$(mktemp -d "$PROTON_CURRENT_DOWNLOAD_DIR/rpmdb.XXXXXX")" || return 2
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
  local key="$1" re="${TOOL_PKG_RE[$1]}" n v lc learned
  INSTALLED_NAME=""; INSTALLED_VERSION=""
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

# prune_old_runs BASE KEEP : delete all but the newest KEEP run directories of one
# category (downloads, logs or backups).  Only directories literally named
# proton_ag_* inside a directory literally named proton_ag are ever touched.
# Downloaded app RPMs are 100 MB or more each, so without this the data directory
# would grow with every run.
prune_old_runs() {
  local base="$1" keep="$2" d
  [[ "${base##*/}" == proton_ag && -d "$base" ]] || return 0
  local -a dirs=()
  mapfile -t dirs < <(find "$base" -mindepth 1 -maxdepth 1 -type d -name 'proton_ag_*' | sort)
  local n=$(( ${#dirs[@]} - keep )) i
  for ((i = 0; i < n; i++)); do
    d="${dirs[$i]}"
    [[ "$d" == "$PROTON_CURRENT_DOWNLOAD_DIR" || "$d" == "$PROTON_CURRENT_LOG_DIR" || "$d" == "$PROTON_CURRENT_BACKUP_DIR" ]] && continue
    rm -rf -- "$d" && log_info "pruned old run directory: $d"
  done
  return 0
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
           "${HOME_DIR:-/nonexistent}/.config/mimeapps.list"; do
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
  # published a repository for a brand-new release yet (404).
  while ((v >= 40)); do
    root="https://repo.protonvpn.com/fedora-${v}-stable"
    base="$root/protonvpn-stable-release"
    if fetch "$base/" "$index" 30; then
      found_v="$v"
      if ((found_v != FEDORA_RELEASE_VERSION)); then
        log_warn "Proton repo for Fedora $FEDORA_RELEASE_VERSION not published yet; using Fedora $found_v fallback."
      fi
      break
    fi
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
      gh="$(mktemp -d "$PROTON_CURRENT_DOWNLOAD_DIR/gnupg.XXXXXX")"
      fpr="$(GNUPGHOME="$gh" gpg --batch --no-tty --show-keys --with-colons "$key_file" 2>/dev/null \
             | sed -n 's/^fpr:::::::::\([0-9A-F]*\):$/\1/p' | head -n1)"
      rm -rf -- "$gh"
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
  [[ "$sha" == "-" ]] || verify_sha512 "$dest" "$sha" || return 1
  inspect_rpm "$dest" || return 1
  [[ "${INSPECTED_NAME,,}" =~ ${TOOL_PKG_RE[$key]} ]] \
    || log_warn "$name: package name '$INSPECTED_NAME' is not what was expected; it will be remembered for future updates"

  # Tools with a published GPG key must verify against it.
  if [[ -n "${TOOL_SIG_KEY_URL[$key]:-}" ]]; then
    local keyf="$PROTON_CURRENT_DOWNLOAD_DIR/${key}_pubkey.gpg"
    url_is_allowed "${TOOL_SIG_KEY_URL[$key]}" || { fail "signature key URL is not on an allowed host"; return 1; }
    fetch "${TOOL_SIG_KEY_URL[$key]}" "$keyf" 60 || { fail "could not download the signing key ${TOOL_SIG_KEY_URL[$key]}"; return 1; }
    verify_rpm_signature "$keyf" "$dest" || { fail "GPG signature of the RPM could not be verified; not installing"; return 1; }
  elif [[ "$sha" == "-" ]]; then
    fail "manifest has no SHA-512 and no signing key is configured; refusing to install"; return 1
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

install_tool() {   # install_tool KEY  (called through run_step)
  log_step "${TOOL_NAME[$1]}"
  if [[ "$1" == vpn ]]; then install_proton_vpn; else install_manifest_tool "$1"; fi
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
      if ((UPDATE_MODE || VERIFY_ONLY)); then log_info "verify: $name is not installed (skipped)"
      else vcheck_bad "$name is not installed"; fi
      continue
    fi
    vcheck_ok "$name installed: $INSTALLED_NAME $INSTALLED_VERSION"

    # A desktop launcher should exist for every GUI tool.
    desktop="$(rpm -ql "$INSTALLED_NAME" 2>/dev/null | grep -cE '/applications/.*\.desktop$')"
    if [[ "$key" == vpn ]]; then desktop="$(rpm -ql proton-vpn-gtk-app 2>/dev/null | grep -cE '/applications/.*\.desktop$')"; fi
    ((desktop > 0)) && vcheck_ok "$name has a desktop launcher" || log_warn "verify: $name has no desktop launcher (CLI-only package?)"

    # rpm -V compares installed files with the package database (modified files,
    # missing files).  Configuration changes are normal, so this only warns.
    if timeout 180 rpm -V "$INSTALLED_NAME" >/dev/null 2>&1; then vcheck_ok "$name files match the package"
    else log_warn "verify: rpm -V reports differences for $INSTALLED_NAME (inspect: rpm -V $INSTALLED_NAME)"; fi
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
main() {
  parse_args "$@"
  resolve_settings
  require_tools
  compute_selection
  ((UNATTENDED)) || { detect_desktop; }
  detect_fedora_version

  # Fresh run directories; the log file is created first so everything after this
  # point is recorded.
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
  log_info "mode=$mode tools=${SELECTED_TOOLS[*]} user=$REAL_USER desktop=${DESKTOP:-n/a} fedora=$FEDORA_RELEASE_VERSION channel=$CHANNEL min-rollout=$MIN_ROLLOUT min-age=${MIN_AGE_DAYS}d dry-run=$DRY_RUN force=$FORCE"
  log_info "log directory: $PROTON_CURRENT_LOG_DIR"
  log_info "download directory: $PROTON_CURRENT_DOWNLOAD_DIR"

  if ((VERIFY_ONLY)); then
    run_verification
    summary_and_exit
  fi

  # jq parses the manifests.  Dry runs must not change the system, so they only
  # report when it is missing.
  if ! command -v jq >/dev/null 2>&1; then
    ((DRY_RUN)) && die "jq is required (sudo dnf install jq)"
    log_warn "jq not found; installing it from Fedora's repositories"
    start_sudo_keepalive
    as_root_logged "install jq" 300 dnf install -y jq || die "Could not install jq"
  fi

  if ! ((DRY_RUN)); then
    start_sudo_keepalive
    trap stop_sudo_keepalive EXIT
    # The weekly unattended run changes no configuration files, so it takes no backup.
    ((UNATTENDED)) || backup_existing_state
    # Install mode starts from a clean repository state (Reset section); update
    # mode never deletes anything.
    if ((! UPDATE_MODE)) && tool_selected vpn; then reset_vpn_leftovers; fi
  fi

  refresh_inventory
  local key
  for key in "${SELECTED_TOOLS[@]}"; do
    # Unattended runs skip the VPN: dnf already updates it from its repository.
    if ((UNATTENDED)) && [[ "$key" == vpn ]]; then continue; fi
    run_step "${TOOL_NAME[$key]}" install_tool "$key"
  done

  if ((! DRY_RUN && ! UPDATE_MODE)) || ((! DRY_RUN && UPDATE_MODE && ! UNATTENDED)); then
    refresh_inventory
    setup_bleachbit_cleaner
    apply_mailto_handler
    setup_auto_update_timer
  fi

  if ((! DRY_RUN)); then
    prune_old_runs "$PROTON_DOWNLOAD_DIR_BASE" "$KEEP_DOWNLOAD_RUNS"
    prune_old_runs "$PROTON_LOG_DIR_BASE" "$KEEP_LOG_RUNS"
    prune_old_runs "$PROTON_BACKUP_DIR_BASE" "$KEEP_LOG_RUNS"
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
    log_info "Not installed, left alone (${#SKIPPED[@]}): ${SKIPPED[*]}"
  fi
  if ((${#FAILED[@]})); then
    log_error "Failed (${#FAILED[@]}):"
    for item in "${FAILED[@]}"; do
      log_error "  $item"; printf '%s\n' "$item" >>"$PROTON_CURRENT_LOG_DIR/failed.txt"
    done
  fi
  log_info "Full log:   $LOG_FILE"
  log_info "Downloads/manifests kept in: $PROTON_CURRENT_DOWNLOAD_DIR"
  if ((! VERIFY_ONLY && ! STATUS_MODE && ! UPDATE_MODE && ! DRY_RUN && ! UNATTENDED)); then
    log_info "Post-install checklist (cannot be scripted safely): in each app's Settings turn off crash reports / usage statistics, and review what each app may access."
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
#     * Proton Drive: no official Linux desktop app exists yet (an official CLI
#       and a Linux client in development were announced in 2026).  Community
#       clients are not installed by this script.
#     * Lumo Code (a curl | sh installer for a coding CLI) is not used: piping a
#       download into a shell skips every check above.
#     * Telemetry/crash-report switches live inside each app's account settings.
#     * Lumo Desktop's Connectors can run shell commands and edit files.  Consider
#       an OpenSnitch rule per binary and keep each connector tool on "ask".
#     * While Proton VPN is connected DNS goes through Proton, so a NextDNS profile
#       does not apply unless Custom DNS is configured in the VPN app.  The VPN
#       interface is managed by NetworkManager; assign it to a firewalld zone via
#       the connection's zone setting if the default zone is not what you want.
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
#  Proton Mail Bridge, RPM install and verification:
#    https://proton.me/support/install-bridge-linux-rpm-file
#    https://proton.me/support/verifying-bridge-package
#  Proton Drive status on Linux (CLI only so far): https://proton.me/blog/proton-drive-cli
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