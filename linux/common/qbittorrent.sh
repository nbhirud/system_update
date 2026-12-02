#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
# Fresh, hardened, hardware-tuned qBittorrent (GUI) setup for Fedora + KDE.
#
# What it does, in order:
#   1. (--use-local-vpn only) makes you connect Proton VPN, waits for the tunnel
#      and checks that traffic really flows through it, before anything changes
#   2. closes a running qBittorrent, then backs up every old setup location
#   3. resets: removes the dnf package, old configs, Flatpak overrides, firewalld
#      service, OpenSnitch rules, BleachBit cleaner and autostart entries
#   4. installs the Flathub Flatpak and shrinks its sandbox to the Torrents dir
#   5. creates/repairs the download directories (ownership, btrfs +C, SELinux)
#   6. fetches curated clearnet + I2P tracker lists, writes a brand-new config
#   7. MIME handlers, firewalld (only if needed), OpenSnitch rules, BleachBit
#   8. verification
#
# Deliberately NOT configured: AutoRun hook (ClamAV on-access watches Completed),
# autostart, WebUI, RSS, search plugins, NextDNS (qBittorrent resolves names
# through the OS resolver, so it cannot use a per-app NextDNS identity).
#
# Sample calls (assuming the caller uses the same variable names):
#   (a) every option:
#       bash qbittorrent.sh --use-local-vpn --real-user "$REAL_USER" \
#            --filename-timestamp "$FILENAME_TIMESTAMP"
#   (b) mandatory only (nothing is mandatory):
#       bash qbittorrent.sh
#   (c) verify an existing setup without changing anything:
#       bash qbittorrent.sh --verify-setup
#   (d) before formatting the PC: save the client state (torrent list, progress, UI layout):
#       bash qbittorrent.sh --export-state                       # default: next to the script backups
#       bash qbittorrent.sh --export-state /path/to/my/backups   # into your own backup directory
#       The export lands in <dir>/qbittorrent_state_<timestamp>/ so it sits beside other apps' exports.
#   (e) after the clean install, restore from wherever you kept it (repeatable):
#       bash qbittorrent.sh --state-from /path/to/my/backups
#       Without --state-from the script still searches its own backup folder.
# Any QB_* variable from "User defined variables" can be exported before the call
# to override its default, e.g.  QB_PORT=51413 bash qbittorrent.sh

# -E: ERR trap is inherited by functions. -e: stop on error. -u: unset variable is
# an error. pipefail: a failing command inside a pipe fails the whole pipe.
set -Eeuo pipefail

# Saved untouched so the script can re-launch itself inside `script` (see logging).
ORIGINAL_ARGS=("$@")

##################################################################################
# User defined variables
##################################################################################
# Early scan: only --real-user and --filename-timestamp are needed BEFORE the paths
# below can be derived, so they are picked up here. Every option (these two
# included) is parsed again, with validation, in "Named Options processing".
_early_args=("$@")
for ((_i = 0; _i < ${#_early_args[@]}; _i++)); do
    case "${_early_args[_i]}" in
        --real-user=*)          REAL_USER="${_early_args[_i]#*=}" ;;
        --real-user)            REAL_USER="${_early_args[_i + 1]:-}" ;;
        --filename-timestamp=*) FILENAME_TIMESTAMP="${_early_args[_i]#*=}" ;;
        --filename-timestamp)   FILENAME_TIMESTAMP="${_early_args[_i + 1]:-}" ;;
    esac
done
unset _early_args _i

# ---- Standard variables (identical in every script of this project) ----------
: "${USER:=$(id -un)}"
REAL_USER="${REAL_USER:-${SUDO_USER:-$USER}}"
FILENAME_TIMESTAMP="${FILENAME_TIMESTAMP:-$(date +%Y-%m-%d_%H-%M-%S)}"
HOME_DIR="$(getent passwd "${REAL_USER}" | cut -d: -f6)"
NBDIR="${HOME_DIR}/nb"
CODEPROJECTS_DIR="${NBDIR}/CodeProjects" # all code projects
SYSUPDATE_CODE_BASE_DIR="${CODEPROJECTS_DIR}/system_update" # linux setup project
COMMON_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/common" # setup scripts for general things (zsh, syncthing, docker, ...)
GETTER_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/commong" # all get_* getters
HELPER_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/commonh" # all helper_* helpers
SECURITY_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/security" # security/privacy setup scripts
FEDORA_DIR="${SYSUPDATE_CODE_BASE_DIR}/linux/fedora" # fedora specific scripts
SCRIPT_DATA="${NBDIR}/nb_script_data" # base dir for everything created by scripts
SCRIPT_DATA_DOWNLOADS="${SCRIPT_DATA}/downloads"
SCRIPT_DATA_BACKUPS="${SCRIPT_DATA}/backups"
SCRIPT_DATA_LOGS="${SCRIPT_DATA}/logs"

# Per-package dirs: every download, backup and log of this script goes in the CURRENT dirs.
QBITTORRENT_DOWNLOAD_DIR_BASE="${SCRIPT_DATA_DOWNLOADS}/qbittorrent"
QBITTORRENT_CURRENT_DOWNLOAD_DIR="${QBITTORRENT_DOWNLOAD_DIR_BASE}/qbittorrent_${FILENAME_TIMESTAMP}"
QBITTORRENT_BACKUP_DIR_BASE="${SCRIPT_DATA_BACKUPS}/qbittorrent"
QBITTORRENT_CURRENT_BACKUP_DIR="${QBITTORRENT_BACKUP_DIR_BASE}/qbittorrent_${FILENAME_TIMESTAMP}"
QBITTORRENT_LOG_DIR_BASE="${SCRIPT_DATA_LOGS}/qbittorrent"
QBITTORRENT_CURRENT_LOG_DIR="${QBITTORRENT_LOG_DIR_BASE}/qbittorrent_${FILENAME_TIMESTAMP}"

# ---- qBittorrent identity (Flatpak keeps its private files under ~/.var/app) ---
QB_APP_ID="${QB_APP_ID:-org.qbittorrent.qBittorrent}"
QB_DESKTOP_ID="${QB_APP_ID}.desktop"
QB_FLATPAK_REMOTE="${QB_FLATPAK_REMOTE:-flathub}"
QB_FLATPAK_REMOTE_URL="${QB_FLATPAK_REMOTE_URL:-https://dl.flathub.org/repo/flathub.flatpakrepo}"
QB_FLATPAK_DIR="${HOME_DIR}/.var/app/${QB_APP_ID}"
QB_CONF_DIR="${QB_FLATPAK_DIR}/config/qBittorrent"
QB_CONF_FILE="${QB_CONF_DIR}/qBittorrent.conf"
QB_DATA_DIR="${QB_FLATPAK_DIR}/data/qBittorrent"

# ---- Fixed download layout (the ONLY host directory the sandbox may touch) -----
QB_TORRENTS_DIR="${QB_TORRENTS_DIR:-${NBDIR}/Torrents}"
QB_COMPLETED_DIR="${QB_COMPLETED_DIR:-${QB_TORRENTS_DIR}/Completed}"   # watched by ClamAV on-access
QB_INPROGRESS_DIR="${QB_INPROGRESS_DIR:-${QB_TORRENTS_DIR}/InProgress}" # must NOT be on-access scanned
QB_APP_LOG_DIR="${QB_APP_LOG_DIR:-${QB_TORRENTS_DIR}/logs}"
QB_TORRENTFILES_DONE_DIR="${QB_TORRENTFILES_DONE_DIR:-${QB_TORRENTS_DIR}/TorrentFiles/Done}"
QB_TORRENTFILES_INPROGRESS_DIR="${QB_TORRENTFILES_INPROGRESS_DIR:-${QB_TORRENTS_DIR}/TorrentFiles/InProgress}"
QB_DIR_MODE="${QB_DIR_MODE:-700}" # permissions of the directories above (files inside are untouched)
# Extra host directories the app may write to (e.g. a second save location). Empty = none.
QB_EXTRA_WRITE_DIRS=()

# ---- Network, speed and schedule ------------------------------------------------
QB_PORT="${QB_PORT:-7324}"          # fixed listening port; rotating it has no benefit (see Notes)
QB_SSL_PORT="${QB_SSL_PORT:-9277}"  # only used by SSL torrents
QB_UPLOAD_LIMIT_KIB="${QB_UPLOAD_LIMIT_KIB:-5120}"   # 5 MiB/s, in KiB/s (qBittorrent's unit)
QB_DOWNLOAD_LIMIT_KIB="${QB_DOWNLOAD_LIMIT_KIB:-0}"  # 0 = unlimited
QB_ALT_UPLOAD_LIMIT_KIB="${QB_ALT_UPLOAD_LIMIT_KIB:-1}"   # 1 KiB/s is the lowest value (0 would mean unlimited)
QB_ALT_DOWNLOAD_LIMIT_KIB="${QB_ALT_DOWNLOAD_LIMIT_KIB:-1}"
QB_SCHEDULE_START="${QB_SCHEDULE_START:-04:00}"  # alternative (throttled) mode window, HH:MM
QB_SCHEDULE_END="${QB_SCHEDULE_END:-05:30}"
QB_ENCRYPTION="${QB_ENCRYPTION:-0}" # 0 = prefer encryption (peer pool stays large), 1 = require, 2 = disable
# Anonymous mode hides the client fingerprint but makes trackers see port "1", so incoming
# connections mostly stop. Set to false only if your router VPN gives you a forwarded port.
QB_ANONYMOUS_MODE="${QB_ANONYMOUS_MODE:-true}"

# ---- I2P (installed and configured by another script: i2pd with SAM enabled) ----
QB_I2P_HOST="${QB_I2P_HOST:-127.0.0.1}"
QB_I2P_PORT="${QB_I2P_PORT:-7656}" # i2pd SAM bridge default

# ---- Trackers appended to every new (non-private) torrent ------------------------
QB_TRACKER_LIST_BASES=(
    "https://raw.githubusercontent.com/ngosang/trackerslist/master"
    "https://ngosang.github.io/trackerslist"
    "https://cdn.jsdelivr.net/gh/ngosang/trackerslist@master"
)
# "best" (about 20 trackers) instead of "all" (80+): fewer dead trackers and less announce traffic.
QB_CLEARNET_LIST_NAME="${QB_CLEARNET_LIST_NAME:-trackers_best.txt}"
QB_I2P_LIST_NAME="${QB_I2P_LIST_NAME:-trackers_all_i2p.txt}"
# Offline fallbacks, used only when none of the mirrors above works.
QB_STATIC_CLEARNET_TRACKERS=(
    "udp://tracker.opentrackr.org:1337/announce"
    "udp://open.stealth.si:80/announce"
    "udp://exodus.desync.com:6969/announce"
    "udp://tracker.torrent.eu.org:451/announce"
    "udp://explodie.org:6969/announce"
    "udp://open.tracker.cl:1337/announce"
    "udp://tracker.dler.org:6969/announce"
    "udp://tracker.theoks.net:6969/announce"
    "udp://opentracker.io:6969/announce"
    "https://tracker.tamersunion.org:443/announce"
)
# Matches ngosang's current I2P list; dead names from older lists were dropped.
QB_STATIC_I2P_TRACKERS=(
    "http://opentracker.dg2.i2p:80/a"
    "http://opentracker.r4sas.i2p:80/a"
    "http://opentracker.fattydove.i2p:80/a"
    "http://opentracker.skank.i2p:80/a"
    "http://kyu.i2p:80/a"
    "http://tracker.insulaocculta.i2p:80/a"
    "http://freetracker.i2p:7331/announce"
    "http://yet-another-public-tracker.i2p:80/announce"
)

# ---- Optional local VPN (--use-local-vpn) ----------------------------------------
QB_VPN_INTERFACE="${QB_VPN_INTERFACE:-}"            # empty = auto-detect the Proton VPN interface
QB_VPN_WAIT_SECONDS="${QB_VPN_WAIT_SECONDS:-300}"   # how long to wait for you to connect
QB_VPN_CHECK_URL="${QB_VPN_CHECK_URL:-https://api.protonvpn.ch/vpn/location}"

# ---- Dark UI theme ----------------------------------------------------------------------
# catppuccin-mocha (darkest) | catppuccin-macchiato | catppuccin-frappe | dracula |
# system-dark (qBittorrent's built-in dark color scheme, nothing is downloaded) | none
# Downloads are pinned to a release/hash; a mismatch falls back to system-dark.
QB_UI_THEME="${QB_UI_THEME:-catppuccin-mocha}"
QB_THEME_PATH="" QB_COLOR_SCHEME="Dark"

# ---- Misc ---------------------------------------------------------------------------
QB_MIGRATE_TORRENT_STATE="${QB_MIGRATE_TORRENT_STATE:-true}" # keep the whole client state (torrents, categories, stats, cache)
QB_KEEP_UI_STATE="${QB_KEEP_UI_STATE:-true}"   # keep column layout, sort order, window/dialog sizes
QB_KEEP_COOKIES="${QB_KEEP_COOKIES:-true}"     # keep tracker-site login cookies (plain text in the config)
QB_OLD_CONF_FILE=""                            # chosen by carry_over_state()
QB_STATE_EXTRA_DIRS=()                         # host dirs existing torrents live in (found in resume data)
QB_OPENSNITCH_RULES_DIR="${OPENSNITCH_RULES_DIR:-/etc/opensnitchd/rules}"
QB_FIREWALLD_SERVICE="qbittorrent"
QB_BLEACHBIT_CLEANER_FILE="qbittorrent_flatpak.xml"

##################################################################################
# Inferred variables
##################################################################################
# Filled in by infer_system() from the getters in GETTER_DIR (nothing is hardcoded
# to one machine; the same script tunes itself on any 64-bit PC from ~2008 on).
CPU_CORES="" RAM_MB="" RAM_PROFILE="" SSD_PRESENT="" PC_TYPE="" DESKTOP="" DISTRO=""
CPU_IS_ULV="" CONNECTION_TYPE="" INPROGRESS_ROTATIONAL="" INPROGRESS_FSTYPE=""
# Tuned values computed by compute_tuning().
T_MAX_CONN="" T_MAX_CONN_TORRENT="" T_MAX_UPLOADS="" T_MAX_UPLOADS_TORRENT=""
T_ASYNC_IO="" T_HASH_THREADS="" T_DISK_IO_TYPE="" T_MEM_LIMIT_MB="" T_PREALLOC=""
T_ACTIVE_DL="" T_ACTIVE_UL="" T_ACTIVE_TOTAL="" T_ACTIVE_CHECK=""
QB_CLEARNET_TRACKERS_FILE="" QB_I2P_TRACKERS_FILE=""
QB_FIREWALLD_RELOAD_NEEDED=false
VERIFY_FAILS=0 VERIFY_WARNS=0

##################################################################################
# Named Options processing
##################################################################################
USE_LOCAL_VPN=false
VERIFY_ONLY=false
EXPORT_STATE=false
EXPORT_DIR=""            # destination for --export-state (empty = script backup area)
STATE_FROM_DIRS=()       # extra places to look for exported state (--state-from)

# Used before helper_logging.sh is sourced (and if it is missing).
_die() { echo "ERROR: $*" >&2; exit 1; }

usage() {
    cat <<'USAGE'
Usage: qbittorrent.sh [options]
  --use-local-vpn              bind qBittorrent to the Proton VPN interface (fail-closed);
                               you will be asked to connect the VPN first
  --verify-setup               only run the verification section
  --export-state [DIR]         closes qBittorrent and saves its state (run this BEFORE
                               formatting the PC). DIR is your own backup directory; the
                               export goes in DIR/qbittorrent_state_<timestamp>/.
                               Without DIR it is saved in the script's backup area.
  --state-from DIR             also look for exported state in DIR (repeatable); DIR may be
                               one export or a directory that holds several
  --real-user NAME             user to set up (default: invoking user)
  --filename-timestamp STAMP   shared timestamp for backup/download/log dirs
  -h, --help                   this text
USAGE
}

parse_options() {
    while (($# > 0)); do
        case "$1" in
            --use-local-vpn) USE_LOCAL_VPN=true ;;
            --verify-setup)  VERIFY_ONLY=true ;;
            --export-state)
                EXPORT_STATE=true
                # The directory is optional: take the next argument only if it is not an option.
                if [[ $# -ge 2 && "$2" != -* ]]; then EXPORT_DIR="$2"; shift; fi ;;
            --export-state=*) EXPORT_STATE=true; EXPORT_DIR="${1#*=}" ;;
            --state-from)
                [[ $# -ge 2 ]] || _die "--state-from needs a directory"
                STATE_FROM_DIRS+=("$2"); shift ;;
            --state-from=*) STATE_FROM_DIRS+=("${1#*=}") ;;
            --real-user)
                [[ $# -ge 2 ]] || _die "--real-user needs a value"
                REAL_USER="$2"; shift ;;
            --real-user=*) REAL_USER="${1#*=}" ;;
            --filename-timestamp)
                [[ $# -ge 2 ]] || _die "--filename-timestamp needs a value"
                FILENAME_TIMESTAMP="$2"; shift ;;
            --filename-timestamp=*) FILENAME_TIMESTAMP="${1#*=}" ;;
            -h | --help) usage; exit 0 ;;
            *) _die "Unknown option: $1 (try --help)" ;;
        esac
        shift
    done
}

##################################################################################
# Helpers
##################################################################################
# Shared helpers live in HELPER_DIR. Only helpers that are specific to this script
# are defined below; anything reusable elsewhere was moved to its own helper_*.sh.
source_helpers() {
    local f
    for f in helper_logging helper_run_as_user helper_dnf helper_backup \
        helper_download helper_mimeapps helper_opensnitch; do
        [[ -r "${HELPER_DIR}/${f}.sh" ]] || _die "Missing helper: ${HELPER_DIR}/${f}.sh"
        # shellcheck source=/dev/null
        . "${HELPER_DIR}/${f}.sh"
    done
}

have_cmd() { command -v "$1" >/dev/null 2>&1; }

# Run a getter; a failing getter must never abort the whole setup, callers
# provide a default when the answer is empty.
getter() {
    local name="$1"
    shift
    sh "${GETTER_DIR}/${name}.sh" "$@" 2>/dev/null || true
}

# Absolute path with a leading ~ expanded to the target user's home (no need for it to exist).
expand_path() {
    local p="$1"
    p="${p/#\~/${HOME_DIR}}"
    [[ "$p" == /* ]] || p="${PWD}/${p}"
    realpath -m -- "$p"
}

# Nearest parent of a path that already exists (the target may not be created yet).
nearest_existing_path() {
    local p="$1"
    while [[ ! -e "$p" && "$p" != "/" ]]; do p="$(dirname "$p")"; done
    printf '%s\n' "$p"
}

fs_type_of() { stat -f -c %T "$(nearest_existing_path "$1")"; }

# clamp <value> <min> <max>
clamp() {
    local v="$1" lo="$2" hi="$3"
    if ((v < lo)); then v="$lo"; fi
    if ((v > hi)); then v="$hi"; fi
    echo "$v"
}

# Read one key from the generated qBittorrent.conf. Keys contain backslashes
# (Session\Port), so the key travels through the environment: awk -v would
# interpret the backslashes.
qb_conf_get() {
    K="$1" awk 'BEGIN { FS = "=" } $1 == ENVIRON["K"] { sub(/^[^=]*=/, ""); print; exit }' "$QB_CONF_FILE" 2>/dev/null || true
}

# Same path with $HOME replaced by ~ (BleachBit expands ~ itself).
tilde_path() { printf '%s\n' "${1/#"${HOME_DIR}"/\~}"; }

# Closes qBittorrent the polite way so it can write its resume data.
stop_qbittorrent() {
    pgrep -u "$REAL_USER" -x qbittorrent >/dev/null 2>&1 || return 0
    log_warn "qBittorrent is running; asking it to quit so its state is saved cleanly"
    pkill -TERM -u "$REAL_USER" -x qbittorrent || true
    local i
    for ((i = 0; i < 60; i++)); do
        pgrep -u "$REAL_USER" -x qbittorrent >/dev/null 2>&1 || return 0
        sleep 1
    done
    log_die "qBittorrent did not exit within 60s. Close it manually and run again."
}

# Keep the sudo timestamp fresh for long runs (VPN wait, downloads).
SUDO_KEEPALIVE_PID=""
start_sudo_keepalive() {
    log_info "sudo is needed for dnf, system Flatpak, firewalld and /etc rules"
    sudo -v
    (while true; do sudo -n true 2>/dev/null; sleep 50; kill -0 "$$" 2>/dev/null || exit 0; done) &
    SUDO_KEEPALIVE_PID=$!
    trap 'kill "${SUDO_KEEPALIVE_PID:-0}" 2>/dev/null || true' EXIT
}

# Terminal output stays colored (a pty is kept) AND everything lands in a log file:
# the script re-launches itself inside util-linux `script`. The log keeps the raw
# color codes; strip them with:  sed -r 's/\x1b\[[0-9;?]*[A-Za-z]//g' <log> | col -b
# Without `script` it falls back to tee (the log is complete, colors may degrade).
start_logging() {
    mkdir -p "$QBITTORRENT_CURRENT_LOG_DIR"
    chmod 700 "$QBITTORRENT_CURRENT_LOG_DIR"
    local logfile="${QBITTORRENT_CURRENT_LOG_DIR}/qbittorrent_setup.log"
    [[ -z "${QBITTORRENT_LOGGING_ACTIVE:-}" ]] || return 0
    export QBITTORRENT_LOGGING_ACTIVE=1 REAL_USER FILENAME_TIMESTAMP
    if have_cmd script && [[ -t 1 ]]; then
        local cmd
        cmd="$(printf '%q ' bash "${BASH_SOURCE[0]}" "${ORIGINAL_ARGS[@]}")"
        exec script -qefa -c "$cmd" "$logfile"
    fi
    exec > >(tee -a "$logfile") 2>&1
}

##################################################################################
# Inference and tuning (hardware-aware)
##################################################################################
infer_system() {
    log_header "Inferring system profile"
    CPU_CORES="$(getter get_cpu_cores)";         : "${CPU_CORES:=2}"
    RAM_MB="$(getter get_ram_size)";             : "${RAM_MB:=4096}"
    RAM_PROFILE="$(getter get_ram_profile)";     : "${RAM_PROFILE:=mid}"
    SSD_PRESENT="$(getter get_ssd_present)";     : "${SSD_PRESENT:=false}"
    PC_TYPE="$(getter get_pc_type)";             : "${PC_TYPE:=desktop}"
    DESKTOP="$(getter get_desktop_env)";         : "${DESKTOP:=unknown}"
    DISTRO="$(getter get_distro_name)"
    CPU_IS_ULV="$(getter get_cpu_is_ulv)";       : "${CPU_IS_ULV:=false}"
    CONNECTION_TYPE="$(getter get_connection_type)"
    # The download dir may live on a different disk than / (SSD root + HDD data disk),
    # so ask about THAT path instead of using the system-wide SSD flag.
    INPROGRESS_ROTATIONAL="$(getter get_path_rotational --path "$QB_INPROGRESS_DIR")"
    : "${INPROGRESS_ROTATIONAL:=true}"
    INPROGRESS_FSTYPE="$(fs_type_of "$QB_INPROGRESS_DIR")"
    log_info "cores=${CPU_CORES} ram=${RAM_MB}MB(${RAM_PROFILE}) type=${PC_TYPE} de=${DESKTOP} ulv=${CPU_IS_ULV} net=${CONNECTION_TYPE:-unknown}"
    log_info "InProgress dir: fs=${INPROGRESS_FSTYPE} rotational=${INPROGRESS_ROTATIONAL} (system SSD present: ${SSD_PRESENT})"
}

compute_tuning() {
    local profile="$RAM_PROFILE"
    # A low-voltage dual-core behaves like a low-RAM machine even with 8 GB.
    if [[ "$CPU_IS_ULV" == true && "$profile" == high ]]; then profile=mid; fi

    case "$profile" in
        low)
            T_MAX_CONN=200; T_MAX_CONN_TORRENT=40; T_MAX_UPLOADS=6; T_MAX_UPLOADS_TORRENT=2
            T_MEM_LIMIT_MB=256; T_DISK_IO_TYPE=2 # POSIX I/O: no big mmap page-cache footprint
            T_ACTIVE_DL=2; T_ACTIVE_UL=3; T_ACTIVE_TOTAL=5 ;;
        high)
            T_MAX_CONN=500; T_MAX_CONN_TORRENT=100; T_MAX_UPLOADS=12; T_MAX_UPLOADS_TORRENT=4
            T_MEM_LIMIT_MB=1024; T_DISK_IO_TYPE=0 # libtorrent default (mmap on 64-bit)
            T_ACTIVE_DL=5; T_ACTIVE_UL=6; T_ACTIVE_TOTAL=10 ;;
        *)
            T_MAX_CONN=400; T_MAX_CONN_TORRENT=75; T_MAX_UPLOADS=8; T_MAX_UPLOADS_TORRENT=3
            T_MEM_LIMIT_MB=512; T_DISK_IO_TYPE=0
            T_ACTIVE_DL=4; T_ACTIVE_UL=5; T_ACTIVE_TOTAL=8 ;;
    esac

    # Wi-Fi: cheap access points choke on hundreds of simultaneous sockets.
    if [[ "$CONNECTION_TYPE" == wifi ]]; then
        T_MAX_CONN="$(clamp "$T_MAX_CONN" 1 250)"
        T_MAX_CONN_TORRENT="$(clamp "$T_MAX_CONN_TORRENT" 1 50)"
    fi

    # Spinning disk: parallel downloads become random seeks. Fewer active torrents,
    # fewer I/O threads, a single hashing thread, preallocate to limit fragmentation.
    if [[ "$INPROGRESS_ROTATIONAL" == true ]]; then
        T_ASYNC_IO=4; T_HASH_THREADS=1
        T_ACTIVE_CHECK=1 # one recheck at a time: parallel rechecks on an HDD are seek storms
        T_ACTIVE_DL="$(clamp "$T_ACTIVE_DL" 1 3)"
        T_ACTIVE_UL="$(clamp "$T_ACTIVE_UL" 1 4)"
        T_ACTIVE_TOTAL="$(clamp "$T_ACTIVE_TOTAL" 1 7)"
    else
        T_ASYNC_IO="$(clamp $((CPU_CORES * 2)) 4 16)"
        T_HASH_THREADS="$(clamp $((CPU_CORES / 2)) 1 4)"
        T_ACTIVE_CHECK="$(clamp $((CPU_CORES / 2)) 1 4)"
    fi
    if [[ "$CPU_IS_ULV" == true ]]; then T_HASH_THREADS=1; fi

    # Preallocation only helps on in-place filesystems; on copy-on-write ones
    # (btrfs) it is wasted work.
    case "$INPROGRESS_FSTYPE" in
        ext2/ext3 | ext4 | xfs) [[ "$INPROGRESS_ROTATIONAL" == true ]] && T_PREALLOC=true || T_PREALLOC=false ;;
        *) T_PREALLOC=false ;;
    esac
    log_info "tuning: conns=${T_MAX_CONN}/${T_MAX_CONN_TORRENT} uploads=${T_MAX_UPLOADS}/${T_MAX_UPLOADS_TORRENT} io-threads=${T_ASYNC_IO} hash-threads=${T_HASH_THREADS} disk-io=${T_DISK_IO_TYPE} prealloc=${T_PREALLOC} active=${T_ACTIVE_DL}/${T_ACTIVE_UL}/${T_ACTIVE_TOTAL} checking=${T_ACTIVE_CHECK}"
}

##################################################################################
# Local VPN gate (only with --use-local-vpn)
##################################################################################
# Finds the Proton VPN interface. Order: explicit QB_VPN_INTERFACE, then the active
# NetworkManager connection named like Proton's (kill-switch/leak-protection helper
# connections are skipped), then any UP interface that looks like a VPN tunnel.
vpn_find_interface() {
    local dev=""
    if [[ -n "$QB_VPN_INTERFACE" ]]; then
        if ip link show "$QB_VPN_INTERFACE" >/dev/null 2>&1; then printf '%s\n' "$QB_VPN_INTERFACE"; fi
        return 0
    fi
    if have_cmd nmcli; then
        dev="$(nmcli -t -f NAME,TYPE,DEVICE connection show --active 2>/dev/null |
            awk -F: 'tolower($1) ~ /proton|pvpn/ && tolower($1) !~ /kill|leak/ && $3 != "" && $3 != "--" { print $3; exit }' || true)"
    fi
    if [[ -z "$dev" ]]; then
        dev="$(ip -o link show up 2>/dev/null |
            awk -F': ' '$2 ~ /^(proton[0-9]*|pvpn[0-9a-z_-]*|wg[0-9]+|tun[0-9]+)(@|$)/ { sub(/@.*/, "", $2); print $2; exit }' || true)"
    fi
    if [[ -n "$dev" ]]; then printf '%s\n' "$dev"; fi
    return 0
}

# Public exit IP as seen by Proton's own endpoint; optional interface to send the request through.
vpn_exit_ip() {
    local -a via=()
    [[ -n "${1:-}" ]] && via=(--interface "$1")
    curl "${via[@]}" -fsS --max-time 15 "$QB_VPN_CHECK_URL" 2>/dev/null |
        python3 -c 'import json,sys; print(json.load(sys.stdin).get("IP",""))' 2>/dev/null || true
}

# Makes you connect, waits for the tunnel, proves traffic flows through it.
# Runs BEFORE any change so a failed VPN leaves the system untouched.
vpn_gate() {
    [[ "$USE_LOCAL_VPN" == true ]] || return 0
    log_header "Local VPN (Proton VPN): connect, wait, verify"
    have_cmd curl || log_die "curl is required for the VPN check"
    if ! rpm -qa --qf '%{NAME}\n' 2>/dev/null | grep -iE '^proton-?vpn' | grep -viqE 'release'; then
        log_die "No Proton VPN app rpm found. Install the official rpm first (see Useful Links)."
    fi
    # Baseline BEFORE connecting (only the router VPN is active now): after connecting,
    # the tunnel must show a different exit IP or it is not doing anything.
    local baseline_ip
    baseline_ip="$(vpn_exit_ip)"
    [[ -n "$baseline_ip" ]] && log_info "exit IP before connecting: ${baseline_ip}"
    if [[ -t 0 ]]; then
        log_warn "Open the Proton VPN app and connect now (pick a P2P-capable server)."
        read -r -p "Press ENTER once the app shows 'Connected'... " _
    else
        log_warn "No terminal for a prompt; waiting for the VPN to come up by itself."
    fi

    local waited=0 dev=""
    while ((waited < QB_VPN_WAIT_SECONDS)); do
        dev="$(vpn_find_interface || true)"
        [[ -n "$dev" ]] && break
        sleep 3
        waited=$((waited + 3))
        if ((waited % 15 == 0)); then log_info "still waiting for a VPN interface (${waited}s/${QB_VPN_WAIT_SECONDS}s)"; fi
    done
    [[ -n "$dev" ]] || log_die "No VPN interface appeared in ${QB_VPN_WAIT_SECONDS}s. Connect, or export QB_VPN_INTERFACE=<name>."

    # Interface up is not enough: send a real request THROUGH the tunnel.
    local info
    info="$(curl --interface "$dev" -fsS --max-time 20 "$QB_VPN_CHECK_URL" 2>/dev/null)" ||
        log_die "Interface '${dev}' is up but no traffic passes through it. Reconnect and retry."
    log_success "Tunnel '${dev}' works: $(printf '%s' "$info" | python3 -c 'import json,sys; d=json.load(sys.stdin); print(d.get("IP","?"), d.get("Country","?"), d.get("ISP","?"))' 2>/dev/null || echo 'details unavailable')"
    local tunnel_ip
    tunnel_ip="$(vpn_exit_ip "$dev")"
    if [[ -n "$baseline_ip" && "$tunnel_ip" == "$baseline_ip" ]]; then
        log_warn "exit IP did not change after connecting; the tunnel may be pass-through only"
    fi
    if ip route get 1.1.1.1 2>/dev/null | grep -q "dev ${dev}"; then
        log_success "default route goes through ${dev}"
    else
        log_info "default route is not ${dev} (split tunnel); only qBittorrent is forced through it"
    fi
    QB_VPN_INTERFACE="$dev"
    log_info "qBittorrent will be bound to '${QB_VPN_INTERFACE}': if the VPN drops, it has no route and stalls (fail-closed)."
    log_info "Also enable the kill switch inside the Proton VPN app for everything else."
}

##################################################################################
# Backup (before any change)
##################################################################################
backup_everything() {
    log_header "Backup"
    mkdir -p "$QBITTORRENT_CURRENT_BACKUP_DIR"
    # The old config holds tracker session cookies: keep the backup private.
    chmod 700 "$QBITTORRENT_BACKUP_DIR_BASE" "$QBITTORRENT_CURRENT_BACKUP_DIR" 2>/dev/null || true

    local item
    local -a paths=(
        "${HOME_DIR}/.config/qBittorrent"                 # dnf-package config
        "${HOME_DIR}/.local/share/qBittorrent"            # dnf-package data (resume data, stats)
        "${HOME_DIR}/.cache/qBittorrent"
        "${QB_FLATPAK_DIR}"                               # an earlier Flatpak setup
        "${HOME_DIR}/.local/share/flatpak/overrides/${QB_APP_ID}"
        "${HOME_DIR}/.config/mimeapps.list"
        "${HOME_DIR}/.local/share/applications/mimeapps.list"
        "${HOME_DIR}/.config/bleachbit/cleaners/${QB_BLEACHBIT_CLEANER_FILE}"
        "${HOME_DIR}/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners/${QB_BLEACHBIT_CLEANER_FILE}"
        "/etc/firewalld/services/${QB_FIREWALLD_SERVICE}.xml"
    )
    # OpenSnitch rules and autostart entries are discovered, not guessed.
    while IFS= read -r -d '' item; do paths+=("$item"); done < <(find "$QB_OPENSNITCH_RULES_DIR" -maxdepth 1 -name 'qbittorrent-*.json' -print0 2>/dev/null || true)
    while IFS= read -r -d '' item; do paths+=("$item"); done < <(find "${HOME_DIR}/.config/autostart" -maxdepth 1 -iname '*qbittorrent*' -print0 2>/dev/null || true)

    for item in "${paths[@]}"; do
        if [[ -e "$item" ]]; then
            log_info "backing up ${item}"
            backup_path_parents "$item" "$QBITTORRENT_CURRENT_BACKUP_DIR"
        fi
    done

    # State that is not a file: records of what was installed/configured.
    backup_record "$QBITTORRENT_CURRENT_BACKUP_DIR" rpm_qbittorrent rpm -qa 'qbittorrent*'
    backup_record "$QBITTORRENT_CURRENT_BACKUP_DIR" flatpak_apps flatpak list --app --columns=application,version,origin,installation
    backup_record "$QBITTORRENT_CURRENT_BACKUP_DIR" flatpak_overrides flatpak override --user --show "$QB_APP_ID"
    if have_cmd firewall-cmd; then
        backup_record "$QBITTORRENT_CURRENT_BACKUP_DIR" firewalld_zones sudo firewall-cmd --list-all-zones
    fi
    log_success "backup stored in ${QBITTORRENT_CURRENT_BACKUP_DIR}"
}

##################################################################################
# Reset (clean slate; everything below was backed up above)
##################################################################################
reset_old_setup() {
    log_header "Reset"
    local pkg f zone
    for pkg in qbittorrent qbittorrent-nox; do
        if rpm_is_installed "$pkg"; then
            log_info "removing dnf package ${pkg}"
            sudo dnf remove -y "$pkg"
        fi
    done

    # ${VAR:?} aborts instead of ever expanding to an empty path in rm -rf.
    rm -rf -- "${HOME_DIR:?}/.config/qBittorrent" "${HOME_DIR:?}/.local/share/qBittorrent" \
        "${HOME_DIR:?}/.cache/qBittorrent" "${QB_FLATPAK_DIR:?}"
    flatpak override --user --reset "$QB_APP_ID" 2>/dev/null || true
    find "${HOME_DIR}/.config/autostart" -maxdepth 1 -iname '*qbittorrent*' -delete 2>/dev/null || true
    rm -f -- "${HOME_DIR}/.config/bleachbit/cleaners/${QB_BLEACHBIT_CLEANER_FILE}" \
        "${HOME_DIR}/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners/${QB_BLEACHBIT_CLEANER_FILE}"

    if opensnitch_is_present; then
        for f in "$QB_OPENSNITCH_RULES_DIR"/qbittorrent-*.json; do
            [[ -e "$f" ]] && opensnitch_remove_rule "$(basename "$f" .json)"
        done
    fi

    if have_cmd firewall-cmd && [[ -e "/etc/firewalld/services/${QB_FIREWALLD_SERVICE}.xml" ]]; then
        for zone in $(sudo firewall-cmd --permanent --get-zones); do
            sudo firewall-cmd --permanent --zone="$zone" --remove-service="$QB_FIREWALLD_SERVICE" >/dev/null 2>&1 || true
        done
        sudo firewall-cmd --permanent --delete-service="$QB_FIREWALLD_SERVICE" >/dev/null
        QB_FIREWALLD_RELOAD_NEEDED=true
    fi

    mimeapps_forget application/x-bittorrent x-scheme-handler/magnet || true
    log_success "old setup removed"
}

##################################################################################
# Main setup: install, directories, sandbox
##################################################################################
install_flatpak_app() {
    log_header "Install qBittorrent (Flatpak, system-wide)"
    have_cmd flatpak || dnf_install_packages flatpak
    if ! sudo flatpak remotes --system --columns=name | grep -qx "$QB_FLATPAK_REMOTE"; then
        sudo flatpak remote-add --system --if-not-exists "$QB_FLATPAK_REMOTE" "$QB_FLATPAK_REMOTE_URL"
    fi
    sudo flatpak remote-modify --system --enable "$QB_FLATPAK_REMOTE" 2>/dev/null || true
    if flatpak info --system "$QB_APP_ID" >/dev/null 2>&1; then
        sudo flatpak update --system -y --noninteractive "$QB_APP_ID" || true
    else
        sudo flatpak install --system -y --noninteractive "$QB_FLATPAK_REMOTE" "$QB_APP_ID"
    fi
    flatpak info --system "$QB_APP_ID" >/dev/null 2>&1 || log_die "Flatpak install of ${QB_APP_ID} failed"
    log_success "installed: $(flatpak info --system "$QB_APP_ID" | awk -F': *' '/Version:/ { print $2; exit }')"
}

prepare_directories() {
    log_header "Download directories"
    local d group
    group="$(id -gn "$REAL_USER")"
    for d in "$QB_TORRENTS_DIR" "$QB_COMPLETED_DIR" "$QB_INPROGRESS_DIR" "$QB_APP_LOG_DIR" \
        "$(dirname "$QB_TORRENTFILES_DONE_DIR")" "$QB_TORRENTFILES_DONE_DIR" "$QB_TORRENTFILES_INPROGRESS_DIR"; do
        mkdir -p "$d"
        chmod "$QB_DIR_MODE" "$d" # directories only; downloaded files are left alone
    done

    # Ownership: files created by an old `sudo` run are the usual culprit.
    local bad
    bad="$(sudo find "$QB_TORRENTS_DIR" -xdev \( ! -user "$REAL_USER" -o ! -group "$group" \) -print -quit 2>/dev/null || true)"
    if [[ -n "$bad" ]]; then
        log_warn "wrong owner found (e.g. ${bad}); fixing ownership under ${QB_TORRENTS_DIR}"
        sudo find "$QB_TORRENTS_DIR" -xdev \( ! -user "$REAL_USER" -o ! -group "$group" \) -exec chown -h "${REAL_USER}:${group}" {} +
    else
        log_success "ownership already correct"
    fi

    # btrfs: random piece writes fragment copy-on-write files badly. +C (nodatacow) on
    # the EMPTY incomplete dir makes new files inside it in-place. Torrent data is
    # verified by piece hashes anyway, so losing btrfs checksums there is acceptable.
    # Note: a finished file keeps +C when it is moved within the same filesystem.
    if [[ "$INPROGRESS_FSTYPE" == btrfs ]]; then
        if ! lsattr -d "$QB_INPROGRESS_DIR" | awk '{ print $1 }' | grep -q C; then
            chattr +C "$QB_INPROGRESS_DIR"
            log_info "set +C (nodatacow) on ${QB_INPROGRESS_DIR}"
        fi
    fi
}

# Shrinks the Flatpak sandbox: no home/host filesystem, only the Torrents dir.
# .torrent files opened from the file manager/browser reach the app through the
# document portal and magnet links are plain text, so neither needs more access.
configure_sandbox() {
    log_header "Flatpak sandbox"
    local -a args=(
        --nofilesystem=host --nofilesystem=host-os --nofilesystem=host-etc --nofilesystem=home
        --nosocket=ssh-auth --nosocket=gpg-agent --nosocket=pcsc --nosocket=cups --nosocket=pulseaudio
        "--filesystem=${QB_TORRENTS_DIR}:rw"
    )
    local d
    for d in "${QB_EXTRA_WRITE_DIRS[@]}" "${QB_STATE_EXTRA_DIRS[@]}"; do
        [[ -d "$d" ]] && args+=("--filesystem=${d}:rw")
    done
    # System tray on KDE needs the StatusNotifier D-Bus name.
    if [[ "$DESKTOP" == *kde* || "$DESKTOP" == *plasma* ]]; then
        args+=(--talk-name=org.kde.StatusNotifierWatcher)
    fi
    flatpak override --user --reset "$QB_APP_ID"
    flatpak override --user "${args[@]}" "$QB_APP_ID"
    log_success "sandbox limited to ${QB_TORRENTS_DIR}"
}

##################################################################################
# Main setup: trackers and configuration
##################################################################################
# sanitize_trackers <clearnet|i2p> <file>: prints only well-formed tracker URLs.
# Rejects anything with commas/quotes/backslashes (they would force INI quoting),
# non-http/udp schemes (ws/wss WebTorrent trackers are unsupported by libtorrent),
# and keeps I2P and clearnet lists strictly separate.
sanitize_trackers() {
    python3 - "$1" "$2" <<'PY'
import re, sys
kind, path = sys.argv[1], sys.argv[2]
rx = re.compile(r"^(?P<scheme>udp|http|https)://(?P<host>[A-Za-z0-9.\-]+|\[[0-9A-Fa-f:]+\])"
                r"(?::(?P<port>\d{1,5}))?(?P<path>/[A-Za-z0-9._~!$&()*+;=:@%/?\-]*)?$")
seen, out = set(), []
with open(path, encoding="utf-8", errors="ignore") as fh:
    for line in fh:
        url = line.strip()
        m = rx.match(url) if url and len(url) <= 300 else None
        if not m or url in seen:
            continue
        host = m.group("host").lower()
        is_i2p = host.endswith(".i2p")
        if kind == "i2p" and not (is_i2p and m.group("scheme") in ("http", "https")):
            continue
        if kind == "clearnet" and (is_i2p or host.endswith(".onion")):
            continue
        if m.group("port") and not 0 < int(m.group("port")) < 65536:
            continue
        seen.add(url)
        out.append(url)
print("\n".join(out[:300]))
PY
}

# fetch_tracker_list <clearnet|i2p> <list file name> <minimum count>
# Tries each mirror in turn (HTTPS only, ClamAV-scanned); falls back to the static
# list embedded above. Result file: QB_<KIND>_TRACKERS_FILE.
fetch_tracker_list() {
    local kind="$1" name="$2" min="$3" base raw out n
    raw="${QBITTORRENT_CURRENT_DOWNLOAD_DIR}/${kind}_raw.txt"
    out="${QBITTORRENT_CURRENT_DOWNLOAD_DIR}/${kind}_trackers.txt"
    for base in "${QB_TRACKER_LIST_BASES[@]}"; do
        rm -f "$raw"
        if ! download_file "${base}/${name}" "$raw"; then log_warn "download failed: ${base}/${name}"; continue; fi
        if ! scan_downloaded_file "$raw"; then log_warn "scan rejected ${raw}"; continue; fi
        sanitize_trackers "$kind" "$raw" >"$out"
        n="$(wc -l <"$out")"
        if ((n >= min)); then
            log_success "${kind} trackers: ${n} from ${base}"
            printf -v "QB_$(printf '%s' "$kind" | tr '[:lower:]' '[:upper:]')_TRACKERS_FILE" '%s' "$out"
            return 0
        fi
        log_warn "only ${n} valid ${kind} trackers from ${base}"
    done
    log_warn "using the static ${kind} fallback list (offline or mirrors unusable)"
    if [[ "$kind" == i2p ]]; then printf '%s\n' "${QB_STATIC_I2P_TRACKERS[@]}" >"$out"; else printf '%s\n' "${QB_STATIC_CLEARNET_TRACKERS[@]}" >"$out"; fi
    printf -v "QB_$(printf '%s' "$kind" | tr '[:lower:]' '[:upper:]')_TRACKERS_FILE" '%s' "$out"
}

prepare_trackers() {
    log_header "Tracker lists"
    mkdir -p "$QBITTORRENT_CURRENT_DOWNLOAD_DIR"
    fetch_tracker_list clearnet "$QB_CLEARNET_LIST_NAME" 5
    fetch_tracker_list i2p "$QB_I2P_LIST_NAME" 1
}

# Prints "<url> <sha256>" for a known theme, nothing for an unknown one. Catppuccin is pinned
# to release v2.0.1; Dracula only offers a master-branch file, so its content hash is the pin.
theme_source() {
    case "$1" in
        catppuccin-mocha)     echo "https://github.com/catppuccin/qbittorrent/releases/download/v2.0.1/catppuccin-mocha.qbtheme f6ddf59ed881ea4a423e8d48a73f6f507c594a560f398097891fcb70bc8255e1" ;;
        catppuccin-macchiato) echo "https://github.com/catppuccin/qbittorrent/releases/download/v2.0.1/catppuccin-macchiato.qbtheme f889fa406c5163ba8fabecbe5026b22cdff56d33c0608cafbfaf63f7f964d000" ;;
        catppuccin-frappe)    echo "https://github.com/catppuccin/qbittorrent/releases/download/v2.0.1/catppuccin-frappe.qbtheme 61a681e678e23f11f8c71b640c23a72a7ce3467cecdbea52ae7a72ed1d3c18a4" ;;
        dracula)              echo "https://github.com/dracula/qbittorrent/raw/master/dracula.qbtheme b4485f9f4ee6139b7c77bbfb72206b608bcfa748f34d49205c4c4b65e7976d37" ;;
    esac
}

# Installs the chosen .qbtheme into the app's own config dir (inside the sandbox) after
# hash and ClamAV checks. A .qbtheme is a Qt resource file with a stylesheet and a JSON
# config: it cannot run code, but it is still verified like any other download.
# The color scheme is also set to Dark so menus, dialogs and scrollbars match.
install_theme() {
    log_header "UI theme: ${QB_UI_THEME}"
    QB_THEME_PATH=""
    QB_COLOR_SCHEME="Dark"
    case "$QB_UI_THEME" in
        none) QB_COLOR_SCHEME="System"; log_info "no theme requested"; return 0 ;;
        system-dark) log_info "using qBittorrent's built-in dark color scheme"; return 0 ;;
    esac
    local src url sha file dest
    src="$(theme_source "$QB_UI_THEME")"
    if [[ -z "$src" ]]; then log_warn "unknown theme '${QB_UI_THEME}'; using the built-in dark scheme"; return 0; fi
    read -r url sha <<<"$src"
    mkdir -p "$QBITTORRENT_CURRENT_DOWNLOAD_DIR"
    file="${QBITTORRENT_CURRENT_DOWNLOAD_DIR}/${QB_UI_THEME}.qbtheme"
    if ! download_file "$url" "$file"; then log_warn "theme download failed; using the built-in dark scheme"; return 0; fi
    if [[ "$(sha256sum "$file" | cut -d' ' -f1)" != "$sha" ]]; then
        log_warn "theme checksum mismatch (upstream changed?); NOT installed, using the built-in dark scheme"
        return 0
    fi
    scan_downloaded_file "$file" || { log_warn "scan rejected the theme file; using the built-in dark scheme"; return 0; }
    dest="${QB_CONF_DIR}/themes/${QB_UI_THEME}.qbtheme"
    install -d -m 700 "$QB_CONF_DIR" "${QB_CONF_DIR}/themes"
    install -m 644 "$file" "$dest"
    QB_THEME_PATH="$dest"
    log_success "theme installed: ${dest}"
}

# Writes a brand-new qBittorrent.conf. Python builds it so QSettings escaping is
# exact (backslash-separated keys, \n inside values, QTime variants).
write_config() {
    log_header "Writing qBittorrent.conf"
    install -d -m 700 "$QB_CONF_DIR" "$QB_DATA_DIR"
    local iface=""
    [[ "$USE_LOCAL_VPN" == true ]] && iface="$QB_VPN_INTERFACE"

    export QBC_COMPLETED="$QB_COMPLETED_DIR" QBC_INPROGRESS="$QB_INPROGRESS_DIR" QBC_LOGDIR="$QB_APP_LOG_DIR"
    export QBC_TF_DONE="$QB_TORRENTFILES_DONE_DIR" QBC_TF_INPROGRESS="$QB_TORRENTFILES_INPROGRESS_DIR"
    export QBC_PORT="$QB_PORT" QBC_SSL_PORT="$QB_SSL_PORT" QBC_UL="$QB_UPLOAD_LIMIT_KIB" QBC_DL="$QB_DOWNLOAD_LIMIT_KIB"
    export QBC_ALT_UL="$QB_ALT_UPLOAD_LIMIT_KIB" QBC_ALT_DL="$QB_ALT_DOWNLOAD_LIMIT_KIB"
    export QBC_SCHED_START="$QB_SCHEDULE_START" QBC_SCHED_END="$QB_SCHEDULE_END"
    export QBC_ENCRYPTION="$QB_ENCRYPTION" QBC_ANON="$QB_ANONYMOUS_MODE" QBC_IFACE="$iface"
    export QBC_I2P_HOST="$QB_I2P_HOST" QBC_I2P_PORT="$QB_I2P_PORT"
    export QBC_URL="${QB_TRACKER_LIST_BASES[0]}/${QB_CLEARNET_LIST_NAME}"
    export QBC_CLEARNET_FILE="$QB_CLEARNET_TRACKERS_FILE" QBC_I2P_FILE="$QB_I2P_TRACKERS_FILE"
    export QBC_MAX_CONN="$T_MAX_CONN" QBC_MAX_CONN_T="$T_MAX_CONN_TORRENT" QBC_MAX_UP="$T_MAX_UPLOADS" QBC_MAX_UP_T="$T_MAX_UPLOADS_TORRENT"
    export QBC_ASYNC_IO="$T_ASYNC_IO" QBC_HASH="$T_HASH_THREADS" QBC_DISK_IO="$T_DISK_IO_TYPE" QBC_MEM="$T_MEM_LIMIT_MB" QBC_PREALLOC="$T_PREALLOC"
    export QBC_OLD_CONF="$QB_OLD_CONF_FILE" QBC_KEEP_UI="$QB_KEEP_UI_STATE" QBC_KEEP_COOKIES="$QB_KEEP_COOKIES"
    export QBC_THEME_PATH="$QB_THEME_PATH" QBC_COLOR_SCHEME="$QB_COLOR_SCHEME"
    export QBC_ACT_DL="$T_ACTIVE_DL" QBC_ACT_UL="$T_ACTIVE_UL" QBC_ACT_TOTAL="$T_ACTIVE_TOTAL" QBC_ACT_CHECK="$T_ACTIVE_CHECK"

    python3 - "$QB_CONF_FILE" <<'PY'
import os, struct, sys
E = os.environ
out = sys.argv[1]

class Raw(str):
    pass

sections = {}
def put(section, key, value):
    sections.setdefault(section, []).append((key, value))

def fmt(v):
    if isinstance(v, Raw): return str(v)
    if isinstance(v, bool): return "true" if v else "false"
    if isinstance(v, int): return str(v)
    s = str(v)
    if "," in s or s[:1] in ('"', "@", " ") or s[-1:] == " ":
        raise ValueError("value needs INI quoting, refusing: %r" % s)
    return s.replace("\\", "\\\\").replace("\r", "").replace("\n", "\\n")

def qtime(hhmm):
    # QSettings stores QTime as @Variant(type=15 as 4 bytes, ms since midnight as 4 bytes).
    h, m = (int(x) for x in hhmm.split(":"))
    raw = struct.pack(">II", 15, (h * 3600 + m * 60) * 1000)
    return Raw("@Variant(" + "".join("\\0" if b == 0 else "\\x%x" % b for b in raw) + ")")

def lines(path):
    with open(path) as fh:
        return [l.strip() for l in fh if l.strip()]

S = "Session\\"
B = "BitTorrent"
trackers = lines(E["QBC_I2P_FILE"]) + lines(E["QBC_CLEARNET_FILE"])

# --- paths (fixed layout) ---
put(B, S + "DefaultSavePath", E["QBC_COMPLETED"])
put(B, S + "TempPath", E["QBC_INPROGRESS"])
put(B, S + "TempPathEnabled", True)
put(B, S + "TorrentExportDirectory", E["QBC_TF_INPROGRESS"])
put(B, S + "FinishedTorrentExportDirectory", E["QBC_TF_DONE"])
put(B, S + "SubcategoriesEnabled", True)
put(B, S + "UseCategoryPathsInManualMode", True)
put(B, S + "AddExtensionToIncompleteFiles", True)
put(B, S + "StartPaused", False)
# --- network / privacy ---
put(B, S + "Port", int(E["QBC_PORT"]))
put(B, S + "SSL\\Port", int(E["QBC_SSL_PORT"]))
put(B, S + "Encryption", int(E["QBC_ENCRYPTION"]))
put(B, S + "AnonymousModeEnabled", E["QBC_ANON"] == "true")
put(B, S + "DHTEnabled", True)
put(B, S + "PeXEnabled", True)
put(B, S + "LSDEnabled", False)
put(B, S + "Interface", E["QBC_IFACE"])
put(B, S + "InterfaceName", E["QBC_IFACE"])
put(B, S + "I2P\\Enabled", True)
put(B, S + "I2P\\Address", E["QBC_I2P_HOST"])
put(B, S + "I2P\\Port", int(E["QBC_I2P_PORT"]))
put(B, S + "I2P\\MixedMode", True)
# --- trackers ---
put(B, "MergeTrackersEnabled", True)
put(B, S + "AddTrackersEnabled", True)
put(B, S + "AdditionalTrackers", "\n".join(trackers))
put(B, S + "AddTrackersFromURLEnabled", True)
put(B, S + "AdditionalTrackersURL", E["QBC_URL"])
# All trackers of a public torrent share one tier; without this only the first working
# tracker is announced to and the I2P trackers would never be contacted.
put(B, S + "AnnounceToAllTrackers", True)
# --- speed + schedule ---
put(B, S + "GlobalDLSpeedLimit", int(E["QBC_DL"]))
put(B, S + "GlobalUPSpeedLimit", int(E["QBC_UL"]))
put(B, S + "AlternativeGlobalDLSpeedLimit", int(E["QBC_ALT_DL"]))
put(B, S + "AlternativeGlobalUPSpeedLimit", int(E["QBC_ALT_UL"]))
put(B, S + "UseAlternativeGlobalSpeedLimit", False)
put(B, S + "BandwidthSchedulerEnabled", True)
put(B, S + "IncludeOverheadInLimits", True)
put(B, S + "IgnoreLimitsOnLAN", False)
put(B, S + "uTPRateLimited", True)
# --- hardware-tuned ---
put(B, S + "MaxConnections", int(E["QBC_MAX_CONN"]))
put(B, S + "MaxConnectionsPerTorrent", int(E["QBC_MAX_CONN_T"]))
put(B, S + "MaxUploads", int(E["QBC_MAX_UP"]))
put(B, S + "MaxUploadsPerTorrent", int(E["QBC_MAX_UP_T"]))
put(B, S + "AsyncIOThreadsCount", int(E["QBC_ASYNC_IO"]))
put(B, S + "HashingThreadsCount", int(E["QBC_HASH"]))
put(B, S + "DiskIOType", int(E["QBC_DISK_IO"]))
put(B, S + "Preallocation", E["QBC_PREALLOC"] == "true")
put(B, S + "QueueingSystemEnabled", True)
put(B, S + "MaxActiveDownloads", int(E["QBC_ACT_DL"]))
put(B, S + "MaxActiveUploads", int(E["QBC_ACT_UL"]))
put(B, S + "MaxActiveTorrents", int(E["QBC_ACT_TOTAL"]))
put(B, S + "MaxActiveCheckingTorrents", int(E["QBC_ACT_CHECK"]))
put(B, S + "IgnoreSlowTorrentsForQueueing", True)

put("Application", "FileLogger\\Enabled", True)
put("Application", "FileLogger\\Path", E["QBC_LOGDIR"])
put("Application", "FileLogger\\Backup", True)
put("Application", "FileLogger\\DeleteOld", True)
put("Application", "FileLogger\\Age", 1)
put("Application", "FileLogger\\AgeType", 2)
put("Application", "FileLogger\\MaxSizeBytes", 66560)
put("Application", "MemoryWorkingSetLimit", int(E["QBC_MEM"]))
put("Application", "GUI\\Notifications\\TorrentAdded", False)

put("GUI", "DownloadTrackerFavicon", False)   # no extra requests to tracker sites
put("Core", "AutoDeleteAddedTorrentFile", "Never")
put("LegalNotice", "Accepted", True)
put("Meta", "MigrationVersion", 8)
put("Network", "PortForwardingEnabled", False)          # UPnP/NAT-PMP off
put("AddNewTorrentDialog", "RememberLastSavePath", False)
put("RSS", "Session\\EnableProcessing", False)
put("RSS", "AutoDownloader\\EnableProcessing", False)

P = "Preferences"
put(P, "Search\\SearchEnabled", False)
put(P, "Connection\\ResolvePeerCountries", False)       # also avoids the GeoIP database download
put(P, "Connection\\ResolvePeerHostNames", False)
put(P, "Advanced\\DisableRecursiveDownload", True)
put(P, "Advanced\\RecheckOnCompletion", True)
put(P, "Advanced\\TrayIconStyle", "MonoDark")
put(P, "Advanced\\useSystemIconTheme", False)
put(P, "General\\UseCustomUITheme", bool(E["QBC_THEME_PATH"]))
if E["QBC_THEME_PATH"]:
    put(P, "General\\CustomUIThemePath", E["QBC_THEME_PATH"])
put("Appearance", "ColorScheme", E["QBC_COLOR_SCHEME"])   # System | Light | Dark
put(P, "General\\Locale", "en")
put(P, "General\\MinimizeToTray", True)
put(P, "General\\CloseToTrayNotified", True)
put(P, "General\\ExitConfirm", False)
put(P, "General\\AlternatingRowColors", True)
put(P, "General\\PreventFromSuspendWhenDownloading", True)
put(P, "General\\StatusbarExternalIPDisplayed", True)
put(P, "Scheduler\\start_time", qtime(E["QBC_SCHED_START"]))
put(P, "Scheduler\\end_time", qtime(E["QBC_SCHED_END"]))

# --- carry over UI state (and optionally cookies) from the previous config, as RAW lines so
# QSettings binary values (@ByteArray header states, @Size) survive byte for byte. Keys that
# this script sets are never overridden; only an allow-list of UI-only sections is copied.
import re
UI_SECTIONS = {"AboutDialog", "AddNewTorrentDialog", "AddTrackersDialog", "CookiesDialog",
               "DownloadFromURLDialog", "GUI", "MainWindow", "OptionsDialog", "SpeedLimitDialog",
               "TorrentOptionsDialog", "TorrentProperties", "TrackerEntriesDialog", "TransferList"}
PREF_UI = re.compile(r"^(Downloads\\DblClOnTor(Dl|Fn)|General\\(SpeedInTitleBar|HideZeroValues|"
                     r"HideZeroComboValues|RefreshInterval|ShowFiltersSidebar|ToolbarTextPosition))$")
extra = {}
old = E.get("QBC_OLD_CONF", "")
if old and os.path.isfile(old):
    mine = {sec: {k for k, _ in items} for sec, items in sections.items()}
    keep_ui, keep_cookies = E["QBC_KEEP_UI"] == "true", E["QBC_KEEP_COOKIES"] == "true"
    cur = None
    with open(old, encoding="utf-8", errors="surrogateescape") as fh:
        for line in fh:
            line = line.rstrip("\n")
            m = re.match(r"^\[(.+)\]$", line)
            if m:
                cur = m.group(1); continue
            if cur is None or "=" not in line:
                continue
            key = line.split("=", 1)[0]
            if key in mine.get(cur, set()):
                continue
            take = (keep_ui and (cur in UI_SECTIONS or (cur == "Preferences" and PREF_UI.match(key)))) \
                or (keep_cookies and cur == "Network" and key == "Cookies")
            if take:
                extra.setdefault(cur, []).append(line)

fd = os.open(out, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w", encoding="utf-8", errors="surrogateescape") as fh:
    for name in list(sections) + [n for n in extra if n not in sections]:
        fh.write("[%s]\n" % name)
        for k, v in sections.get(name, []):
            fh.write("%s=%s\n" % (k, fmt(v)))
        for line in extra.get(name, []):
            fh.write(line + "\n")
        fh.write("\n")
PY
    chmod 600 "$QB_CONF_FILE"
    log_success "wrote ${QB_CONF_FILE}"
}

# Prints the host directories that existing torrents, categories and watch folders point
# at (resume data is bencoded; categories/watched_folders are JSON). The sandbox must be able
# to see them, otherwise those torrents would come back as "missing files".
scan_state_dirs() { # <data dir> <config dir>
    python3 - "$1" "$2" <<'PY'
import glob, json, os, sys
data, cfg = sys.argv[1:3]

def bdecode(b, i=0):
    c = b[i:i + 1]
    if c == b"i":
        j = b.index(b"e", i); return int(b[i + 1:j]), j + 1
    if c == b"l":
        i += 1; out = []
        while b[i:i + 1] != b"e":
            v, i = bdecode(b, i); out.append(v)
        return out, i + 1
    if c == b"d":
        i += 1; out = {}
        while b[i:i + 1] != b"e":
            k, i = bdecode(b, i); v, i = bdecode(b, i); out[k] = v
        return out, i + 1
    j = b.index(b":", i); n = int(b[i:j])
    return b[j + 1:j + 1 + n], j + 1 + n

found = set()
for f in glob.glob(os.path.join(data, "BT_backup", "*.fastresume")):
    try:
        d, _ = bdecode(open(f, "rb").read())
    except Exception:
        continue
    for k in (b"qBt-savePath", b"save_path", b"qBt-downloadPath"):
        v = d.get(k)
        if isinstance(v, bytes) and v:
            found.add(v.decode("utf-8", "surrogateescape"))
for name, keyfn in (("categories.json", lambda d: [x.get("save_path", "") for x in d.values()] + [x.get("download_path", "") or "" for x in d.values()]),
                    ("watched_folders.json", lambda d: list(d.keys()))):
    try:
        found.update(keyfn(json.load(open(os.path.join(cfg, name)))))
    except Exception:
        pass
for p in sorted(found):
    if p.startswith("/") and os.path.isdir(p):
        print(os.path.normpath(p))
PY
}

# Rating of a saved state: the newest of its config file and its resume files. Used to pick
# the most recent state when several backups/exports exist.
state_score() { # <conf file> <data dir>
    local t1 t2
    t1="$(stat -c %Y "$1" 2>/dev/null || echo 0)"
    t2="$(find "$2/BT_backup" -type f -printf '%T@\n' 2>/dev/null | sort -n | tail -n 1 | cut -d. -f1)"
    echo $((t1 > ${t2:-0} ? t1 : ${t2:-0}))
}

# Looks for saved client state in this run's backup AND in every earlier backup/export under
# QBITTORRENT_BACKUP_DIR_BASE, for both layouts (dnf: ~/.config + ~/.local/share, Flatpak:
# ~/.var/app/<id>), whatever user name they were taken under. Sets SRC_CFG/SRC_DATA/SRC_CACHE
# to the newest one. After a clean install the "live" folders are gone; the saved copies are
# what restores everything.
SRC_CFG="" SRC_DATA="" SRC_CACHE=""
find_state_source() {
    SRC_CFG="" SRC_DATA="" SRC_CACHE=""
    local best=0 root conf cfg data cache base score
    local -a roots=("$QBITTORRENT_CURRENT_BACKUP_DIR")
    while IFS= read -r -d '' root; do roots+=("$root"); done < <(find "$QBITTORRENT_BACKUP_DIR_BASE" -mindepth 1 -maxdepth 1 -type d ! -path "$QBITTORRENT_CURRENT_BACKUP_DIR" -print0 2>/dev/null)
    # --state-from: every directory holding a MANIFEST.txt (what --export-state writes), either
    # DIR itself or up to two levels below it. Looking only for exports keeps the search away from
    # the rest of a large backup directory.
    local from conf_manifest
    for from in "${STATE_FROM_DIRS[@]}"; do
        from="$(expand_path "$from")"
        [[ -d "$from" ]] || { log_warn "--state-from: ${from} is not a directory"; continue; }
        while IFS= read -r -d '' conf_manifest; do roots+=("$(dirname "$conf_manifest")"); done < <(find "$from" -maxdepth 3 -type f -name MANIFEST.txt -print0 2>/dev/null)
    done
    for root in "${roots[@]}"; do
        [[ -d "$root" ]] || continue
        while IFS= read -r -d '' conf; do
            cfg="$(dirname "$conf")"
            case "$cfg" in
                */.var/app/*/config/qBittorrent)
                    base="${cfg%/config/qBittorrent}"
                    data="${base}/data/qBittorrent"; cache="${base}/cache/qBittorrent" ;;
                */.config/qBittorrent)
                    base="${cfg%/.config/qBittorrent}"
                    data="${base}/.local/share/qBittorrent"
                    [[ -d "$data" ]] || data="${base}/.local/share/data/qBittorrent"
                    cache="${base}/.cache/qBittorrent" ;;
                *) continue ;;
            esac
            score="$(state_score "$conf" "$data")"
            if ((score > best)); then best="$score"; SRC_CFG="$cfg"; SRC_DATA="$data"; SRC_CACHE="$cache"; fi
        done < <(find "$root" -type f -path '*/qBittorrent/qBittorrent.conf' -print0 2>/dev/null)
    done
    # No config anywhere, but resume data exists: use the newest resume data on its own.
    if [[ -z "$SRC_DATA" ]]; then
        for root in "${roots[@]}"; do
            [[ -d "$root" ]] || continue
            while IFS= read -r -d '' data; do
                data="$(dirname "$data")"
                score="$(state_score /nonexistent "$data")"
                if ((score > best)); then best="$score"; SRC_DATA="$data"; SRC_CFG="${data/\/data\/qBittorrent/\/config\/qBittorrent}"; SRC_CACHE=""; fi
            done < <(find "$root" -type d -name BT_backup -print0 2>/dev/null)
        done
    fi
}

# Restores the complete client state, so a re-run, the first switch from the dnf package and
# a clean Fedora install all end with everything as it was: torrent list and progress,
# categories, watch folders, lifetime stats, cache. The freshly generated qBittorrent.conf is
# the only thing NOT copied; write_config() merges the UI-state keys of the old one into it.
# Files in the Torrents directory are never touched by this script.
carry_over_state() {
    [[ "$QB_MIGRATE_TORRENT_STATE" == true ]] || return 0
    log_header "Carrying over client state"
    find_state_source
    if [[ -z "$SRC_DATA" && ! -f "${SRC_CFG}/qBittorrent.conf" ]]; then log_info "no previous state found; starting empty"; return 0; fi

    install -d -m 700 "$QB_CONF_DIR" "$QB_DATA_DIR" "${QB_FLATPAK_DIR}/cache/qBittorrent"
    if [[ -d "$SRC_CFG" ]]; then
        find "$SRC_CFG" -mindepth 1 -maxdepth 1 ! -name qBittorrent.conf ! -name themes -exec cp -a {} "$QB_CONF_DIR/" \;
        [[ -f "${SRC_CFG}/qBittorrent.conf" ]] && QB_OLD_CONF_FILE="${SRC_CFG}/qBittorrent.conf"
    fi
    [[ -d "$SRC_DATA" ]] && cp -a "${SRC_DATA}/." "$QB_DATA_DIR/"
    [[ -n "$SRC_CACHE" && -d "$SRC_CACHE" ]] && cp -a "${SRC_CACHE}/." "${QB_FLATPAK_DIR}/cache/qBittorrent/"
    # Some setups keep BT_backup next to the config; the app only looks in the data dir.
    if [[ -d "${QB_CONF_DIR}/BT_backup" && ! -d "${QB_DATA_DIR}/BT_backup" ]]; then mv "${QB_CONF_DIR}/BT_backup" "${QB_DATA_DIR}/"; fi

    local n=0
    [[ -d "${QB_DATA_DIR}/BT_backup" ]] && n="$(find "${QB_DATA_DIR}/BT_backup" -name '*.fastresume' | wc -l)"
    log_success "restored ${n} torrent(s) with resume data from ${SRC_DATA}"
    [[ -f "${QB_DATA_DIR}/torrents.db" ]] && log_info "SQLite resume storage found; save paths inside it are not scanned for sandbox access"

    # Resume data stores absolute paths. A different user name/home means they no longer exist.
    local old_home
    old_home="$(printf '%s' "$SRC_CFG" | sed -E 's#^.*/(home/[^/]+|root)/(\.var|\.config)/.*#/\1#')"
    if [[ "$old_home" == /home/* || "$old_home" == /root ]] && [[ "$old_home" != "$HOME_DIR" ]]; then
        log_warn "state was saved under ${old_home}, this home is ${HOME_DIR}: stored torrent paths will not match. Use the same user name, or fix with 'Set location' in qBittorrent."
    fi

    # Make sure the sandbox can see wherever existing torrents are stored.
    local d covered
    while IFS= read -r d; do
        [[ -n "$d" ]] || continue
        covered=false
        [[ "$d" == "$QB_TORRENTS_DIR" || "$d" == "$QB_TORRENTS_DIR"/* ]] && covered=true
        case "$d" in "/" | "/home" | "$HOME_DIR") log_warn "not granting broad directory ${d} to the sandbox"; covered=true ;; esac
        if [[ "$covered" == false ]]; then
            QB_STATE_EXTRA_DIRS+=("$d")
            log_info "existing torrents use ${d}: it will be added to the sandbox"
        fi
    done < <(scan_state_dirs "$QB_DATA_DIR" "$QB_CONF_DIR" | sort -u)
}

# --export-state: closes qBittorrent cleanly, then saves the live state (Flatpak or dnf layout,
# whichever exists) into the backup area with full paths, exactly where carry_over_state()
# looks after a clean install. Keep that area on a disk that survives the format (it lives
# under ~/nb), and in your regular off-disk backup.
export_state() {
    log_header "Exporting qBittorrent state"
    local out item n=0 found=false
    # Work out the destination and check it BEFORE creating anything.
    if [[ -n "$EXPORT_DIR" ]]; then
        # Your own backup directory: the export gets a self-describing subfolder next to the
        # exports of other apps. Only that subfolder's permissions are changed, never DIR's.
        out="$(expand_path "$EXPORT_DIR")/qbittorrent_state_${FILENAME_TIMESTAMP}"
    else
        out="${QBITTORRENT_BACKUP_DIR_BASE}/state_export_${FILENAME_TIMESTAMP}"
    fi
    # Exporting into one of the folders being exported would copy the export into itself.
    for item in "$QB_FLATPAK_DIR" "${HOME_DIR}/.config/qBittorrent" "${HOME_DIR}/.local/share/qBittorrent" "${HOME_DIR}/.cache/qBittorrent"; do
        [[ "$out" == "$item" || "$out" == "$item"/* ]] && log_die "export directory ${out} is inside ${item}"
    done
    mkdir -p "$out" || log_die "cannot create ${out}"
    [[ -n "$EXPORT_DIR" ]] || chmod 700 "$QBITTORRENT_BACKUP_DIR_BASE" 2>/dev/null || true
    chmod 700 "$out"
    for item in "$QB_FLATPAK_DIR" "${HOME_DIR}/.config/qBittorrent" "${HOME_DIR}/.local/share/qBittorrent" "${HOME_DIR}/.cache/qBittorrent"; do
        if [[ -e "$item" ]]; then found=true; backup_path_parents "$item" "$out"; fi
    done
    [[ "$found" == true ]] || log_die "no qBittorrent state found to export"
    n="$(find "$out" -name '*.fastresume' | wc -l)"
    {
        echo "exported:  $(date -Is)"
        echo "user:      ${REAL_USER}"
        echo "home:      ${HOME_DIR}"
        echo "torrents:  ${n} (resume files)"
        echo "restore:   install Fedora, create the same user, restore ~/nb, then run:"
        echo "           bash qbittorrent.sh --state-from $(dirname "$out")"
    } >"${out}/MANIFEST.txt"
    log_success "exported ${n} torrent state file(s) to ${out}"
    log_info "Also copy ${QB_TORRENTS_DIR} (it holds the actual data and partial downloads)."
    log_info "Restore later with: bash qbittorrent.sh --state-from $(dirname "$out")"
}

##################################################################################
# Main setup: desktop integration
##################################################################################
setup_mime() {
    log_header "MIME handlers"
    local d found=""
    for d in /var/lib/flatpak/exports/share/applications "${HOME_DIR}/.local/share/flatpak/exports/share/applications"; do
        [[ -e "${d}/${QB_DESKTOP_ID}" ]] && found="${d}/${QB_DESKTOP_ID}"
    done
    [[ -n "$found" ]] || log_warn "desktop file not exported yet; MIME defaults may need a re-login"
    mimeapps_set_default "$QB_DESKTOP_ID" application/x-bittorrent x-scheme-handler/magnet
    if [[ "$DESKTOP" == *kde* || "$DESKTOP" == *plasma* ]] && have_cmd kbuildsycoca6; then
        kbuildsycoca6 --noincremental >/dev/null 2>&1 || true
    fi
    log_success "magnet links and .torrent files open in qBittorrent"
}

# BleachBit has no cleaner for this Flatpak's paths, so a personal one is written
# for every BleachBit install type found (dnf and/or Flatpak). Options are off by
# default in BleachBit; torrent state (BT_backup) is never touched.
setup_bleachbit() {
    log_header "BleachBit"
    local -a targets=()
    rpm_is_installed bleachbit && targets+=("${HOME_DIR}/.config/bleachbit/cleaners")
    flatpak info org.bleachbit.BleachBit >/dev/null 2>&1 &&
        targets+=("${HOME_DIR}/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners")
    if ((${#targets[@]} == 0)); then log_info "BleachBit not installed; skipping"; return 0; fi

    local logs cache t
    logs="$(tilde_path "$QB_APP_LOG_DIR")"
    cache="$(tilde_path "${QB_FLATPAK_DIR}/cache")"
    for t in "${targets[@]}"; do
        install -d -m 700 "$t"
        cat >"${t}/${QB_BLEACHBIT_CLEANER_FILE}" <<XML
<?xml version="1.0" encoding="UTF-8"?>
<!-- Generated by qbittorrent.sh; regenerated on every run. -->
<cleaner id="qbittorrent_flatpak" os="linux">
  <label>qBittorrent (Flatpak)</label>
  <description>BitTorrent client</description>
  <running type="exe">qbittorrent</running>
  <option id="logs">
    <label>Logs</label>
    <description>Delete qBittorrent application log files</description>
    <action command="delete" search="glob" path="${logs}/qbittorrent.log*"/>
  </option>
  <option id="cache">
    <label>Cache</label>
    <description>Delete cached data in the Flatpak cache directory</description>
    <action command="delete" search="walk.files" path="${cache}"/>
  </option>
</cleaner>
XML
        chmod 644 "${t}/${QB_BLEACHBIT_CLEANER_FILE}"
        log_success "cleaner written to ${t}"
        bleachbit_keep_list "$(dirname "$t")/bleachbit.ini" ||
            log_warn "BleachBit keep list not applied (the cleaner itself is installed); the rest of the setup continues"
    done
}

# BleachBit "keep list": paths no cleaner (or free-space wipe) may ever touch. Protects
# the torrent tree and qBittorrent's config/resume data from other cleaners.
# Format per BleachBit's Options.py: [whitelist/paths] with N_type=folder, N_path=<abs path>.
bleachbit_keep_list() { # <path to bleachbit.ini>
    # dnf BleachBit runs as "python3 /usr/bin/bleachbit"; the Flatpak shows up in `flatpak ps`.
    if pgrep -f '(^|/)bleachbit( |$)' >/dev/null 2>&1 ||
        flatpak ps --columns=application 2>/dev/null | grep -qx org.bleachbit.BleachBit; then
        log_warn "BleachBit is running and would overwrite its settings on exit; keep list skipped (re-run with it closed)"
        return 0
    fi
    python3 - "$1" "$QB_TORRENTS_DIR" "$QB_CONF_DIR" "$QB_DATA_DIR" <<'PY'
import configparser, json, os, re, shutil, sys
ini, *paths = sys.argv[1:]
# BleachBit reads and writes this file as utf-8-sig (a BOM before "[bleachbit]"), so do the same;
# plain utf-8 fails with "File contains no section headers".
ENC = dict(encoding="utf-8-sig", errors="surrogateescape")
cp = configparser.ConfigParser(interpolation=None)
cp.optionxform = str
if os.path.exists(ini):
    try:
        with open(ini, **ENC) as fh:
            cp.read_file(fh)
    except configparser.Error as exc:
        # Never rewrite a file that cannot be understood: BleachBit's settings must stay intact.
        print("BleachBit keep list skipped, cannot parse %s: %s" % (ini, exc), file=sys.stderr)
        sys.exit(1)
if not cp.has_section("bleachbit"):
    cp.add_section("bleachbit")   # BleachBit's own main section; present in files it creates itself
sec = "whitelist/paths"
if not cp.has_section(sec):
    cp.add_section(sec)
known, nxt = set(), 0
for opt in cp.options(sec):
    m = re.match(r"^(\d+)_(type|path)$", opt)
    if not m:
        continue
    nxt = max(nxt, int(m.group(1)) + 1)
    if m.group(2) == "path":
        v = cp.get(sec, opt)
        known.add(json.loads(v) if v.startswith('"') else v)
added = 0
for p in paths:
    p = os.path.abspath(p)
    if p not in known:
        cp.set(sec, "%d_type" % nxt, "folder")
        cp.set(sec, "%d_path" % nxt, p)
        nxt += 1
        added += 1
os.makedirs(os.path.dirname(ini), exist_ok=True)
tmp = ini + ".tmp"
with open(tmp, "w", **ENC) as fh:
    cp.write(fh)
if os.path.exists(ini):
    shutil.copymode(ini, tmp)
os.replace(tmp, ini)
print("BleachBit keep list: %d path(s) added" % added)
PY
}

##################################################################################
# Security
##################################################################################
# firewalld: a rule is added ONLY if incoming traffic is useful AND the zone blocks it.
firewalld_port_covered() { # <zone> <port> <proto>
    local zone="$1" port="$2" proto="$3" r p lo hi
    [[ "$(sudo firewall-cmd --zone="$zone" --get-target 2>/dev/null)" == ACCEPT ]] && return 0
    for r in $(sudo firewall-cmd --zone="$zone" --list-ports 2>/dev/null); do
        [[ "${r##*/}" == "$proto" ]] || continue
        p="${r%/*}"; lo="${p%-*}"; hi="${p#*-}"
        ((port >= lo && port <= hi)) && return 0
    done
    return 1
}

security_firewalld() {
    log_header "firewalld"
    if [[ "$QB_ANONYMOUS_MODE" == true ]]; then
        log_info "anonymous mode announces port 1 to trackers: incoming connections are not relied upon, no rule needed"
        return 0
    fi
    if ! have_cmd firewall-cmd || ! sudo firewall-cmd --state >/dev/null 2>&1; then
        log_info "firewalld not running; nothing to do"; return 0
    fi
    local dev zone proto missing=false
    if [[ "$USE_LOCAL_VPN" == true ]]; then dev="$QB_VPN_INTERFACE"; else dev="$(ip route show default 2>/dev/null | awk '{ print $5; exit }')"; fi
    zone="$(sudo firewall-cmd --get-zone-of-interface="$dev" 2>/dev/null || true)"
    [[ -n "$zone" && "$zone" != "no zone" ]] || zone="$(sudo firewall-cmd --get-default-zone)"
    for proto in tcp udp; do
        firewalld_port_covered "$zone" "$QB_PORT" "$proto" || missing=true
    done
    if [[ "$missing" == false ]]; then
        log_success "zone '${zone}' already accepts ${QB_PORT}/tcp+udp; no rule added"
        return 0
    fi
    sudo firewall-cmd --permanent --new-service="$QB_FIREWALLD_SERVICE" >/dev/null
    sudo firewall-cmd --permanent --service="$QB_FIREWALLD_SERVICE" --set-short="qBittorrent" >/dev/null
    sudo firewall-cmd --permanent --service="$QB_FIREWALLD_SERVICE" --add-port="${QB_PORT}/tcp" --add-port="${QB_PORT}/udp" >/dev/null
    sudo firewall-cmd --permanent --zone="$zone" --add-service="$QB_FIREWALLD_SERVICE" >/dev/null
    QB_FIREWALLD_RELOAD_NEEDED=true
    log_success "service '${QB_FIREWALLD_SERVICE}' (${QB_PORT}) added to zone '${zone}'"
}

# OpenSnitch: identity = Flatpak id (environment) AND executable path (regexp).
# Checksums are not used: a Flatpak update changes the binary and would break the rule.
security_opensnitch() {
    log_header "OpenSnitch"
    if ! opensnitch_is_present; then log_info "OpenSnitch not installed; skipping"; return 0; fi
    have_cmd jq || { log_warn "jq is missing (helper_opensnitch.sh needs it); skipping OpenSnitch rules. Install: sudo dnf install jq"; return 0; }
    local id_re="${QB_APP_ID//./\\.}"
    local path_re="^(/app/bin/qbittorrent|/.*/flatpak/app/${id_re}/.*/files/bin/qbittorrent)\$"
    local cond_path="process.path,regexp,${path_re}"
    local cond_env="process.env.FLATPAK_ID,simple,${QB_APP_ID}"
    if [[ "$USE_LOCAL_VPN" == true ]]; then
        # Allow only via the VPN (or loopback, for the I2P SAM bridge); everything else is denied.
        opensnitch_write_rule_conditions qbittorrent-allow-vpn allow true "qBittorrent via VPN interface only" \
            "$cond_path" "$cond_env" "iface.out,regexp,^(${QB_VPN_INTERFACE}|lo)\$" ||
            log_die "could not write OpenSnitch allow rule"
        opensnitch_write_rule_conditions qbittorrent-reject-off-vpn reject false "qBittorrent anywhere else (VPN down)" "$cond_path"
    else
        opensnitch_write_rule_conditions qbittorrent-allow allow false "qBittorrent outbound" "$cond_path" "$cond_env"
    fi
    log_success "rules written to ${QB_OPENSNITCH_RULES_DIR}"
}

# SELinux: Flatpak apps are not SELinux-confined, so the only real risk is a data disk
# whose root was never labeled (files show unlabeled_t) which confined daemons such as
# clamd then cannot read. Relabel only in that case.
security_selinux() {
    log_header "SELinux"
    have_cmd selinuxenabled && selinuxenabled || { log_info "SELinux disabled; nothing to do"; return 0; }
    local ctx
    ctx="$(stat -c %C "$QB_TORRENTS_DIR" 2>/dev/null || true)"
    if [[ "$ctx" == *unlabeled_t* ]]; then
        log_warn "${QB_TORRENTS_DIR} is unlabeled (${ctx}); running restorecon"
        sudo restorecon -R "$QB_TORRENTS_DIR"
    else
        log_success "labels fine (${ctx}); no policy changes required"
    fi
    # A torrent root outside $HOME would get generic labels; label it like $HOME instead.
    if [[ "$QB_TORRENTS_DIR" != "${HOME_DIR}"/* ]] && have_cmd semanage; then
        if ! sudo semanage fcontext -l 2>/dev/null | grep -qF "$QB_TORRENTS_DIR"; then
            sudo semanage fcontext -a -e "$HOME_DIR" "${QB_TORRENTS_DIR}(/.*)?"
        fi
        sudo restorecon -R "$QB_TORRENTS_DIR"
    fi
    # Report real denials instead of guessing.
    if have_cmd ausearch; then
        local avc
        avc="$(sudo ausearch -m avc -ts recent 2>/dev/null | grep -i -m1 qbittorrent || true)"
        if [[ -n "$avc" ]]; then log_warn "recent SELinux denial mentions qBittorrent: ${avc}"; else log_success "no recent AVC denials for qBittorrent"; fi
    fi
}

apply_firewalld_reload() {
    if [[ "$QB_FIREWALLD_RELOAD_NEEDED" == true ]] && have_cmd firewall-cmd; then
        sudo firewall-cmd --reload >/dev/null && log_info "firewalld reloaded"
    fi
}

##################################################################################
# Verification
##################################################################################
v_ok()   { log_success "$*"; }
v_warn() { log_warn "$*"; VERIFY_WARNS=$((VERIFY_WARNS + 1)); }
v_fail() { log_error "$*"; VERIFY_FAILS=$((VERIFY_FAILS + 1)); }
v_expect() { # <key> <expected>
    local got; got="$(qb_conf_get "$1")"
    if [[ "$got" == "$2" ]]; then v_ok "$1 = $2"; else v_fail "$1 is '${got}', expected '$2'"; fi
}

# True if an I2P SAM bridge answers a HELLO on host:port (an open port proves less).
i2p_sam_handshake() { # <host> <port>
    (
        exec 3<>"/dev/tcp/$1/$2" || exit 1
        printf 'HELLO VERSION MIN=3.0 MAX=3.1\n' >&3
        read -r -t 5 reply <&3 || exit 1
        [[ "$reply" == *"RESULT=OK"* ]]
    ) 2>/dev/null
}

verify_clamav() {
    local f inc ex covered=false overlap=false
    local -a incs=() excs=()
    for f in /etc/clamd.d/*.conf /etc/clamav/clamd.conf; do
        [[ -r "$f" ]] || continue
        while read -r _ inc; do incs+=("${inc%/}"); done < <(grep -E '^OnAccess(Include|Mount)Path' "$f" 2>/dev/null || true)
        while read -r _ ex; do excs+=("${ex%/}"); done < <(grep -E '^OnAccessExcludePath' "$f" 2>/dev/null || true)
    done
    if ((${#incs[@]} == 0)); then v_warn "no OnAccess*Path found in clamd config; cannot confirm on-access scanning of Completed"; return 0; fi
    for inc in "${incs[@]}"; do
        [[ "$QB_COMPLETED_DIR" == "$inc" || "$QB_COMPLETED_DIR" == "$inc"/* ]] && covered=true
        [[ "$QB_INPROGRESS_DIR" == "$inc" || "$QB_INPROGRESS_DIR" == "$inc"/* ]] && overlap=true
    done
    for ex in "${excs[@]}"; do [[ "$QB_INPROGRESS_DIR" == "$ex" || "$QB_INPROGRESS_DIR" == "$ex"/* ]] && overlap=false; done
    if [[ "$covered" == true ]]; then v_ok "ClamAV on-access covers ${QB_COMPLETED_DIR}"; else v_warn "ClamAV on-access paths do not cover ${QB_COMPLETED_DIR}"; fi
    if [[ "$overlap" == true ]]; then v_warn "ClamAV on-access also covers InProgress; add OnAccessExcludePath ${QB_INPROGRESS_DIR}"; else v_ok "InProgress is not on-access scanned"; fi
    pgrep -x clamonacc >/dev/null 2>&1 && v_ok "clamonacc is running" || v_warn "clamonacc is not running"
    systemctl is-active --quiet clamd@scan.service 2>/dev/null && v_ok "clamd@scan is active" || v_warn "clamd@scan is not active"
    if grep -qhiE '^[[:space:]]*OnAccessPrevention[[:space:]]+(yes|true)' /etc/clamd.d/*.conf /etc/clamav/clamd.conf 2>/dev/null; then
        log_info "OnAccessPrevention is on: opening an infected file is blocked until it is scanned"
    else
        log_info "OnAccessPrevention is off: on-access scanning detects and reports, it does not block"
    fi
}

verify_setup() {
    log_header "Verification"
    local d perms vpn_if
    flatpak info --system "$QB_APP_ID" >/dev/null 2>&1 && v_ok "Flatpak installed" || v_fail "Flatpak ${QB_APP_ID} missing"
    rpm_is_installed qbittorrent && v_fail "dnf package qbittorrent still installed" || v_ok "dnf package removed"

    if [[ -f "$QB_CONF_FILE" ]]; then
        v_expect 'Session\Port' "$QB_PORT"
        v_expect 'Session\GlobalUPSpeedLimit' "$QB_UPLOAD_LIMIT_KIB"
        v_expect 'Session\GlobalDLSpeedLimit' "$QB_DOWNLOAD_LIMIT_KIB"
        v_expect 'Session\Encryption' "$QB_ENCRYPTION"
        v_expect 'Session\I2P\Enabled' true
        v_expect 'Session\AnnounceToAllTrackers' true
        v_expect 'Session\BandwidthSchedulerEnabled' true
        v_expect 'Session\LSDEnabled' false
        v_expect 'ColorScheme' "$QB_COLOR_SCHEME"
        if [[ "$(qb_conf_get 'General\UseCustomUITheme')" == true ]]; then
            [[ -f "$(qb_conf_get 'General\CustomUIThemePath')" ]] && v_ok "custom theme file present" || v_fail "custom theme file missing"
        fi
        v_expect 'Session\DefaultSavePath' "$QB_COMPLETED_DIR"
        v_expect 'Session\TempPath' "$QB_INPROGRESS_DIR"
        [[ "$(qb_conf_get 'Session\AdditionalTrackers')" == *.i2p* ]] && v_ok "I2P trackers present" || v_fail "no I2P trackers in config"
        grep -q '^\[AutoRun\]' "$QB_CONF_FILE" && v_fail "AutoRun section present" || v_ok "no AutoRun hook (ClamAV on-access handles scanning)"
        vpn_if="$(qb_conf_get 'Session\Interface')"
        if [[ -n "$vpn_if" || "$USE_LOCAL_VPN" == true ]]; then
            ip link show "$vpn_if" >/dev/null 2>&1 && v_ok "bound VPN interface '${vpn_if}' is up" || v_warn "bound interface '${vpn_if}' is down (qBittorrent is blocked, by design)"
        fi
    else
        v_fail "config missing: ${QB_CONF_FILE}"
    fi

    if [[ -d "${QB_DATA_DIR}/BT_backup" ]]; then
        v_ok "$(find "${QB_DATA_DIR}/BT_backup" -name '*.fastresume' | wc -l) torrent(s) in resume data"
    else
        log_info "no resume data yet (empty client or SQLite storage)"
    fi
    for d in "$QB_COMPLETED_DIR" "$QB_INPROGRESS_DIR" "$QB_APP_LOG_DIR" "$QB_TORRENTFILES_DONE_DIR" "$QB_TORRENTFILES_INPROGRESS_DIR"; do
        if [[ -d "$d" ]]; then
            perms="$(stat -c '%U %a' "$d")"
            [[ "${perms%% *}" == "$REAL_USER" ]] && v_ok "${d} (${perms})" || v_fail "${d} owned by ${perms%% *}"
        else
            v_fail "missing directory ${d}"
        fi
    done
    if [[ "$(fs_type_of "$QB_INPROGRESS_DIR")" == btrfs ]]; then
        lsattr -d "$QB_INPROGRESS_DIR" | awk '{ print $1 }' | grep -q C && v_ok "InProgress has +C" || v_warn "InProgress lacks +C"
    fi

    local ov
    ov="$(flatpak override --user --show "$QB_APP_ID" 2>/dev/null || true)"
    if [[ "$ov" == *'!host'* && "$ov" == *'!home'* ]]; then v_ok "sandbox: host/home filesystem revoked"; else v_fail "sandbox override missing (host/home not revoked)"; fi
    if flatpak info --show-permissions "$QB_APP_ID" 2>/dev/null | grep -E 'sockets=.*(session-bus|system-bus)' >/dev/null; then v_warn "manifest grants a raw D-Bus bus; review: flatpak info --show-permissions ${QB_APP_ID}"; fi

    mimeapps_check_default "$QB_DESKTOP_ID" application/x-bittorrent x-scheme-handler/magnet && v_ok "MIME defaults set" || v_fail "MIME defaults not set"
    [[ -z "$(find "${HOME_DIR}/.config/autostart" -maxdepth 1 -iname '*qbittorrent*' 2>/dev/null)" ]] && v_ok "no autostart entry" || v_fail "autostart entry exists"

    systemctl is-active --quiet i2pd 2>/dev/null && v_ok "i2pd service is active" || v_warn "i2pd service is not active"
    if i2p_sam_handshake "$QB_I2P_HOST" "$QB_I2P_PORT"; then v_ok "I2P SAM bridge answers on ${QB_I2P_HOST}:${QB_I2P_PORT}"; else v_warn "no SAM answer on ${QB_I2P_HOST}:${QB_I2P_PORT}: enable [sam] in i2pd.conf and start i2pd, otherwise no I2P peers"; fi
    verify_clamav
    if opensnitch_is_present; then ls "$QB_OPENSNITCH_RULES_DIR"/qbittorrent-*.json >/dev/null 2>&1 && v_ok "OpenSnitch rules present" || v_fail "OpenSnitch rules missing"; fi
    if have_cmd selinuxenabled && selinuxenabled; then v_ok "SELinux $(getenforce); label $(stat -c %C "$QB_TORRENTS_DIR" 2>/dev/null)"; fi

    log_info "verification finished: ${VERIFY_FAILS} failure(s), ${VERIFY_WARNS} warning(s)"
    ((VERIFY_FAILS == 0))
}

##################################################################################
# Main
##################################################################################
main() {
    parse_options "$@"
    source_helpers
    ensure_real_user "$@"
    [[ "$(id -u)" -ne 0 ]] || log_die "Run as your normal user; sudo is used where needed."
    start_logging
    log_header "qBittorrent setup (log: ${QBITTORRENT_CURRENT_LOG_DIR})"
    require_fedora
    infer_system
    compute_tuning

    if [[ "$VERIFY_ONLY" == true ]]; then
        verify_setup
        return
    fi
    if [[ "$EXPORT_STATE" == true ]]; then
        start_sudo_keepalive
        stop_qbittorrent
        export_state
        return
    fi

    start_sudo_keepalive
    vpn_gate                # first: a failed VPN must leave the system untouched
    stop_qbittorrent
    backup_everything
    reset_old_setup
    install_flatpak_app
    prepare_directories
    carry_over_state        # before the sandbox: it discovers extra directories to grant
    security_selinux
    configure_sandbox
    prepare_trackers
    install_theme
    write_config
    setup_mime
    setup_bleachbit
    security_firewalld
    security_opensnitch
    apply_firewalld_reload
    verify_setup || log_warn "verification reported failures; see the log"
    log_success "Done. Start qBittorrent from the menu. Backup: ${QBITTORRENT_CURRENT_BACKUP_DIR}"
}

# Run only when executed, not when sourced (lets the functions be tested in isolation).
if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
    main "$@"
fi

##################################################################################
# Notes
##################################################################################
# - Flatpak vs dnf: nothing here needs deep integration (no WebUI, no search plugin,
#   no AutoRun hook). Flatpak gives a real sandbox (only ~/nb/Torrents visible);
#   bubblewrap around the RPM would re-implement that by hand and break on updates.
#   Memory cost is the same; the Flatpak adds ~18 MB of disk plus shared runtimes.
# - The old AutoRun hook ran `clamscan` per torrent: it reloads the whole signature
#   database each time (seconds of CPU, ~1 GB RAM) and duplicated on-access scanning.
#   ClamAV on-access scans a file when it is OPENED; seeding reopens every finished
#   file, so moved-in files are scanned on first use even though a rename itself
#   triggers nothing.
# - Port: a fixed port is correct. Changing it every few days gives no privacy or
#   security gain; it only breaks any forwarding and peers that remember you.
# - Anonymous mode: trackers see port "1", so incoming connections are mostly lost.
#   Kept ON by default for privacy; flip QB_ANONYMOUS_MODE=false if your router VPN
#   forwards a port. Mixed-mode I2P plus a router VPN covers the clearnet IP exposure.
# - AnnounceToAllTrackers=true is required for I2P trackers to be used at all.
# - 5 MBps upload = 5120 KiB/s (qBittorrent stores KiB/s). Alternative mode is 1 KiB/s
#   because 0 means unlimited; it runs on the schedule every day.
# - Encryption = 0 means "prefer": encrypted when the peer supports it, plain otherwise.
# - LSD stays off: it only finds peers on your LAN.
# - NextDNS: libtorrent resolves names through the OS resolver and Qt has no DoH/DoT,
#   so a per-app NextDNS identity is impossible. The system-wide resolver is used.
# - Local VPN binds libtorrent to the tunnel interface by name. Proton port forwarding
#   needs a helper that rotates the listening port; not included.
# - State is carried over on every run (first switch from dnf, and plain re-runs): torrent
#   list and progress (BT_backup), categories, watch folders, stats, cache. Every SETTING is
#   rebuilt from scratch; only UI layout keys and (optionally) tracker cookies are merged in
#   from the old config. Cookies are plain-text session tokens: QB_KEEP_COOKIES=false drops them.
# - --export-state DIR writes DIR/qbittorrent_state_<timestamp>/ (full paths + MANIFEST.txt);
#   --state-from DIR finds those by their MANIFEST.txt, so DIR can be a general backup
#   directory shared with other apps without the script crawling through it.
# - Directories that existing torrents use outside the Torrents dir are found in the resume
#   data and added to the sandbox automatically (logged). Broad ones ($HOME, /home, /) never are.
# - Helpers dnf_install_packages / backup_* are assumed to escalate with sudo themselves.
# - Verified against qBittorrent's sessionimpl.cpp: the I2P keys are I2P/Address and
#   I2P/Port (not SamHost/SamPort); Encryption 0 = prefer, 1 = require, 2 = disable.
# - MaxActiveCheckingTorrents defaults to 1 and stays 1 on a spinning disk; values like
#   8-10 only make sense on SSDs, since RecheckOnCompletion re-reads every finished file.
# - Binding to an interface is enforced at socket level, but it is not a firewall:
#   DNS lookups still use the system resolver. Layers used in --use-local-vpn mode:
#   (1) interface binding, (2) OpenSnitch reject rule for anything not on the VPN or
#   loopback, (3) the kill switch inside the Proton VPN app, which you enable yourself.
#   A watchdog that kills qBittorrent when the tunnel drops was left out as redundant.
# - Theme: .qbtheme files are Qt resource bundles (stylesheet.qss + config.json) with no
#   code. Settings: Preferences\General\UseCustomUITheme / CustomUIThemePath and
#   Appearance\ColorScheme (System|Light|Dark), both checked in qBittorrent's source.
# - BleachBit keep list protects the torrent tree and qBittorrent config/resume data.
##################################################################################
# Useful Links
##################################################################################
# https://flathub.org/apps/org.qbittorrent.qBittorrent
# https://docs.flatpak.org/en/latest/sandbox-permissions.html
# https://github.com/qbittorrent/qBittorrent/wiki/Anonymous-Mode
# https://www.libtorrent.org/reference-Settings.html
# https://github.com/ngosang/trackerslist
# https://i2pd.readthedocs.io/en/latest/user-guide/configuration/
# https://docs.clamav.net/manual/OnAccess.html
# https://github.com/evilsocket/opensnitch/wiki/Rules
# https://docs.bleachbit.org/cml/cleanerml.html
# https://github.com/catppuccin/qbittorrent
# https://github.com/dracula/qbittorrent
# https://github.com/qbittorrent/qBittorrent/wiki/List-of-known-qBittorrent-themes
# https://protonvpn.com/support/official-linux-vpn-fedora
# https://docs.fedoraproject.org/en-US/quick-docs/selinux-getting-started/
##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
#   Log without color codes:  sed -r 's/\x1b\[[0-9;?]*[A-Za-z]//g' <log> | col -b
#   Re-check everything:      bash qbittorrent.sh --verify-setup
#   Run the app:              flatpak run org.qbittorrent.qBittorrent
#   Effective sandbox:        flatpak override --user --show org.qbittorrent.qBittorrent
#                             flatpak info --show-permissions org.qbittorrent.qBittorrent
#   No I2P peers:             ss -ltn | grep 7656   (SAM); i2pd needs a few minutes after start
#   Tracker errors:           a NextDNS blocklist may block tracker domains; check NextDNS logs
#   OpenSnitch prompts again: the daemon may see another path; ls -l /proc/$(pgrep -nx qbittorrent)/exe
#   SELinux denials:          sudo ausearch -m avc -ts recent ; sealert -a /var/log/audit/audit.log
#   Restore a backup:         copy from ~/nb/nb_script_data/backups/qbittorrent/<timestamp>/ (full paths kept)
#   Tracker refresh:          re-run the script (clearnet list also self-updates inside qBittorrent)