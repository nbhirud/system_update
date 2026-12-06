#!/usr/bin/env bash
##################################################################################
# Overview and Usage
##################################################################################
# helper_bleachbit.sh - BleachBit helpers (source this file; do not execute).
#
# Two ways to add a custom cleaner, for two audiences:
#
# A) PER-USER placement (original helper; unchanged, other scripts rely on it)
#   bleachbit_cleaner_dir
#       Prints where custom cleaners (CleanerML .xml) go for the way BleachBit is
#       installed on this machine, exit 1 (prints nothing) if neither applies:
#         dnf package  -> ~/.config/bleachbit/cleaners
#         flatpak      -> ~/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners
#       Honors HOME_DIR if the caller defined it (scripts run as REAL_USER).
#       Usage:
#         source "$HELPER_DIR/helper_bleachbit.sh"
#         if dir="$(bleachbit_cleaner_dir)"; then install -D -m 0644 my.xml "$dir/my.xml"; fi
#       Caveat: BleachBit run as administrator uses /root as "~", so it does not
#       see these, and the GUI may ask to approve "unrecognized" personal cleaners.
#
# B) SYSTEM-WIDE placement (used by bleachbit.sh; dnf/official RPM only; needs root)
#   bleachbit_xml_validate <file.xml>
#       Sanity-checks a CleanerML file (well-formed XML, <cleaner id=...>, every
#       <option> has an id and label, every <action> uses a known command and has
#       the attributes that command needs). Works without BleachBit installed.
#       Exit 0 = valid. Prints the reason on stderr otherwise.
#   bleachbit_install_cleaner <file.xml>
#       Validates, then installs the file as <cleaner id>.xml into the SYSTEM
#       cleaner directory (root:root 0644) and fixes the SELinux label. Visible to
#       every user and to root, no "unrecognized cleaner" prompt.
#   bleachbit_load_options
#       Caches `bleachbit --list-cleaners` into BLEACHBIT_OPTION_CACHE.
#   bleachbit_option_exists <cleaner.option>
#       Exit 0 if the installed BleachBit really provides that option. Use it to
#       build presets from a *wish list* without guessing option IDs.
#   Usage (as root):
#     bleachbit_install_cleaner "/path/to/local_syncthing.xml"
#     bleachbit_load_options
#     bleachbit_option_exists "local_syncthing.logs" && echo "registered"

# Guard: sourcing twice must be harmless.
if [ -n "${HELPER_BLEACHBIT_LOADED:-}" ]; then
  return 0
fi
HELPER_BLEACHBIT_LOADED=1

##################################################################################
# Helpers: per-user placement (original, unchanged behavior)
##################################################################################
bleachbit_cleaner_dir() {
  local home="${HOME_DIR:-$HOME}"
  if rpm -q bleachbit >/dev/null 2>&1; then
    printf '%s\n' "$home/.config/bleachbit/cleaners"
  elif command -v flatpak >/dev/null 2>&1 && flatpak info org.bleachbit.BleachBit >/dev/null 2>&1; then
    printf '%s\n' "$home/.var/app/org.bleachbit.BleachBit/config/bleachbit/cleaners"
  else
    return 1
  fi
}

##################################################################################
# User defined variables
##################################################################################
# Where BleachBit looks for cleaners that every user (and root) should see.
BLEACHBIT_SYSTEM_CLEANERS_DIR="${BLEACHBIT_SYSTEM_CLEANERS_DIR:-/usr/share/bleachbit/cleaners}"
BLEACHBIT_OPTION_CACHE=""

##################################################################################
# Helpers: system-wide placement
##################################################################################

bleachbit_xml_validate() {
    local file="$1"
    [ -r "$file" ] || { echo "cannot read ${file}" >&2; return 1; }
    # Python is used instead of xmllint because it is guaranteed to exist
    # (BleachBit itself is a Python program) while xmllint may not be installed.
    python3 - "$file" <<'PY'
import sys
import xml.etree.ElementTree as ET

# Commands accepted by BleachBit's CleanerML (see docs.bleachbit.org/cml/cleanerml).
# Windows-only commands are deliberately absent: these cleaners are Linux-only.
ALLOWED = {"delete", "truncate", "process", "ini", "json", "sqlite.vacuum"}
# Commands that operate on files must say how to find them and where.
NEEDS_PATH = {"delete", "truncate", "ini", "json", "sqlite.vacuum"}
SEARCH_KINDS = {"file", "glob", "walk.all", "walk.files", "walk.top", "deep"}

path = sys.argv[1]
try:
    root = ET.parse(path).getroot()
except ET.ParseError as exc:
    sys.exit(f"{path}: not well-formed XML: {exc}")

if root.tag != "cleaner" or not root.get("id"):
    sys.exit(f"{path}: root element must be <cleaner id=\"...\">")
if root.find("label") is None or root.find("description") is None:
    sys.exit(f"{path}: <cleaner> needs <label> and <description>")

options = root.findall("option")
if not options:
    sys.exit(f"{path}: <cleaner> has no <option>")

for opt in options:
    oid = opt.get("id")
    if not oid:
        sys.exit(f"{path}: <option> without id")
    if opt.find("label") is None or opt.find("description") is None:
        sys.exit(f"{path}: option '{oid}' needs <label> and <description>")
    actions = opt.findall("action")
    if not actions:
        sys.exit(f"{path}: option '{oid}' has no <action>")
    for act in actions:
        cmd = act.get("command")
        if cmd not in ALLOWED:
            sys.exit(f"{path}: option '{oid}': unsupported command '{cmd}'")
        if cmd == "process":
            if not act.get("cmd"):
                sys.exit(f"{path}: option '{oid}': process action needs cmd=")
        elif cmd in NEEDS_PATH:
            if act.get("search") not in SEARCH_KINDS or not act.get("path"):
                sys.exit(f"{path}: option '{oid}': {cmd} needs valid search= and path=")
sys.exit(0)
PY
}

bleachbit_install_cleaner() {
    local src="$1" id dest
    [ "$(id -u)" -eq 0 ] || { echo "bleachbit_install_cleaner: must run as root" >&2; return 1; }
    bleachbit_xml_validate "$src" || return 1
    # The cleaner id is the file name BleachBit users will see in the CLI
    # (<id>.<option>), so keep file name and id identical.
    id="$(python3 -c 'import sys,xml.etree.ElementTree as E;print(E.parse(sys.argv[1]).getroot().get("id"))' "$src")"
    dest="${BLEACHBIT_SYSTEM_CLEANERS_DIR}/${id}.xml"
    # Stock cleaners are owned by the bleachbit RPM and must never be replaced.
    if [ -e "$dest" ] && rpm -qf "$dest" >/dev/null 2>&1; then
        echo "bleachbit_install_cleaner: ${dest} belongs to an installed package; choose another cleaner id" >&2
        return 1
    fi
    install -d -m 0755 -o root -g root "${BLEACHBIT_SYSTEM_CLEANERS_DIR}"
    install -m 0644 -o root -g root "$src" "$dest"
    # New files under /usr/share get the right SELinux type from policy defaults;
    # restorecon makes sure even if the source file came from a home directory.
    if command -v restorecon >/dev/null 2>&1; then restorecon -F "$dest" >/dev/null 2>&1 || true; fi
}

bleachbit_load_options() {
    command -v bleachbit >/dev/null 2>&1 || { echo "bleachbit not installed" >&2; return 1; }
    # Output is one "cleaner.option" per line (docs: command-line-interface).
    BLEACHBIT_OPTION_CACHE="$(bleachbit --list-cleaners 2>/dev/null)"
}

bleachbit_option_exists() {
    # -F fixed string, -x whole line, -q quiet: exact match, no regex surprises.
    printf '%s\n' "$BLEACHBIT_OPTION_CACHE" | grep -Fxq -- "$1"
}