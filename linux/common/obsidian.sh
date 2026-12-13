#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
# Sets up Obsidian on Fedora (KDE) as a sandboxed Flatpak and configures one vault.
#
# What it does (full run):
#   1. Detects and removes older installs (AppImage + Gear Lever launcher, snap, rpm)
#      after backing everything up.
#   2. Installs/updates the official, Obsidian-team-verified Flathub build.
#   3. Hardens the sandbox: network OFF, no $HOME access, only the vault is visible.
#   4. Registers the vault and writes ONLY the vault's `.obsidian/` configuration
#      (core plugins, community plugin list, a few app settings). Notes are never touched.
#   5. Downloads the chosen community plugins from their GitHub releases, verifies
#      the SHA-256 (when GitHub publishes one), scans them with ClamAV, and installs them.
#   6. Adds a tray autostart entry, MIME handler, BleachBit cleaner and a weekly
#      systemd user timer that updates the plugins (the sandbox has no network).
#
# Install methods (--install-method, default flatpak):
#   flatpak  : sandboxed, network off, updated by your Flatpak timers. Recommended.
#   appimage : official AppImage from obsidianmd/obsidian-releases, downloaded with
#              SHA-256 verification (refuses to install without a published digest),
#              ClamAV scan, one stable filename, integrated into Gear Lever, and Gear
#              Lever's GitHub update source set through its CLI. No sandbox.
#
# Sample calls (assuming the standard variables below are what you use):
#   (a) every option:
#       bash "${COMMON_DIR}/obsidian.sh" --real-user "$USER" \
#            --filename-timestamp "2026-01-31_09-00-00" --vault-dir "${NBDIR}/Syncthing/Obsidian"
#   (b) mandatory only (nothing is mandatory; defaults are used):
#       bash "${COMMON_DIR}/obsidian.sh"
#   (c) verify only (no changes):
#       bash "${COMMON_DIR}/obsidian.sh" --verify-setup
#   (d) update community plugins only (this is what the systemd timer runs):
#       bash "${COMMON_DIR}/obsidian.sh" --update-plugins
#   (e) AppImage + Gear Lever instead of Flatpak:
#       bash "${COMMON_DIR}/obsidian.sh" --install-method appimage
#   (f) read-only report of the vault's current plugins / config-only backup:
#       bash "${COMMON_DIR}/obsidian.sh" --audit-vault
#       bash "${COMMON_DIR}/obsidian.sh" --backup-vault-config
#
# Note on section order: "Named Options processing" comes BEFORE the variables,
# because --real-user and --filename-timestamp feed into every path below.

set -euo pipefail

##################################################################################
# Named Options processing
##################################################################################
ORIGINAL_ARGS=("$@")        # kept so ensure_real_user can re-run us as the real user
RUN_MODE="setup"            # setup | verify | update-plugins | audit | backup-vault
VAULT_DIR_OVERRIDE=""

usage() {
  sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'
}

while [ "$#" -gt 0 ]; do
  case "$1" in
    --real-user)          REAL_USER="${2:?--real-user needs a value}"; shift 2 ;;
    --filename-timestamp) FILENAME_TIMESTAMP="${2:?--filename-timestamp needs a value}"; shift 2 ;;
    --vault-dir)          VAULT_DIR_OVERRIDE="${2:?--vault-dir needs a value}"; shift 2 ;;
    --install-method)     OBSIDIAN_INSTALL_METHOD="${2:?--install-method needs flatpak or appimage}"; shift 2 ;;
    --audit-vault)        RUN_MODE="audit"; shift ;;
    --backup-vault-config) RUN_MODE="backup-vault"; shift ;;
    --verify-setup)       RUN_MODE="verify"; shift ;;
    --update-plugins)     RUN_MODE="update-plugins"; shift ;;
    -h|--help)            usage; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

##################################################################################
# User defined variables
##################################################################################
# --- Standard variables (shared by all setup scripts; do not rename) ---
REAL_USER="${REAL_USER:-${SUDO_USER:-${USER:-$(id -un)}}}"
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

OBSIDIAN_DOWNLOADS_DIR_BASE="${SCRIPT_DATA_DOWNLOADS}/obsidian"
OBSIDIAN_BACKUP_DIR_BASE="${SCRIPT_DATA_BACKUPS}/obsidian"
OBSIDIAN_LOG_DIR_BASE="${SCRIPT_DATA_LOGS}/obsidian"
OBSIDIAN_CURRENT_DOWNLOADS_DIR="${OBSIDIAN_DOWNLOADS_DIR_BASE}/obsidian_${FILENAME_TIMESTAMP}"
OBSIDIAN_CURRENT_BACKUP_DIR="${OBSIDIAN_BACKUP_DIR_BASE}/obsidian_${FILENAME_TIMESTAMP}"
OBSIDIAN_CURRENT_LOG_DIR="${OBSIDIAN_LOG_DIR_BASE}/obsidian_${FILENAME_TIMESTAMP}"

# --- Obsidian-specific settings ---
OBSIDIAN_INSTALL_METHOD="${OBSIDIAN_INSTALL_METHOD:-flatpak}"   # flatpak | appimage
OBSIDIAN_FLATPAK_ID="md.obsidian.Obsidian"
# AppImage method only:
OBSIDIAN_APPIMAGE_REPO="obsidianmd/obsidian-releases"
OBSIDIAN_APPIMAGE_NAME="Obsidian.AppImage"             # ONE stable name: launcher/MIME/OpenSnitch rules survive updates
GEARLEVER_ID="it.mijorus.gearlever"
GEARLEVER_REPO_FILENAME='Obsidian-*.AppImage'          # Gear Lever "Release file name"
# Optional ntfy topic URL: push notification when the plugin timer updates something or fails.
OBSIDIAN_NTFY_URL="${OBSIDIAN_NTFY_URL:-}"
OBSIDIAN_SCRIPT_PATH="${COMMON_DIR}/obsidian.sh"
OBSIDIAN_APPIMAGES_DIR="${HOME_DIR}/AppImages"        # where old AppImages are looked for
OBSIDIAN_VAULT_DIR="${VAULT_DIR_OVERRIDE:-${NBDIR}/Syncthing/Obsidian}"
OBSIDIAN_APPIMAGE="${OBSIDIAN_APPIMAGES_DIR}/${OBSIDIAN_APPIMAGE_NAME}"

# Sandbox network. "off" = Obsidian (and every plugin) cannot reach the internet. Plugins are
# updated by the host-side timer instead. Flip to "on" only for a temporary need.
OBSIDIAN_NETWORK_ACCESS="off"                          # on | off
# Native Wayland (crisp fractional scaling) instead of XWayland.
OBSIDIAN_USE_WAYLAND="1"                               # 1 | 0
# Start Obsidian hidden in the tray at login. "auto" skips low-RAM machines (Electron
# stays resident, roughly a few hundred MB, even when the window is hidden).
OBSIDIAN_AUTOSTART="auto"                              # auto | yes | no
OBSIDIAN_WINDOW_FRAME="hidden"                         # hidden | native | obsidian
# Standard Markdown links ([text](relative/path.md)) instead of [[wikilinks]] for NEW links:
# keeps notes readable in Joplin/Zettlr/VSCodium. Existing wikilinks are not rewritten.
OBSIDIAN_PORTABLE_LINKS="true"                         # true | false
# Extra host folders the sandbox may READ (for attaching files). Flatpak names or paths.
OBSIDIAN_READONLY_DIRS=("xdg-download")
OBSIDIAN_PLUGIN_UPDATE_SCHEDULE="weekly"               # systemd OnCalendar expression

# Community plugins to keep (order = load order). Everything else under
# .obsidian/plugins/ is backed up, then removed. To add one, put its ID here; it must
# exist in the PLUGIN_REPO registry below.
OBSIDIAN_PLUGINS_ENABLED=(
  templater-obsidian      # templates (daily note template)
  obsidian-tasks-plugin   # tasks, recurring todos, habit-style queries
  calendar                # click a date -> daily note
  tray                    # tray icon / run in background
)

# Core plugins to keep ON. Every other known core plugin is written as disabled.
# Add "graph", "canvas", "workspaces", ... here if you start using them.
OBSIDIAN_CORE_PLUGINS_ENABLED=(
  file-explorer global-search switcher backlink outgoing-link tag-pane properties
  page-preview daily-notes note-composer command-palette slash-command editor-status
  bookmarks outline word-count file-recovery bases
)
# All core plugin IDs Obsidian knows at the time of writing (used to write explicit false).
OBSIDIAN_CORE_PLUGINS_ALL=(
  file-explorer global-search switcher graph backlink canvas outgoing-link tag-pane
  footnotes properties page-preview daily-notes templates note-composer command-palette
  slash-command editor-status bookmarks markdown-importer zk-prefixer random-note outline
  word-count slides audio-recorder workspaces file-recovery publish sync bases webviewer
)

# Registry: plugin ID -> GitHub "owner/repo". The ID is verified against the downloaded
# manifest.json, so a wrong repo here fails loudly instead of installing the wrong thing.
# Optional entries (not enabled by default) are listed so enabling one is a one-line change.
declare -A PLUGIN_REPO=(
  [templater-obsidian]="SilentVoid13/Templater"
  [obsidian-tasks-plugin]="obsidian-tasks-group/obsidian-tasks"
  [calendar]="liamcain/obsidian-calendar-plugin"
  [tray]="dragonwocky/obsidian-tray"
  # Optional (disabled by default):
  [dataview]="blacksmithgu/obsidian-dataview"
  # Kanban: the original repo is archived; community-archive/obsidian-kanban continues it.
  [obsidian-kanban]="mgmeyers/obsidian-kanban"
  # Habit tracking in plain Markdown (alternatives to Super Productivity's habits):
  [obsidian-tracker]="pyrochlore/obsidian-tracker"            # charts/streaks from daily notes
  [heatmap-calendar]="richardsl/heatmap-calendar-obsidian"    # heatmap; needs Dataview
  [quickadd]="chhoumann/quickadd"                             # fast capture
  [obsidian-excalidraw-plugin]="zsviczian/obsidian-excalidraw-plugin"
  [obsidian-linter]="platers/obsidian-linter"
  [obsidian-reminder-plugin]="uphy/obsidian-reminder"
)

# Pin a plugin to an exact release tag. Calendar: the newest tag is a 2021-era 2.0.0 beta,
# the stable line is 1.5.x. ("v" is tried automatically if the tag has no "v" prefix.)
declare -A PLUGIN_PIN=(
  [calendar]="1.5.10"
)

##################################################################################
# Inferred variables
##################################################################################
LOG_FILE="${OBSIDIAN_CURRENT_LOG_DIR}/obsidian.log"
case "${OBSIDIAN_INSTALL_METHOD}" in
  flatpak|appimage) ;;
  *) echo "Unsupported install method '${OBSIDIAN_INSTALL_METHOD}' (use flatpak or appimage)." >&2; exit 2 ;;
esac
FLATPAK_APP_DIR="${HOME_DIR}/.var/app/${OBSIDIAN_FLATPAK_ID}"
FLATPAK_OBSIDIAN_CONFIG_DIR="${FLATPAK_APP_DIR}/config/obsidian"
LEGACY_OBSIDIAN_CONFIG_DIR="${HOME_DIR}/.config/obsidian"   # AppImage / rpm profile
if [ "${OBSIDIAN_INSTALL_METHOD}" = "flatpak" ]; then
  APP_CONFIG_DIR="${FLATPAK_OBSIDIAN_CONFIG_DIR}"               # profile the running app uses
else
  APP_CONFIG_DIR="${LEGACY_OBSIDIAN_CONFIG_DIR}"
fi
OBSIDIAN_APPIMAGE_ACTUAL="${OBSIDIAN_APPIMAGE}"                 # Gear Lever may move/rename it; refreshed after integrate
ENV_D_FILE="${HOME_DIR}/.config/environment.d/obsidian-wayland.conf"
CHANGED_FILE="${OBSIDIAN_CURRENT_DOWNLOADS_DIR}/changed.txt"    # plugins updated in this run (for ntfy)
AUTOSTART_FILE="${HOME_DIR}/.config/autostart/${OBSIDIAN_FLATPAK_ID}.desktop"
SYSTEMD_USER_DIR="${HOME_DIR}/.config/systemd/user"
BLEACHBIT_CLEANER_FILE="${HOME_DIR}/.config/bleachbit/cleaners/obsidian_flatpak.xml"
VERIFY_PASS=0; VERIFY_WARN=0; VERIFY_FAIL=0

##################################################################################
# Helpers
##################################################################################
# Helpers live in separate files so every script shares tried-and-tested code.
for helper in helper_logging helper_array helper_backup helper_dnf helper_download \
              helper_mimeapps helper_run_as_user; do
  if [ ! -r "${HELPER_DIR}/${helper}.sh" ]; then
    echo "Missing helper: ${HELPER_DIR}/${helper}.sh" >&2; exit 1
  fi
  # shellcheck disable=SC1090
  source "${HELPER_DIR}/${helper}.sh"
done

# If started as root through sudo, re-run as the real user (config lives in that user's HOME).
ensure_real_user "${ORIGINAL_ARGS[@]}"
[ "$(id -u)" -ne 0 ] || log_die "Do not run as root (use a normal user; sudo is called when needed)."

# Terminal output keeps its colors; the log copy has the color codes stripped.
mkdir -p "${OBSIDIAN_CURRENT_LOG_DIR}"
exec > >(tee >(sed -u -e 's/\x1b\[[0-9;]*[A-Za-z]//g' >> "${LOG_FILE}")) 2>&1

# Getters (see GETTER_DIR). "|| echo" keeps set -e from aborting on an odd machine.
get_value() { sh "${GETTER_DIR}/$1.sh" 2>/dev/null || echo "$2"; }

# json_apply <file> <replace|merge|defaults> <json>
#   replace  : file becomes exactly <json>
#   merge    : existing keys kept, keys in <json> overwrite (script wins)
#   defaults : existing keys kept, keys in <json> only fill gaps (your value wins)
# The file is rewritten only when the content really changes. That matters because the
# vault is synced by Syncthing: needless rewrites would create sync churn and conflicts.
json_apply() {
  python3 - "$1" "$2" "$3" <<'PYEOF'
import json, os, sys, tempfile
path, mode, payload = sys.argv[1], sys.argv[2], sys.argv[3]
desired = json.loads(payload)
try:
    with open(path, encoding="utf-8") as fh:
        current = json.load(fh)
except (FileNotFoundError, json.JSONDecodeError):
    current = None
base = current if isinstance(current, dict) else {}
if mode == "merge":
    result = {**base, **desired}
elif mode == "defaults":
    result = {**desired, **base}
else:
    result = desired
if current == result:
    print("unchanged"); sys.exit(0)
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".tmp-obsidian-")
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    json.dump(result, fh, indent=2, ensure_ascii=False); fh.write("\n")
os.chmod(tmp, 0o644)
os.replace(tmp, path)
print("written")
PYEOF
}

# some_command | write_if_changed <dest> <mode>   (same idea as json_apply, for text files)
write_if_changed() {
  local dest="$1" mode="$2" tmp
  tmp="$(mktemp)"; cat > "${tmp}"
  if [ -f "${dest}" ] && cmp -s "${tmp}" "${dest}"; then
    rm -f "${tmp}"; log_info "unchanged: ${dest}"; return 0
  fi
  install -D -m "${mode}" "${tmp}" "${dest}"; rm -f "${tmp}"
  log_success "written: ${dest}"
}

# gh_api_to_file <url> <dest>: GitHub API call; an exported GH_TOKEN lifts the 60/hour limit.
gh_api_to_file() {
  local url="$1" dest="$2"
  local args=(-fsSL --proto '=https' --retry 3 --retry-delay 2 --max-time 60 -H 'Accept: application/vnd.github+json')
  [ -z "${GH_TOKEN:-}" ] || args+=(-H "Authorization: Bearer ${GH_TOKEN}")
  curl "${args[@]}" -o "${dest}" "${url}"
}

notify_ntfy() {   # fire-and-forget: a notification outage must never fail the job
  [ -n "${OBSIDIAN_NTFY_URL}" ] || return 0
  curl -fsS --max-time 15 -d "$1" "${OBSIDIAN_NTFY_URL}" >/dev/null 2>&1 || true
}

is_elf() { [ "$(head -c 4 "$1" | od -An -tx1 | tr -d ' \n')" = "7f454c46" ]; }

gl() {   # Gear Lever CLI (native binary if present, otherwise the Flatpak)
  if command -v gearlever >/dev/null 2>&1; then gearlever "$@"; else flatpak run "${GEARLEVER_ID}" "$@"; fi
}

gearlever_find_obsidian_path() {   # path of the Obsidian AppImage Gear Lever manages, if any
  local json
  json="$(gl --list-installed --json 2>/dev/null)" || return 1
  python3 - "${json}" <<'PYEOF'
import json, os, sys
try:
    for item in json.loads(sys.argv[1]).get("installed", []):
        name, path = str(item.get("name", "")), str(item.get("path", ""))
        if path and ("obsidian" in name.lower() or os.path.basename(path).lower().startswith("obsidian")):
            print(path)
            raise SystemExit(0)
except SystemExit:
    raise
except Exception:
    pass
raise SystemExit(1)
PYEOF
}

plugin_version() {  # prints the version in a plugin's manifest.json, or "none"
  python3 - "$1" <<'PYEOF' 2>/dev/null || echo none
import json, sys
print(json.load(open(sys.argv[1])).get("version", "none"))
PYEOF
}

flatpak_scope() {   # where the user already has Flathub configured: system | user
  if flatpak remotes --system --columns=name 2>/dev/null | grep -qx flathub; then echo system; else echo user; fi
}

stop_obsidian() {
  if pgrep -u "${REAL_USER}" -x obsidian >/dev/null 2>&1; then
    log_info "Obsidian is running; asking it to quit (config files must not change under it)"
    flatpak kill "${OBSIDIAN_FLATPAK_ID}" >/dev/null 2>&1 || true
    pkill -TERM -u "${REAL_USER}" -x obsidian >/dev/null 2>&1 || true
    local i
    for i in $(seq 1 20); do
      pgrep -u "${REAL_USER}" -x obsidian >/dev/null 2>&1 || return 0
      sleep 0.5
    done
    log_die "Obsidian is still running. Quit it (tray icon -> Quit) and run the script again."
  fi
}

##################################################################################
# Backup
##################################################################################
# Everything the script will change is copied first. The backup may contain
# credentials (e.g. a Remotely Save plugin data.json), so it is private (700).
backup_everything() {
  log_header "Backup -> ${OBSIDIAN_CURRENT_BACKUP_DIR}"
  mkdir -p "${OBSIDIAN_CURRENT_BACKUP_DIR}"; chmod 700 "${OBSIDIAN_CURRENT_BACKUP_DIR}"

  # 1) The vault's configuration folder (NOT the notes).
  [ -d "${OBSIDIAN_VAULT_DIR}/.obsidian" ] && \
    backup_path "${OBSIDIAN_VAULT_DIR}/.obsidian" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "vault_dot_obsidian"

  # 2) App-level state of every earlier install type.
  [ -d "${LEGACY_OBSIDIAN_CONFIG_DIR}" ] && \
    backup_path "${LEGACY_OBSIDIAN_CONFIG_DIR}" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "legacy_config_obsidian"
  [ -d "${FLATPAK_OBSIDIAN_CONFIG_DIR}" ] && \
    backup_path "${FLATPAK_OBSIDIAN_CONFIG_DIR}" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "flatpak_config_obsidian"

  # 3) Launchers, autostart entries, icons left by Gear Lever or manual installs.
  local f
  for f in "${EXISTING_DESKTOP_FILES[@]}" "${EXISTING_AUTOSTART_FILES[@]}" "${EXISTING_ICON_FILES[@]}" \
           "${HOME_DIR}/.config/mimeapps.list" "${HOME_DIR}/.local/share/applications/mimeapps.list" \
           "${BLEACHBIT_CLEANER_FILE}" "${SYSTEMD_USER_DIR}/obsidian-plugin-update.service" \
           "${SYSTEMD_USER_DIR}/obsidian-plugin-update.timer"; do
    [ -e "${f}" ] && backup_path_parents "${f}" "${OBSIDIAN_CURRENT_BACKUP_DIR}/files"
  done

  # 4) The AppImage binaries are ~100 MB and re-downloadable: record name+hash, don't copy.
  for f in "${EXISTING_APPIMAGES[@]}"; do
    backup_record "${OBSIDIAN_CURRENT_BACKUP_DIR}" "appimage_$(basename "${f}")" sha256sum "${f}"
  done

  # 5) State queries: how things looked before we touched them.
  backup_record "${OBSIDIAN_CURRENT_BACKUP_DIR}" "flatpak_info"      flatpak info "${OBSIDIAN_FLATPAK_ID}" || true
  backup_record "${OBSIDIAN_CURRENT_BACKUP_DIR}" "flatpak_overrides" flatpak override --user --show "${OBSIDIAN_FLATPAK_ID}" || true
  backup_record "${OBSIDIAN_CURRENT_BACKUP_DIR}" "mime_obsidian_scheme" xdg-mime query default x-scheme-handler/obsidian || true
  backup_record "${OBSIDIAN_CURRENT_BACKUP_DIR}" "mime_markdown"     xdg-mime query default text/markdown || true
  log_success "Backup complete."
}

##################################################################################
# Reset
##################################################################################
# Removes every OLD install and the pieces this script manages, so the new setup starts clean.
# Exceptions, on purpose:
#  - Notes are never touched.
#  - Kept plugins' data.json (your plugin settings) stays: that is your data, not setup.
#  - The Flatpak profile (window state, spellcheck choices) is kept on re-runs; only the
#    files this script owns inside it are rewritten.
#  - Files whose content is already correct are left alone (see json_apply).
detect_existing_installs() {
  mapfile -t EXISTING_APPIMAGES < <(compgen -G "${OBSIDIAN_APPIMAGES_DIR}/[Oo]bsidian*.AppImage" || true)
  mapfile -t EXISTING_DESKTOP_FILES < <(find "${HOME_DIR}/.local/share/applications" -maxdepth 1 -iname '*obsidian*.desktop' 2>/dev/null || true)
  mapfile -t EXISTING_AUTOSTART_FILES < <(find "${HOME_DIR}/.config/autostart" -maxdepth 1 -iname '*obsidian*.desktop' 2>/dev/null || true)
  mapfile -t EXISTING_ICON_FILES < <(find "${HOME_DIR}/.local/share/icons" -maxdepth 6 -type f -iname 'obsidian*' 2>/dev/null || true)
  HAS_RPM=false; HAS_SNAP=false; HAS_FLATPAK=false
  rpm -q obsidian >/dev/null 2>&1 && HAS_RPM=true
  if command -v snap >/dev/null 2>&1 && snap list obsidian >/dev/null 2>&1; then HAS_SNAP=true; fi
  flatpak info "${OBSIDIAN_FLATPAK_ID}" >/dev/null 2>&1 && HAS_FLATPAK=true
  log_info "Existing: appimage=${#EXISTING_APPIMAGES[@]} desktop=${#EXISTING_DESKTOP_FILES[@]} rpm=${HAS_RPM} snap=${HAS_SNAP} flatpak=${HAS_FLATPAK}"
}

reset_old_installs() {
  log_header "Reset old installs"
  local f
  for f in "${EXISTING_APPIMAGES[@]}" "${EXISTING_DESKTOP_FILES[@]}" "${EXISTING_AUTOSTART_FILES[@]}" "${EXISTING_ICON_FILES[@]}"; do
    log_info "removing ${f}"; rm -f -- "${f}"
  done
  [ "${HAS_RPM}" = true ]  && { log_info "removing rpm"; sudo dnf remove -y obsidian; }
  [ "${HAS_SNAP}" = true ] && { log_info "removing snap"; sudo snap remove --purge obsidian; }
  if [ "${OBSIDIAN_INSTALL_METHOD}" = "flatpak" ]; then
    # The old AppImage/rpm profile is separate from the Flatpak one; the backup has it.
    rm -rf -- "${LEGACY_OBSIDIAN_CONFIG_DIR}"
  elif [ "${HAS_FLATPAK}" = true ]; then
    log_warn "The Flatpak copy is still installed. Remove it later with: flatpak uninstall --delete-data ${OBSIDIAN_FLATPAK_ID}"
  fi
  command -v update-desktop-database >/dev/null 2>&1 && update-desktop-database "${HOME_DIR}/.local/share/applications" 2>/dev/null || true
  log_warn "If Gear Lever still lists an Obsidian entry, remove it there once (it only tracked the deleted file)."
}

reset_vault_config() {
  # Removes plugin folders that are not in OBSIDIAN_PLUGINS_ENABLED. The backup has them.
  local obs="${OBSIDIAN_VAULT_DIR}/.obsidian" d id
  shopt -s nullglob
  for d in "${obs}"/plugins/*/; do
    id="$(basename "${d}")"
    if ! array_contains "${id}" "${OBSIDIAN_PLUGINS_ENABLED[@]}"; then
      log_info "removing plugin not in the keep-list: ${id}"; rm -rf -- "${d}"
    fi
  done
  shopt -u nullglob
}

##################################################################################
# Security
##################################################################################
# Flatpak sandbox hardening. The Flathub build ships with network, ssh-auth and your whole
# home folder. We reset any old override and grant the minimum.
apply_sandbox() {
  log_header "Flatpak sandbox permissions"
  local opts=(
    --nofilesystem=home --nofilesystem=/media --nofilesystem=/mnt --nofilesystem=/run/media
    "--filesystem=${OBSIDIAN_VAULT_DIR}"
    --nosocket=ssh-auth                              # only the obsidian-git plugin needs it
    --talk-name=org.kde.StatusNotifierWatcher        # lets the tray icon appear in Plasma
    "--env=OBSIDIAN_DISABLE_GPU=${OBSIDIAN_DISABLE_GPU}"
  )
  local d; for d in "${OBSIDIAN_READONLY_DIRS[@]}"; do opts+=("--filesystem=${d}:ro"); done
  if [ "${OBSIDIAN_USE_WAYLAND}" = "1" ]; then opts+=(--socket=wayland --env=OBSIDIAN_USE_WAYLAND=1); else opts+=(--env=OBSIDIAN_USE_WAYLAND=0); fi
  if [ "${OBSIDIAN_NETWORK_ACCESS}" = "on" ]; then opts+=(--share=network); else opts+=(--unshare=network); fi
  flatpak override --user --reset "${OBSIDIAN_FLATPAK_ID}"
  flatpak override --user "${opts[@]}" "${OBSIDIAN_FLATPAK_ID}"
  log_success "Sandbox overrides applied: $(flatpak override --user --show "${OBSIDIAN_FLATPAK_ID}" | tr '\n' ' ')"
}

##################################################################################
# Main setup
##################################################################################
preflight() {
  log_header "Preflight"
  require_fedora
  [ -d "${OBSIDIAN_VAULT_DIR}" ] || log_die "Vault folder not found: ${OBSIDIAN_VAULT_DIR} (it must exist before this script runs)."
  [ -w "${OBSIDIAN_VAULT_DIR}" ] || log_die "Vault folder is not writable: ${OBSIDIAN_VAULT_DIR}"
  OBSIDIAN_VAULT_DIR="$(readlink -f "${OBSIDIAN_VAULT_DIR}")"   # Flatpak needs the real path

  local id
  for id in "${OBSIDIAN_PLUGINS_ENABLED[@]}"; do
    [ -n "${PLUGIN_REPO[${id}]:-}" ] || log_die "Plugin '${id}' is not in the PLUGIN_REPO registry."
  done
  for id in "${OBSIDIAN_CORE_PLUGINS_ENABLED[@]}"; do
    array_contains "${id}" "${OBSIDIAN_CORE_PLUGINS_ALL[@]}" || log_die "Unknown core plugin '${id}'."
  done

  DESKTOP="$(get_value get_desktop_env unknown)"
  RAM_PROFILE="$(get_value get_ram_profile unknown)"
  GPU_TIER="$(get_value get_gpu_tier unknown)"
  # Old/weak iGPUs run Chromium more reliably (and with less RAM) on software rendering.
  OBSIDIAN_DISABLE_GPU=0; [ "${GPU_TIER}" = "low" ] && OBSIDIAN_DISABLE_GPU=1
  log_info "desktop=${DESKTOP} ram_profile=${RAM_PROFILE} gpu_tier=${GPU_TIER} disable_gpu=${OBSIDIAN_DISABLE_GPU}"
  case "${DESKTOP}" in
    kde*|plasma*|lxqt*|cosmic*|hyprland*) ;;
    gnome*) log_warn "GNOME has no tray by default: install the AppIndicator/KStatusNotifierItem extension." ;;
    *)      log_warn "Desktop '${DESKTOP}': make sure a StatusNotifier-capable tray is running." ;;
  esac
}

# Package installs happen only in a real setup run, never in --verify-setup.
install_prereqs() {
  dnf_install_packages curl python3 flatpak
  if [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ]; then
    # Type-2 AppImages need libfuse2 to mount themselves.
    if [ -n "$(dnf_available_names fuse-libs 2>/dev/null || true)" ]; then dnf_install_packages fuse-libs
    else log_warn "fuse-libs not found in the repos; the AppImage may need --appimage-extract-and-run."; fi
  fi
}

install_flatpak_app() {
  log_header "Install Obsidian (Flatpak)"
  local scope; scope="$(flatpak_scope)"
  if [ "${scope}" = "user" ]; then
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
  fi
  if flatpak info "${OBSIDIAN_FLATPAK_ID}" >/dev/null 2>&1; then
    log_info "Already installed; updating."
    if [ "${scope}" = "system" ]; then sudo flatpak update --system -y "${OBSIDIAN_FLATPAK_ID}"; else flatpak update --user -y "${OBSIDIAN_FLATPAK_ID}"; fi
  else
    if [ "${scope}" = "system" ]; then sudo flatpak install --system -y flathub "${OBSIDIAN_FLATPAK_ID}"; else flatpak install --user -y flathub "${OBSIDIAN_FLATPAK_ID}"; fi
  fi
}

install_gearlever_if_needed() {
  if command -v gearlever >/dev/null 2>&1 || flatpak info "${GEARLEVER_ID}" >/dev/null 2>&1; then return 0; fi
  log_info "Installing Gear Lever (needed for the AppImage method)"
  if [ "$(flatpak_scope)" = "system" ]; then
    sudo flatpak install --system -y flathub "${GEARLEVER_ID}"
  else
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    flatpak install --user -y flathub "${GEARLEVER_ID}"
  fi
}

# Picks the plain x86_64/aarch64 AppImage from a release JSON; prints version, name, url, sha256.
select_appimage_asset() {
  python3 - "$1" "$(uname -m)" <<'PYEOF'
import json, re, sys
data = json.load(open(sys.argv[1], encoding="utf-8")); arch = sys.argv[2]
version = data.get("tag_name", "").lstrip("v")
assets = data.get("assets", [])
if arch == "x86_64":
    cand = [a for a in assets if re.fullmatch(r"Obsidian-[0-9][^/]*\.AppImage", a.get("name", "")) and not re.search(r"arm|aarch64", a.get("name", ""), re.I)]
elif arch == "aarch64":
    cand = [a for a in assets if re.fullmatch(r"Obsidian-[0-9][^/]*(?:arm64|aarch64)[^/]*\.AppImage", a.get("name", ""), re.I)]
else:
    cand = []
if not version or len(cand) != 1:
    raise SystemExit("expected exactly one AppImage asset for " + arch + ", found " + str(len(cand)))
a = cand[0]; d = a.get("digest") or ""
print(version); print(a["name"]); print(a["browser_download_url"]); print(d.split(":", 1)[1] if d.startswith("sha256:") else "")
PYEOF
}

install_appimage_app() {
  log_header "Install Obsidian (AppImage + Gear Lever)"
  install_gearlever_if_needed
  local work="${OBSIDIAN_CURRENT_DOWNLOADS_DIR}/appimage" meta version name url digest actual
  mkdir -p "${work}" "${OBSIDIAN_APPIMAGES_DIR}"
  gh_api_to_file "https://api.github.com/repos/${OBSIDIAN_APPIMAGE_REPO}/releases/latest" "${work}/release.json" \
    || log_die "Cannot read the latest Obsidian release (rate limit? export GH_TOKEN)."
  meta="$(select_appimage_asset "${work}/release.json")" || log_die "Could not identify the official AppImage asset."
  { read -r version; read -r name; read -r url; read -r digest; } <<< "${meta}"
  case "${url}" in
    https://github.com/${OBSIDIAN_APPIMAGE_REPO}/releases/download/*) ;;
    *) log_die "Unexpected download URL: ${url}" ;;
  esac
  # No published digest = nothing to verify against = no install (use the Flatpak instead).
  [ -n "${digest}" ] || log_die "GitHub published no SHA-256 for ${name}; refusing an unverifiable download."
  log_info "Obsidian ${version}: ${name}"
  download_file "${url}" "${work}/${name}"
  actual="$(sha256sum "${work}/${name}" | cut -d' ' -f1)"
  [ "${actual}" = "${digest}" ] || log_die "SHA-256 mismatch for ${name} (expected ${digest}, got ${actual})"
  log_success "SHA-256 verified"
  scan_downloaded_file "${work}/${name}" || log_die "${name} failed the ClamAV scan"
  is_elf "${work}/${name}" || log_die "${name} is not an ELF binary"
  install -m 755 "${work}/${name}" "${OBSIDIAN_APPIMAGE}.new"
  mv -f "${OBSIDIAN_APPIMAGE}.new" "${OBSIDIAN_APPIMAGE}"

  # Integrate, then ask Gear Lever where it put the file (it may move/rename it).
  local help_text; help_text="$(gl --help 2>&1 || true)"
  if grep -q -- '--integrate' <<< "${help_text}"; then
    gl --integrate "${OBSIDIAN_APPIMAGE}" || log_warn "Gear Lever --integrate failed; integrate it once in the GUI."
  else
    log_warn "This Gear Lever has no --integrate; update it or integrate manually."
  fi
  OBSIDIAN_APPIMAGE_ACTUAL="$(gearlever_find_obsidian_path || true)"
  [ -n "${OBSIDIAN_APPIMAGE_ACTUAL}" ] || OBSIDIAN_APPIMAGE_ACTUAL="${OBSIDIAN_APPIMAGE}"
  log_info "AppImage path: ${OBSIDIAN_APPIMAGE_ACTUAL}"

  # The step you used to do by hand ("Update Management"): GitHub source + file pattern.
  if grep -q -- '--set-update-source' <<< "${help_text}"; then
    if gl --set-update-source "${OBSIDIAN_APPIMAGE_ACTUAL}" --manager GithubUpdater \
         "repo=${OBSIDIAN_APPIMAGE_REPO}" "repo_filename=${GEARLEVER_REPO_FILENAME}" "allow_prereleases=0"; then
      log_success "Gear Lever update source set (${OBSIDIAN_APPIMAGE_REPO} / ${GEARLEVER_REPO_FILENAME})"
    else
      log_warn "set-update-source failed. In Gear Lever > Obsidian > Update Management enter: ${OBSIDIAN_APPIMAGE_REPO} and ${GEARLEVER_REPO_FILENAME}"
    fi
  else
    log_warn "This Gear Lever has no --set-update-source. In Update Management enter: ${OBSIDIAN_APPIMAGE_REPO} and ${GEARLEVER_REPO_FILENAME}"
  fi
}

# AppImage method: ELECTRON_OZONE_PLATFORM_HINT=auto = native Wayland. It applies to every Electron
# app of the user session and takes effect at the next login. (Flatpak uses OBSIDIAN_USE_WAYLAND.)
configure_wayland_env() {
  [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ] || return 0
  if [ "${OBSIDIAN_USE_WAYLAND}" = "1" ]; then
    write_if_changed "${ENV_D_FILE}" 644 <<EOF
# Native Wayland for Electron apps (written by obsidian.sh)
ELECTRON_OZONE_PLATFORM_HINT=auto
EOF
  else
    rm -f -- "${ENV_D_FILE}"
  fi
}

# App-level registry: tells Obsidian which vault to open. A new random vault ID is created
# only when this vault path is not registered yet (the ID keys per-vault browser state).
configure_app_registry() {
  log_header "App registry (obsidian.json)"
  python3 - "${APP_CONFIG_DIR}/obsidian.json" "${OBSIDIAN_VAULT_DIR}" "${OBSIDIAN_WINDOW_FRAME}" <<'PYEOF'
import json, os, secrets, sys, time
path, vault, frame = sys.argv[1:4]
vault_id = None
try:
    with open(path, encoding="utf-8") as fh:
        for vid, meta in json.load(fh).get("vaults", {}).items():
            if meta.get("path") == vault:
                vault_id = vid
except (FileNotFoundError, json.JSONDecodeError):
    pass
vault_id = vault_id or secrets.token_hex(8)
data = {
    "vaults": {vault_id: {"path": vault, "ts": int(time.time() * 1000), "open": True}},
    "frame": frame,
    "updateDisabled": True,   # undocumented key (from memory): harmless if ignored; also switch it off in Settings > About
}
os.makedirs(os.path.dirname(path), exist_ok=True)
with open(path, "w", encoding="utf-8") as fh:
    json.dump(data, fh, separators=(",", ":"))
os.chmod(path, 0o644)
print("vault id:", vault_id)
PYEOF
}

configure_vault() {
  log_header "Vault configuration (.obsidian)"
  local obs="${OBSIDIAN_VAULT_DIR}/.obsidian" id first=1 core="{" r

  for id in "${OBSIDIAN_CORE_PLUGINS_ALL[@]}"; do
    [ "${first}" -eq 1 ] || core+=","
    first=0
    if array_contains "${id}" "${OBSIDIAN_CORE_PLUGINS_ENABLED[@]}"; then core+="\"${id}\":true"; else core+="\"${id}\":false"; fi
  done
  core+="}"
  r="$(json_apply "${obs}/core-plugins.json" replace "${core}")"; log_info "core-plugins.json: ${r}"

  local community
  community="$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "${OBSIDIAN_PLUGINS_ENABLED[@]}")"
  r="$(json_apply "${obs}/community-plugins.json" replace "${community}")"; log_info "community-plugins.json: ${r}"

  # Opinionated app settings (script wins). Your other keys in app.json are preserved.
  local links='{"useMarkdownLinks":false,"newLinkFormat":"shortest"}'
  [ "${OBSIDIAN_PORTABLE_LINKS}" = "true" ] && links='{"useMarkdownLinks":true,"newLinkFormat":"relative"}'
  r="$(json_apply "${obs}/app.json" merge "{\"alwaysUpdateLinks\":true,\"trashOption\":\"local\"}")"; log_info "app.json (policy): ${r}"
  r="$(json_apply "${obs}/app.json" merge "${links}")";                                              log_info "app.json (links): ${r}"
  # Only fills gaps; your own choices win.
  r="$(json_apply "${obs}/app.json" defaults '{"showLineNumber":true,"readableLineLength":false,"strictLineBreaks":false}')"; log_info "app.json (defaults): ${r}"
  r="$(json_apply "${obs}/appearance.json" defaults '{"theme":"obsidian","baseFontSizeAction":true,"textFontFamily":"NotoSans Nerd Font","monospaceFontFamily":"NotoMono Nerd Font Mono","baseFontSize":14,"showRibbon":true}')"
  log_info "appearance.json: ${r}"
}

# fetch_plugin <id>: download the release files, verify, scan, install if changed.
# Never touches data.json (your plugin settings).
fetch_plugin() {
  local id="$1" repo="${PLUGIN_REPO[$1]}" pin="${PLUGIN_PIN[$1]:-}"
  local work="${OBSIDIAN_CURRENT_DOWNLOADS_DIR}/${id}" dest="${OBSIDIAN_VAULT_DIR}/.obsidian/plugins/${id}"
  local api="${work}/release.json" base="https://api.github.com/repos/${repo}/releases"
  local name url digest actual tag listing
  mkdir -p "${work}"
  if [ -n "${pin}" ]; then
    gh_api_to_file "${base}/tags/${pin}" "${api}" || gh_api_to_file "${base}/tags/v${pin}" "${api}" \
      || log_die "${id}: pinned tag '${pin}' not found in ${repo} (edit PLUGIN_PIN)"
  else
    gh_api_to_file "${base}/latest" "${api}" \
      || log_die "${id}: cannot read the latest release of ${repo} (rate limit? export GH_TOKEN)"
  fi
  tag="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("tag_name",""))' "${api}")"
  if [ -z "${pin}" ] && printf '%s' "${tag}" | grep -qiE '(alpha|beta|rc)[.0-9-]*$'; then
    log_die "${id}: latest release '${tag}' is a pre-release; add the plugin to PLUGIN_PIN"
  fi

  listing="$(python3 - "${api}" <<'PYEOF'
import json, sys
for a in json.load(open(sys.argv[1])).get("assets", []):
    if a["name"] in ("main.js", "manifest.json", "styles.css"):
        print("%s|%s|%s" % (a["name"], a["browser_download_url"], a.get("digest") or ""))
PYEOF
)"
  while IFS='|' read -r name url digest; do
    [ -n "${name}" ] || continue
    download_file "${url}" "${work}/${name}"
    actual="$(sha256sum "${work}/${name}" | cut -d' ' -f1)"
    if [ -n "${digest}" ]; then
      [ "${digest#sha256:}" = "${actual}" ] || log_die "${id}/${name}: SHA-256 mismatch (expected ${digest#sha256:}, got ${actual})"
    else
      log_warn "${id}/${name}: release publishes no digest; recorded sha256 ${actual}"
    fi
    scan_downloaded_file "${work}/${name}" || log_die "${id}/${name}: failed the ClamAV scan"
  done <<< "${listing}"

  [ -f "${work}/main.js" ] && [ -f "${work}/manifest.json" ] || log_die "${id}: release ${tag:-?} lacks main.js/manifest.json"
  local mid; mid="$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "${work}/manifest.json")"
  [ "${mid}" = "${id}" ] || log_die "${id}: manifest id is '${mid}' (wrong repo in registry?)"

  local before after f changed=0
  before="$(plugin_version "${dest}/manifest.json")"
  install -d -m 755 "${dest}"
  for f in main.js manifest.json styles.css; do
    [ -f "${work}/${f}" ] || continue
    if ! cmp -s "${work}/${f}" "${dest}/${f}" 2>/dev/null; then install -m 644 "${work}/${f}" "${dest}/${f}"; changed=1; fi
  done
  after="$(plugin_version "${dest}/manifest.json")"
  if [ "${changed}" -eq 1 ]; then
    log_success "${id}: ${before} -> ${after}"
    echo "${id} ${before}->${after}" >> "${CHANGED_FILE}"
  else
    log_info "${id}: up to date (${after})"
  fi
}

install_plugins() {
  log_header "Community plugins"
  mkdir -p "${OBSIDIAN_CURRENT_DOWNLOADS_DIR}"
  local id; for id in "${OBSIDIAN_PLUGINS_ENABLED[@]}"; do fetch_plugin "${id}"; done
}

configure_plugin_settings() {
  log_header "Plugin settings"
  local base="${OBSIDIAN_VAULT_DIR}/.obsidian/plugins" r
  if array_contains tray "${OBSIDIAN_PLUGINS_ENABLED[@]}"; then
    # launchOnStartup uses Electron's login-item API, which does nothing on Linux; the XDG
    # autostart entry below does the real work, so the plugin's own toggle is forced off.
    r="$(json_apply "${base}/tray/data.json" merge '{"launchOnStartup":false,"hideOnLaunch":true,"runInBackground":true,"createTrayIcon":true}')"
    log_info "tray (enforced): ${r}"
    r="$(json_apply "${base}/tray/data.json" defaults '{"hideTaskbarIcon":false,"trayIconTooltip":"{{vault}} | Obsidian","toggleWindowFocusHotkey":"CmdOrCtrl+Shift+Tab","quickNoteLocation":"Quick Notes","quickNoteDateFormat":"YYYY-MM-DD_HH-mm-ss","quickNoteHotkey":"CmdOrCtrl+Shift+Q"}')"
    log_info "tray (defaults): ${r}"
  fi
  if array_contains templater-obsidian "${OBSIDIAN_PLUGINS_ENABLED[@]}" && [ -f "${base}/templater-obsidian/data.json" ]; then
    # Shell commands from templates stay off (Templater runs them on the host shell).
    r="$(json_apply "${base}/templater-obsidian/data.json" merge '{"enable_system_commands":false}')"
    log_info "templater (enforced): ${r}"
  fi
}

configure_autostart() {
  log_header "Tray autostart"
  local want=false
  case "${OBSIDIAN_AUTOSTART}" in
    yes) want=true ;;
    no)  want=false ;;
    *)   [ "${RAM_PROFILE}" != "low" ] && want=true ;;
  esac
  array_contains tray "${OBSIDIAN_PLUGINS_ENABLED[@]}" || want=false   # no tray plugin = a window would pop up
  local exec_line="flatpak run ${OBSIDIAN_FLATPAK_ID}"
  [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ] && exec_line="\"${OBSIDIAN_APPIMAGE_ACTUAL}\""
  if [ "${want}" = true ]; then
    # X-KDE-autostart-after=panel waits for Plasma's panel so the tray exists. The Tray
    # plugin's "hide on launch" then keeps the window hidden.
    write_if_changed "${AUTOSTART_FILE}" 644 <<EOF
[Desktop Entry]
Type=Application
Name=Obsidian (tray)
Exec=${exec_line}
Icon=obsidian
X-KDE-autostart-after=panel
X-GNOME-Autostart-Delay=5
StartupNotify=false
EOF
  else
    rm -f -- "${AUTOSTART_FILE}"; log_info "Autostart disabled (setting=${OBSIDIAN_AUTOSTART}, ram=${RAM_PROFILE})."
  fi
}

configure_mime() {
  log_header "MIME handlers"
  local desktop_id="${OBSIDIAN_FLATPAK_ID}.desktop" found
  if [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ]; then
    found="$(find "${HOME_DIR}/.local/share/applications" -maxdepth 1 -iname '*obsidian*.desktop' 2>/dev/null | head -n1 || true)"
    [ -n "${found}" ] || { log_warn "No Gear Lever launcher found; skipping MIME setup."; return 0; }
    desktop_id="$(basename "${found}")"
  fi
  mimeapps_set_default "${desktop_id}" x-scheme-handler/obsidian
  # The Flathub desktop file also claims text/markdown. Keep .md files in your editor.
  if [ "$(xdg-mime query default text/markdown 2>/dev/null)" = "${desktop_id}" ]; then
    mimeapps_forget text/markdown
    log_warn "Obsidian had become the default for .md files; cleared it. Pick your editor for text/markdown if prompted."
  fi
}

configure_bleachbit() {
  log_header "BleachBit cleaner"
  if ! command -v bleachbit >/dev/null 2>&1 && ! rpm_is_installed bleachbit; then
    log_info "BleachBit not installed; skipping."; return 0
  fi
  # Caches only. NEVER add the config folder itself: it holds the vault registry and settings.
  local c="~/.var/app/${OBSIDIAN_FLATPAK_ID}/config/obsidian"
  [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ] && c="~/.config/obsidian"
  write_if_changed "${BLEACHBIT_CLEANER_FILE}" 644 <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<cleaner id="obsidian_flatpak" os="linux">
  <label>Obsidian (Flatpak)</label>
  <description>Browser-engine caches of the Obsidian Flatpak (vault and settings are not touched)</description>
  <option id="cache">
    <label>Caches</label>
    <description>Delete regenerable caches</description>
    <action command="delete" search="walk.all" path="~/.var/app/${OBSIDIAN_FLATPAK_ID}/cache"/>
    <action command="delete" search="walk.all" path="${c}/Cache"/>
    <action command="delete" search="walk.all" path="${c}/Code Cache"/>
    <action command="delete" search="walk.all" path="${c}/GPUCache"/>
    <action command="delete" search="walk.all" path="${c}/DawnGraphiteCache"/>
    <action command="delete" search="walk.all" path="${c}/DawnWebGPUCache"/>
  </option>
</cleaner>
EOF
}

# The sandbox has no network, so plugin updates run on the host from a user timer. The
# service is sandboxed itself: it may write only the vault's .obsidian and the script-data folder.
configure_update_timer() {
  log_header "Plugin update timer (systemd --user)"
  local ntfy_env_line=""
  [ -z "${OBSIDIAN_NTFY_URL}" ] || ntfy_env_line="Environment=OBSIDIAN_NTFY_URL=${OBSIDIAN_NTFY_URL}"
  write_if_changed "${SYSTEMD_USER_DIR}/obsidian-plugin-update.service" 644 <<EOF
[Unit]
Description=Update Obsidian community plugins in the managed vault

[Service]
Type=oneshot
ExecStart=/usr/bin/bash ${OBSIDIAN_SCRIPT_PATH} --update-plugins --real-user ${REAL_USER} --vault-dir ${OBSIDIAN_VAULT_DIR}
${ntfy_env_line}
NoNewPrivileges=true
PrivateTmp=true
PrivateDevices=true
ProtectSystem=strict
ProtectHome=read-only
ReadWritePaths=${OBSIDIAN_VAULT_DIR}/.obsidian ${SCRIPT_DATA}
ProtectKernelTunables=true
ProtectKernelModules=true
ProtectControlGroups=true
RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6
RestrictSUIDSGID=true
LockPersonality=true
EOF
  write_if_changed "${SYSTEMD_USER_DIR}/obsidian-plugin-update.timer" 644 <<EOF
[Unit]
Description=Weekly Obsidian plugin update

[Timer]
OnCalendar=${OBSIDIAN_PLUGIN_UPDATE_SCHEDULE}
Persistent=true
RandomizedDelaySec=1h

[Install]
WantedBy=timers.target
EOF
  systemctl --user daemon-reload || log_warn "systemctl --user not available (no user session?)."
  systemctl --user enable --now obsidian-plugin-update.timer || log_warn "Could not enable the timer; run: systemctl --user enable --now obsidian-plugin-update.timer"
}

##################################################################################
# Audit and config-only backup (read-only / no installs)
##################################################################################
audit_vault() {
  [ -d "${OBSIDIAN_VAULT_DIR}/.obsidian" ] || log_die "No .obsidian folder in ${OBSIDIAN_VAULT_DIR}"
  python3 - "${OBSIDIAN_VAULT_DIR}" <<'PYEOF'
import json, pathlib, sys
conf = pathlib.Path(sys.argv[1]) / ".obsidian"
def load(name):
    try:
        return json.loads((conf / name).read_text(encoding="utf-8"))
    except Exception as exc:
        print("%s: unreadable (%s)" % (name, exc)); return None
core = load("core-plugins.json")
if isinstance(core, dict):
    print("Core plugins enabled:", ", ".join(sorted(k for k, v in core.items() if v is True)) or "none")
elif isinstance(core, list):
    print("Core plugins enabled:", ", ".join(sorted(map(str, core))))
enabled = set(load("community-plugins.json") or [])
print("\nCommunity plugin folders (E = listed as enabled):")
for d in sorted(p for p in (conf / "plugins").glob("*") if p.is_dir()):
    try:
        m = json.loads((d / "manifest.json").read_text(encoding="utf-8"))
        print("  [%s] %-28s v%-10s by %s" % ("E" if d.name in enabled else " ", d.name, m.get("version", "?"), m.get("author", "?")))
    except Exception:
        print("  [%s] %-28s (no readable manifest)" % ("E" if d.name in enabled else " ", d.name))
print("\nRead-only report: nothing was changed.")
PYEOF
}

# tar.gz of ONLY the vault's .obsidian folder (private permissions: it can hold plugin tokens).
backup_vault_config() {
  [ -d "${OBSIDIAN_VAULT_DIR}/.obsidian" ] || log_die "No .obsidian folder in ${OBSIDIAN_VAULT_DIR}"
  mkdir -p "${OBSIDIAN_CURRENT_BACKUP_DIR}"; chmod 700 "${OBSIDIAN_CURRENT_BACKUP_DIR}"
  local archive="${OBSIDIAN_CURRENT_BACKUP_DIR}/vault-dot-obsidian_${FILENAME_TIMESTAMP}.tar.gz"
  tar -C "${OBSIDIAN_VAULT_DIR}" -czf "${archive}" .obsidian
  chmod 600 "${archive}"
  log_success "Config backup: ${archive}"
  log_warn "It may contain credentials (e.g. Remotely Save). Keep it private."
}

##################################################################################
# Verification
##################################################################################
v_ok()   { VERIFY_PASS=$((VERIFY_PASS + 1)); log_success "PASS  $*"; }
v_warn() { VERIFY_WARN=$((VERIFY_WARN + 1)); log_warn    "WARN  $*"; }
v_fail() { VERIFY_FAIL=$((VERIFY_FAIL + 1)); log_error   "FAIL  $*"; }

verify_appimage_method() {
  local app tmp meta digest
  app="$(gearlever_find_obsidian_path 2>/dev/null || true)"; [ -n "${app}" ] || app="${OBSIDIAN_APPIMAGE}"
  if [ -x "${app}" ]; then v_ok "AppImage present: ${app}"; else v_fail "AppImage missing or not executable: ${app}"; fi
  if gl --list-installed 2>/dev/null | grep -qi obsidian; then v_ok "Gear Lever lists Obsidian"; else v_warn "Gear Lever does not list Obsidian"; fi
  if [ "${OBSIDIAN_USE_WAYLAND}" = "1" ]; then
    grep -q '^ELECTRON_OZONE_PLATFORM_HINT=auto$' "${ENV_D_FILE}" 2>/dev/null && v_ok "Wayland drop-in present" || v_fail "Wayland drop-in missing"
  fi
  # Live comparison with the published digest; warning only so verification works offline.
  tmp="$(mktemp)"
  if [ -f "${app}" ] && gh_api_to_file "https://api.github.com/repos/${OBSIDIAN_APPIMAGE_REPO}/releases/latest" "${tmp}" 2>/dev/null \
     && meta="$(select_appimage_asset "${tmp}" 2>/dev/null)"; then
    digest="$(sed -n '4p' <<< "${meta}")"
    if [ -n "${digest}" ] && [ "$(sha256sum "${app}" | cut -d' ' -f1)" = "${digest}" ]; then v_ok "AppImage matches the latest published digest"
    else v_warn "AppImage differs from the latest release (an update may be pending)"; fi
  else v_warn "Could not compare with the latest release (offline or rate limited)"; fi
  rm -f "${tmp}"
}

verify_setup() {
  log_header "Verification"
  local obs="${OBSIDIAN_VAULT_DIR}/.obsidian" id f ov

  [ -d "${OBSIDIAN_VAULT_DIR}" ] && v_ok "vault exists" || v_fail "vault missing: ${OBSIDIAN_VAULT_DIR}"

  for f in core-plugins.json community-plugins.json app.json appearance.json; do
    if python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${obs}/${f}" 2>/dev/null; then v_ok "${f} is valid JSON"; else v_fail "${f} missing or invalid"; fi
  done

  local listed; listed="$(python3 -c 'import json,sys; print(" ".join(json.load(open(sys.argv[1]))))' "${obs}/community-plugins.json" 2>/dev/null || true)"
  [ "${listed}" = "${OBSIDIAN_PLUGINS_ENABLED[*]}" ] && v_ok "community-plugins.json matches the keep-list" || v_fail "community-plugins.json differs from the keep-list (${listed})"

  for id in "${OBSIDIAN_PLUGINS_ENABLED[@]}"; do
    if [ -f "${obs}/plugins/${id}/main.js" ] && [ -f "${obs}/plugins/${id}/manifest.json" ]; then
      v_ok "plugin ${id} installed ($(plugin_version "${obs}/plugins/${id}/manifest.json"))"
    else v_fail "plugin ${id} files missing"; fi
  done
  for f in "${obs}"/plugins/*/; do
    [ -d "${f}" ] || continue
    id="$(basename "${f}")"
    array_contains "${id}" "${OBSIDIAN_PLUGINS_ENABLED[@]}" || v_warn "unmanaged plugin folder present: ${id}"
  done

  # Templater: folder templates must point at real files.
  if [ -f "${obs}/plugins/templater-obsidian/data.json" ]; then
    local t
    while IFS= read -r t; do
      [ -z "${t}" ] && continue
      if [ -f "${OBSIDIAN_VAULT_DIR}/${t}" ]; then v_ok "Templater folder template exists: ${t}"
      else v_warn "Templater folder template NOT found in the vault: '${t}' (check the file name, e.g. a doubled .md.md)"; fi
    done < <(python3 -c 'import json,sys
for ft in json.load(open(sys.argv[1])).get("folder_templates", []): print(ft.get("template",""))' "${obs}/plugins/templater-obsidian/data.json" 2>/dev/null || true)
  fi

  if [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ]; then
    verify_appimage_method
  elif flatpak info "${OBSIDIAN_FLATPAK_ID}" >/dev/null 2>&1; then
    v_ok "Flatpak installed"
    ov="$(flatpak override --user --show "${OBSIDIAN_FLATPAK_ID}" 2>/dev/null || true)"
    if [ "${OBSIDIAN_NETWORK_ACCESS}" = "off" ]; then
      echo "${ov}" | grep -q '!network' && v_ok "network disabled" || v_fail "network is NOT disabled"
    fi
    echo "${ov}" | grep -q '!home' && v_ok "home folder hidden from sandbox" || v_fail "home folder still exposed"
    echo "${ov}" | grep -qF "${OBSIDIAN_VAULT_DIR}" && v_ok "vault path granted" || v_fail "vault path not granted"
  else v_fail "Flatpak ${OBSIDIAN_FLATPAK_ID} not installed"; fi

  if grep -qF "\"${OBSIDIAN_VAULT_DIR}\"" "${APP_CONFIG_DIR}/obsidian.json" 2>/dev/null || grep -qF "${OBSIDIAN_VAULT_DIR}" "${APP_CONFIG_DIR}/obsidian.json" 2>/dev/null; then
    v_ok "vault registered in obsidian.json"; else v_fail "vault not registered in obsidian.json"; fi

  [ -e "${AUTOSTART_FILE}" ] && v_ok "autostart entry present" || v_warn "no autostart entry (expected on low-RAM machines or with autostart=no)"
  local scheme_handler md_handler
  scheme_handler="$(xdg-mime query default x-scheme-handler/obsidian 2>/dev/null || true)"
  md_handler="$(xdg-mime query default text/markdown 2>/dev/null || true)"
  case "${scheme_handler}" in *bsidian*) v_ok "obsidian:// handled by ${scheme_handler}" ;; *) v_warn "obsidian:// handler is '${scheme_handler}'" ;; esac
  case "${md_handler}" in *bsidian*) v_fail "Obsidian is the default for text/markdown" ;; *) v_ok ".md files not hijacked by Obsidian" ;; esac
  systemctl --user is-enabled obsidian-plugin-update.timer >/dev/null 2>&1 && v_ok "plugin update timer enabled" || v_warn "plugin update timer not enabled"
  if [ "${OBSIDIAN_INSTALL_METHOD}" = "flatpak" ]; then
    ls "${OBSIDIAN_APPIMAGES_DIR}"/[Oo]bsidian*.AppImage >/dev/null 2>&1 && v_warn "an Obsidian AppImage is still present" || v_ok "no leftover AppImage"
  fi

  log_info "Verification: ${VERIFY_PASS} passed, ${VERIFY_WARN} warnings, ${VERIFY_FAIL} failed."
  [ "${VERIFY_FAIL}" -eq 0 ]
}

##################################################################################
# Run
##################################################################################
case "${RUN_MODE}" in
  audit)
    audit_vault ;;
  backup-vault)
    backup_vault_config ;;
  verify)
    preflight; verify_setup ;;
  update-plugins)
    require_fedora
    [ -d "${OBSIDIAN_VAULT_DIR}/.obsidian" ] || log_die "No .obsidian folder in ${OBSIDIAN_VAULT_DIR}"
    mkdir -p "${OBSIDIAN_CURRENT_DOWNLOADS_DIR}"
    # Subshell: log_die exits only the subshell, so we can still send the failure notification.
    if ( install_plugins ); then
      if [ -s "${CHANGED_FILE}" ]; then notify_ntfy "Obsidian plugins updated: $(tr '\n' ';' < "${CHANGED_FILE}")"; fi
    else
      notify_ntfy "Obsidian plugin update FAILED on $(hostname -s); see ${LOG_FILE}"
      exit 1
    fi ;;
  setup)
    preflight
    install_prereqs
    detect_existing_installs
    stop_obsidian
    backup_everything
    reset_old_installs
    reset_vault_config
    if [ "${OBSIDIAN_INSTALL_METHOD}" = "flatpak" ]; then
      install_flatpak_app
      apply_sandbox
    else
      install_appimage_app
      configure_wayland_env
    fi
    configure_app_registry
    configure_vault
    install_plugins
    configure_plugin_settings
    configure_autostart
    configure_mime
    configure_bleachbit
    configure_update_timer
    verify_setup || log_warn "Verification reported failures; see above."
    log_header "Next steps"
    log_info "1) Launch Obsidian once. Click 'Turn on community plugins' (this switch is stored per device, not in the vault)."
    log_info "2) Syncthing: follow the ordered steps in the Notes at the bottom of this script (create .stignore BEFORE adding the folder)."
    log_info "3) Log file: ${LOG_FILE}; backup: ${OBSIDIAN_CURRENT_BACKUP_DIR} (delete it once you are happy; it may contain old plugin credentials)."
    [ "${OBSIDIAN_INSTALL_METHOD}" = "appimage" ] && log_info "4) Log out and in once so the Wayland environment.d drop-in applies."
    ;;
esac

##################################################################################
# Notes
##################################################################################
# * Methods: --install-method flatpak (default) or appimage. The AppImage path exists because
#   some people need plugins that launch host programs, which the sandbox blocks. Both paths
#   share the vault, plugin and autostart logic. Gear Lever's CLI (--integrate,
#   --set-update-source --manager GithubUpdater repo=... repo_filename=...) is checked with
#   --help first; if this Gear Lever lacks it, the script prints the two GUI fields to enter.
# * Why Flatpak, not AppImage: the Flathub build is verified by the Obsidian team, updates
#   with your normal Flatpak timers, and can be locked down (no network, no $HOME). The
#   AppImage has no sandbox, and Gear Lever updates need a manual repo mapping.
# * What Obsidian talks to (its privacy policy says it collects no telemetry): releases.obsidian.md
#   (update check), api.obsidian.md (licence lookups), github.com / raw.githubusercontent.com
#   (plugin and theme directory, plugin deprecation list), and anything a plugin chooses to call.
#   Sync/Publish hosts only if you pay for them. There is no telemetry switch to flip.
#   Other scripts' "analytics": false / "telemetry": false keys in obsidian.json do not exist.
# * Calendar is pinned to 1.5.10 because the newest tag is a 2021 beta. Pre-release tags are
#   refused for unpinned plugins. Set GH_TOKEN to raise GitHub's 60 requests/hour limit.
# * Tray plugin ID is "tray" (taken from your community-plugins.json), not "obsidian-tray".
# * Habits without Super Productivity: Tasks recurrence ("🔁 every day") covers recurring
#   todos. For streaks or a heatmap add obsidian-tracker or heatmap-calendar (the latter needs
#   Dataview) from the registry. Super Productivity stays better for timers and Pomodoro.
# * Why the network is off: Obsidian has no telemetry switch, but it contacts GitHub hosts
#   at startup even with auto-update off, and Chromium fetches spellcheck dictionaries from
#   Google. With the network unshared none of that can happen, and every plugin is contained
#   too. Plugin updates run on the host (timer), with hash check + ClamAV scan.
#   Trade-off: in-app plugin/theme browsing and spellcheck dictionary downloads do not work.
#   Temporarily: flatpak override --user --share=network md.obsidian.Obsidian
#   Back to off:  flatpak override --user --unshare=network md.obsidian.Obsidian
# * Digest check: GitHub exposes a SHA-256 per release asset. It protects against corrupted or
#   swapped downloads, not against a malicious release by the plugin author. Keep the plugin
#   list short and prefer actively maintained plugins.
# * Why vault config is converged, not wiped each run: .obsidian/ is synced by Syncthing to
#   your other devices. Deleting and recreating identical files on every machine causes sync
#   conflicts. So files are rewritten only when their content differs. Plugin data.json
#   (your settings) is kept; plugin code (main.js etc.) is replaced when a release differs.
# * Not managed on purpose: hotkeys.json, bookmarks, workspace files, themes, snippets,
#   daily-notes.json, your notes. The script never edits notes.
# * Tray plugin: dragonwocky/obsidian-tray has had no release for ~4 years. It works today.
#   Maintained forks exist (BigHoss/obsidian-tray-extended with obsidian:// URI toggles that
#   suit Wayland; gabrielbacha/run-in-background with Linux startup support). Their settings
#   schemas are not seeded here; test one on a spare vault before switching.
# * Global hotkeys in the Tray plugin (toggle window, quick note) are an Electron
#   globalShortcut feature; they generally do not work under Wayland. Use a KDE custom
#   shortcut instead (System Settings -> Shortcuts), e.g. running `flatpak run md.obsidian.Obsidian`.
# * "launchOnStartup" in the Tray plugin is forced off: Electron's login-item API is not
#   supported on Linux, so autostart is done by the XDG entry this script writes.
# * Portable links: new links are written as standard Markdown relative links. Wikilinks,
#   Excalidraw/Kanban/Dataview/Tasks syntax stay Obsidian-specific, so fewer plugins means
#   more portability.
# * Your Templater folder template pointed at "Templates/Daily Focus & Hourly Log.md.md".
#   Verification warns if that file does not exist in the vault; a doubled extension is a
#   common typo. Fix the file name or the plugin setting.
# * Remotely Save stored sync credentials in its data.json inside the vault (which Syncthing
#   copied to every device, including Android). If you ever used it with a cloud account,
#   revoke those tokens. The backup folder holds a copy; delete it when done.
# * Obsidian CLI (the "cli": true flag of the old profile) is not carried over; the sandbox
#   cannot register a host command.
# * Getter paths: the getters are called from GETTER_DIR ("linux/commong").
#
# Syncthing guidance (Syncthing itself is set up elsewhere):
#   Order of operations (do not skip the first two steps):
#     1. Take a full copy of the vault OUTSIDE the synced folder (cp -a), then run this script on
#        ONE primary desktop and open Obsidian once.
#     2. In the vault root create .stignore (it never syncs, so repeat it on every device) with the
#        patterns below BEFORE adding the folder to Syncthing. Ignore patterns inline, not via
#        "#include": a missing include file stops the folder on a device where it has not arrived yet.
#     3. Add the folder on the primary, share it. On each other device create the target folder and
#        its .stignore FIRST, then accept the share into that existing folder (Syncthing starts
#        scanning immediately; the Ignore Patterns tab only exists after the folder is created).
#     4. Set new devices to Receive Only until the first sync shows Up to Date, then switch to
#        Send & Receive. Never merge two diverged copies of a vault: move the old copy aside.
#     5. Only then run this script on the other Linux machines (it converges: identical files are not
#        rewritten). On macOS install Obsidian manually; plugin files arrive through the sync.
#
#   .stignore for Linux and macOS (same shared .obsidian):
#         // per-device UI state
#         .obsidian/workspace.json
#         .obsidian/workspace-mobile.json
#         .obsidian/workspaces.json
#         .obsidian/cache
#         // Android keeps its own config folder (see below)
#         .obsidian-mobile
#         .trash
#         (?d).DS_Store
#
#   Android (Syncthing-Fork + Obsidian mobile): give the phone its OWN config folder so desktop and
#   phone settings never overwrite each other. Right after opening the vault the first time, set
#   Settings > Files and links > Override config folder to ".obsidian-mobile" and restart Obsidian,
#   then install Tasks/Templater/Calendar in-app (the Tray plugin is desktop-only). Enable
#   "Ignore Permissions" on the Android folder. If you can pre-create .stignore on the phone, also
#   put ".obsidian" and ".obsidian-mobile" in it so configs are never exchanged with the phone.
#
#   General: Staggered or Trash Can versioning on the desktops (sync is not backup); wait for
#   "Up to Date" before editing the same note on another device; search the vault for
#   "sync-conflict" now and then. A conflict copy of a .json file in .obsidian can simply be deleted.
#
##################################################################################
# Useful Links
##################################################################################
# Flathub page (verified by the Obsidian team): https://flathub.org/apps/md.obsidian.Obsidian
# Flathub repo and issues:                      https://github.com/flathub/md.obsidian.Obsidian
# Obsidian forum, network connections thread:   https://forum.obsidian.md/t/network-connections-network-traffic/12294
# Tray plugin page:                             https://community.obsidian.md/plugins/tray
# Tray-Extended (fork):                         https://community.obsidian.md/plugins/tray-extended
# Run in Background (fork):                     https://community.obsidian.md/plugins/run-in-background
# Flatpak permissions:                          https://docs.flatpak.org/en/latest/sandbox-permissions.html
# flatpak-override man page:                    https://docs.flatpak.org/en/latest/flatpak-command-reference.html#flatpak-override
# GitHub releases API:                          https://docs.github.com/en/rest/releases/releases
# Syncthing ignore patterns:                    https://docs.syncthing.net/users/ignoring.html
# BleachBit CleanerML:                          https://docs.bleachbit.org/doc/cleanerml.html
# Gear Lever:                                   https://github.com/mijorus/gearlever
# Obsidian privacy policy:                      https://obsidian.md/privacy
# Obsidian Bases (replaces most Dataview tables): https://help.obsidian.md/bases
# Tasks plugin docs:                            https://publish.obsidian.md/tasks
# ELECTRON_OZONE_PLATFORM_HINT:                 https://www.electronjs.org/docs/latest/api/environment-variables
# XDG autostart spec:                           https://specifications.freedesktop.org/autostart-spec/latest/
#
##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
# Show effective sandbox permissions:   flatpak info --show-permissions md.obsidian.Obsidian
# Show your overrides:                  flatpak override --user --show md.obsidian.Obsidian
# Undo all overrides:                   flatpak override --user --reset md.obsidian.Obsidian
# Run with logs:                        flatpak run md.obsidian.Obsidian
# Tray icon missing: confirm a tray host runs (Plasma: yes), then try
#     flatpak override --user --own-name='org.kde.StatusNotifierItem-*' md.obsidian.Obsidian
#   (a wider permission; test before keeping it). Also check the Tray plugin is enabled.
# Blank/glitchy window: set OBSIDIAN_DISABLE_GPU=1 (Flatseal or the override --env=), or
#   OBSIDIAN_USE_WAYLAND=0 to fall back to XWayland.
# Plugin not loading after a restore: Settings -> Community plugins -> "Turn on community plugins".
# Plugin says it needs a newer Obsidian: the Flathub build can lag a few days behind upstream.
# Update plugins now:                   bash "${COMMON_DIR}/obsidian.sh" --update-plugins
# Timer state/logs:                     systemctl --user list-timers obsidian-plugin-update.timer
#                                       journalctl --user -u obsidian-plugin-update.service -e
# GitHub API rate limit (60/hour per IP, anonymous): wait an hour or run from another network.
# Restore an old config:                copy back from the backup dir shown at the end of the run.
# Hash a downloaded file by hand:       sha256sum <file>
# Gear Lever (AppImage method): flatpak run it.mijorus.gearlever --help ; ... --list-installed --json
# Verify only (no changes):             bash "${COMMON_DIR}/obsidian.sh" --verify-setup
# Check MIME defaults:                  xdg-mime query default x-scheme-handler/obsidian