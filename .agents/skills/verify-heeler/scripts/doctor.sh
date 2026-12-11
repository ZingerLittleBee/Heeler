#!/usr/bin/env bash
set -euo pipefail

JSON_MODE=0
REPO_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../../.." && pwd)"
MIN_FREE_GB="${HEELER_DOCTOR_MIN_FREE_GB:-10}"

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
    --min-free-gb)
      MIN_FREE_GB="$2"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      exit 2
      ;;
  esac
done

CHECK_NAMES=()
CHECK_STATUSES=()
CHECK_DETAILS=()
CHECK_ACTIONS=()
HAS_FAIL=0

record_check() {
  local name="$1"
  local status="$2"
  local detail="$3"
  local action="$4"
  CHECK_NAMES+=("$name")
  CHECK_STATUSES+=("$status")
  CHECK_DETAILS+=("$detail")
  CHECK_ACTIONS+=("$action")
  if [[ "$status" == "fail" ]]; then
    HAS_FAIL=1
  fi
}

if XCODE_OUT="$(xcodebuild -version 2>&1)"; then
  XCODE_SUMMARY="$(printf '%s' "$XCODE_OUT" | tr '\n' ' ' | sed -E 's/[[:space:]]+/ /g; s/[[:space:]]*$//')"
  record_check "xcodebuild" "pass" "$XCODE_SUMMARY" ""
else
  record_check "xcodebuild" "fail" "xcodebuild -version failed: ${XCODE_OUT}" "Select a working Xcode with xcode-select -s"
fi

if XCODEGEN_PATH="$(command -v xcodegen 2>/dev/null)"; then
  XCODEGEN_VER="$(xcodegen --version 2>/dev/null || echo unknown)"
  record_check "xcodegen" "pass" "${XCODEGEN_PATH} (${XCODEGEN_VER})" ""
else
  record_check "xcodegen" "fail" "xcodegen not found on PATH" "Install with brew install xcodegen"
fi

if SIMCTL_BOOTED_OUT="$(xcrun simctl list devices booted 2>&1)"; then
  BOOTED_LINES="$(printf '%s\n' "$SIMCTL_BOOTED_OUT" | grep '(Booted)' || true)"
  if [[ -n "$BOOTED_LINES" ]]; then
    BOOTED_COUNT="$(printf '%s\n' "$BOOTED_LINES" | wc -l | tr -d ' ')"
    BOOTED_SUMMARY="$(printf '%s\n' "$BOOTED_LINES" | sed 's/^[[:space:]]*//; s/[[:space:]]*$//' | awk 'NR>1{printf "; "} {printf "%s", $0}')"
    record_check "simctl_booted" "pass" "${BOOTED_COUNT} booted: ${BOOTED_SUMMARY}" ""
  else
    AVAIL_COUNT="$(xcrun simctl list devices available 2>/dev/null | grep -c '(' || true)"
    if [[ "${AVAIL_COUNT:-0}" -gt 0 ]]; then
      record_check "simctl_booted" "warn" "0 booted simulators (${AVAIL_COUNT} available)" "Boot or create a dedicated simulator with xcrun simctl boot <udid>"
    else
      record_check "simctl_booted" "fail" "0 booted and 0 available simulators" "Install an iOS Simulator runtime in Xcode"
    fi
  fi
else
  record_check "simctl_booted" "fail" "xcrun simctl list devices booted failed: ${SIMCTL_BOOTED_OUT}" "Verify Xcode Simulator runtime installation"
fi

PROJECT_YML="${REPO_ROOT}/project.yml"
PBXPROJ="${REPO_ROOT}/Heeler.xcodeproj/project.pbxproj"
if [[ ! -f "$PROJECT_YML" ]]; then
  record_check "project_freshness" "fail" "missing ${PROJECT_YML}" "Run doctor inside the Heeler repository root"
elif [[ ! -f "$PBXPROJ" ]]; then
  record_check "project_freshness" "fail" "missing ${PBXPROJ}" "Run make generate"
elif git -C "$REPO_ROOT" rev-parse --is-inside-work-tree >/dev/null 2>&1; then
  YML_DIRTY="$(git -C "$REPO_ROOT" status --porcelain -- project.yml 2>/dev/null || true)"
  PBX_DIRTY="$(git -C "$REPO_ROOT" status --porcelain -- Heeler.xcodeproj/project.pbxproj 2>/dev/null || true)"
  if [[ -n "$YML_DIRTY" ]]; then
    if [[ -z "$PBX_DIRTY" || "$PROJECT_YML" -nt "$PBXPROJ" ]]; then
      record_check "project_freshness" "fail" "project.yml has uncommitted edits newer than Heeler.xcodeproj/project.pbxproj" "Run make generate"
    else
      record_check "project_freshness" "pass" "Heeler.xcodeproj/project.pbxproj is up to date with uncommitted project.yml edits" ""
    fi
  else
    YML_SHA="$(git -C "$REPO_ROOT" log -n 1 --format=%H -- project.yml 2>/dev/null || true)"
    PBX_SHA="$(git -C "$REPO_ROOT" log -n 1 --format=%H -- Heeler.xcodeproj/project.pbxproj 2>/dev/null || true)"
    if [[ -n "$YML_SHA" && -n "$PBX_SHA" ]]; then
      if git -C "$REPO_ROOT" merge-base --is-ancestor "$YML_SHA" "$PBX_SHA" 2>/dev/null; then
        record_check "project_freshness" "pass" "Heeler.xcodeproj/project.pbxproj is up to date with project.yml" ""
      else
        record_check "project_freshness" "fail" "project.yml was updated in ${YML_SHA:0:9} after Heeler.xcodeproj/project.pbxproj (${PBX_SHA:0:9})" "Run make generate"
      fi
    elif [[ "$PROJECT_YML" -nt "$PBXPROJ" ]]; then
      record_check "project_freshness" "fail" "project.yml is newer than Heeler.xcodeproj/project.pbxproj" "Run make generate"
    else
      record_check "project_freshness" "pass" "Heeler.xcodeproj/project.pbxproj is up to date with project.yml" ""
    fi
  fi
elif [[ "$PROJECT_YML" -nt "$PBXPROJ" ]]; then
  record_check "project_freshness" "fail" "project.yml is newer than Heeler.xcodeproj/project.pbxproj" "Run make generate"
else
  record_check "project_freshness" "pass" "Heeler.xcodeproj/project.pbxproj is up to date with project.yml" ""
fi

PKG_CACHE="${REPO_ROOT}/.ci/source-packages"
if [[ -d "$PKG_CACHE" ]] && [[ -n "$(ls -A "$PKG_CACHE" 2>/dev/null)" ]]; then
  PKG_COUNT="$(find "$PKG_CACHE" -mindepth 1 -maxdepth 2 | wc -l | tr -d ' ')"
  record_check "source_packages" "pass" ".ci/source-packages present (${PKG_COUNT} entries)" ""
else
  record_check "source_packages" "fail" ".ci/source-packages is missing or empty" "Run make resolve"
fi

HERDR_PATH="$(command -v herdr 2>/dev/null || true)"
REX_PATH="$(command -v rex 2>/dev/null || true)"
if [[ -z "$REX_PATH" ]] && [[ -x "${HOME}/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex" ]]; then
  REX_PATH="${HOME}/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex"
fi

if [[ -n "$HERDR_PATH" && -n "$REX_PATH" ]]; then
  record_check "backend_clis" "pass" "herdr=${HERDR_PATH}; rex=${REX_PATH}" ""
elif [[ -n "$HERDR_PATH" ]]; then
  record_check "backend_clis" "warn" "herdr=${HERDR_PATH}; rex=missing" "Install Rex CLI if verifying Rex host flows"
elif [[ -n "$REX_PATH" ]]; then
  record_check "backend_clis" "warn" "herdr=missing; rex=${REX_PATH}" "Install herdr CLI if verifying Herdr or store-shots flows"
else
  record_check "backend_clis" "warn" "herdr=missing; rex=missing" "Install herdr or rex CLI for live host flows (Demo Mode works without them)"
fi

FREE_KB="$(df -Pk "$REPO_ROOT" | awk 'NR==2 {print $4}')"
FREE_GB="$(( FREE_KB / 1024 / 1024 ))"
if [[ "$FREE_GB" -ge "$MIN_FREE_GB" ]]; then
  record_check "disk_space" "pass" "${FREE_GB} GB free (threshold ${MIN_FREE_GB} GB)" ""
else
  record_check "disk_space" "fail" "${FREE_GB} GB free is below ${MIN_FREE_GB} GB threshold" "Free disk space or clean old build/ and Simulator caches"
fi

OVERALL="healthy"
EXIT_CODE=0
if [[ "$HAS_FAIL" -ne 0 ]]; then
  OVERALL="unhealthy"
  EXIT_CODE=1
fi

if [[ "$JSON_MODE" -eq 1 ]]; then
  python3 - "$OVERALL" "$REPO_ROOT" "${#CHECK_NAMES[@]}" "${CHECK_NAMES[@]}" "${CHECK_STATUSES[@]}" "${CHECK_DETAILS[@]}" "${CHECK_ACTIONS[@]}" <<'PY'
import json
import sys

overall = sys.argv[1]
repo = sys.argv[2]
count = int(sys.argv[3])
rest = sys.argv[4:]
names = rest[0:count]
statuses = rest[count:2*count]
details = rest[2*count:3*count]
actions = rest[3*count:4*count]

checks = []
failures = []
for i in range(count):
    item = {
        "name": names[i],
        "status": statuses[i],
        "detail": details[i],
    }
    if actions[i]:
        item["action"] = actions[i]
    checks.append(item)
    if statuses[i] == "fail":
        failures.append(names[i])

print(json.dumps({
    "status": overall,
    "healthy": overall == "healthy",
    "repo": repo,
    "failures": failures,
    "checks": checks,
}, indent=2))
PY
else
  echo "Heeler Doctor: ${OVERALL} (${REPO_ROOT})"
  for ((i=0; i<${#CHECK_NAMES[@]}; i++)); do
    printf "  [%-4s] %-18s %s\n" "${CHECK_STATUSES[$i]}" "${CHECK_NAMES[$i]}" "${CHECK_DETAILS[$i]}"
    if [[ -n "${CHECK_ACTIONS[$i]}" ]]; then
      printf "         action: %s\n" "${CHECK_ACTIONS[$i]}"
    fi
  done
fi

exit "$EXIT_CODE"
