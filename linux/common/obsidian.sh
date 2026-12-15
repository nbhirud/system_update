#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
# Simple Obsidian setup for Fedora KDE. Safe to re-run at any time.
#
#   1. Backs up the old setup and removes old AppImage / Gear Lever leftovers.
#   2. Installs the official Flathub build, sandboxed: no network, no home folder,
#      only the vault is visible.
#   3. Registers the vault, turns on a small set of core plugins, installs three
#      community plugins (Templater, Tasks, Tray) and removes all other plugins.
#   4. Starts Obsidian hidden in the tray at login, and writes the vault's .stignore.
#
# Your notes are never touched. Only the vault's .obsidian/ folder is changed.
# Re-running the script also updates the plugins.
#
# Sample calls:
#   (a) all options:
#       bash "${COMMON_DIR}/obsidian.sh" --real-user "$USER" \
#            --filename-timestamp "2026-01-31_09-00-00" --vault-dir "${NBDIR}/Syncthing/Obsidian"
#   (b) mandatory only (nothing is mandatory):
#       bash "${COMMON_DIR}/obsidian.sh"
#   (c) verify only, changes nothing:
#       bash "${COMMON_DIR}/obsidian.sh" --verify-setup

set -euo pipefail

##################################################################################
# Named Options processing
##################################################################################
ORIGINAL_ARGS=("$@")
RUN_MODE="setup"
VAULT_DIR_OVERRIDE=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --real-user)          REAL_USER="${2:?--real-user needs a value}"; shift 2 ;;
    --filename-timestamp) FILENAME_TIMESTAMP="${2:?--filename-timestamp needs a value}"; shift 2 ;;
    --vault-dir)          VAULT_DIR_OVERRIDE="${2:?--vault-dir needs a value}"; shift 2 ;;
    --verify-setup)       RUN_MODE="verify"; shift ;;
    -h|--help)            sed -n '2,/^set -euo/p' "$0" | sed '$d' | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1 (try --help)" >&2; exit 2 ;;
  esac
done

##################################################################################
# User defined variables
##################################################################################
# --- Standard variables (shared by all setup scripts) ---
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

# --- Obsidian settings ---
OBSIDIAN_FLATPAK_ID="md.obsidian.Obsidian"
OBSIDIAN_VAULT_DIR="${VAULT_DIR_OVERRIDE:-${NBDIR}/Syncthing/Obsidian}"
OBSIDIAN_APPIMAGES_DIR="${HOME_DIR}/AppImages"     # old AppImages are looked for here

# Community plugins to keep (ID = folder name = "id" in the plugin's manifest.json).
# Every other plugin folder in the vault is backed up, then removed.
# To add a plugin: put its ID here AND "ID=owner/repo" in the map below.
OBSIDIAN_PLUGINS_ENABLED=(templater-obsidian obsidian-tasks-plugin tray)
declare -A PLUGIN_REPO=(
  [templater-obsidian]="SilentVoid13/Templater"
  [obsidian-tasks-plugin]="obsidian-tasks-group/obsidian-tasks"
  [tray]="dragonwocky/obsidian-tray"
)

# Core plugins that stay ON. All other core plugins are written as off.
OBSIDIAN_CORE_ENABLED=(
  file-explorer global-search switcher backlink outgoing-link tag-pane properties
  page-preview daily-notes note-composer command-palette slash-command editor-status
  bookmarks outline word-count file-recovery bases
)
OBSIDIAN_CORE_ALL=(
  file-explorer global-search switcher graph backlink canvas outgoing-link tag-pane
  footnotes properties page-preview daily-notes templates note-composer command-palette
  slash-command editor-status bookmarks markdown-importer zk-prefixer random-note outline
  word-count slides audio-recorder workspaces file-recovery publish sync bases webviewer
)

# Lines kept in <vault>/.stignore (lines you add yourself are never removed).
STIGNORE_LINES=(
  "// managed by obsidian.sh: per-device UI state, Android's own config folder, local trash"
  ".obsidian/workspace.json"
  ".obsidian/workspace-mobile.json"
  ".obsidian/workspaces.json"
  ".obsidian/cache"
  ".obsidian-mobile"
  ".trash"
  "(?d).DS_Store"
)

##################################################################################
# Inferred variables
##################################################################################
LOG_FILE="${OBSIDIAN_CURRENT_LOG_DIR}/obsidian.log"
FLATPAK_CONFIG_DIR="${HOME_DIR}/.var/app/${OBSIDIAN_FLATPAK_ID}/config/obsidian"
OLD_CONFIG_DIR="${HOME_DIR}/.config/obsidian"          # profile of the old AppImage install
AUTOSTART_FILE="${HOME_DIR}/.config/autostart/${OBSIDIAN_FLATPAK_ID}.desktop"
OBS="${OBSIDIAN_VAULT_DIR}/.obsidian"
PASS=0; FAIL=0

##################################################################################
# Helpers
##################################################################################
for helper in helper_logging helper_array helper_backup helper_dnf helper_download \
              helper_mimeapps helper_run_as_user; do
  [ -r "${HELPER_DIR}/${helper}.sh" ] || { echo "Missing helper: ${HELPER_DIR}/${helper}.sh" >&2; exit 1; }
  # shellcheck disable=SC1090
  source "${HELPER_DIR}/${helper}.sh"
done

ensure_real_user "${ORIGINAL_ARGS[@]}"
[ "$(id -u)" -ne 0 ] || log_die "Do not run as root; sudo is used where needed."

# Terminal keeps its colours; the log copy has them stripped.
mkdir -p "${OBSIDIAN_CURRENT_LOG_DIR}"
exec > >(tee >(sed -u -e 's/\x1b\[[0-9;]*[A-Za-z]//g' >> "${LOG_FILE}")) 2>&1

# json_apply <file> <replace|merge> <json>
#   replace: the file becomes exactly <json>.   merge: your other keys are kept.
# A file is only rewritten when its content changes, because the vault is synced and
# needless rewrites on every machine would cause sync conflicts.
json_apply() {
  python3 - "$1" "$2" "$3" <<'PYEOF'
import json, os, sys, tempfile
path, mode, desired = sys.argv[1], sys.argv[2], json.loads(sys.argv[3])
try:
    current = json.load(open(path, encoding="utf-8"))
except (FileNotFoundError, json.JSONDecodeError):
    current = None
result = {**current, **desired} if (mode == "merge" and isinstance(current, dict)) else desired
if current == result:
    print("unchanged"); sys.exit(0)
os.makedirs(os.path.dirname(path), exist_ok=True)
fd, tmp = tempfile.mkstemp(dir=os.path.dirname(path), prefix=".tmp-obsidian-")
with os.fdopen(fd, "w", encoding="utf-8") as fh:
    json.dump(result, fh, indent=2, ensure_ascii=False); fh.write("\n")
os.chmod(tmp, 0o644); os.replace(tmp, path); print("written")
PYEOF
}

# some_command | write_if_changed <dest> <mode>
write_if_changed() {
  local tmp; tmp="$(mktemp)"; cat > "${tmp}"
  if [ -f "$1" ] && cmp -s "${tmp}" "$1"; then rm -f "${tmp}"; log_info "unchanged: $1"; return 0; fi
  install -D -m "$2" "${tmp}" "$1"; rm -f "${tmp}"; log_success "written: $1"
}

plugin_version() { python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("version","none"))' "$1" 2>/dev/null || echo none; }

check() {  # check "<description>" <command...>
  local msg="$1"; shift
  if "$@" >/dev/null 2>&1; then PASS=$((PASS + 1)); log_success "PASS  ${msg}"; else FAIL=$((FAIL + 1)); log_error "FAIL  ${msg}"; fi
}

##################################################################################
# Backup
##################################################################################
# Copies everything that will change. The backup can contain old plugin credentials
# (for example Remotely Save), so it is private (700).
backup_everything() {
  log_header "Backup -> ${OBSIDIAN_CURRENT_BACKUP_DIR}"
  mkdir -p "${OBSIDIAN_CURRENT_BACKUP_DIR}"; chmod 700 "${OBSIDIAN_CURRENT_BACKUP_DIR}"
  [ ! -d "${OBS}" ] || backup_path "${OBS}" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "vault_dot_obsidian"
  [ ! -d "${OLD_CONFIG_DIR}" ] || backup_path "${OLD_CONFIG_DIR}" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "old_config_obsidian"
  [ ! -d "${FLATPAK_CONFIG_DIR}" ] || backup_path "${FLATPAK_CONFIG_DIR}" "${OBSIDIAN_CURRENT_BACKUP_DIR}" "flatpak_config_obsidian"
  local f
  for f in "${HOME_DIR}"/.local/share/applications/*bsidian*.desktop "${HOME_DIR}"/.config/autostart/*bsidian*.desktop \
           "${OBSIDIAN_VAULT_DIR}/.stignore"; do
    [ ! -e "${f}" ] || backup_path_parents "${f}" "${OBSIDIAN_CURRENT_BACKUP_DIR}/files"
  done
  log_success "Backup complete."
}

##################################################################################
# Reset
##################################################################################
# Removes the old AppImage install (the AppImage is large and re-downloadable, so it is
# not copied) and every plugin folder that is not in the keep-list.
reset_old_install() {
  log_header "Remove old install and unwanted plugins"
  pkill -u "${REAL_USER}" -x obsidian 2>/dev/null || true; sleep 1     # config must not change under a running app
  flatpak kill "${OBSIDIAN_FLATPAK_ID}" 2>/dev/null || true
  shopt -s nullglob
  local f d id
  for f in "${OBSIDIAN_APPIMAGES_DIR}"/[Oo]bsidian*.AppImage \
           "${HOME_DIR}"/.local/share/applications/*bsidian*.desktop \
           "${HOME_DIR}"/.config/autostart/*bsidian*.desktop; do
    log_info "removing ${f}"; rm -f -- "${f}"
  done
  rm -rf -- "${OLD_CONFIG_DIR}"
  for d in "${OBS}"/plugins/*/; do
    id="$(basename "${d}")"
    array_contains "${id}" "${OBSIDIAN_PLUGINS_ENABLED[@]}" || { log_info "removing plugin: ${id}"; rm -rf -- "${d}"; }
  done
  shopt -u nullglob
  log_warn "If Gear Lever still lists Obsidian, remove that entry once in its window."
}

##################################################################################
# Security
##################################################################################
# The Flathub build ships with network, ssh-auth and your whole home folder.
# We take all of that away; plugins are downloaded by this script instead.
apply_sandbox() {
  log_header "Sandbox permissions"
  flatpak override --user --reset "${OBSIDIAN_FLATPAK_ID}"
  flatpak override --user "${OBSIDIAN_FLATPAK_ID}" \
    --nofilesystem=home --nofilesystem=/media --nofilesystem=/mnt --nofilesystem=/run/media \
    "--filesystem=${OBSIDIAN_VAULT_DIR}" "--filesystem=xdg-download:ro" \
    --nosocket=ssh-auth --unshare=network \
    --socket=wayland --env=OBSIDIAN_USE_WAYLAND=1 \
    --talk-name=org.kde.StatusNotifierWatcher
  log_success "Overrides: $(flatpak override --user --show "${OBSIDIAN_FLATPAK_ID}" | tr '\n' ' ')"
}

##################################################################################
# Main setup
##################################################################################
install_app() {
  log_header "Install Obsidian (Flatpak)"
  dnf_install_packages curl python3 flatpak
  local scope=user
  flatpak remotes --system --columns=name 2>/dev/null | grep -qx flathub && scope=system
  if [ "${scope}" = "user" ]; then
    flatpak remote-add --user --if-not-exists flathub https://dl.flathub.org/repo/flathub.flatpakrepo
    flatpak install --user -y flathub "${OBSIDIAN_FLATPAK_ID}"          # also updates if already installed
  else
    sudo flatpak install --system -y flathub "${OBSIDIAN_FLATPAK_ID}"
  fi
}

# Tells Obsidian which vault to open. The vault ID is reused if this path is already known.
register_vault() {
  log_header "Register vault"
  python3 - "${FLATPAK_CONFIG_DIR}/obsidian.json" "${OBSIDIAN_VAULT_DIR}" <<'PYEOF'
import json, os, secrets, sys, time
path, vault = sys.argv[1], sys.argv[2]
vid = None
try:
    for k, v in json.load(open(path)).get("vaults", {}).items():
        if v.get("path") == vault:
            vid = k
except (FileNotFoundError, json.JSONDecodeError):
    pass
vid = vid or secrets.token_hex(8)
os.makedirs(os.path.dirname(path), exist_ok=True)
json.dump({"vaults": {vid: {"path": vault, "ts": int(time.time() * 1000), "open": True}},
           "frame": "hidden"}, open(path, "w"), separators=(",", ":"))
print("vault id:", vid)
PYEOF
}

configure_vault() {
  log_header "Vault configuration"
  local id first=1 core="{" r
  for id in "${OBSIDIAN_CORE_ALL[@]}"; do
    [ "${first}" -eq 1 ] || core+=","
    first=0
    if array_contains "${id}" "${OBSIDIAN_CORE_ENABLED[@]}"; then core+="\"${id}\":true"; else core+="\"${id}\":false"; fi
  done
  r="$(json_apply "${OBS}/core-plugins.json" replace "${core}}")"; log_info "core-plugins.json: ${r}"
  r="$(json_apply "${OBS}/community-plugins.json" replace \
        "$(python3 -c 'import json,sys; print(json.dumps(sys.argv[1:]))' "${OBSIDIAN_PLUGINS_ENABLED[@]}")")"
  log_info "community-plugins.json: ${r}"

  local line f="${OBSIDIAN_VAULT_DIR}/.stignore"          # Syncthing ignore list; your own lines are kept
  [ -f "${f}" ] || : > "${f}"
  for line in "${STIGNORE_LINES[@]}"; do grep -qxF -- "${line}" "${f}" || printf '%s\n' "${line}" >> "${f}"; done
}

# Downloads one plugin from its latest GitHub release, checks the SHA-256 GitHub publishes,
# scans it with ClamAV, confirms the manifest id, and installs it only if it changed.
# Your plugin settings (data.json) are never touched.
fetch_plugin() {
  local id="$1" repo="${PLUGIN_REPO[$1]}" work="${OBSIDIAN_CURRENT_DOWNLOADS_DIR}/$1" dest="${OBS}/plugins/$1"
  local name url digest actual f changed=0 before after
  mkdir -p "${work}"
  download_file "https://api.github.com/repos/${repo}/releases/latest" "${work}/release.json"
  python3 - "${work}/release.json" > "${work}/assets.txt" <<'PYEOF'
import json, sys
for a in json.load(open(sys.argv[1])).get("assets", []):
    if a["name"] in ("main.js", "manifest.json", "styles.css"):
        print(a["name"], a["browser_download_url"], (a.get("digest") or "none").replace("sha256:", ""))
PYEOF
  while read -r name url digest; do
    download_file "${url}" "${work}/${name}"
    actual="$(sha256sum "${work}/${name}" | cut -d' ' -f1)"
    if [ "${digest}" = "none" ]; then log_warn "${id}/${name}: no published digest (sha256 ${actual})"
    elif [ "${digest}" != "${actual}" ]; then log_die "${id}/${name}: SHA-256 mismatch"; fi
    scan_downloaded_file "${work}/${name}" || log_die "${id}/${name}: failed the ClamAV scan"
  done < "${work}/assets.txt"
  [ -f "${work}/main.js" ] && [ -f "${work}/manifest.json" ] || log_die "${id}: release lacks main.js or manifest.json"
  [ "$(python3 -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "${work}/manifest.json")" = "${id}" ] \
    || log_die "${id}: manifest id does not match (wrong repo in PLUGIN_REPO?)"
  before="$(plugin_version "${dest}/manifest.json")"
  install -d -m 755 "${dest}"
  for f in main.js manifest.json styles.css; do
    [ -f "${work}/${f}" ] || continue
    cmp -s "${work}/${f}" "${dest}/${f}" 2>/dev/null || { install -m 644 "${work}/${f}" "${dest}/${f}"; changed=1; }
  done
  after="$(plugin_version "${dest}/manifest.json")"
  if [ "${changed}" -eq 1 ]; then log_success "${id}: ${before} -> ${after}"; else log_info "${id}: up to date (${after})"; fi
}

install_plugins() {
  log_header "Community plugins"
  local id; for id in "${OBSIDIAN_PLUGINS_ENABLED[@]}"; do fetch_plugin "${id}"; done
  # Tray: Electron cannot register login items on Linux, so the autostart file below does that.
  # Your other Tray settings (hotkeys, icon, ...) are kept.
  json_apply "${OBS}/plugins/tray/data.json" merge \
    '{"launchOnStartup":false,"hideOnLaunch":true,"runInBackground":true,"createTrayIcon":true}' >/dev/null
}

configure_desktop() {
  log_header "Tray autostart and links"
  write_if_changed "${AUTOSTART_FILE}" 644 <<EOF
[Desktop Entry]
Type=Application
Name=Obsidian (tray)
Exec=flatpak run ${OBSIDIAN_FLATPAK_ID}
Icon=${OBSIDIAN_FLATPAK_ID}
X-KDE-autostart-after=panel
StartupNotify=false
EOF
  mimeapps_set_default "${OBSIDIAN_FLATPAK_ID}.desktop" x-scheme-handler/obsidian
  # The Flathub launcher also claims .md files; keep those in your editor.
  if [ "$(xdg-mime query default text/markdown 2>/dev/null)" = "${OBSIDIAN_FLATPAK_ID}.desktop" ]; then
    mimeapps_forget text/markdown; log_warn "Cleared Obsidian as default for .md files; pick your editor if asked."
  fi
}

##################################################################################
# Verification
##################################################################################
verify_setup() {
  log_header "Verification"
  local id
  check "vault exists"                       test -d "${OBSIDIAN_VAULT_DIR}"
  check "Flatpak installed"                  flatpak info "${OBSIDIAN_FLATPAK_ID}"
  check "network disabled"                   bash -c "flatpak override --user --show ${OBSIDIAN_FLATPAK_ID} | grep -q '!network'"
  check "home folder hidden"                 bash -c "flatpak override --user --show ${OBSIDIAN_FLATPAK_ID} | grep -q '!home'"
  check "vault registered"                   grep -qF "${OBSIDIAN_VAULT_DIR}" "${FLATPAK_CONFIG_DIR}/obsidian.json"
  check "core-plugins.json valid"            python3 -c 'import json,sys; json.load(open(sys.argv[1]))' "${OBS}/core-plugins.json"
  check "community-plugins.json lists the keep-list" \
        python3 -c 'import json,sys; sys.exit(json.load(open(sys.argv[1])) != sys.argv[2:])' "${OBS}/community-plugins.json" "${OBSIDIAN_PLUGINS_ENABLED[@]}"
  for id in "${OBSIDIAN_PLUGINS_ENABLED[@]}"; do
    check "plugin ${id} installed"           test -f "${OBS}/plugins/${id}/main.js" -a -f "${OBS}/plugins/${id}/manifest.json"
  done
  check "tray autostart entry"               test -f "${AUTOSTART_FILE}"
  check ".stignore present"                  test -f "${OBSIDIAN_VAULT_DIR}/.stignore"
  check "no leftover AppImage"               bash -c "! ls ${OBSIDIAN_APPIMAGES_DIR}/[Oo]bsidian*.AppImage"
  log_info "Verification: ${PASS} passed, ${FAIL} failed."
  [ "${FAIL}" -eq 0 ]
}

##################################################################################
# Run
##################################################################################
[ -d "${OBSIDIAN_VAULT_DIR}" ] || log_die "Vault folder not found: ${OBSIDIAN_VAULT_DIR} (it must exist before this script runs)."
OBSIDIAN_VAULT_DIR="$(readlink -f "${OBSIDIAN_VAULT_DIR}")"; OBS="${OBSIDIAN_VAULT_DIR}/.obsidian"   # Flatpak needs the real path

if [ "${RUN_MODE}" = "verify" ]; then
  verify_setup
else
  require_fedora
  backup_everything
  reset_old_install
  install_app
  apply_sandbox
  register_vault
  configure_vault
  install_plugins
  configure_desktop
  verify_setup || log_warn "Verification reported failures; see above."
  log_header "Next steps"
  log_info "1) Start Obsidian once and click 'Turn on community plugins' (stored per device, not in the vault)."
  log_info "2) Log out and in once so the tray autostart applies."
  log_info "3) Syncthing: see the Notes at the bottom. Log: ${LOG_FILE}"
  log_info "4) Backup: ${OBSIDIAN_CURRENT_BACKUP_DIR} (private; may hold old plugin credentials; delete when happy)."
fi

##################################################################################
# Notes
##################################################################################
# * Flatpak, not AppImage: Flathub lists the build as verified by the Obsidian team, it updates
#   with your normal Flatpak updates, and it can be sandboxed. The AppImage cannot.
# * Network off: Obsidian has no telemetry switch but contacts GitHub hosts at startup, and
#   Chromium fetches spellcheck dictionaries. Without network none of that happens. Plugins
#   are updated by re-running this script. Temporary network (spellcheck, in-app plugin browser):
#     flatpak override --user --share=network md.obsidian.Obsidian     # undo: --unshare=network
# * Plugins: Templater (daily template), Tasks (todos and recurring tasks), Tray (tray icon).
#   Removed: Remotely Save (Syncthing already syncs; it stored credentials in the vault, so
#   revoke any tokens it held), Claudian, Mind Map, Super Productivity provider. Add Calendar,
#   Dataview, Kanban, Excalidraw or Linter via OBSIDIAN_PLUGINS_ENABLED + PLUGIN_REPO.
#   Calendar caution: its newest GitHub tag may be a 2.0 beta; check before adding it.
# * Tray plugin: no release for years, but it works. Its global hotkeys do not work on Wayland.
# * Your Templater folder template pointed at "Templates/Daily Focus & Hourly Log.md.md".
#   If that file does not exist in the vault, fix the name (a doubled .md is a common typo).
# * Files are rewritten only when their content changes, so running this on several machines
#   that share one synced vault causes no sync churn.
# * Everything that was left out to keep this simple is listed under "Ideas left out" below.
#   The previous full version is saved as obsidian_full_backup.sh and contains working code for
#   most of them.
#
# Ideas left out (kept here so they are not lost; most are implemented in obsidian_full_backup.sh)
#
#   Install methods
#   - AppImage + Gear Lever instead of Flatpak (needed only for plugins that launch host programs):
#       download the asset "Obsidian-<ver>.AppImage" from obsidianmd/obsidian-releases, refuse to
#       install without the SHA-256 GitHub publishes (asset "digest" field), run the ClamAV scan,
#       check it is an ELF file, install it under ONE stable name (Obsidian.AppImage) so launchers,
#       MIME and firewall rules survive updates, and install libfuse2 (dnf: fuse-libs).
#       Gear Lever CLI (check "--help" first, flags differ between versions):
#         flatpak run it.mijorus.gearlever --integrate <file>
#         flatpak run it.mijorus.gearlever --list-installed --json     (find the path it moved the file to)
#         flatpak run it.mijorus.gearlever --set-update-source <file> --manager GithubUpdater \
#              repo=obsidianmd/obsidian-releases repo_filename='Obsidian-*.AppImage' allow_prereleases=0
#       Native Wayland for the AppImage: ~/.config/environment.d/obsidian-wayland.conf with
#       ELECTRON_OZONE_PLATFORM_HINT=auto (affects every Electron app; needs a re-login).
#   - Removing other install types before installing: "sudo dnf remove obsidian" (rpm),
#     "sudo snap remove --purge obsidian" (snap).
#   - Flatpak scope: use "sudo flatpak install --system" when Flathub is a system remote, else a user remote.
#
#   Updates and safety nets (systemd user timers, preferred over cron)
#   - Weekly plugin update: a timer running this script again (a --update-plugins mode that only
#     runs fetch_plugin). Sandbox the service: NoNewPrivileges, PrivateTmp, PrivateDevices,
#     ProtectSystem=strict, ProtectHome=read-only, ReadWritePaths=<vault>/.obsidian + SCRIPT_DATA,
#     RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6. OnCalendar=weekly, Persistent=true,
#     RandomizedDelaySec=1h. Optional ntfy push on success/failure: curl -d "<text>" <topic URL>.
#   - Weekly local archive of the notes (Syncthing is not a backup): tar the vault, excluding
#     .trash and .obsidian/cache, compress with zstd (fallback gzip), chmod 600, test it with
#     "tar -tf", keep the newest 8. Point restic/borg at that folder for encrypted off-site copies.
#   - A "--backup-vault-config" mode (tar.gz of only .obsidian) and an "--audit-vault" mode that
#     prints the core plugins enabled and every plugin folder with version/author (read-only).
#
#   Syncthing automation (local REST API; key from ~/.local/state/syncthing/config.xml or
#   ~/.config/syncthing/config.xml, header X-API-Key; needs Syncthing 1.13+ for pending folders)
#   - Detect role: GET /rest/cluster/pending/folders has an offer with label "Obsidian" = secondary;
#     no offer and no folder for the vault path = primary; folder exists = already configured.
#   - Primary: PUT /rest/config/folders/<id> as type "sendonly" (template from
#     /rest/config/defaults/folder), staggered versioning 30 days, shared with chosen devices.
#   - Secondary: add the folder as "receiveonly" into the existing path, poll /rest/db/status until
#     state is idle, devices connected, nothing needed, three quiet polls in a row. Then list
#     GET /rest/db/localchanged. Items under .obsidian/ are reverted automatically; anything else
#     needs the user to type REVERT (never silently), then POST /rest/db/revert and switch the
#     folder to "sendreceive".
#   - Finalize on the primary: when every connected device shows completion 100
#     (/rest/db/completion), switch "sendonly" to "sendreceive".
#   - Status in verification: folder type, state, per-device completion, count of
#     *.sync-conflict-* files in the vault.
#   - Create the folder on a fresh machine before accepting the share, and write .stignore first.
#
#   Vault settings (written with the merge helper so your own values stay)
#   - Portable links: app.json "useMarkdownLinks": true and "newLinkFormat": "relative"
#     (notes stay readable in Joplin and others; wikilinks stay Obsidian-only).
#   - app.json "alwaysUpdateLinks": true, "trashOption": "local".
#   - appearance.json defaults: theme "obsidian", baseFontSize 14, fonts "NotoSans Nerd Font" and
#     "NotoMono Nerd Font Mono" (host fonts are visible inside the Flatpak).
#   - daily-notes.json defaults: folder "Daily Notes", format "YYYY-MM-DD" (matches the Templater
#     folder template).
#   - obsidian.json "updateDisabled": true (undocumented key from memory, harmless if ignored; also
#     switch automatic updates off in Settings > About).
#   - Templater: force "enable_system_commands": false.
#
#   Plugins
#   - Pin a plugin to a release tag with /releases/tags/<tag> (try "v"+tag too). Refuse an unpinned
#     latest tag that looks like alpha/beta/rc. Calendar is stable at 1.5.10.
#   - An exported GH_TOKEN (Authorization: Bearer) lifts GitHub's 60 requests/hour limit.
#   - Registry entries ready to enable: dataview (blacksmithgu/obsidian-dataview), kanban
#     (mgmeyers/obsidian-kanban; continued at community-archive/obsidian-kanban), excalidraw
#     (zsviczian/obsidian-excalidraw-plugin), linter (platers/obsidian-linter), calendar
#     (liamcain/obsidian-calendar-plugin), reminder (uphy/obsidian-reminder, id obsidian-reminder-plugin,
#     desktop notifications for tasks), obsidian-tracker (pyrochlore/obsidian-tracker, streaks and
#     charts), heatmap-calendar (richardsl/heatmap-calendar-obsidian, needs Dataview), quickadd
#     (chhoumann/quickadd). The manifest id check protects against a wrong repo.
#   - Habits without Super Productivity: Tasks recurrence ("every day") for recurring todos; add
#     tracker or heatmap-calendar for streaks. Super Productivity stays better for timers/Pomodoro.
#   - Tray alternatives: BigHoss/obsidian-tray-extended (obsidian:// URIs that suit Wayland) and
#     gabrielbacha/run-in-background (Linux startup support). Their settings were not verified.
#
#   Desktop integration
#   - Small commands in ~/.local/bin: obsidian-quick-note (xdg-open
#     "obsidian://new?vault=<URL-encoded name>&file=Quick%20Notes%2F$(date +%Y-%m-%d_%H-%M-%S)"),
#     obsidian-show (obsidian://open?vault=...), obsidian-net on|off|status (flatpak override
#     --share=network / --unshare=network).
#   - KDE global shortcuts through launchers with "X-KDE-Shortcuts=Meta+Alt+N" in
#     ~/.local/share/applications/*.desktop (appear after a re-login). They replace the Tray
#     plugin's hotkeys, which do not work on Wayland.
#   - BleachBit custom cleaner (~/.config/bleachbit/cleaners/obsidian_flatpak.xml, CleanerML,
#     walk.all deletes) for ~/.var/app/md.obsidian.Obsidian/cache and config/obsidian/{Cache,
#     "Code Cache",GPUCache,DawnGraphiteCache,DawnWebGPUCache}. Never include the config folder itself.
#   - Hardware tuning: get_gpu_tier "low" -> flatpak override --env=OBSIDIAN_DISABLE_GPU=1; a
#     variable to switch native Wayland (OBSIDIAN_USE_WAYLAND) off; autostart skipped on low-RAM
#     machines was removed on purpose (identical setup everywhere).
#   - Desktop check: tray needs a StatusNotifier host (KDE has one; GNOME needs an AppIndicator extension).
#   - Optional "--dry-run" that only prints what would change.
#
#   Security ideas from your list that apply here
#   - OpenSnitch rule bound to the Flatpak process path if the network is ever turned on.
#   - Flatseal review of the overrides; D-Bus talk-names kept to StatusNotifierWatcher only.
#
#   What Obsidian connects to (its policy says it collects no telemetry; there is no telemetry
#   switch): releases.obsidian.md (update check), api.obsidian.md (licence), github.com and
#   raw.githubusercontent.com (plugin/theme lists, deprecation list), Chromium spellcheck
#   dictionaries, and whatever a plugin calls. Network off in the sandbox stops all of it.
#
#   Maybe later
#   - restic/borg off-site backups, a Reminder plugin for notifications, KDE Connect hand-off.
#
# Syncthing (done by hand in its web UI; the script only writes .stignore):
#   1. Copy the whole vault somewhere outside the synced folder first (cp -a).
#   2. Run this script on ONE machine. It creates .stignore in the vault.
#   3. In Syncthing add the folder on that machine, type Send Only, versioning Staggered.
#      Share it with your other devices.
#   4. On each other device create the folder with its own .stignore FIRST (copy the lines
#      from the first one), then accept the share into that existing folder as Receive Only.
#      Never merge two different copies of a vault: move the old copy aside.
#   5. When every device shows Up to Date, set the first machine to Send & Receive, and the
#      others too (Receive Only > Revert Local Changes first if it lists local differences;
#      read the list, it shows what would be deleted).
#   6. On the other Linux machines run this script AFTER the vault has arrived.
#   7. Android: Syncthing-Fork, folder Receive Only then Send & Receive, "Ignore Permissions" on.
#      In Obsidian set Files and links > Override config folder to ".obsidian-mobile" and
#      install the plugins in the app (Tray is desktop-only). macOS: install Obsidian by hand.
#
##################################################################################
# Useful Links
##################################################################################
# Flathub page:        https://flathub.org/apps/md.obsidian.Obsidian
# Flatpak permissions: https://docs.flatpak.org/en/latest/sandbox-permissions.html
# Syncthing ignores:   https://docs.syncthing.net/users/ignoring.html
# Syncthing folders:   https://docs.syncthing.net/users/foldertypes.html
# GitHub releases API: https://docs.github.com/en/rest/releases/releases
#
##################################################################################
# Troubleshooting/Debugging/Testing/Commands
##################################################################################
# Verify only:                 bash "${COMMON_DIR}/obsidian.sh" --verify-setup
# Show your overrides:         flatpak override --user --show md.obsidian.Obsidian
# Undo all overrides:          flatpak override --user --reset md.obsidian.Obsidian
# Run with logs in a terminal: flatpak run md.obsidian.Obsidian
# Tray icon missing:           check the Tray plugin is enabled; then try
#                              flatpak override --user --own-name='org.kde.StatusNotifierItem-*' md.obsidian.Obsidian
# Blank window:                flatpak override --user --env=OBSIDIAN_DISABLE_GPU=1 md.obsidian.Obsidian
#                              (or --env=OBSIDIAN_USE_WAYLAND=0 for XWayland)
# GitHub rate limit (60/hour): wait an hour and re-run; plugins already installed are kept.
# Restore old config:          copy back from the backup folder printed at the end of the run.
# Syncthing conflicts:         find "<vault>" -name '*.sync-conflict-*'