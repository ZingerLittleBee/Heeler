#!/bin/sh
# Heeler's Claude Code answer hook. A PermissionRequest is held open here while
# the terminal dialog stays usable, and Chat may answer it by writing
# `<name>.json`, which is printed as the hook's decision. PostToolUse and Stop
# clear what an answer given in the terminal left behind. It never fails a hook.

LC_ALL=C
export LC_ALL
umask 077

dir=${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/.heeler/claude-answers}
claude=$PPID
input=$(cat)

json_word() {
  printf '%s' "$input" | grep -o "\"$1\":[ ]*\"[A-Za-z0-9_.-]*\"" | head -n 1 | cut -d '"' -f 4
}

event=$(json_word hook_event_name)
tool=$(json_word tool_name)

case $event in
  PermissionRequest)
    [ "$tool" != ExitPlanMode ] || exit 0
    mkdir -p "$dir" 2>/dev/null || exit 0
    name=$dir/$claude.$$
    printf '%s\n' "$input" > "$name.tmp" && mv "$name.tmp" "$name.open" || exit 0
    trap 'rm -f "$name.open" "$name.json"; exit 0' HUP INT TERM
    waited=0
    while [ -e "$name.open" ] && kill -0 "$claude" 2>/dev/null && [ "$waited" -lt 172000 ]; do
      if [ -e "$name.json" ]; then
        cat "$name.json"
        : > "$name.sent"
        break
      fi
      sleep 0.5
      waited=$((waited + 1))
    done
    rm -f "$name.open" "$name.json"
    ;;
  PostToolUse | PostToolUseFailure)
    for open in "$dir/$claude".*.open; do
      [ -e "$open" ] || continue
      if grep -q "\"tool_name\":[ ]*\"$tool\"" "$open"; then rm -f "$open"; fi
    done
    ;;
  Stop)
    rm -f "$dir/$claude".*.open "$dir/$claude".*.sent
    ;;
esac
exit 0
