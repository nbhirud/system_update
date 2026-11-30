#!/usr/bin/env bash
##################################################################################
# helper_opensnitch.sh
##################################################################################
# Purpose
#   Create OpenSnitch (process-aware egress firewall) rule files from a setup
#   script, but ONLY when OpenSnitch is actually installed.
#
# Usage
#   source "$HELPER_DIR/helper_opensnitch.sh"
#   if opensnitch_is_present; then
#     opensnitch_write_rule "allow-foo" allow false "Foo updater" \
#         '^.*/\.local/share/foo/bin/.*' '(^|\.)foo\.com$'
#   fi
#
# Arguments of opensnitch_write_rule
#   1 name         file name without .json (also the rule name shown in the UI)
#   2 action       allow | deny | reject
#   3 precedence   true | false  (true = wins over normal allow rules; use for deny)
#   4 description  free text
#   5 process_re   regex matched against the binary path ("" = any process)
#   6 host_re      regex matched against the destination host ("" = any host)
#
# Notes
#   - Paths are regexes, so a rule can be synced between machines (Syncthing)
#     even when the home directory differs: use '^.*/\.local/...' not '/home/x/...'.
#   - The daemon watches the rules directory and reloads rules automatically.
#   - Needs: jq, sudo (rules directory is root-owned).
#   - Rule JSON layout follows the OpenSnitch rule format: "operator" of type
#     "list" holds the conditions, which are ANDed together.
#
# Additional functions (added later; the ones above are unchanged)
#   opensnitch_write_rule_conditions <name> <action> <precedence> <description> <condition>...
#       Generic variant for rules that need other operands than process.path and
#       dest.host. Each <condition> is "operand,type,data"; all are ANDed.
#       The split happens on the first two commas only, so data may contain commas.
#         operand: process.path | process.command | process.env.<NAME> | dest.ip |
#                  dest.host | dest.port | dest.network | protocol | iface.out | ...
#         type:    simple | regexp | network
#       Example (qBittorrent via VPN only):
#         opensnitch_write_rule_conditions qbittorrent-allow-vpn allow true "qBittorrent via VPN" \
#             'process.path,regexp,^/app/bin/qbittorrent$' 'iface.out,regexp,^(proton0|lo)$'
#   opensnitch_remove_rule <name>
#       Deletes <rules dir>/<name>.json if it exists (no error if it does not).
#   opensnitch_write_rule is now a thin wrapper over opensnitch_write_rule_conditions and
#   produces exactly the same JSON as before.
##################################################################################

if [ -n "${HELPER_OPENSNITCH_LOADED:-}" ]; then
  return 0
fi
HELPER_OPENSNITCH_LOADED=1

opensnitch_rules_dir() {
  printf '%s\n' "${OPENSNITCH_RULES_DIR:-/etc/opensnitchd/rules}"
}

# True when the rules directory exists (i.e. OpenSnitch daemon is installed).
opensnitch_is_present() {
  [ -d "$(opensnitch_rules_dir)" ]
}

# Generic writer. Conditions come as "operand,type,data" strings (see header).
opensnitch_write_rule_conditions() {
  local name="$1" action="$2" precedence="$3" description="$4"
  shift 4
  local rules_dir tmp now

  rules_dir="$(opensnitch_rules_dir)"
  [ -d "$rules_dir" ] || return 1
  command -v jq >/dev/null 2>&1 || return 1

  now="$(date -u +%Y-%m-%dT%H:%M:%S.000000000Z)"
  tmp="$(mktemp)"

  # One list entry per condition. `data` carries the same list as a JSON string,
  # which is how OpenSnitch stores list operators. capture() splits on the first
  # two commas only, so the data part may contain commas.
  jq -n \
    --arg name "$name" --arg action "$action" --arg prec "$precedence" \
    --arg desc "$description" --arg now "$now" '
    [ $ARGS.positional[]
      | capture("^(?<operand>[^,]*),(?<type>[^,]*),(?<data>.*)$")
      | {type:.type, operand:.operand, sensitive:false, data:.data} ] as $ops
    | { created:$now, updated:$now, name:$name, description:$desc,
        enabled:true, precedence:($prec == "true"), nolog:false,
        action:$action, duration:"always",
        operator:{ type:"list", operand:"list", sensitive:false,
                   data:($ops | tojson), list:$ops } }' --args "$@" >"$tmp" || { rm -f "$tmp"; return 1; }

  sudo install -D -m 0644 -o root -g root "$tmp" "$rules_dir/$name.json" || { rm -f "$tmp"; return 1; }
  rm -f "$tmp"
}

# Original API, unchanged for existing callers: optional process and host regexes.
opensnitch_write_rule() {
  local name="$1" action="$2" precedence="$3" description="$4"
  local proc_re="${5:-}" host_re="${6:-}"
  local -a conds=()

  if [ -n "$proc_re" ]; then conds+=("process.path,regexp,${proc_re}"); fi
  if [ -n "$host_re" ]; then conds+=("dest.host,regexp,${host_re}"); fi

  opensnitch_write_rule_conditions "$name" "$action" "$precedence" "$description" "${conds[@]}"
}

opensnitch_remove_rule() {
  local f
  f="$(opensnitch_rules_dir)/$1.json"
  if [ -e "$f" ]; then sudo rm -f -- "$f"; fi
}
