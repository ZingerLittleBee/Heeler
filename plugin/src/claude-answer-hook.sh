#!/bin/sh

LC_ALL=C
export LC_ALL
umask 077

dir=${HEELER_CLAUDE_ANSWERS_DIR:-$HOME/.heeler/claude-answers}
claude=$PPID
input=$(cat)

json_field() {
  awk -v target="$1" '
    function trailing_bs(str,   k, j) {
      k = length(str)
      if (k == 0 || substr(str, k, 1) != "\\") return 0
      j = 1
      while (j < k && substr(str, k - j, 1) == "\\") j++
      return j
    }
    BEGIN {
      RS = "\""
      in_str = 0
      depth = 0
      state = "start"
      keep = 0
      val = ""
      sbuf = ""
    }
    {
      if (in_str) {
        if (trailing_bs($0) % 2 == 1) {
          if (keep || (depth == 1 && state == "key")) sbuf = sbuf $0 "\""
          next
        }
        in_str = 0
        if (depth == 1 && state == "key") {
          k = "\"" sbuf $0 "\""
          sbuf = ""
          state = "colon"
        } else if (depth == 1 && state == "val") {
          if (keep) {
            printf "\"%s%s\"", sbuf, $0
            exit
          }
          sbuf = ""
          state = "after_val"
        } else if (depth > 1 && keep) {
          val = val "\"" sbuf $0 "\""
          sbuf = ""
        } else {
          sbuf = ""
        }
        next
      }

      if (depth > 1 && !keep && index($0, "}") == 0 && index($0, "]") == 0) {
        if (index($0, "{") || index($0, "[")) {
          seg = $0
          depth += gsub(/\{/, "", seg) + gsub(/\[/, "", seg)
        }
        in_str = 1
        next
      }

      seg = $0
      gsub(/[ \t\r\n]+/, "", seg)
      m = length(seg)
      for (j = 1; j <= m; j++) {
        c = substr(seg, j, 1)
        if (depth == 0) {
          if (c == "{") {
            depth = 1
            state = "key"
          } else {
            exit
          }
        } else if (depth == 1) {
          if (state == "key") {
            if (c == "}") exit
            if (c == ",") continue
            exit
          } else if (state == "colon") {
            if (c == ":") {
              keep = (k == "\"" target "\"")
              val = ""
              state = "val"
            } else {
              exit
            }
          } else if (state == "val") {
            if (c == "{" || c == "[") {
              depth++
              if (keep) val = val c
            } else if (c == "," || c == "}") {
              if (keep) {
                printf "%s", val
                exit
              }
              if (c == "}") exit
              state = "key"
            } else {
              if (keep) val = val c
            }
          } else if (state == "after_val") {
            if (c == ",") state = "key"
            else if (c == "}") exit
            else exit
          }
        } else {
          if (keep) val = val c
          if (c == "{" || c == "[") depth++
          else if (c == "}" || c == "]") {
            depth--
            if (depth == 1) {
              if (keep) {
                printf "%s", val
                exit
              }
              state = "after_val"
            }
          }
        }
      }
      in_str = 1
    }
  '
}

event=$(printf '%s' "$input" | json_field hook_event_name)

case $event in
  '"PermissionRequest"')
    mkdir -p "$dir" 2>/dev/null || exit 0
    name=$dir/$claude.$$
    printf '%s\n' "$input" > "$name.tmp" && mv "$name.tmp" "$name.open" || exit 0
    trap 'rm -f "$name.open" "$name.json" "$name.taken"; exit 0' HUP INT TERM
    waited=0
    while [ -e "$name.open" ] && kill -0 "$claude" 2>/dev/null && [ "$waited" -lt 172000 ]; do
      if [ -e "$name.json" ] && mv "$name.json" "$name.taken" 2>/dev/null; then
        cat "$name.taken"
        : > "$name.sent"
        break
      fi
      sleep 0.5
      waited=$((waited + 1))
    done
    rm -f "$name.open" "$name.json" "$name.taken"
    ;;
  '"PostToolUse"' | '"PostToolUseFailure"')
    has_open=0
    for open in "$dir/$claude".*.open; do
      if [ -e "$open" ]; then
        has_open=1
        break
      fi
    done
    [ "$has_open" -eq 1 ] || exit 0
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
    rm -f "$dir/$claude".*.open
    ;;
esac
exit 0
