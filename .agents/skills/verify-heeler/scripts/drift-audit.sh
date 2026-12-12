#!/usr/bin/env bash
set -euo pipefail

JSON_MODE=0
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/../../../.." && pwd)"
FEATURE_MAP="$(cd "${SCRIPT_DIR}/.." && pwd)/references/feature-map.md"

while [[ $# -gt 0 ]]; do
  case "$1" in
    --json)
      JSON_MODE=1
      shift
      ;;
    --repo)
      REPO_ROOT="$(cd "$2" && pwd)"
      shift 2
      ;;
    --feature-map)
      FEATURE_MAP="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

emit_result() {
  local status="$1"
  local pinned="$2"
  local head_sha="$3"
  local reason="$4"
  local drifted_views_file="$5"
  local makefile_changed="$6"
  local makefile_targets_file="$7"
  local missing_files_file="$8"
  local exit_code="$9"

  if [[ "$JSON_MODE" -eq 1 ]]; then
    python3 - "$status" "$REPO_ROOT" "$FEATURE_MAP" "$pinned" "$head_sha" "$reason" "$drifted_views_file" "$makefile_changed" "$makefile_targets_file" "$missing_files_file" <<'PY'
import json
import sys
from pathlib import Path

status, repo, fmap, pinned, head_sha, reason, views_p, mk_changed, mk_targets_p, missing_p = sys.argv[1:11]

def read_lines(path_str: str) -> list[str]:
    if not path_str:
        return []
    p = Path(path_str)
    if not p.is_file():
        return []
    return [line.strip() for line in p.read_text(encoding="utf-8").splitlines() if line.strip()]

payload = {
    "status": status,
    "repo": repo,
    "feature_map": fmap,
    "pinned_commit": pinned or None,
    "head_commit": head_sha or None,
    "drifted_view_files": read_lines(views_p),
    "makefile_changed": mk_changed == "1",
    "changed_makefile_targets": read_lines(mk_targets_p),
    "missing_referenced_files": read_lines(missing_p),
}
if reason:
    payload["reason"] = reason
print(json.dumps(payload, indent=2))
PY
  else
    echo "Heeler Drift Audit: ${status}"
    echo "  repo:          ${REPO_ROOT}"
    echo "  feature_map:   ${FEATURE_MAP}"
    echo "  pinned_commit: ${pinned:-<missing>}"
    echo "  head_commit:   ${head_sha:-<unknown>}"
    if [[ -n "$reason" ]]; then
      echo "  reason:        ${reason}"
    fi
    if [[ -n "$drifted_views_file" && -s "$drifted_views_file" ]]; then
      echo "  drifted_view_files:"
      sed 's/^/    - /' "$drifted_views_file"
    fi
    if [[ "$makefile_changed" == "1" ]]; then
      echo "  makefile_changed: true"
      if [[ -n "$makefile_targets_file" && -s "$makefile_targets_file" ]]; then
        echo "  changed_makefile_targets:"
        sed 's/^/    - /' "$makefile_targets_file"
      fi
    fi
    if [[ -n "$missing_files_file" && -s "$missing_files_file" ]]; then
      echo "  missing_referenced_files:"
      sed 's/^/    - /' "$missing_files_file"
    fi
  fi
  exit "$exit_code"
}

if [[ ! -f "$FEATURE_MAP" ]]; then
  emit_result "blocked" "" "" "feature-map.md not found at ${FEATURE_MAP}" "" "0" "" "" 2
fi

if ! git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  emit_result "blocked" "" "" "not a git repository: ${REPO_ROOT}" "" "0" "" "" 2
fi

HEAD_SHA="$(git -C "$REPO_ROOT" rev-parse HEAD 2>/dev/null || true)"
if [[ -z "$HEAD_SHA" ]]; then
  emit_result "blocked" "" "" "unable to resolve HEAD commit" "" "0" "" "" 2
fi

PINNED_SHA="$(sed -n 's/^[[:space:]]*pinned_commit:[[:space:]]*\([0-9a-fA-F]\{7,40\}\)[[:space:]]*$/\1/p' "$FEATURE_MAP" | head -n 1)"
if [[ -z "$PINNED_SHA" ]]; then
  emit_result "blocked" "" "$HEAD_SHA" "pinned_commit not found in ${FEATURE_MAP}" "" "0" "" "" 2
fi

if ! git -C "$REPO_ROOT" cat-file -e "${PINNED_SHA}^{commit}" 2>/dev/null; then
  emit_result "blocked" "$PINNED_SHA" "$HEAD_SHA" "pinned_commit ${PINNED_SHA} is not present in local git history" "" "0" "" "" 2
fi

TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

DRIFTED_VIEWS="${TMP_DIR}/drifted_views.txt"
MAKEFILE_TARGETS="${TMP_DIR}/makefile_targets.txt"
MISSING_FILES="${TMP_DIR}/missing_files.txt"
: > "$DRIFTED_VIEWS"
: > "$MAKEFILE_TARGETS"
: > "$MISSING_FILES"

git -C "$REPO_ROOT" diff --name-only "${PINNED_SHA}..HEAD" -- Sources/Heeler/ | grep '\.swift$' | sort -u > "$DRIFTED_VIEWS" || true

MAKEFILE_CHANGED=0
if git -C "$REPO_ROOT" diff --name-only "${PINNED_SHA}..HEAD" -- Makefile | grep -qx 'Makefile'; then
  MAKEFILE_CHANGED=1
  python3 - "$REPO_ROOT" "$PINNED_SHA" "$HEAD_SHA" > "$MAKEFILE_TARGETS" <<'PY'
import re
import subprocess
import sys

repo, old_sha, new_sha = sys.argv[1:4]
rule_re = re.compile(r"^([A-Za-z0-9_./ -]+):(.*)$")
assign_re = re.compile(r"^\s*[A-Za-z0-9_]+\s*[:+?]?=")

def targets_for(sha: str) -> dict[str, str]:
    proc = subprocess.run(
        ["git", "-C", repo, "show", f"{sha}:Makefile"],
        text=True, capture_output=True, check=False
    )
    if proc.returncode != 0:
        return {}
    lines = proc.stdout.splitlines()
    blocks: dict[str, list[str]] = {}
    current: list[str] = []
    for line in lines:
        if line.startswith("\t"):
            for name in current:
                blocks.setdefault(name, []).append(line)
            continue
        m = rule_re.match(line)
        if m and not assign_re.match(m.group(2)):
            names = [n for n in m.group(1).split() if not n.startswith(".") and not n.startswith("$")]
            current = names
            for name in names:
                blocks.setdefault(name, []).append(line)
        else:
            current = []
    return {k: "\n".join(v) for k, v in blocks.items()}

old_t = targets_for(old_sha)
new_t = targets_for(new_sha)
changed = sorted(set(old_t.keys()) ^ set(new_t.keys()) | {k for k in set(old_t.keys()) & set(new_t.keys()) if old_t[k] != new_t[k]})
for name in changed:
    print(name)
PY
fi

python3 - "$REPO_ROOT" "$FEATURE_MAP" > "$MISSING_FILES" <<'PY'
import re
import sys
from pathlib import Path

repo = Path(sys.argv[1])
text = Path(sys.argv[2]).read_text(encoding="utf-8")
refs = sorted(set(re.findall(r"(?:Sources|Packages)/[A-Za-z0-9_./+-]+\.swift", text)))
for ref in refs:
    if not (repo / ref).is_file():
        print(ref)
PY

if [[ -s "$DRIFTED_VIEWS" || "$MAKEFILE_CHANGED" -eq 1 || -s "$MISSING_FILES" ]]; then
  emit_result "changed" "$PINNED_SHA" "$HEAD_SHA" "SwiftUI views, Makefile targets, or referenced files drifted since pinned_commit" "$DRIFTED_VIEWS" "$MAKEFILE_CHANGED" "$MAKEFILE_TARGETS" "$MISSING_FILES" 1
fi

emit_result "clean" "$PINNED_SHA" "$HEAD_SHA" "" "$DRIFTED_VIEWS" "$MAKEFILE_CHANGED" "$MAKEFILE_TARGETS" "$MISSING_FILES" 0
