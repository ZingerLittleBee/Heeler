#!/bin/sh
# Heeler's Claude Code hook for tmux Panes (ADR 0046). The app keeps this one
# file in Heeler's own directory on the Host, apart from the Host Helper, and
# Heeler's hook entries run it for each event they name. Inside a tmux Pane it
# writes the Pane's `@heeler-status`, continuing its counts as
# plugin/test-vectors/tmux-heeler-status-v1.json says, and `@heeler-session`,
# through the tmux the app stored for the server named in `TMUX`. Outside a
# tmux Pane, for a Claude Code that does not lead the Pane's foreground, or
# without stored paths for that server, it does nothing. It never fails a hook.
#
# `hook.sh continue <value> <state> <app> [kind] [msg]` prints what a report
# makes of a value, which the shared vector checks.

LC_ALL=C
export LC_ALL

APP=claude-code
STATUS_OPTION=@heeler-status
SESSION_OPTION=@heeler-session
# The questions Claude Code has open in this Pane while it reads blocked: the
# asking process, then one entry per question, each its tool's fingerprint, or
# `u` for a prompt that named no tool.
ASK_OPTION=@heeler-ask
# Programs known to report done, so their idle ends no turn (the shared vector).
DONE_REPORTERS="claude-code codex pi omp grok grok-build droid antigravity"
# Characters, as the Pi extension keeps a message.
MESSAGE_LIMIT=512

JSON_MEMBERS='
function blank(c) { return c == " " || c == "\t" || c == "\n" || c == "\r" }
function skip_blanks() { while (at <= n && blank(substr(text, at, 1))) at++ }
function skip_string(   c) {
  at++
  while (at <= n) {
    c = substr(text, at, 1)
    if (c == "\\") at += 2
    else if (c == "\"") { at++; return 1 }
    else at++
  }
  return 0
}
function skip_value(   c, depth) {
  c = substr(text, at, 1)
  if (c == "\"") return skip_string()
  if (c == "{" || c == "[") {
    depth = 0
    while (at <= n) {
      c = substr(text, at, 1)
      if (c == "\"") { if (!skip_string()) return 0; continue }
      if (c == "{" || c == "[") depth++
      else if (c == "}" || c == "]") { depth--; if (depth == 0) { at++; return 1 } }
      at++
    }
    return 0
  }
  while (at <= n) {
    c = substr(text, at, 1)
    if (c == "," || c == "}" || c == "]" || blank(c)) break
    at++
  }
  return 1
}
function parse_obj(src, wlist, stop_k, pref,   count, k, names, wanted, start, key, value) {
  split("", wanted)
  count = split(wlist, names, " ")
  for (k = 1; k <= count; k++) wanted[names[k]] = 1
  text = src; n = length(text); at = 1
  skip_blanks()
  if (substr(text, at, 1) != "{") return
  at++
  while (1) {
    skip_blanks()
    if (substr(text, at, 1) != "\"") return
    start = at
    if (!skip_string()) return
    key = substr(text, start + 1, at - start - 2)
    if (stop_k != "" && key == stop_k) return
    skip_blanks()
    if (substr(text, at, 1) != ":") return
    at++
    skip_blanks()
    start = at
    if (!skip_value()) return
    if (key in wanted) {
      value = substr(text, start, at - start)
      gsub(/[\t\n\r]/, " ", value)
      print pref key "\t" value
    }
    skip_blanks()
    if (substr(text, at, 1) != ",") return
    at++
  }
}
BEGIN {
  if (paths_file != "") {
    pt = ""
    while ((getline pl < paths_file) > 0) pt = pt == "" ? pl : pt "\n" pl
    close(paths_file)
    parse_obj(pt, "executable socket", "", "__p_")
  }
}
{ body = NR == 1 ? $0 : body "\n" $0 }
END {
  parse_obj(body, want, stop, "")
}'

# Five fields from `#{pid} #{q:pane_tty} #{q:@heeler-status} #{q:@heeler-ask} #{q:@heeler-session} .`,
# unescaping `#{q:...}` (`format_quote_shell`, with the `{`, `}`, tab and newline tmux 3.8 added)
# and tmux 3.4/3.5a `strvis` (`\$`, C escapes, `\ooo`).
PANE_FIELDS='
function qf(   r, b, c, d, k) {
  r = ""
  while (p <= e) {
    b = 0
    while (p <= e && substr(s, p, 1) == "\\") { b++; p++ }
    if (p > e) return 0
    c = substr(s, p, 1)
    if (b == 0) {
      if (c == " ") { p++; v = r; return 1 }
      if (index("|&;<>()$`\"\047*?[#=%", c)) return 0
      r = r c; p++; continue
    }
    if (c == "$") {
      for (k = int((b - 1) / 2); k > 0; k--) r = r "\\"
      r = r "$"; p++; continue
    }
    for (k = int(b / 2); k > 0; k--) r = r "\\"
    if (b % 2 == 0) continue
    if (index("|&;<>(){}`\"\047*?[# =%\n\t", c)) { r = r c; p++; continue }
    if (c == "a") { r = r sprintf("%c", 7); p++; continue }
    if (c == "b") { r = r sprintf("%c", 8); p++; continue }
    if (c == "f") { r = r sprintf("%c", 12); p++; continue }
    if (c == "r") { r = r sprintf("%c", 13); p++; continue }
    if (c == "v") { r = r sprintf("%c", 11); p++; continue }
    d = substr(s, p, 3)
    if (d ~ /^[0-7][0-7][0-7]$/ && d != "000") {
      r = r sprintf("%c", substr(d, 1, 1) * 64 + substr(d, 2, 1) * 8 + substr(d, 3, 1))
      p += 3; continue
    }
    return 0
  }
  return 0
}
{ s = NR == 1 ? $0 : s "\n" $0 }
END {
  e = length(s)
  sp = index(s, " ")
  if (sp <= 1) exit
  pid = substr(s, 1, sp - 1)
  if (pid !~ /^[0-9]+$/) exit
  p = sp + 1
  if (!qf() || index(v, "\n")) exit
  tty = v
  if (!qf()) exit
  st = v; gsub(/\n/, "\r", st)
  if (!qf()) exit
  ask = v; gsub(/\n/, "\r", ask)
  if (!qf()) exit
  sess = index(v, "\n") ? "" : v
  if (substr(s, p) != ".") exit
  print pid
  print tty
  print st
  print ask
  print sess
  print "."
}'

json_text_val() {
  jt_val=
  case $1 in
    \"*\") ;;
    *) return 1 ;;
  esac
  jt_raw=${1#\"}
  jt_raw=${jt_raw%\"}
  case $jt_raw in
    *\\u*) return 1 ;;
    *\\*) jt_val=$(printf '%s' "$jt_raw" | sed -e 's/\\"/"/g' -e 's/\\\//\//g' -e 's/\\\\/\\/g') ;;
    *) jt_val=$jt_raw ;;
  esac
  return 0
}

# OSC 7501's message from a JSON string literal: its first line, control
# characters as spaces, trimmed, at most MESSAGE_LIMIT characters, in base64.
# Nothing for an empty one.
JSON_MESSAGE='
function hex(c) { return index("0123456789abcdef", tolower(c)) - 1 }
function put(code) {
  if (code < 32 || code == 127 || (code >= 128 && code < 160)) code = 32
  if (code < 128) { out[++len] = code }
  else if (code < 2048) { out[++len] = 192 + int(code / 64); out[++len] = 128 + code % 64 }
  else if (code < 65536) {
    out[++len] = 224 + int(code / 4096); out[++len] = 128 + int(code / 64) % 64; out[++len] = 128 + code % 64
  } else {
    out[++len] = 240 + int(code / 262144); out[++len] = 128 + int(code / 4096) % 64
    out[++len] = 128 + int(code / 64) % 64; out[++len] = 128 + code % 64
  }
  chars++
}
{ for (k = 1; k <= NF; k++) bytes[++total] = $k }
END {
  if (total < 2 || bytes[1] != 34) exit
  len = 0; chars = 0; k = 2
  while (k < total && chars < limit) {
    b = bytes[k]
    if (b == 92) {
      e = bytes[k + 1]
      if (e == 110 || e == 114) break
      if (e == 117) {
        code = 0
        for (d = 2; d <= 5; d++) code = code * 16 + hex(sprintf("%c", bytes[k + d]))
        k += 6
        if (code >= 55296 && code < 56320 && bytes[k] == 92 && bytes[k + 1] == 117) {
          low = 0
          for (d = 2; d <= 5; d++) low = low * 16 + hex(sprintf("%c", bytes[k + d]))
          if (low >= 56320 && low < 57344) { code = 65536 + (code - 55296) * 1024 + (low - 56320); k += 6 }
        }
        put(code)
        continue
      }
      if (e == 116 || e == 98 || e == 102) put(32)
      else put(e)
      k += 2
      continue
    }
    if (b == 10 || b == 13) break
    if (b < 32 || b == 127) { put(32); k++; continue }
    out[++len] = b
    if (b < 128 || b >= 192) chars++
    k++
    while (k < total && bytes[k] >= 128 && bytes[k] < 192) { out[++len] = bytes[k]; k++ }
  }
  first = 1
  while (first <= len && (out[first] == 32 || out[first] == 9)) first++
  while (len >= first && (out[len] == 32 || out[len] == 9)) len--
  alphabet = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
  line = ""
  for (k = first; k <= len; k += 3) {
    a = out[k]; b1 = k + 1 <= len ? out[k + 1] : 0; c = k + 2 <= len ? out[k + 2] : 0
    word = a * 65536 + b1 * 256 + c
    line = line substr(alphabet, int(word / 262144) + 1, 1) substr(alphabet, int(word / 4096) % 64 + 1, 1)
    line = line (k + 1 <= len ? substr(alphabet, int(word / 64) % 64 + 1, 1) : "=")
    line = line (k + 2 <= len ? substr(alphabet, word % 64 + 1, 1) : "=")
  }
  if (line != "") print line
}'

status_message() {
  [ -n "$1" ] || return 0
  printf '%s' "$1" | od -An -v -tu1 | awk -v limit="$MESSAGE_LIMIT" "$JSON_MESSAGE"
}

count_of_val() {
  case $1 in
    '' | *[!0-9]*) count_val=0 ;;
    *)
      number=${1#"${1%%[!0]*}"}
      count_val=${number:-0}
      ;;
  esac
}

read_status() {
  s_state= s_app= s_turn=0 s_blocked=0 s_at=
  saved_ifs=$IFS
  IFS=:
  set -f
  set -- $1
  set +f
  IFS=$saved_ifs
  for word in "$@"; do
    case $word in
      *=*) ;;
      *) continue ;;
    esac
    case ${word%%=*} in
      state) s_state=${word#*=} ;;
      app) s_app=${word#*=} ;;
      turn) count_of_val "${word#*=}"; s_turn=$count_val ;;
      blocked) count_of_val "${word#*=}"; s_blocked=$count_val ;;
      at)
        case ${word#*=} in
          '' | *[!0-9]*) s_at= ;;
          *) s_at=${word#*=} ;;
        esac
        ;;
    esac
  done
}

reports_done() {
  for reporter in $DONE_REPORTERS; do
    [ "$reporter" = "$1" ] && return 0
  done
  return 1
}

now_val() {
  now_val=$(date +%s 2>/dev/null)
  case $now_val in
    '' | *[!0-9]*) now_val= ;;
    *) now_val=${now_val}000 ;;
  esac
}

continue_status_val() {
  read_status "$1"
  state=$2 app=$3 kind=${4-} msg=${5-}
  if [ "$state" = clear ]; then
    cs_out="turn=$s_turn:blocked=$s_blocked"
    return
  fi
  same=0
  [ -n "$s_state" ] && [ "$s_app" = "$app" ] && same=1
  turn=$s_turn
  if [ "$same" = 1 ]; then
    case $s_state:$state in
      working:done | working:error | blocked:done | blocked:error) turn=$((turn + 1)) ;;
      working:idle) reports_done "$app" || turn=$((turn + 1)) ;;
    esac
  fi
  blocked=$s_blocked
  if [ "$state" = blocked ] && ! { [ "$same" = 1 ] && [ "$s_state" = blocked ]; }; then
    blocked=$((blocked + 1))
  fi
  keeps=0
  if [ "$same" = 1 ]; then
    case $s_state:$state in
      idle:done | done:idle) keeps=1 ;;
      *) [ "$s_state" != "$state" ] || keeps=1 ;;
    esac
  fi
  if [ "$keeps" = 1 ]; then
    at=$s_at
  else
    now_val
    at=$now_val
  fi
  words="state=$state:app=$app"
  [ -z "$kind" ] || words="$words:kind=$kind"
  [ -z "$msg" ] || words="$words:msg=$msg"
  cs_out="$words:turn=$turn:blocked=$blocked${at:+:at=$at}"
}

continue_status() {
  continue_status_val "$@"
  printf '%s\n' "$cs_out"
}

os_name=
detect_os() {
  [ -n "$os_name" ] && return 0
  if [ -d /proc/self ]; then
    os_name=Linux
  else
    os_name=$(uname -s)
  fi
}

data_home_val() {
  [ -n "${HOME-}" ] || return 1
  detect_os
  case $os_name in
    Darwin) data_dir="$HOME/Library/Application Support" ;;
    *)
      case ${XDG_DATA_HOME-} in
        /*) data_dir=$XDG_DATA_HOME ;;
        *) data_dir="$HOME/.local/share" ;;
      esac
      ;;
  esac
}

resolved() {
  dir=${1%/*}
  [ -n "$dir" ] || dir=/
  folder=$(cd -P -- "$dir" 2>/dev/null && pwd -P) || return 1
  printf '%s/%s\n' "$folder" "${1##*/}"
}

process_start() {
  detect_os
  case $os_name in
    Linux)
      stat=$(cat "/proc/$1/stat" 2>/dev/null) || return 1
      fields=${stat##*') '}
      set -f
      set -- $fields
      set +f
      [ "$#" -ge 20 ] || return 1
      shift 19
      case $1 in
        '' | *[!0-9]*) return 1 ;;
      esac
      printf '%s\n' "$1"
      ;;
    *)
      start=$(TZ=UTC /bin/ps -o lstart= -p "$1" 2>/dev/null) || return 1
      start=${start#"${start%%[! ]*}"}
      start=${start%"${start##*[! ]}"}
      [ -n "$start" ] || return 1
      printf '%s\n' "$start"
      ;;
  esac
}

plain_value() {
  case $1 in
    *[!A-Za-z0-9=:+/._\ -]*) return 1 ;;
  esac
  return 0
}

parse_pane_fields() {
  live_pid= pane_tty= status= open= saved_session=
  case $1 in
    *\\* | *"$NL"*) ;;
    *' .')
      body=${1%' .'}
      case $body in
        *'|'* | *'&'* | *';'* | *'<'* | *'>'* | *'('* | *')'* | *'$'* | *'`'* | *'"'* | *"'"* | *'*'* | *'?'* | *'['* | *'#'* | *'='* | *'%'*) ;;
        *)
          px=$body
          live_pid=${px%%' '*}; [ "$live_pid" != "$px" ] || return 1; px=${px#*' '}
          pane_tty=${px%%' '*}; [ "$pane_tty" != "$px" ] || return 1; px=${px#*' '}
          status=${px%%' '*}; [ "$status" != "$px" ] || return 1; px=${px#*' '}
          open=${px%%' '*}; [ "$open" != "$px" ] || return 1; px=${px#*' '}
          saved_session=$px
          case $live_pid in '' | *[!0-9]*) return 1 ;; esac
          case $saved_session in *' '*) return 1 ;; esac
          return 0
          ;;
      esac
      ;;
  esac
  parsed=$(printf '%s\n' "$1" | awk "$PANE_FIELDS")
  [ -n "$parsed" ] || return 1
  end_mark=
  {
    IFS= read -r live_pid
    IFS= read -r pane_tty
    IFS= read -r status
    IFS= read -r open
    IFS= read -r saved_session
    IFS= read -r end_mark
  } <<EOF
$parsed
EOF
  [ "$end_mark" = . ]
}

NL='
'
TAB='	'

hook() {
  pane=${TMUX_PANE-}
  case $pane in
    %*) ;;
    *) return ;;
  esac
  case ${pane#%} in
    '' | *[!0-9]*) return ;;
  esac
  environment=${TMUX-}
  socket=${environment%,*,*}
  [ "$socket" != "$environment" ] || return
  server_pid=${environment#"$socket",}
  server_pid=${server_pid%%,*}
  case $socket in
    /*) ;;
    *) return ;;
  esac
  case $server_pid in
    '' | *[!0-9]*) return ;;
  esac
  data_home_val || return
  paths_file="$data_dir/heeler/host-helper/tmux/${socket##*/}/paths.json"
  [ -r "$paths_file" ] || return

  parsed_in=$(awk -v paths_file="$paths_file" -v want="hook_event_name source notification_type tool_name tool_input session_id transcript_path last_assistant_message" -v stop="tool_response" "$JSON_MEMBERS") || return

  stored_executable= stored_socket=
  event= source= notification= tool= input= session= transcript= message=
  while IFS="$TAB" read -r key value; do
    case $key in
      __p_executable) json_text_val "$value" && stored_executable=$jt_val ;;
      __p_socket) json_text_val "$value" && stored_socket=$jt_val ;;
      hook_event_name) json_text_val "$value" && event=$jt_val ;;
      source) json_text_val "$value" && source=$jt_val ;;
      notification_type) json_text_val "$value" && notification=$jt_val ;;
      tool_name) tool=$value ;;
      tool_input) input=$value ;;
      session_id) session=$value ;;
      transcript_path) transcript=$value ;;
      last_assistant_message) message=$value ;;
    esac
  done <<EOF
$parsed_in
EOF

  case $stored_executable in
    /*) ;;
    *) return ;;
  esac
  [ -n "$stored_socket" ] || return
  if [ "$stored_socket" != "$socket" ]; then
    [ "$(resolved "$stored_socket")" = "$(resolved "$socket")" ] || return
  fi
  tmux=$stored_executable

  report= kind= msg= settles= asks=
  case $event in
    SessionStart)
      case $source in
        startup | resume | clear) report=idle ;;
      esac
      ;;
    UserPromptSubmit) report=working settles=1 ;;
    PreToolUse) report=working ;;
    PostToolUse | PostToolUseFailure) report=working ;;
    PermissionRequest) report=blocked kind=permission asks=tool ;;
    Notification)
      case $notification in
        permission_prompt) report=blocked kind=permission asks=u ;;
        idle_prompt) report=idle ;;
      esac
      ;;
    Stop) report=done settles=1 ;;
    StopFailure) report=error settles=1 msg=$(status_message "$message") ;;
    SessionEnd) report=clear settles=1 ;;
  esac
  [ -n "$report" ] || [ -n "$session" ] || return

  question=
  case $event in
    PermissionRequest | PostToolUse | PostToolUseFailure)
      set -f
      set -- $(printf '%s\n%s' "$tool" "$input" | cksum)
      set +f
      question="${1-}-${2-}"
      ;;
  esac
  [ "$asks" = u ] && question=u

  claude=$PPID
  attempt=0
  while [ "$attempt" -lt 3 ]; do
    attempt=$((attempt + 1))
    read=$("$tmux" -N -u -S "$socket" display-message -p -t "$pane" \
      "#{pid} #{q:pane_tty} #{q:$STATUS_OPTION} #{q:$ASK_OPTION} #{q:$SESSION_OPTION} ." 2>/dev/null) || return
    parse_pane_fields "$read" || return
    [ "$live_pid" = "$server_pid" ] || return
    if [ "$attempt" = 1 ]; then
      set -f
      set -- $(ps -o pgid= -o tpgid= -o tty= -p "$claude" 2>/dev/null)
      set +f
      [ "${1-}" = "$claude" ] && [ "${2-}" = "$claude" ] && [ "/dev/${3-}" = "$pane_tty" ] || return
      write_session
    fi
    [ -n "$report" ] || return

    read_status "$status"
    holding=
    if [ "$s_state" = blocked ] && [ "$s_app" = "$APP" ]; then
      set -f
      set -- $open
      set +f
      [ "${1-}" = "$claude" ] && holding=1
    fi
    next=$status
    next_open=$open
    if [ -n "$settles" ] || [ -z "$holding" ]; then
      continue_status_val "$status" "$report" "$APP" "$kind" "$msg"
      next=$cs_out
      if [ "$report" = blocked ]; then next_open="$claude $question"; else next_open=; fi
    elif [ "$report" = blocked ] && [ "$asks" = tool ]; then
      next_open="$open $question"
    elif [ "$event" = PostToolUse ] || [ "$event" = PostToolUseFailure ]; then
      shift
      remaining= answered=
      for entry in "$@"; do
        if [ -z "$answered" ] && [ "$entry" = "$question" ]; then answered=1; else remaining="$remaining $entry"; fi
      done
      [ -n "$answered" ] || return
      if [ -n "$remaining" ]; then
        next_open="$claude$remaining"
      else
        continue_status_val "$status" working "$APP"
        next=$cs_out
        next_open=
      fi
    else
      return
    fi
    [ "$next" != "$status" ] || [ "$next_open" != "$open" ] || return

    if plain_value "$status" && plain_value "$open"; then
      result=$("$tmux" -N -u -S "$socket" \
        if-shell -F -t "$pane" "#{&&:#{==:#{$STATUS_OPTION},$status},#{==:#{$ASK_OPTION},$open}}" \
        "set-option -p -t '$pane' $STATUS_OPTION '$next' ; set-option -p -t '$pane' $ASK_OPTION '$next_open'" \
        \; display-message -p -t "$pane" "#{$STATUS_OPTION}
#{$ASK_OPTION}." 2>/dev/null) || return
      [ "$result" = "$next
$next_open." ] && return
    else
      "$tmux" -N -S "$socket" set-option -p -t "$pane" "$STATUS_OPTION" "$next" \; \
        set-option -p -t "$pane" "$ASK_OPTION" "$next_open" >/dev/null 2>&1
      return
    fi
  done
}

# The session Chat verifies (ADR 0034): its id, its Transcript, and this
# Claude Code's pid and start. Written when it names another session or process.
write_session() {
  [ -n "$session" ] || return 0
  [ "$event" != SessionEnd ] || return 0
  value="{\"session\":$session"
  [ -z "$transcript" ] || value="$value,\"file\":$transcript"
  value="$value,\"pid\":$claude"
  case $saved_session in
    "$value,"* | "$value}") return 0 ;;
  esac
  start=$(process_start "$claude") && value="$value,\"start\":\"$start\""
  "$tmux" -N -S "$socket" set-option -p -t "$pane" "$SESSION_OPTION" "$value}" >/dev/null 2>&1
  return 0
}

if [ "${1-}" = continue ]; then
  shift
  continue_status "$@"
  exit 0
fi
hook
exit 0
