#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
# Installs and configures BleachBit from the OFFICIAL bleachbit.org RPM (Fedora's
# own package lags many major versions behind), verifies the package signature,
# keeps it updated through a systemd timer, adds cleaners for tools BleachBit does
# not know about, and writes a conservative, privacy-minded configuration.
#
# What it does, in order:
#   1. Backup everything it will touch, then reset those items (fresh start).
#   2. Installs a root-owned updater (/usr/local/libexec/bleachbit-update) plus a
#      systemd service/timer, and uses that same updater for the first install.
#   3. Installs custom cleaners (prefix "local_") into the system cleaner dir.
#   4. Writes bleachbit.ini for the user AND root (preset, keep list, no phone-home).
#   5. Verifies everything (also runs a harmless preview, nothing is deleted).
#
# Runs as root; if started as a normal user it re-executes itself through sudo.
#
# Other options:
#   --update  update-only mode for update_all-style callers: refreshes the root
#             updater if this script carries a newer one, then installs a newer
#             BleachBit RPM if one is published. Does NOT back up, reset or rewrite
#             any configuration or cleaner, needs no home directory (works from a
#             root shell too), and exits 0 when already up to date.
#   --clean-install  start from a truly clean slate: back everything up, then REMOVE the
#             bleachbit package, the signing key, the updater and all BleachBit config
#             (user and root), and install again. Personal cleaners in
#             ~/.config/bleachbit/cleaners are kept (see CLEAN_INSTALL_KEEP_PERSONAL_CLEANERS).
#             Passing the option is the confirmation; nothing is asked. The backup
#             directory is printed in the log.
#   --debug   trace every command (set -x) when troubleshooting.
# With no option the script does the full fresh setup described above.
#
# Sample calls (assuming the caller uses the same variable names):
#   (a) every option:
#       ./bleachbit.sh --real-user "$REAL_USER" --filename-timestamp "$FILENAME_TIMESTAMP"
#   (b) mandatory only (there are none; everything has a default):
#       ./bleachbit.sh
#   (c) verification only (changes nothing):
#       ./bleachbit.sh --verify-setup

# NOTE on `set`: the old script used `set -eux`. `-x` prints every command, which
# buries the useful output and can leak values into logs. `-E` makes the ERR trap
# work inside functions, `-u` stops on typos in variable names, `pipefail` stops
# a pipeline when any stage fails (plain `-e` only looks at the last stage).
set -Eeuo pipefail

##################################################################################
# Named Options processing
##################################################################################
ORIGINAL_ARGS=("$@")
VERIFY_ONLY=false
UPDATE_ONLY=false
CLEAN_INSTALL=false
DEBUG=false

usage() {
    sed -n '/^# Overview and Usage/,/^# NOTE on/p' "$0" | sed '1d;$d' | sed 's/^# \{0,1\}//'
}

while [ $# -gt 0 ]; do
    case "$1" in
        --real-user)            REAL_USER="${2:?--real-user needs a value}"; shift 2 ;;
        --real-user=*)          REAL_USER="${1#*=}"; shift ;;
        --filename-timestamp)   FILENAME_TIMESTAMP="${2:?--filename-timestamp needs a value}"; shift 2 ;;
        --filename-timestamp=*) FILENAME_TIMESTAMP="${1#*=}"; shift ;;
        --verify-setup)         VERIFY_ONLY=true; shift ;;
        --update)               UPDATE_ONLY=true; shift ;;
        --clean-install)        CLEAN_INSTALL=true; shift ;;
        --debug)                DEBUG=true; shift ;;
        -h|--help)              usage; exit 0 ;;
        *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
    esac
done
if ${CLEAN_INSTALL} && { ${UPDATE_ONLY} || ${VERIFY_ONLY}; }; then
    echo "--clean-install cannot be combined with --update or --verify-setup" >&2; exit 2
fi

##################################################################################
# Inferred variables
##################################################################################
# Standard variables (names and layout are shared by all setup scripts).
REAL_USER="${REAL_USER:-${SUDO_USER:-$USER}}"
FILENAME_TIMESTAMP="${FILENAME_TIMESTAMP:-$(date +%Y-%m-%d_%H-%M-%S)}"
HOME_DIR="$(getent passwd "${REAL_USER}" | cut -d: -f6)"
NBDIR="${HOME_DIR}/nb"
CODEPROJECTS_DIR="${NBDIR}/CodeProjects"
SYSUPDATE_CODE_BASE_DIR="${CODEPROJECTS_DIR}/system_update"
COMMON_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/common"
GETTER_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/commong"
HELPER_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/commonh"
SECURITY_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/security"
FEDORA_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/fedora"
SCRIPT_DATA="${NBDIR}/nb_script_data"
SCRIPT_DATA_DOWNLOADS="${SCRIPT_DATA}/downloads"
SCRIPT_DATA_BACKUPS="${SCRIPT_DATA}/backups"
SCRIPT_DATA_LOGS="${SCRIPT_DATA}/logs"

BLEACHBIT_DOWNLOADS_DIR_BASE="${SCRIPT_DATA_DOWNLOADS}/bleachbit"
BLEACHBIT_CURRENT_DOWNLOADS_DIR="${BLEACHBIT_DOWNLOADS_DIR_BASE}/bleachbit_${FILENAME_TIMESTAMP}"
BLEACHBIT_BACKUP_DIR_BASE="${SCRIPT_DATA_BACKUPS}/bleachbit"
BLEACHBIT_CURRENT_BACKUP_DIR="${BLEACHBIT_BACKUP_DIR_BASE}/bleachbit_${FILENAME_TIMESTAMP}"
BLEACHBIT_LOG_DIR_BASE="${SCRIPT_DATA_LOGS}/bleachbit"
BLEACHBIT_CURRENT_LOG_DIR="${BLEACHBIT_LOG_DIR_BASE}/bleachbit_${FILENAME_TIMESTAMP}"

# Re-run through sudo when not root. Done BEFORE sourcing helpers so the helpers
# (and the log file) are only ever set up once, in the privileged process.
if [ "$(id -u)" -ne 0 ]; then
    export REAL_USER FILENAME_TIMESTAMP
    # Re-run through `bash`, not by executing the file: callers often run
    # `bash path/to/bleachbit.sh`, and the file need not have the executable bit.
    exec sudo --preserve-env=REAL_USER,FILENAME_TIMESTAMP -- bash "$(readlink -f "$0")" "${ORIGINAL_ARGS[@]}"
fi
if ! ${UPDATE_ONLY} && { [ "${REAL_USER}" = "root" ] || [ -z "${HOME_DIR}" ]; }; then
    echo "Run this as your normal user (it uses sudo itself); REAL_USER resolved to '${REAL_USER}'." >&2
    exit 1
fi
REAL_GROUP="$(id -gn "${REAL_USER}")"
ROOT_HOME="$(getent passwd root | cut -d: -f6)"
# sudo may keep the caller's HOME. A root-run bleachbit would then create
# root-owned files inside the USER's ~/.config/bleachbit, so pin HOME to root's.
export HOME="${ROOT_HOME}"

# Helpers (source). helper_logging provides log_header/info/success/warn/error/die.
if [ -r "${HELPER_DIR}/helper_logging.sh" ]; then
    # shellcheck source=/dev/null
    source "${HELPER_DIR}/helper_logging.sh"
    source "${HELPER_DIR}/helper_dnf.sh"
    source "${HELPER_DIR}/helper_backup.sh"
    source "${HELPER_DIR}/helper_bleachbit.sh"
else
    # Only --update may run without the helper library (for example from a root
    # shell where the repository path cannot be derived).
    ${UPDATE_ONLY} || { echo "Helpers not found in ${HELPER_DIR}" >&2; exit 1; }
    log_header()  { printf '\n== %s ==\n' "$*"; }
    log_info()    { printf '[INFO] %s\n' "$*"; }
    log_success() { printf '[ OK ] %s\n' "$*"; }
    log_warn()    { printf '[WARN] %s\n' "$*" >&2; }
    log_error()   { printf '[FAIL] %s\n' "$*" >&2; }
    log_die()     { log_error "$*"; exit 1; }
fi

# Logging: terminal keeps its colors, the log file gets the same text without
# color codes. Done after sourcing helper_logging so it has already chosen colors.
if ${DEBUG}; then set -x; fi
BLEACHBIT_LOG_FILE="${BLEACHBIT_CURRENT_LOG_DIR}/bleachbit_setup.log"
if ! { ${UPDATE_ONLY} && [ "${REAL_USER}" = "root" ]; }; then
    mkdir -p "${BLEACHBIT_CURRENT_LOG_DIR}"
    exec > >(tee >(sed -u 's/\x1b\[[0-9;]*m//g' >> "${BLEACHBIT_LOG_FILE}")) 2>&1
fi
trap 'log_error "Failed at line ${LINENO}: ${BASH_COMMAND}"' ERR

##################################################################################
# User defined variables
##################################################################################
# Updater location. Must be root-owned and NOT inside a user-writable directory,
# because a root timer executes it (a user-writable script run by root is a
# privilege-escalation hole).
# --clean-install keeps ~/.config/bleachbit/cleaners: those files come from OTHER setup
# scripts (and from you), not from BleachBit. They are backed up either way.
# Set to false to wipe the whole config directory.
CLEAN_INSTALL_KEEP_PERSONAL_CLEANERS=true
KEEP_DOWNLOADS=5                          # archived RPM directories to keep (0 = keep all)
UPDATER_PATH="/usr/local/libexec/bleachbit-update"
UPDATER_UNIT_NAME="bleachbit-update"
UPDATER_TIMER_CALENDAR="weekly"           # systemd OnCalendar= value
UPDATER_TIMER_RANDOM_DELAY="6h"           # spreads load, avoids a fixed moment

# Maintainer signing key of the BleachBit packages (Andrew Ziem). The updater has
# its own copy of this value; keep both in sync if the key ever changes.
BLEACHBIT_KEY_FPR="A9E582E4054A159315EDC943D6D447B02B4D4C9D"
BLEACHBIT_KEY_ID_SHORT="d6d447b02b4d4c9d"

CLEANER_PREFIX="local_"                   # custom cleaner IDs start with this
CLEANER_LABEL_PREFIX="nb_"                # prefix of the heading each custom cleaner shows in the UI
CLEANER_STAGE_DIR="$(mktemp -d /tmp/bleachbit_cleaners.XXXXXX)"
trap 'rm -rf "${CLEANER_STAGE_DIR}"' EXIT

# Cleaner options switched ON in the preset. This is a WISH LIST: entries the
# installed BleachBit does not provide are skipped automatically, so a wrong or
# renamed option ID can never break the config. Only caches, logs and DB
# vacuuming are on; history, cookies, passwords, trash, free-space wiping and
# anything that removes packages are never in the preset.
PRESET_USER=(
    brave.cache brave.vacuum
    librewolf.cache librewolf.vacuum
    thunderbird.cache thunderbird.vacuum
    vscode.cache vscode.logs
    kde.cache thumbnails.cache
    "${CLEANER_PREFIX}neovim.logs" "${CLEANER_PREFIX}neovim.cache"
    "${CLEANER_PREFIX}pycharm.logs" "${CLEANER_PREFIX}pycharm.tmp" "${CLEANER_PREFIX}pycharm.crash"
    "${CLEANER_PREFIX}obsidian.cache"
    "${CLEANER_PREFIX}signal.cache" "${CLEANER_PREFIX}signal.logs"
    "${CLEANER_PREFIX}superproductivity.cache"
    "${CLEANER_PREFIX}mpv.cache"
    "${CLEANER_PREFIX}kodi.logs"
    "${CLEANER_PREFIX}syncthing.logs"
)
PRESET_ROOT=(
    "${CLEANER_PREFIX}coredump.dumps"
    system.dns_cache
)

# Keep list ("whitelist"): paths BleachBit must never touch, even if a cleaner or
# a deep scan matches them. Format "type|path" with type = folder or file.
# Defense in depth against a buggy or mis-toggled cleaner.
KEEP_USER=(
    "folder|${NBDIR}"                              # data storage
    "folder|${HOME_DIR}/.ssh"
    "folder|${HOME_DIR}/.gnupg"
    "folder|${HOME_DIR}/.local/share/keyrings"
    "folder|${HOME_DIR}/.cache/huggingface"        # model downloads: GBs to re-fetch
    "folder|${HOME_DIR}/.cache/torch"
    "folder|${HOME_DIR}/.cache/whisper"
)
KEEP_ROOT=(
    # The whole of /var/log. BleachBit matches keep-list folders only on path
    # boundaries and files only by exact name, so "/var/log/fail2ban" can never
    # protect "/var/log/fail2ban.log-20261101" or "/var/log/clamav-freshclam.log.1",
    # and rotated names change every cycle. Protecting the whole directory is the only
    # reliable way to keep the auditd/fail2ban/ClamAV/Lynis trail safe from the stock
    # "System -> Rotated logs" option. Effect: that one option does nothing for root.
    "folder|/var/log"
)

##################################################################################
# Helpers
##################################################################################
PASS_COUNT=0; FAIL_COUNT=0; WARN_COUNT=0

check_pass() { PASS_COUNT=$((PASS_COUNT + 1)); log_success "PASS: $*"; }
check_fail() { FAIL_COUNT=$((FAIL_COUNT + 1)); log_error   "FAIL: $*"; }
check_warn() { WARN_COUNT=$((WARN_COUNT + 1)); log_warn    "WARN: $*"; }

# Run bleachbit as the real user. runuser does not reset HOME, and sudo has set
# it to root's, so it is passed explicitly; otherwise "~" would expand to /root.
bleachbit_as_user() {
    runuser -u "${REAL_USER}" -- env HOME="${HOME_DIR}" XDG_CONFIG_HOME="${HOME_DIR}/.config" \
        XDG_CACHE_HOME="${HOME_DIR}/.cache" bleachbit "$@"
}

# Fail early, with the full list, instead of halfway through the setup.
require_commands() {
    local missing=() c
    for c in curl gpg rpm rpmkeys dnf python3 systemctl runuser clamscan install awk sed grep; do
        command -v "$c" >/dev/null 2>&1 || missing+=("$c")
    done
    [ "${#missing[@]}" -eq 0 ] || log_die "Missing required commands: ${missing[*]}"
}

# Keep only the newest KEEP_DOWNLOADS archived download directories.
prune_old_downloads() {
    local d
    [[ "${KEEP_DOWNLOADS}" =~ ^[0-9]+$ ]] && [ "${KEEP_DOWNLOADS}" -gt 0 ] || return 0
    while IFS= read -r d; do
        [ -n "$d" ] && [ "$d" != "${BLEACHBIT_CURRENT_DOWNLOADS_DIR}" ] || continue
        rm -rf -- "$d" && log_info "pruned old download dir: ${d}"
    done < <(find "${BLEACHBIT_DOWNLOADS_DIR_BASE}" -mindepth 1 -maxdepth 1 -type d -name 'bleachbit_*' \
                 | sort -r | tail -n +"$((KEEP_DOWNLOADS + 1))")
}

##################################################################################
# Backup
##################################################################################
backup_existing() {
    log_header "Backup of existing BleachBit setup"
    mkdir -p "${BLEACHBIT_CURRENT_BACKUP_DIR}"

    local item
    # Every location this script (or an older manual setup) may have written.
    local -a candidates=(
        "${HOME_DIR}/.config/bleachbit"
        "${ROOT_HOME}/.config/bleachbit"
        "${UPDATER_PATH}"
        "/etc/systemd/system/${UPDATER_UNIT_NAME}.service"
        "/etc/systemd/system/${UPDATER_UNIT_NAME}.timer"
    )
    # Our own previously installed cleaners only; BleachBit's stock files belong
    # to the RPM and are restored by it.
    for item in "${BLEACHBIT_SYSTEM_CLEANERS_DIR}/${CLEANER_PREFIX}"*.xml; do
        [ -e "$item" ] && candidates+=("$item")
    done
    for item in "${candidates[@]}"; do
        if [ -e "$item" ]; then
            backup_path_parents "$item" "${BLEACHBIT_CURRENT_BACKUP_DIR}"
            log_info "backed up: ${item}"
        fi
    done

    # State queries: useful to compare "before" and "after".
    backup_record "${BLEACHBIT_CURRENT_BACKUP_DIR}" rpm_bleachbit  rpm -qi bleachbit || true
    backup_record "${BLEACHBIT_CURRENT_BACKUP_DIR}" rpm_pubkeys    rpm -qa 'gpg-pubkey*' || true
    backup_record "${BLEACHBIT_CURRENT_BACKUP_DIR}" timers         systemctl list-timers --all --no-pager || true
    # Personal cleaners (~/.config/bleachbit/cleaners) are the user's own work and
    # are backed up above but never deleted; they may duplicate ours.
    if compgen -G "${HOME_DIR}/.config/bleachbit/cleaners/*.xml" >/dev/null; then
        log_info "Personal cleaners found (left untouched): $(cd "${HOME_DIR}/.config/bleachbit/cleaners" && ls -- *.xml | tr '\n' ' ')"
    fi
    chown -R "${REAL_USER}:${REAL_GROUP}" "${BLEACHBIT_BACKUP_DIR_BASE}"
}

##################################################################################
# Clean install (--clean-install)
##################################################################################
# Runs AFTER backup_existing and BEFORE reset_existing: removes what a normal run
# leaves in place (the package, the rest of the config directories, the signing key).
wipe_bleachbit_state() {
    log_header "Clean install: removing the package and all BleachBit state"
    local dir pk
    systemctl disable --now "${UPDATER_UNIT_NAME}.timer" >/dev/null 2>&1 || true
    if rpm_is_installed bleachbit; then
        # Keep dependencies (clean_requirements_on_remove=0): other software may share them.
        dnf remove -y --setopt=clean_requirements_on_remove=0 bleachbit
    fi
    for dir in "${HOME_DIR}/.config/bleachbit" "${ROOT_HOME}/.config/bleachbit"; do
        [ -d "${dir}" ] || continue
        # Guard against an empty or wrong HOME turning this into a dangerous rm.
        case "${dir}" in
            /.config/bleachbit|//.config/bleachbit|"") log_die "refusing to delete suspicious path '${dir}'" ;;
        esac
        if ${CLEAN_INSTALL_KEEP_PERSONAL_CLEANERS}; then
            find "${dir}" -mindepth 1 -maxdepth 1 ! -name cleaners -exec rm -rf -- {} +
            log_info "wiped ${dir} (kept cleaners/)"
        else
            rm -rf -- "${dir}"
            log_info "removed ${dir}"
        fi
    done
    # Drop the signing key too, so the updater imports a fresh, verified copy.
    rpmkeys --delete "${BLEACHBIT_KEY_FPR}" >/dev/null 2>&1 || true
    for pk in $(rpm -qa 'gpg-pubkey-2b4d4c9d*' 'gpg-pubkey-d6d447b02b4d4c9d*' 2>/dev/null); do
        rpm -e "${pk}" >/dev/null 2>&1 || true
    done
    rm -rf -- /var/cache/bleachbit-update
    log_success "Clean slate ready (backup: ${BLEACHBIT_CURRENT_BACKUP_DIR})"
}

##################################################################################
# Reset
##################################################################################
reset_existing() {
    log_header "Reset (fresh start; everything below was backed up first)"
    if systemctl list-unit-files "${UPDATER_UNIT_NAME}.timer" >/dev/null 2>&1; then
        systemctl disable --now "${UPDATER_UNIT_NAME}.timer" >/dev/null 2>&1 || true
    fi
    rm -f "/etc/systemd/system/${UPDATER_UNIT_NAME}.service" \
          "/etc/systemd/system/${UPDATER_UNIT_NAME}.timer" \
          "${UPDATER_PATH}" \
          "${BLEACHBIT_SYSTEM_CLEANERS_DIR}/${CLEANER_PREFIX}"*.xml \
          "${HOME_DIR}/.config/bleachbit/bleachbit.ini" \
          "${HOME_DIR}/.config/bleachbit/bleachbit.ini.README" \
          "${ROOT_HOME}/.config/bleachbit/bleachbit.ini" \
          "${ROOT_HOME}/.config/bleachbit/bleachbit.ini.README"
    systemctl daemon-reload
    log_success "Old updater, units, local cleaners and bleachbit.ini files removed"
}

##################################################################################
# Security
##################################################################################
# Nothing here needs firewalld (outbound HTTPS only, no listening ports) or
# fail2ban. ClamAV: the updater scans the RPM with clamscan itself, and the copy
# kept in SCRIPT_DATA_DOWNLOADS is covered by the on-access scan.
# SELinux: files written by `install` into /usr/{share,local} inherit the right
# default labels; restorecon makes that explicit and is a no-op when disabled.
apply_selinux_labels() {
    command -v restorecon >/dev/null 2>&1 || return 0
    restorecon -RF "${BLEACHBIT_SYSTEM_CLEANERS_DIR}" /usr/local/libexec \
        "/etc/systemd/system/${UPDATER_UNIT_NAME}.service" \
        "/etc/systemd/system/${UPDATER_UNIT_NAME}.timer" >/dev/null 2>&1 || true
}

##################################################################################
# Main setup: updater, units, install
##################################################################################
write_updater() {
    log_header "Installing root-owned updater"
    local tmp="${CLEANER_STAGE_DIR}/updater.sh"
    # Quoted delimiter: nothing inside is expanded by THIS script.
    cat > "${tmp}" <<'UPDATER_EOF'
#!/usr/bin/env bash
# bleachbit-update: install/upgrade BleachBit from bleachbit.org with signature
# verification. Managed by the BleachBit setup script; self-contained on purpose
# (it runs as root from a timer and must not source user-writable files).
#
# Usage: bleachbit-update [--force] [--allow-downgrade] [--check] [--copy-to DIR --owner USER]
#   --force    reinstall even when the installed version is current
#   --allow-downgrade  also replace a NEWER installed version (never done otherwise)
#   --check    only report what would happen
#   --copy-to  after verification, keep a copy of the RPM in DIR (archive only;
#              the install always happens from a root-owned directory)
set -Eeuo pipefail
umask 077

PAGE_URL="https://www.bleachbit.org/download/linux"
KEY_FPR="A9E582E4054A159315EDC943D6D447B02B4D4C9D"
KEY_ID_SHORT="d6d447b02b4d4c9d"
# Several sources, tried in order; the first copy that is the pinned key AND still
# valid wins. The owner keeps the GitHub copy current; keyserver copies can be stale.
KEY_URLS=(
    "https://github.com/az0.gpg"
    "https://keyserver.ubuntu.com/pks/lookup?op=get&options=mr&search=0x${KEY_FPR}"
    "https://keys.openpgp.org/vks/v1/by-fingerprint/${KEY_FPR}"
)
# Only this exact shape of URL is ever downloaded (page content is untrusted).
URL_RE='^https://download\.bleachbit\.org/get/bleachbit-[0-9][0-9A-Za-z._+~-]*\.fc[0-9]+\.noarch\.rpm$'
CACHE_BASE="/var/cache/bleachbit-update"
CURL=(curl --fail --silent --show-error --location --proto '=https' --proto-redir '=https'
      --tlsv1.2 --retry 3 --connect-timeout 15 --max-time 600)

FORCE=false; ALLOW_DOWNGRADE=false; CHECK=false; COPY_TO=""; OWNER=""
while [ $# -gt 0 ]; do
    case "$1" in
        --force) FORCE=true; shift ;;
        --allow-downgrade) ALLOW_DOWNGRADE=true; shift ;;
        --check) CHECK=true; shift ;;
        --copy-to) COPY_TO="${2:?}"; shift 2 ;;
        --owner) OWNER="${2:?}"; shift 2 ;;
        *) echo "unknown option $1" >&2; exit 2 ;;
    esac
done

info() { printf '[bleachbit-update] %s\n' "$*"; }
die()  { printf '[bleachbit-update] ERROR: %s\n' "$*" >&2; exit 1; }

[ "$(id -u)" -eq 0 ] || die "must run as root"
# shellcheck disable=SC1091
. /etc/os-release
[ "${ID:-}" = "fedora" ] || die "Fedora only (found ${ID:-unknown})"
FEDORA_VER="${VERSION_ID}"

install -d -m 0700 -o root -g root "${CACHE_BASE}"
WORK="$(mktemp -d "${CACHE_BASE}/run.XXXXXX")"
trap 'rm -rf "${WORK}"' EXIT

# 1. Find the RPM on the official page ------------------------------------------
"${CURL[@]}" "${PAGE_URL}" -o "${WORK}/page.html"
mapfile -t URLS < <(grep -oE 'https://download\.bleachbit\.org/get/[^"'"'"'[:space:]<>)]+\.noarch\.rpm' \
                    "${WORK}/page.html" | sort -u | grep -E "${URL_RE}" || true)
[ "${#URLS[@]}" -gt 0 ] || die "no Fedora RPM links found on ${PAGE_URL} (page layout changed?)"

# Choose the build for the running Fedora, or the newest build that is not newer
# than it. (The original script took the FIRST link, which was Fedora 43 even on
# newer releases.) A noarch build for N-1 normally installs fine on N.
BEST=""; BEST_FC=0; CLOSE=""; CLOSE_FC=0
for u in "${URLS[@]}"; do
    fc="${u##*.fc}"; fc="${fc%%.*}"
    if [ "${fc}" -le "${FEDORA_VER}" ] && [ "${fc}" -gt "${BEST_FC}" ]; then BEST="${u}"; BEST_FC="${fc}"; fi
    # Remember the CLOSEST newer build (smallest fc above ours) as a last resort:
    # it needs the fewest "newer than my system" dependencies.
    if [ "${fc}" -gt "${FEDORA_VER}" ] && { [ "${CLOSE_FC}" -eq 0 ] || [ "${fc}" -lt "${CLOSE_FC}" ]; }; then CLOSE="${u}"; CLOSE_FC="${fc}"; fi
done
if [ -z "${BEST}" ]; then BEST="${CLOSE}"; BEST_FC="${CLOSE_FC}"; info "WARNING: no build <= fc${FEDORA_VER}; using the closest newer one (fc${BEST_FC})"; fi
[ "${BEST_FC}" -eq "${FEDORA_VER}" ] || info "No fc${FEDORA_VER} build published yet; using fc${BEST_FC} (noarch)"

RPM_NAME="${BEST##*/}"
TARGET_EVR="${RPM_NAME#bleachbit-}"; TARGET_EVR="${TARGET_EVR%.noarch.rpm}"
# The ".fc44" tag is part of the FILE name only; the package's own release field
# is e.g. "1.1". Strip it so installed and available versions compare like for like.
TARGET_EVR="${TARGET_EVR%.fc[0-9]*}"
[[ "${TARGET_EVR}" =~ ^[0-9A-Za-z._+~-]+$ ]] || die "unexpected version string '${TARGET_EVR}'"

# 2. Compare with what is installed ----------------------------------------------
INSTALLED_EVR="$(rpm -q --qf '%{VERSION}-%{RELEASE}' bleachbit 2>/dev/null || true)"
INSTALLED_EVR="${INSTALLED_EVR%.fc[0-9]*}"
ACTION=install
if [ -n "${INSTALLED_EVR}" ] && [[ "${INSTALLED_EVR}" =~ ^[0-9A-Za-z._+~-]+$ ]]; then
    # rpm's own version comparison (handles 6.0.10 > 6.0.9); both strings were
    # validated above, so embedding them in the expression is safe.
    CMP="$(rpm --eval "%{lua:print(rpm.vercmp('${INSTALLED_EVR}','${TARGET_EVR}'))}")"
    info "installed: ${INSTALLED_EVR}   available: ${TARGET_EVR}"
    if [ "${CMP}" -gt 0 ] && ! ${ALLOW_DOWNGRADE}; then
        info "installed version is NEWER than the published RPM; leaving it (--allow-downgrade overrides)"; exit 0
    fi
    if [ "${CMP}" -eq 0 ] && ! ${FORCE}; then info "already up to date"; exit 0; fi
    if [ "${CMP}" -gt 0 ]; then ACTION=downgrade; elif [ "${CMP}" -eq 0 ]; then ACTION=reinstall; else ACTION=upgrade; fi
else
    info "BleachBit not installed; available: ${TARGET_EVR}"
fi
${CHECK} && { info "update available (--check: not installing)"; exit 0; }

# 3. Download into a ROOT-OWNED directory ------------------------------------------
# Verify-then-install must happen on a file no unprivileged process can swap.
"${CURL[@]}" "${BEST}" -o "${WORK}/${RPM_NAME}"
[ -s "${WORK}/${RPM_NAME}" ] || die "downloaded RPM is empty"
head -c 4 "${WORK}/${RPM_NAME}" | grep -q $'\xed\xab\xee\xdb' || die "download is not an RPM (bad magic)"

# 4. Fetch the signing key, PIN its fingerprint, require it to be LIVE ---------------
# The owner extends the key's expiry date from time to time. Keyserver copies can be
# stale (in Sept 2026 the Ubuntu keyserver copy was expired while GitHub's was not),
# so every source is tried and the first copy that is the pinned key and neither
# expired nor revoked is used. A renewed expiry cannot be forged: it is a signature
# made by the key itself, and the fingerprint is pinned.
command -v gpg >/dev/null 2>&1 || die "gpg not installed (dnf install gnupg2)"
KEY_OK=false; n=0
for url in "${KEY_URLS[@]}"; do
    n=$((n + 1)); GH="${WORK}/gnupg.${n}"; install -d -m 0700 "${GH}"
    "${CURL[@]}" "${url}" -o "${WORK}/key.${n}.asc" 2>/dev/null || { info "key source unreachable: ${url}"; continue; }
    # A source may hold several keys (GitHub does); only the pinned one is used.
    gpg --homedir "${GH}" --batch --quiet --import "${WORK}/key.${n}.asc" >/dev/null 2>&1 || true
    PUB="$(gpg --homedir "${GH}" --batch --with-colons --list-keys "${KEY_FPR}" 2>/dev/null \
            | awk -F: '$1=="pub"{print $2 ":" $7; exit}')" || true
    [ -n "${PUB}" ] || { info "pinned key not present at ${url}"; continue; }
    STATE="${PUB%%:*}"; EXPIRES="${PUB#*:}"
    case "${STATE}" in e|r|i) info "key at ${url} is unusable (state '${STATE}': expired/revoked)"; continue ;; esac
    if [ -n "${EXPIRES}" ] && [ "${EXPIRES}" -le "$(date +%s)" ]; then info "key at ${url} is expired"; continue; fi
    # Export ONLY the verified key (never the raw download, which may carry extra keys).
    gpg --homedir "${GH}" --batch --armor --export "${KEY_FPR}" > "${WORK}/key-verified.asc" 2>/dev/null || true
    [ -s "${WORK}/key-verified.asc" ] || continue
    info "using signing key from ${url} (expires $([ -n "${EXPIRES}" ] && date -d "@${EXPIRES}" +%F || echo never))"
    KEY_OK=true; break
done
${KEY_OK} || die "no valid copy of the pinned signing key ${KEY_FPR} found (all sources expired, revoked or unreachable). Check https://docs.bleachbit.org/doc/install-on-linux/ for a key announcement."
# Replace any older copy of this key (for example an expired one imported earlier)
# so rpm sees the renewed expiry date.
rpmkeys --delete "${KEY_FPR}" >/dev/null 2>&1 || true
for pk in $(rpm -qa 'gpg-pubkey-2b4d4c9d*' 'gpg-pubkey-d6d447b02b4d4c9d*' 2>/dev/null); do rpm -e "${pk}" >/dev/null 2>&1 || true; done
rpmkeys --import "${WORK}/key-verified.asc"

# 5. Verify the package ---------------------------------------------------------------
# `dnf install ./file.rpm` does NOT verify local files by default (localpkg_gpgcheck
# is off), so this explicit check is the real gate.
CHK="$(rpmkeys --checksig "${WORK}/${RPM_NAME}" 2>&1 || true)"
grep -q 'digests signatures OK' <<<"${CHK}" || die "RPM signature verification failed: ${CHK}"
# Best-effort: name the signing key. The format of `rpm -qpi` differs between rpm
# versions (rpm 6 prints a bare "Signature :" label), so this only rejects a package
# that clearly names a DIFFERENT key. When no key can be read it relies on the
# `rpmkeys --checksig` above, which already requires a key in the RPM keyring.
SIGINFO="$(rpm -qpi --nosignature "${WORK}/${RPM_NAME}" 2>/dev/null | grep -iA3 '^Signature' || true)"
SIGIDS="$(grep -oiE '[0-9a-f]{40}|key id +[0-9a-f]{8,16}' <<<"${SIGINFO}" | grep -oiE '[0-9a-f]{8,40}$' | tr 'A-F' 'a-f' | sort -u || true)"
if [ -z "${SIGIDS}" ]; then
    info "note: this rpm does not print the signing key in package metadata; relying on rpmkeys --checksig"
else
    OURS=false
    for sid in ${SIGIDS}; do
        # A 8/16-digit key id and the 40-digit fingerprint are all SUFFIXES of the fingerprint.
        case "${KEY_FPR,,}" in *"${sid}") OURS=true ;; esac
    done
    ${OURS} || die "signed by an unexpected key: ${SIGIDS//$'\n'/ }"
fi

# Sanity: it must really be the bleachbit package for noarch.
PKG_NAME="$(rpm -qp --nosignature --qf '%{NAME}' "${WORK}/${RPM_NAME}")"
PKG_ARCH="$(rpm -qp --nosignature --qf '%{ARCH}' "${WORK}/${RPM_NAME}")"
{ [ "${PKG_NAME}" = "bleachbit" ] && [ "${PKG_ARCH}" = "noarch" ]; } || die "unexpected package ${PKG_NAME}.${PKG_ARCH}"

# 6. Malware scan (explicit, even if on-access scanning exists) ---------------------------
# Mandatory: an unscannable download is not installed (fail safe). If ClamAV's
# database is missing or broken, fix that first (freshclam).
command -v clamscan >/dev/null 2>&1 || die "clamscan not installed (dnf install clamav); refusing to install an unscanned download"
rc=0; clamscan --no-summary --infected "${WORK}/${RPM_NAME}" >/dev/null 2>&1 || rc=$?
case "${rc}" in
    0) info "clamscan: clean" ;;
    1) die "clamscan reports the RPM as infected" ;;
    *) die "clamscan failed (exit ${rc}); refusing to install an unscanned download" ;;
esac

# 7. Install --------------------------------------------------------------------------------
# Upgrading a repo-installed (older) bleachbit works the same way: same package name.
DNF_OPTS=(-y --setopt=localpkg_gpgcheck=1)
case "${ACTION}" in
    reinstall)
        # `dnf install` of the same version is a silent no-op; a real reinstall
        # restores damaged files. rpm is the fallback if this dnf cannot reinstall
        # from a local file.
        dnf reinstall "${DNF_OPTS[@]}" "${WORK}/${RPM_NAME}" \
            || rpm -U --replacepkgs --replacefiles "${WORK}/${RPM_NAME}" ;;
    downgrade) dnf downgrade "${DNF_OPTS[@]}" "${WORK}/${RPM_NAME}" ;;
    *)         dnf install   "${DNF_OPTS[@]}" "${WORK}/${RPM_NAME}" ;;
esac
info "${ACTION} done: ${RPM_NAME}"

# 8. Optional archive copy -------------------------------------------------------------------
if [ -n "${COPY_TO}" ]; then
    install -d -m 0755 "${COPY_TO}"
    install -m 0644 "${WORK}/${RPM_NAME}" "${COPY_TO}/${RPM_NAME}"
    [ -z "${OWNER}" ] || chown -R "${OWNER}:$(id -gn "${OWNER}")" "${COPY_TO}"
fi
UPDATER_EOF
    bash -n "${tmp}" || log_die "Updater has a syntax error"
    if [ "${1:-}" = "if-changed" ]; then
        # Update-only mode: touch the installed updater only when it really differs,
        # and keep the previous copy in the backup directory first.
        if [ -x "${UPDATER_PATH}" ] && cmp -s "${tmp}" "${UPDATER_PATH}"; then
            log_info "Updater already current"; return 0
        fi
        if [ -e "${UPDATER_PATH}" ] && [ "${REAL_USER}" != "root" ] && declare -F backup_path_parents >/dev/null; then
            mkdir -p "${BLEACHBIT_CURRENT_BACKUP_DIR}"
            backup_path_parents "${UPDATER_PATH}" "${BLEACHBIT_CURRENT_BACKUP_DIR}"
            chown -R "${REAL_USER}:${REAL_GROUP}" "${BLEACHBIT_BACKUP_DIR_BASE}"
        fi
    fi
    install -d -m 0755 -o root -g root "$(dirname "${UPDATER_PATH}")"
    install -m 0755 -o root -g root "${tmp}" "${UPDATER_PATH}"
    bash -n "${UPDATER_PATH}" || log_die "Updater has a syntax error"
    log_success "Installed ${UPDATER_PATH}"
}

write_units() {
    log_header "Installing systemd service + timer"
    cat > "${CLEANER_STAGE_DIR}/unit.service" <<EOF
[Unit]
Description=Update BleachBit from the official bleachbit.org RPM (signature-verified)
Wants=network-online.target
After=network-online.target
ConditionPathExists=${UPDATER_PATH}

[Service]
Type=oneshot
ExecStart=${UPDATER_PATH}
Nice=10
# Sandboxing. ProtectSystem=strict is NOT possible: the job installs an RPM into
# /usr. ProtectHome is fine (the updater uses /var/cache only).
NoNewPrivileges=yes
PrivateTmp=yes
ProtectHome=yes
ProtectKernelTunables=yes
ProtectKernelModules=yes
ProtectKernelLogs=yes
ProtectControlGroups=yes
ProtectClock=yes
RestrictRealtime=yes
LockPersonality=yes
SystemCallArchitectures=native
EOF
    cat > "${CLEANER_STAGE_DIR}/unit.timer" <<EOF
[Unit]
Description=Weekly check for a new BleachBit release

[Timer]
OnCalendar=${UPDATER_TIMER_CALENDAR}
RandomizedDelaySec=${UPDATER_TIMER_RANDOM_DELAY}
# Run at next boot if the machine was off at the scheduled time.
Persistent=true

[Install]
WantedBy=timers.target
EOF
    install -m 0644 -o root -g root "${CLEANER_STAGE_DIR}/unit.service" "/etc/systemd/system/${UPDATER_UNIT_NAME}.service"
    install -m 0644 -o root -g root "${CLEANER_STAGE_DIR}/unit.timer"   "/etc/systemd/system/${UPDATER_UNIT_NAME}.timer"
    systemctl daemon-reload
    systemctl enable --now "${UPDATER_UNIT_NAME}.timer"
    log_success "Timer enabled (${UPDATER_TIMER_CALENDAR})"
}

install_bleachbit() {
    log_header "Installing / upgrading BleachBit (official RPM, verified)"
    require_fedora
    mkdir -p "${BLEACHBIT_CURRENT_DOWNLOADS_DIR}"
    # --force: this script always re-applies; the updater still downloads and
    # verifies, so a corrupted installation is repaired rather than trusted.
    "${UPDATER_PATH}" --force --copy-to "${BLEACHBIT_CURRENT_DOWNLOADS_DIR}" --owner "${REAL_USER}"
    chown -R "${REAL_USER}:${REAL_GROUP}" "${BLEACHBIT_DOWNLOADS_DIR_BASE}"
    # Run as the real user so no root-owned config appears in their home.
    bleachbit_as_user --version
    prune_old_downloads
}

# Update-only mode (--update). Nothing but the BleachBit package (and, if this
# script carries a newer one, the updater itself) is changed.
run_update_mode() {
    log_header "BleachBit update (update-only mode)"
    write_updater if-changed
    "${UPDATER_PATH}"
    log_success "BleachBit is now: $(rpm -q --qf '%{VERSION}-%{RELEASE}' bleachbit 2>/dev/null || echo 'not installed')"
}

##################################################################################
# Main setup: custom cleaners
##################################################################################
# Cleaner design rules:
#  * only regenerable data (cache, logs, temp). Logins, databases, notes, vaults,
#    message stores and tool configs are never matched.
#  * <running> blocks cleaning while the app is open (best effort; Flatpak apps
#    may show a different process name).
#  * anything expensive to rebuild or privacy-vs-function is OFF in the preset
#    (the user can still tick it in the GUI).
#  * stock BleachBit already covers VSCodium/VS Code forks, Brave, Helium, Docker
#    files, DNS cache, Claude Code, journald, bash/zsh/fish; those are NOT repeated.

# Chromium/Electron cache directories that are always safe to delete.
ELECTRON_CACHE_DIRS=(
    "Cache" "Code Cache" "GPUCache" "DawnCache" "DawnGraphiteCache" "DawnWebGPUCache"
    "GrShaderCache" "GraphiteDawnCache" "ShaderCache" "component_crx_cache"
    "Service Worker/CacheStorage" "Service Worker/ScriptCache"
)
# Deliberately NOT listed (they hold the app's data/login): Local Storage,
# IndexedDB, Session Storage, Cookies, Network, sql, attachments*, drafts*, backups.

# write_electron_cleaner <id> <label> <description> "<exe names>" <base dir>...
write_electron_cleaner() {
    local id="$1" label="$2" desc="$3" exes="$4"; shift 4
    local out="${CLEANER_STAGE_DIR}/${id}.xml" d x
    {
        printf '<?xml version="1.0" encoding="UTF-8"?>\n<cleaner id="%s" os="linux">\n' "${id}"
        printf '  <label>%s</label>\n  <description>%s</description>\n' "${label}" "${desc}"
        for x in ${exes}; do printf '  <running type="exe" os="unix">%s</running>\n' "${x}"; done
        printf '  <var name="base">\n'
        for d in "$@"; do printf '    <value search="glob" os="linux">%s</value>\n' "${d}"; done
        printf '  </var>\n'
        printf '  <option id="cache">\n    <label>Cache</label>\n    <description>Delete the cache</description>\n'
        for d in "${ELECTRON_CACHE_DIRS[@]}"; do
            printf '    <action command="delete" search="walk.all" path="$$base$$/%s/"/>\n' "${d}"
        done
        printf '  </option>\n'
        printf '  <option id="logs">\n    <label>Logs</label>\n    <description>Delete the logs</description>\n'
        printf '    <action command="delete" search="walk.all" path="$$base$$/logs/"/>\n'
        printf '    <action command="delete" search="walk.all" path="$$base$$/Crashpad/completed/"/>\n'
        printf '    <action command="delete" search="walk.all" path="$$base$$/Crashpad/pending/"/>\n'
        printf '    <action command="delete" search="walk.all" path="$$base$$/crashDumps/"/>\n'
        printf '  </option>\n</cleaner>\n'
    } > "${out}"
}

stage_cleaners() {
    local P="${CLEANER_PREFIX}"

    # --- Electron apps (generated from one template) -----------------------------
    write_electron_cleaner "${P}obsidian" "Obsidian" "Note-taking app (cache only; vaults are never touched)" \
        "obsidian" "~/.config/obsidian" "~/.var/app/md.obsidian.Obsidian/config/obsidian"
    write_electron_cleaner "${P}signal" "Signal Desktop" "Messenger (cache and logs only; messages and attachments are never touched)" \
        "signal-desktop Signal" "~/.config/Signal" "~/.var/app/org.signal.Signal/config/Signal"
    write_electron_cleaner "${P}superproductivity" "Super Productivity" "To-do app (cache only; tasks and its backups are never touched)" \
        "superproductivity super-productivity superProductivity" \
        "~/.config/superProductivity" "~/.var/app/com.super_productivity.SuperProductivity/config/superProductivity"

    # --- Flatpak -------------------------------------------------------------------
    cat > "${CLEANER_STAGE_DIR}/${P}flatpak.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_flatpak" os="linux">
  <label>Flatpak</label>
  <description>Application sandbox runtime</description>
  <var name="appcache">
    <value search="glob" os="linux">~/.var/app/*/cache</value>
  </var>
  <option id="app_cache">
    <label>Application caches</label>
    <description>Delete the per-application cache of every Flatpak app</description>
    <warning>Close all Flatpak applications first; deleting a running app's cache can make it misbehave until restarted.</warning>
    <action command="delete" search="walk.all" path="$$appcache$$/"/>
  </option>
  <option id="unused_user">
    <label>Unused runtimes (user installation)</label>
    <description>Uninstall runtimes and extensions no application needs</description>
    <warning>They are downloaded again when an app needs them. Run as the normal user.</warning>
    <action command="process" cmd="flatpak uninstall --user --unused --noninteractive -y"/>
  </option>
  <option id="unused_system">
    <label>Unused runtimes (system installation)</label>
    <description>Uninstall runtimes and extensions no application needs</description>
    <warning>Needs BleachBit as administrator. They are downloaded again when an app needs them.</warning>
    <action command="process" cmd="flatpak uninstall --system --unused --noninteractive -y"/>
  </option>
</cleaner>
XML

    # --- Python tooling ---------------------------------------------------------------
    # Not touched on purpose: ~/.cache/huggingface, ~/.cache/torch (huge downloads).
    cat > "${CLEANER_STAGE_DIR}/${P}pytools.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_pytools" os="linux">
  <label>Python tooling</label>
  <description>pip, uv, ruff and pre-commit caches</description>
  <running type="exe" os="unix">pip</running>
  <running type="exe" os="unix">pip3</running>
  <running type="exe" os="unix">uv</running>
  <option id="pip">
    <label>pip cache</label>
    <description>Delete downloaded packages and wheels that pip cached</description>
    <action command="delete" search="walk.all" path="~/.cache/pip/"/>
  </option>
  <option id="uv">
    <label>uv cache</label>
    <description>Delete uv's package cache</description>
    <warning>Environments created with uv's default hardlink mode keep working. If you set UV_LINK_MODE=symlink, do not use this option.</warning>
    <action command="delete" search="walk.all" path="~/.cache/uv/"/>
  </option>
  <option id="ruff">
    <label>ruff cache</label>
    <description>Delete ruff's user-level cache</description>
    <action command="delete" search="walk.all" path="~/.cache/ruff/"/>
  </option>
  <option id="precommit">
    <label>pre-commit cache</label>
    <description>Delete cloned hook repositories and environments</description>
    <action command="delete" search="walk.all" path="~/.cache/pre-commit/"/>
  </option>
</cleaner>
XML

    # --- Node / npm ---------------------------------------------------------------------
    cat > "${CLEANER_STAGE_DIR}/${P}npm.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_npm" os="linux">
  <label>npm</label>
  <description>Node.js package manager</description>
  <running type="exe" os="unix">npm</running>
  <option id="cache">
    <label>Cache</label>
    <description>Delete the cache</description>
    <action command="delete" search="walk.all" path="~/.npm/_cacache/"/>
  </option>
  <option id="npx">
    <label>npx cache</label>
    <description>Delete packages that npx downloaded to run once</description>
    <action command="delete" search="walk.all" path="~/.npm/_npx/"/>
  </option>
  <option id="logs">
    <label>Logs</label>
    <description>Delete the logs</description>
    <action command="delete" search="walk.all" path="~/.npm/_logs/"/>
  </option>
</cleaner>
XML

    # --- Rust ------------------------------------------------------------------------------
    cat > "${CLEANER_STAGE_DIR}/${P}rust.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_rust" os="linux">
  <label>Rust toolchain</label>
  <description>cargo and rustup downloads</description>
  <running type="exe" os="unix">cargo</running>
  <running type="exe" os="unix">rustc</running>
  <running type="exe" os="unix">rustup</running>
  <option id="registry">
    <label>cargo registry cache</label>
    <description>Delete downloaded crates and their extracted sources</description>
    <warning>Crates are downloaded again on the next build, which needs network access.</warning>
    <action command="delete" search="walk.all" path="~/.cargo/registry/cache/"/>
    <action command="delete" search="walk.all" path="~/.cargo/registry/src/"/>
  </option>
  <option id="git">
    <label>cargo git checkouts</label>
    <description>Delete checked-out sources of git dependencies</description>
    <action command="delete" search="walk.all" path="~/.cargo/git/checkouts/"/>
  </option>
  <option id="rustup_tmp">
    <label>rustup downloads</label>
    <description>Delete temporary toolchain downloads</description>
    <action command="delete" search="walk.all" path="~/.rustup/downloads/"/>
    <action command="delete" search="walk.all" path="~/.rustup/tmp/"/>
  </option>
</cleaner>
XML

    # --- Neovim (LazyVim) -------------------------------------------------------------------
    # Plugins (~/.local/share/nvim/lazy) and Mason tools are never touched.
    cat > "${CLEANER_STAGE_DIR}/${P}neovim.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_neovim" os="linux">
  <label>Neovim</label>
  <description>Text editor (plugins and configuration are never touched)</description>
  <running type="exe" os="unix">nvim</running>
  <option id="logs">
    <label>Logs</label>
    <description>Delete the logs</description>
    <action command="delete" search="file" path="~/.local/state/nvim/log"/>
    <action command="delete" search="glob" path="~/.local/state/nvim/*.log"/>
  </option>
  <option id="cache">
    <label>Cache</label>
    <description>Delete the cache</description>
    <action command="delete" search="walk.all" path="~/.cache/nvim/"/>
  </option>
  <option id="history">
    <label>History</label>
    <description>Delete command, search and register history (shada)</description>
    <action command="delete" search="walk.all" path="~/.local/state/nvim/shada/"/>
  </option>
  <option id="undo">
    <label>Undo history</label>
    <description>Delete persistent undo files, which contain earlier text of your files</description>
    <action command="delete" search="walk.all" path="~/.local/state/nvim/undo/"/>
  </option>
</cleaner>
XML

    # --- JetBrains PyCharm --------------------------------------------------------------------
    # Config (~/.config/JetBrains) is never touched.
    cat > "${CLEANER_STAGE_DIR}/${P}pycharm.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_pycharm" os="linux">
  <label>PyCharm</label>
  <description>Python IDE (settings are never touched)</description>
  <running type="exe" os="unix">pycharm</running>
  <running type="exe" os="unix">pycharm.sh</running>
  <var name="sysdir">
    <value search="glob" os="linux">~/.cache/JetBrains/PyCharm*</value>
    <value search="glob" os="linux">~/.var/app/com.jetbrains.PyCharm-*/cache/JetBrains/PyCharm*</value>
  </var>
  <option id="logs">
    <label>Logs</label>
    <description>Delete the logs</description>
    <action command="delete" search="walk.all" path="$$sysdir$$/log/"/>
  </option>
  <option id="tmp">
    <label>Temporary files</label>
    <description>Delete temporary files</description>
    <action command="delete" search="walk.all" path="$$sysdir$$/tmp/"/>
  </option>
  <option id="crash">
    <label>Crash reports</label>
    <description>Delete JVM crash logs</description>
    <action command="delete" search="glob" path="~/java_error_in_pycharm*.log"/>
    <action command="delete" search="glob" path="~/java_error_in_pycharm*.hprof"/>
  </option>
  <option id="index">
    <label>Indexes and caches</label>
    <description>Delete the project indexes and caches (same as File, Invalidate Caches)</description>
    <warning>Close PyCharm first. Every project is re-indexed on the next start, which can take minutes.</warning>
    <action command="delete" search="walk.all" path="$$sysdir$$/caches/"/>
    <action command="delete" search="walk.all" path="$$sysdir$$/index/"/>
  </option>
</cleaner>
XML

    # --- mpv ---------------------------------------------------------------------------------------
    cat > "${CLEANER_STAGE_DIR}/${P}mpv.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_mpv" os="linux">
  <label>mpv</label>
  <description>Media player</description>
  <running type="exe" os="unix">mpv</running>
  <var name="cache">
    <value search="glob" os="linux">~/.cache/mpv</value>
    <value search="glob" os="linux">~/.var/app/io.mpv.Mpv/cache/mpv</value>
  </var>
  <var name="watchlater">
    <value search="glob" os="linux">~/.local/state/mpv/watch_later</value>
    <value search="glob" os="linux">~/.config/mpv/watch_later</value>
    <value search="glob" os="linux">~/.var/app/io.mpv.Mpv/.local/state/mpv/watch_later</value>
    <value search="glob" os="linux">~/.var/app/io.mpv.Mpv/config/mpv/watch_later</value>
  </var>
  <option id="cache">
    <label>Cache</label>
    <description>Delete the cache</description>
    <action command="delete" search="walk.all" path="$$cache$$/"/>
  </option>
  <option id="history">
    <label>Playback history</label>
    <description>Delete saved playback positions, which record the names of files you watched</description>
    <warning>Videos will no longer resume where you stopped.</warning>
    <action command="delete" search="walk.files" path="$$watchlater$$/"/>
  </option>
</cleaner>
XML

    # --- Kodi ----------------------------------------------------------------------------------------
    cat > "${CLEANER_STAGE_DIR}/${P}kodi.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_kodi" os="linux">
  <label>Kodi</label>
  <description>Media center (library, add-ons and settings are never touched)</description>
  <running type="exe" os="unix">kodi</running>
  <running type="exe" os="unix">kodi.bin</running>
  <var name="temp">
    <value search="glob" os="linux">~/.kodi/temp</value>
    <value search="glob" os="linux">~/.var/app/tv.kodi.Kodi/data/.kodi/temp</value>
  </var>
  <option id="logs">
    <label>Logs</label>
    <description>Delete the logs</description>
    <action command="delete" search="glob" path="$$temp$$/*.log"/>
    <action command="delete" search="glob" path="$$temp$$/*.log.old"/>
    <action command="delete" search="glob" path="$$temp$$/kodi_crashlog*"/>
  </option>
</cleaner>
XML

    # --- Syncthing (logs only; the index database and keys are never matched) -----------------------
    cat > "${CLEANER_STAGE_DIR}/${P}syncthing.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_syncthing" os="linux">
  <label>Syncthing</label>
  <description>File synchronization (index database, keys and configuration are never touched)</description>
  <option id="logs">
    <label>Logs</label>
    <description>Delete the logs</description>
    <action command="delete" search="glob" path="~/.local/state/syncthing/*.log"/>
    <action command="delete" search="glob" path="~/.config/syncthing/*.log"/>
  </option>
</cleaner>
XML

    # --- Docker (build cache and dangling images only; never volumes or tagged images) ----------------
    cat > "${CLEANER_STAGE_DIR}/${P}docker.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_docker" os="linux">
  <label>Docker (prune)</label>
  <description>Reclaim disk space used by Docker (volumes and tagged images are never removed)</description>
  <option id="builder">
    <label>Build cache</label>
    <description>Remove dangling build cache</description>
    <warning>Needs permission to use the Docker daemon. The next image build is slower.</warning>
    <action command="process" cmd="docker builder prune -f"/>
  </option>
  <option id="images">
    <label>Dangling images</label>
    <description>Remove untagged images that no container uses</description>
    <warning>Needs permission to use the Docker daemon.</warning>
    <action command="process" cmd="docker image prune -f"/>
  </option>
</cleaner>
XML

    # --- systemd-coredump (root) ----------------------------------------------------------------------
    # Core dumps hold process memory (tokens, keys). New dumps are disabled by the
    # sysctl/coredump hardening; this removes any that already exist.
    cat > "${CLEANER_STAGE_DIR}/${P}coredump.xml" <<'XML'
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="local_coredump" os="linux">
  <label>Core dumps</label>
  <description>Memory dumps of crashed programs (needs BleachBit as administrator)</description>
  <option id="dumps">
    <label>Core dumps</label>
    <description>Delete stored core dumps, which can contain passwords and keys</description>
    <action command="delete" search="walk.files" path="/var/lib/systemd/coredump/"/>
  </option>
</cleaner>
XML
}

install_cleaners() {
    log_header "Installing custom cleaners into ${BLEACHBIT_SYSTEM_CLEANERS_DIR}"
    stage_cleaners
    local f
    for f in "${CLEANER_STAGE_DIR}/${CLEANER_PREFIX}"*.xml; do
        # Prefix the heading shown in the UI so these are never mistaken for stock
        # cleaners. Only the cleaner-level <label> (2-space indent) is changed;
        # option labels (4-space indent) keep their names.
        sed -i "s|^  <label>|  <label>${CLEANER_LABEL_PREFIX}|" "$f"
        bleachbit_install_cleaner "$f"
        log_info "installed $(basename "$f")"
    done
    bleachbit_load_options
    log_success "BleachBit now lists $(printf '%s\n' "${BLEACHBIT_OPTION_CACHE}" | grep -c '^local_') local_* options"
}

##################################################################################
# Main setup: configuration (bleachbit.ini)
##################################################################################
# Emits "option = True" for every wish-list entry that really exists.
emit_tree() {
    local o
    for o in "$@"; do
        if bleachbit_option_exists "$o"; then printf '%s = True\n' "$o"
        else log_info "preset: '${o}' not provided by this BleachBit, skipped" >&2; fi
    done
}

emit_keep() {
    local entry i=0
    for entry in "$@"; do
        printf '%s_type = %s\n%s_path = %s\n' "$i" "${entry%%|*}" "$i" "${entry#*|}"
        i=$((i + 1))
    done
}

# write_ini <dest> <owner> <group> <tree-array-name> <keep-array-name>
write_ini() {
    local dest="$1" owner="$2" group="$3"
    local -n tree_ref="$4" keep_ref="$5"
    local dir; dir="$(dirname "$dest")"
    local tmp="${CLEANER_STAGE_DIR}/ini.$$.$RANDOM"
    {
        cat <<'EOF'
# Generated by the BleachBit setup script. Re-running the script replaces this file.
# BleachBit rewrites this file when settings change and drops comments when it
# does; every key is documented in bleachbit.ini.README next to it.
[bleachbit]
check_online_updates = False
check_beta = False
update_winapp2 = False
auto_hide = True
shred = False
delete_confirmation = True
exit_done = False
units_iec = True

[tree]
EOF
        emit_tree "${tree_ref[@]}"
        printf '\n[whitelist/paths]\n'
        emit_keep "${keep_ref[@]}"
    } > "$tmp"
    install -d -m 0700 -o "$owner" -g "$group" "$dir"
    install -m 0600 -o "$owner" -g "$group" "$tmp" "$dest"
    install -m 0644 -o "$owner" -g "$group" "${CLEANER_STAGE_DIR}/ini.README" "${dest}.README"
}

write_configs() {
    log_header "Writing bleachbit.ini (user and root)"
    cat > "${CLEANER_STAGE_DIR}/ini.README" <<'EOF'
Documentation of bleachbit.ini as written by the setup script
==============================================================
[bleachbit]
check_online_updates = False   BleachBit never contacts the internet by itself; the
                               systemd timer bleachbit-update updates it instead.
check_beta           = False   never offer beta versions.
update_winapp2       = False   Windows-only feature; off.
auto_hide            = True    hide cleaners for programs that have nothing to clean.
shred                = False   do NOT overwrite files when deleting. On btrfs (copy on
                               write), SSDs and with snapshots overwriting does not
                               reach the old data, and it only adds wear and time.
delete_confirmation  = True    ask before deleting in the GUI.
exit_done            = False   stay open after cleaning.
units_iec            = True    show KiB/MiB instead of kB/MB.

[tree]       Pre-ticked cleaner options (same as ticking them in the GUI; used by
             `bleachbit --preset --clean`). Only caches, logs and vacuuming.
[whitelist/paths]  The "keep list": paths BleachBit never touches. Entries come in
             pairs N_type (file or folder) and N_path. A folder protects everything
             below it (matched on path boundaries); a file matches one exact name.
             Root's list protects all of /var/log (audit trail, fail2ban, ClamAV).

Deliberately NOT set: first_start and [preserve_languages]. BleachBit fills them in
from your locale on first start; a wrong value there would let the Localizations
cleaner delete language files you need.
EOF
    write_ini "${HOME_DIR}/.config/bleachbit/bleachbit.ini" "${REAL_USER}" "${REAL_GROUP}" PRESET_USER KEEP_USER
    write_ini "${ROOT_HOME}/.config/bleachbit/bleachbit.ini" root root PRESET_ROOT KEEP_ROOT
    # Make sure ~/.config/bleachbit and everything below stays user-owned.
    chown -R "${REAL_USER}:${REAL_GROUP}" "${HOME_DIR}/.config/bleachbit"
    log_success "Config written"
}

##################################################################################
# Verification
##################################################################################
verify_setup() {
    log_header "Verification"
    PASS_COUNT=0; FAIL_COUNT=0; WARN_COUNT=0

    # Package + signature --------------------------------------------------------
    if rpm_is_installed bleachbit; then check_pass "bleachbit RPM installed ($(rpm -q --qf '%{VERSION}-%{RELEASE}' bleachbit))"
    else check_fail "bleachbit RPM not installed"; fi

    # Re-verify the archived RPM against the RPM keyring (independent of install time).
    local arch_rpm
    arch_rpm="$(find "${BLEACHBIT_DOWNLOADS_DIR_BASE}" -name 'bleachbit-*.rpm' 2>/dev/null | sort | tail -n 1)"
    if [ -n "${arch_rpm}" ]; then
        if rpmkeys --checksig "${arch_rpm}" 2>&1 | grep -q 'digests signatures OK'; then check_pass "archived RPM passes rpmkeys --checksig ($(basename "${arch_rpm}"))"
        else check_fail "archived RPM fails rpmkeys --checksig: ${arch_rpm}"; fi
    else check_warn "no archived RPM found under ${BLEACHBIT_DOWNLOADS_DIR_BASE} to re-verify"; fi

    if rpm -qa 'gpg-pubkey*' --qf '%{SUMMARY}\n' 2>/dev/null | grep -qi 'ziem'; then check_pass "maintainer key present in the RPM keyring"
    else check_warn "maintainer key not found in the RPM keyring"; fi

    # rpm -V: any file changed since install?
    if rpm -V bleachbit >/dev/null 2>&1; then check_pass "rpm -V bleachbit: files intact"
    else check_warn "rpm -V bleachbit reports differences (compiled .pyc caches are normal)"; fi
    # Stock cleaners belong to the RPM; none of them may differ from the package.
    if rpm -V bleachbit 2>/dev/null | grep -q "${BLEACHBIT_SYSTEM_CLEANERS_DIR}/"; then
        check_fail "a stock cleaner under ${BLEACHBIT_SYSTEM_CLEANERS_DIR} was modified (rpm -V bleachbit | grep cleaners)"
    else check_pass "stock cleaners untouched (package-owned files match the RPM)"; fi

    bleachbit --version >/dev/null 2>&1 && check_pass "bleachbit runs: $(bleachbit --version 2>/dev/null | grep -m1 -i version)" \
        || check_fail "bleachbit --version failed"

    # Cleaners ---------------------------------------------------------------------
    bleachbit_load_options || true
    local f id
    for f in "${BLEACHBIT_SYSTEM_CLEANERS_DIR}/${CLEANER_PREFIX}"*.xml; do
        [ -e "$f" ] || { check_fail "no local_* cleaners installed"; break; }
        id="$(basename "$f" .xml)"
        if ! grep -q "^  <label>${CLEANER_LABEL_PREFIX}" "$f"; then check_fail "${id}: UI heading does not start with '${CLEANER_LABEL_PREFIX}'"
        elif rpm -qf "$f" >/dev/null 2>&1; then check_fail "${id}: file belongs to an RPM (stock cleaner overwritten?)"
        elif ! bleachbit_xml_validate "$f"; then check_fail "${id}: invalid CleanerML"
        elif printf '%s\n' "${BLEACHBIT_OPTION_CACHE}" | grep -q "^${id}\."; then check_pass "${id}: loaded by BleachBit"
        else check_fail "${id}: valid XML but BleachBit did not load it (run: bleachbit --debug --list-cleaners)"; fi
    done

    # Config -------------------------------------------------------------------------
    local ini
    for ini in "${HOME_DIR}/.config/bleachbit/bleachbit.ini" "${ROOT_HOME}/.config/bleachbit/bleachbit.ini"; do
        if [ -f "$ini" ] && grep -q '^check_online_updates = False' "$ini"; then check_pass "${ini}: online update check disabled"
        else check_fail "${ini}: missing or online update check not disabled"; fi
        [ "$(stat -c %a "$ini" 2>/dev/null)" = "600" ] || check_warn "${ini}: permissions are not 600 (BleachBit may have rewritten it)"
    done
    [ "$(stat -c %U "${HOME_DIR}/.config/bleachbit/bleachbit.ini" 2>/dev/null)" = "${REAL_USER}" ] \
        && check_pass "user config is owned by ${REAL_USER}" || check_fail "user config is not owned by ${REAL_USER}"

    # Nothing in the user's config may be root-owned (a root-run BleachBit with the
    # user's HOME creates such files and later breaks the GUI).
    if [ -z "$(find "${HOME_DIR}/.config/bleachbit" ! -user "${REAL_USER}" -print -quit 2>/dev/null)" ]; then
        check_pass "no root-owned files in ${HOME_DIR}/.config/bleachbit"
    else check_fail "root-owned files in ${HOME_DIR}/.config/bleachbit (fix: sudo chown -R ${REAL_USER}:${REAL_GROUP} it)"; fi

    # Updater + timer --------------------------------------------------------------------
    [ -x "${UPDATER_PATH}" ] && [ "$(stat -c %U "${UPDATER_PATH}")" = "root" ] \
        && check_pass "updater is root-owned and executable" || check_fail "updater missing or not root-owned"
    systemd-analyze verify "/etc/systemd/system/${UPDATER_UNIT_NAME}.service" "/etc/systemd/system/${UPDATER_UNIT_NAME}.timer" >/dev/null 2>&1 \
        && check_pass "systemd units pass systemd-analyze verify" || check_warn "systemd-analyze verify reported issues"
    systemctl is-enabled --quiet "${UPDATER_UNIT_NAME}.timer" && systemctl is-active --quiet "${UPDATER_UNIT_NAME}.timer" \
        && check_pass "update timer enabled and active" || check_fail "update timer not enabled/active"
    "${UPDATER_PATH}" --check >/dev/null 2>&1 && check_pass "updater --check works (network + page parsing OK)" \
        || check_warn "updater --check failed (offline, or bleachbit.org layout changed)"

    # Keep list: System -> Rotated logs (the only stock option that touches /var/log)
    # must not be able to delete anything there. BleachBit prints protected files as
    # "Skip ..." and files it would remove as "Delete ..."; only the latter counts.
    local offenders
    offenders="$(bleachbit --preview system.rotated_logs 2>/dev/null | grep -E '^(Delete|Truncate) ' | grep -F ' /var/log/' | head -n 5 || true)"
    if [ -z "${offenders}" ]; then check_pass "keep list protects /var/log (audit, fail2ban, ClamAV, Lynis) from System -> Rotated logs"
    else
        check_fail "System -> Rotated logs would still delete files under /var/log (keep list not effective):"
        printf '    %s\n' "${offenders}"
    fi

    # SSD hygiene (informational) ------------------------------------------------------------
    if [ -f "${GETTER_DIR}/get_ssd_present.sh" ] && [ "$(sh "${GETTER_DIR}/get_ssd_present.sh" 2>/dev/null)" = "true" ]; then
        systemctl is-enabled --quiet fstrim.timer 2>/dev/null && check_pass "SSD present and fstrim.timer enabled (use TRIM, not BleachBit wiping)" \
            || check_warn "SSD present but fstrim.timer is not enabled: systemctl enable --now fstrim.timer"
    fi

    # End-to-end dry run: PREVIEW only, nothing is deleted. ------------------------------------
    local prev="${BLEACHBIT_CURRENT_LOG_DIR}/preview_user.txt"
    if timeout 600 bash -c "$(declare -f bleachbit_as_user); HOME_DIR='${HOME_DIR}' REAL_USER='${REAL_USER}'; bleachbit_as_user --preview --preset" > "$prev" 2>&1; then
        check_pass "preview of the preset ran (log: ${prev}); summary:"
        tail -n 6 "$prev" | sed 's/^/    /'
    else
        check_fail "preview of the preset failed; see ${prev}"
    fi

    log_header "Result: ${PASS_COUNT} passed, ${WARN_COUNT} warnings, ${FAIL_COUNT} failed"
    [ "${FAIL_COUNT}" -eq 0 ]
}

##################################################################################
# Run
##################################################################################
if ${UPDATE_ONLY}; then
    run_update_mode
    exit 0
fi

if ${VERIFY_ONLY}; then
    verify_setup
    exit $?
fi

require_fedora
require_commands
log_header "BleachBit setup ($(date '+%F %T'); user ${REAL_USER}; log ${BLEACHBIT_LOG_FILE})"
backup_existing
if ${CLEAN_INSTALL}; then wipe_bleachbit_state; fi
reset_existing
write_updater
write_units
install_bleachbit
install_cleaners
write_configs
apply_selinux_labels
chown -R "${REAL_USER}:${REAL_GROUP}" "${BLEACHBIT_LOG_DIR_BASE}" "${BLEACHBIT_BACKUP_DIR_BASE}" "${BLEACHBIT_DOWNLOADS_DIR_BASE}" 2>/dev/null || true
verify_setup

##################################################################################
# Notes
##################################################################################
# * BUG FIXED from the old script: it took the FIRST rpm link on the download page.
#   The page lists Fedora 43 before 44, so Fedora 45 machines got the fc43 build.
#   The updater now picks the build for the running Fedora, or the newest build not
#   newer than it (BleachBit publishes noarch RPMs a release or two behind Fedora).
# * Old signature code was commented out (it matched the key id in `rpm -qip` output
#   and ran `rpm --checksig`). It is now live, and stronger: the key is fetched from
#   a keyserver but accepted ONLY if its full fingerprint equals the pinned value;
#   the package must pass `rpmkeys --checksig` and name that key. This matters
#   because dnf does not check signatures of local .rpm files by default.
# * Why a separate root-owned updater: a systemd timer runs it as root, so it cannot
#   live in (or source files from) your home directory; any process running as you
#   could otherwise edit it and gain root. The RPM is downloaded to /var/cache
#   (root-only), verified there and installed from there, so it cannot be swapped
#   between check and install. A copy is archived to SCRIPT_DATA_DOWNLOADS.
# * Cleaners are installed system-wide (/usr/share/bleachbit/cleaners) instead of
#   ~/.config/bleachbit/cleaners because (1) BleachBit run as administrator uses
#   /root as "~" and would not see per-user cleaners, and (2) the upstream author
#   states the "unrecognized cleaner" security prompt is not shown for system-dir
#   cleaners. Files not owned by the RPM survive BleachBit upgrades.
# * Stock cleaners that already cover your tools (not duplicated; checked against the
#   6.0.6 source): LibreWolf (legacy, XDG and Flatpak paths), Brave, Helium, Thunderbird (incl. Flatpak), VSCodium and other
#   VS Code forks (since 6.0.2), Docker Desktop (the Electron app; "docker prune" is covered by local_docker), DNS cache (system.dns_cache), bash/zsh/fish/vim, VLC,
#   KDE, LibreOffice, Transmission, Discord/Slack/Zoom, Claude Code.
# * Keep list for root = all of /var/log. BleachBit matches folders on path boundaries
#   and files by exact name, so rotated names such as fail2ban.log-20261101 or
#   clamav-freshclam.log.2 cannot be protected by name (an earlier version tried and
#   the verification step caught it). Consequence: System -> Rotated logs never deletes
#   anything for root. Remove the entry from KEEP_ROOT if you want that option back.
# * Dangerous stock options this config keeps OFF and protects against:
#   System -> Cache targets ~/.cache broadly (would remove uv, JetBrains indexes and
#   any ML model cache); System -> Rotated logs recurses ALL of /var/log, including rotated audit and
#   fail2ban logs (the keep list protects them);
#   journald and dnf.autoremove alter system state; Free disk space and Memory are
#   slow and pointless on btrfs/SSD; the new deep-scan options can delete venv and
#   node_modules directories inside your projects.
# * Not implemented on purpose: Mullvad Browser and Tor Browser (built not to keep
#   history/cache, nothing worth the risk), KeePassXC (not in use; its ini holds
#   state BleachBit's ini action could corrupt), Grayjay (storage layout unverified),
#   Proton VPN/Pass (unverified paths), Konsole/Alacritty (no history files),
#   Hugging Face / torch caches (expensive; they are on the keep list instead).
# * OpenSnitch: the updater runs `curl`, `gpg`, `dnf` as root; allow them once.
#   NextDNS: BleachBit and the updater use the system resolver; neither supports a
#   per-app DNS endpoint, so device identification works through systemd-resolved.
# * Syncing: nothing is synced between machines. The config differs per machine
#   (installed apps, paths) and the script regenerates it; run it on each machine.
# * Ideas taken from other drafts of this script: pruning of old download
#   directories, picking the CLOSEST newer build when no build <= your Fedora
#   exists, distinct upgrade/reinstall/downgrade handling (a downgrade only with
#   --allow-downgrade), importing only the fingerprint-verified key (not the raw
#   download), package name/arch check, up-front command check, mandatory ClamAV
#   scan, --debug instead of an always-on set -x, running bleachbit as the real
#   user after install and checking for root-owned files in ~/.config/bleachbit.
# * Considered and rejected: the signed SHA-256 checksum file (upstream says to pick
#   ONE verification method, the embedded RPM signature, and the file's download
#   location is not confirmed); the AppImage variant (loses dnf dependency handling,
#   polkit "run as administrator" and SELinux labeling, needs its own update path);
#   `dnf remove` before installing (leaves you without BleachBit if the install
#   fails; an RPM upgrade already replaces files cleanly); continuing after a failed
#   signature check; rpm-ostree support (none of your machines are immutable).
# * Stock cleaners are never modified: only files named local_*.xml are written or
#   removed, the installer refuses to overwrite any file an RPM owns, and verification
#   fails if `rpm -V bleachbit` reports a changed file under the cleaner directory.
#   The preset in bleachbit.ini only PRE-TICKS some stock options (a user setting, not
#   a change to the cleaners); delete those entries from PRESET_USER to opt out.
#   Custom cleaners show up in the UI as "nb_<name>" (CLEANER_LABEL_PREFIX).
# * update_all-style callers: use `bash bleachbit.sh --update`. The full setup backs up
#   and RESETS bleachbit.ini (including GUI preference changes) on every run, which is
#   right for a fresh setup but not for a routine update. Sudo re-execution goes
#   through `bash`, so the script works without the executable bit.
# * Signing key expiry: the maintainer's key (same fingerprint since 2019) expired on
#   2026-09-10 and was renewed to about 2028-09 (GitHub's copy shows it; the Ubuntu
#   keyserver copy stayed expired). The updater therefore tries GitHub, then the
#   Ubuntu keyserver, then keys.openpgp.org, pins the fingerprint, rejects expired or
#   revoked copies, and replaces an older copy in the RPM keyring. Expect the same
#   situation again around Sept 2028; nothing needs editing unless the fingerprint
#   itself changes. Version comparison ignores the ".fcNN" tag that appears only in the
#   RPM file name (the package's own release is e.g. "1.1"); comparing the file-name
#   form made every installed copy look outdated.
# * --clean-install: backup first (same backup as a normal run), then `dnf remove
#   bleachbit` (dependencies are kept), wipe ~/.config/bleachbit and /root/.config/
#   bleachbit (except cleaners/ unless CLEAN_INSTALL_KEEP_PERSONAL_CLEANERS=false),
#   remove the RPM-keyring copy of the signing key, then run the normal setup, which
#   downloads, verifies and installs everything again. A normal run reinstalls the
#   package in place and only resets bleachbit.ini, the updater, units and local_*
#   cleaners.
# * bleachbit.ini comments are lost when BleachBit rewrites the file; the permanent
#   documentation is bleachbit.ini.README beside it.
#
##################################################################################
# Useful Links
##################################################################################
# Official Linux downloads and why not to use distro repos:  https://www.bleachbit.org/download/linux
# Verifying signatures (rpm --checksig, signed checksums):   https://docs.bleachbit.org/doc/install-on-linux/
# Command line (--preset, --list-cleaners, --preview):       https://docs.bleachbit.org/doc/command-line-interface/
# CleanerML (actions, process, running, variables):          https://docs.bleachbit.org/cml/cleanerml/
# Preferences (shred, updates, whitelist/keep list):         https://docs.bleachbit.org/doc/preferences/
# 6.0.1 beta notes (VS Code forks, DNS cache, deep scan):    https://www.bleachbit.org/news/bleachbit-601-beta
# 6.0.2 coverage summary:                                    https://9to5linux.com/bleachbit-6-0-2-adds-support-for-cleaning-ai-models-from-google-chrome
# Cleaner list shipped in 6.0.6:                             https://archlinux.org/packages/extra/any/bleachbit/files
# Keep-list ini format (N_type / N_path):                    https://bugs.launchpad.net/bugs/1700767
# System cleaners and the recognition prompt (author):       https://www.bleachbit.org/comment/50
# Firefox XDG paths (147+):                                  https://wiki.archlinux.org/title/XDG_Base_Directory
# LibreWolf XDG paths:                                       https://librewolf.net/docs/faq/
# Renewed key (GitHub copy of the maintainer's key):         https://github.com/az0.gpg
# Past key-availability issue (expired keyserver copies):    https://github.com/bleachbit/bleachbit/issues/1243
# Upstream: pick ONE of embedded / signed checksums / detached signatures:
#                                                            https://docs.bleachbit.org/doc/install-on-linux.html
# RPM signature handling:                                    https://www.redhat.com/en/blog/rpm-gpg-verify-packages
#
##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
# Routine update (for update_all):   bash bleachbit.sh --update
# Truly clean install:               bash bleachbit.sh --clean-install
# Restore from a backup:             copy from ${SCRIPT_DATA}/backups/bleachbit/bleachbit_<timestamp>/ ;
#   original paths are preserved below it, e.g. .../home/<user>/.config/bleachbit
# Run only the checks:               ./bleachbit.sh --verify-setup
# Setup log / backups:               ${SCRIPT_DATA}/logs/bleachbit/  and  .../backups/bleachbit/
# List everything BleachBit offers:  bleachbit --list-cleaners
# Preview exactly what the preset would delete (deletes nothing):
#                                    bleachbit --preview --preset
# Preview one option / see why it is empty:
#                                    bleachbit --debug --preview local_neovim.logs
# Run the preset for real (when happy with the preview):
#                                    bleachbit --clean --preset
# System-level options (coredumps, DNS cache):
#                                    sudo bleachbit --preview --preset
#   (root has its own ini; "~" is /root there, so user cleaners find nothing)
# A custom cleaner is missing:       bleachbit --debug --list-cleaners 2>&1 | grep -i local_
# Check a cleaner file by hand:      python3 -c 'import xml.etree.ElementTree as E,sys;E.parse(sys.argv[1])' FILE.xml
# Check for / force an update:       sudo /usr/local/libexec/bleachbit-update --check
#                                    sudo /usr/local/libexec/bleachbit-update --force
# Timer status and last run:         systemctl list-timers bleachbit-update.timer
#                                    journalctl -u bleachbit-update.service -e
# Signature check by hand:           rpmkeys --checksig FILE.rpm ; rpm -qi bleachbit | grep -i signature
# "no valid copy of the pinned signing key": see which sources answered with
#   sudo /usr/local/libexec/bleachbit-update --check ; inspect a copy by hand:
#   curl -fsS https://github.com/az0.gpg | gpg --show-keys --with-colons | grep -E '^(pub|fpr)'
#   (expiry is the 7th field of the pub line, in epoch seconds: date -d @NUMBER)
# Updater aborts with "clamscan failed": freshclam (ClamAV database missing/outdated).
# Key problems ("expired", mismatch): the updater aborts rather than install. Compare the
#   fingerprint on https://docs.bleachbit.org/doc/install-on-linux/ with BLEACHBIT_KEY_FPR
#   in this script AND inside the updater heredoc, update both if upstream rotated it.
# Colors missing in the terminal:    helper_logging decides colors when sourced; if it checks
#   "-t 1" on every call, force colors there (the log file is always color-free).
# Keep list not working:             the ini section may have been renamed upstream; open
#   BleachBit -> Preferences -> Whitelist/Keep list, add a path, then compare the section
#   name in ~/.config/bleachbit/bleachbit.ini and rename "[whitelist/paths]" in write_ini.
# Undo everything:                   sudo systemctl disable --now bleachbit-update.timer;
#   restore files from the backup directory (paths are preserved under it), then
#   sudo dnf remove bleachbit


# ##################################################################################
# # Old Installation script
# ##################################################################################

# #!/usr/bin/env bash
# # set -euo pipefail

# set -eux


# # https://www.baeldung.com/linux/clean-up-linux-system


# #HOME_DIR=$(getent passwd "$USER" | cut -d: -f6)

# REAL_USER="${SUDO_USER:-$USER}"
# HOME_DIR="$(getent passwd "$REAL_USER" | cut -d: -f6)"

# NBDIR="$HOME_DIR/nb"
# SCRIPT_DATA="${NBDIR}/nb_script_data"

# FILENAME_TIMESTAMP="$(date +%Y-%m-%d_%H-%M-%S)"


# SCRIPT_DATA_DOWNLOADS="${SCRIPT_DATA}/downloads"

# BLEACHBIT_DOWNLOADS_DIR_BASE="${SCRIPT_DATA_DOWNLOADS}/bleachbit"
# BLEACHBIT_CURRENT_DOWNLOADS_DIR="${BLEACHBIT_DOWNLOADS_DIR_BASE}/bleachbit_${FILENAME_TIMESTAMP}"


# mkdir -p "${BLEACHBIT_CURRENT_DOWNLOADS_DIR}"
# chown "${REAL_USER}":"${REAL_USER}" "${BLEACHBIT_DOWNLOADS_DIR_BASE}" "${BLEACHBIT_CURRENT_DOWNLOADS_DIR}"

# cd "$BLEACHBIT_CURRENT_DOWNLOADS_DIR" || exit

# url=$(curl -fsSL https://www.bleachbit.org/download/linux |
#     grep -oE 'https://download\.bleachbit\.org/[^"]+\.fc[0-9]+\.noarch\.rpm' |
#     head -n1)


# # rpm_url=$(curl -fsSL https://www.bleachbit.org/download/linux |
# #     grep -oE 'https://download\.bleachbit\.org/[^"]+\.fc44\.noarch\.rpm' |
# #     head -n1)

# wget "$url"

# INSTALLER_FILE=$(ls | grep ".rpm")
# # INSTALLER_FILE=${rpm##*/}


# # sig=$(rpm -qip "$INSTALLER_FILE" --nosignature | grep '^Signature')

# # grep -q 'D6D447B02B4D4C9D' <<< "$sig" ||
# #     { echo "ERROR: unexpected BleachBit signing key"; exit 1; }

# # rpm --checksig "$INSTALLER_FILE" | grep -q 'digests signatures OK' ||
# #     { echo "ERROR: RPM signature verification failed"; exit 1; }


# sudo dnf install -y "$INSTALLER_FILE"

# bleachbit --version

# ###################################################################################

