#!/bin/sh

LC_ALL=C
export LC_ALL
umask 077

dir=${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/.heeler/claude-answers}
claude=$PPID
input=$(cat)

json_field() {
  awk -v target="$1" '
    function ws(c) { return c == " " || c == "\t" || c == "\r" || c == "\n" }
    function skip_ws() { while (i <= n && ws(substr(s, i, 1))) i++ }
    function read_str(   start, c) {
      start = i
      i++
      while (i <= n) {
        c = substr(s, i, 1)
        i++
        if (c == "\\") {
          if (i <= n) i++
        } else if (c == "\"") {
          break
        }
      }
      return substr(s, start, i - start)
    }
    function read_val(keep,   r, c, d, start) {
      skip_ws()
      c = substr(s, i, 1)
      if (c == "\"") {
        r = read_str()
        return keep ? r : ""
      }
      if (c == "{" || c == "[") {
        d = 0
        r = ""
        while (i <= n) {
          c = substr(s, i, 1)
          if (c == "\"") {
            if (keep) r = r read_str()
            else read_str()
            continue
          }
          if (ws(c)) {
            skip_ws()
            continue
          }
          start = i
          while (i <= n) {
            c = substr(s, i, 1)
            if (c == "\"" || ws(c)) break
            if (c == "{" || c == "[") d++
            else if (c == "}" || c == "]") d--
            i++
            if (d == 0) break
          }
          if (keep) r = r substr(s, start, i - start)
          if (d == 0) break
        }
        return r
      }
      start = i
      while (i <= n) {
        c = substr(s, i, 1)
        if (c == "," || c == "}" || c == "]" || ws(c)) break
        i++
      }
      return keep ? substr(s, start, i - start) : ""
    }
    BEGIN { s = "" }
    { s = (NR == 1 ? $0 : s "\n" $0) }
    END {
      n = length(s)
      i = 1
      skip_ws()
      if (substr(s, i, 1) != "{") exit
      i++
      while (i <= n) {
        skip_ws()
        c = substr(s, i, 1)
        if (c == "}") break
        if (c == ",") { i++; continue }
        if (c != "\"") break
        k = read_str()
        skip_ws()
        if (substr(s, i, 1) != ":") break
        i++
        if (k == "\"" target "\"") {
          printf "%s", read_val(1)
          exit
        }
        read_val(0)
      }
    }
  '
}

event=$(printf '%s' "$input" | json_field hook_event_name)

case $event in
  '"PermissionRequest"')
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
  '"PostToolUse"' | '"PostToolUseFailure"')
    tool=$(printf '%s' "$input" | json_field tool_name)
    [ -n "$tool" ] || exit 0
    call_id=$(printf '%s' "$input" | json_field tool_use_id)
    tool_input=$(printf '%s' "$input" | json_field tool_input)
    for open in "$dir/$claude".*.open; do
      [ -e "$open" ] || continue
      open_tool=$(json_field tool_name < "$open")
      [ "$open_tool" = "$tool" ] || continue
      open_id=$(json_field tool_use_id < "$open")
      if [ -n "$call_id" ] && [ -n "$open_id" ]; then
        [ "$open_id" = "$call_id" ] || continue
      else
        open_input=$(json_field tool_input < "$open")
        [ "$open_input" = "$tool_input" ] || continue
      fi
      rm -f "$open"
    done
    ;;
  '"Stop"')
    rm -f "$dir/$claude".*.open "$dir/$claude".*.sent
    ;;
esac
exit 0
