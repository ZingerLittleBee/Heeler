#!/bin/bash

set -euo pipefail

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
export PYTHONDONTWRITEBYTECODE=1
fixture_python="$(command -v python3)"

ci_lane="${HEELER_CI_LANE:-app}"
case "$ci_lane" in
    app | package | macos-unit | macos-session-weak | macos-transport | ios-simulator) ;;
    *) echo "HEELER_CI_LANE must be app, package, macos-unit, macos-session-weak, macos-transport, or ios-simulator, got: $ci_lane" >&2; exit 2 ;;
esac

ci_app_shard="${HEELER_CI_APP_SHARD:-all}"
if [[ "$ci_lane" == app ]]; then
    case "$ci_app_shard" in
        all | ordinary) ;;
        *) echo "Invalid HEELER_CI_APP_SHARD for app lane: $ci_app_shard (use HEELER_CI_LANE=macos-session-weak or macos-transport for migrated E2E suites)" >&2; exit 2 ;;
    esac
fi

app_products_archive="${HEELER_CI_APP_PRODUCTS_ARCHIVE:-}"
ordinary_workers="${HEELER_CI_ORDINARY_WORKERS:-1}"
ordinary_in_process_parallel="${HEELER_CI_ORDINARY_IN_PROCESS_PARALLEL:-false}"

fixture_dir="$(mktemp -d /tmp/heeler-ci.XXXXXX)"
app_derived_data_path="${HEELER_CI_APP_DERIVED_DATA_PATH:-$fixture_dir/AppDerivedData}"
owned_app_build_directory=""
if [[ ( "$ci_lane" == app || "$ci_lane" == ios-simulator ) && -n "$app_products_archive" && -n "${HEELER_CI_APP_DERIVED_DATA_PATH:-}" && ! -e "$app_derived_data_path" ]]; then
    mkdir -p "$(dirname "$app_derived_data_path")"
    mkdir "$app_derived_data_path"
    owned_app_build_directory="$app_derived_data_path"
fi
source_packages_dir="${HEELER_CI_SOURCE_PACKAGES_DIR:-$repo_root/.ci/source-packages}"
core_archive_cache_dir="${HEELER_CI_CORE_ARCHIVE_DIR:-$repo_root/.ci/herdr-core-archive}"
diagnostic_root="${RUNNER_TEMP:-/tmp}/heeler-ci-diagnostics-${GITHUB_RUN_ID:-local-$$}-${GITHUB_RUN_ATTEMPT:-1}"
fixture_username="$(id -un)"
fixture_home="$fixture_dir/home"

simulator_udid=""
simulator_state=""
simulator_destination=""
simulator_environment_variables=()
unprivileged_sshd_pids=()
stall_pid=""
fake_herdr_pid=""
weak_network_pid=""
sim_boot_pid=""
app_unpack_pid=""
core_setup_pid=""
tmux_setup_pid=""
core_fixture_dir=""
tmux_fixture_dir=""
tmux_fixture_executable=""
app_base_xctestrun=""

e2e_suite_names=(
    TmuxAttachE2ETests
)

macos_e2e_target_regex='^Heeler(Transport|Domain)E2ETests(/|\.|$)'
macos_session_weak_transport_filter='^HeelerTransportE2ETests\.(HeelerSSHSessionE2ETests|WeakNetworkE2ETests)(/|$)'
macos_session_weak_domain_filter='^HeelerDomainE2ETests\.(WeakNetworkChangesE2ETests|HerdrCoreTransportE2ETests)(/|$)'
macos_session_weak_filter='^(HeelerTransportE2ETests\.(HeelerSSHSessionE2ETests|WeakNetworkE2ETests)|HeelerDomainE2ETests\.(WeakNetworkChangesE2ETests|HerdrCoreTransportE2ETests))(/|$)'

clear_simulator_environment() {
    [[ -n "$simulator_udid" && "${#simulator_environment_variables[@]}" -gt 0 ]] || return 0
    local variable pid
    local -a pids=()
    for variable in "${simulator_environment_variables[@]}"; do
        xcrun simctl spawn "$simulator_udid" launchctl unsetenv "$variable" >/dev/null 2>&1 &
        pids+=("$!")
        unset "$variable"
    done
    simulator_environment_variables=()
    for pid in "${pids[@]}"; do
        wait "$pid" 2>/dev/null || true
    done
}

push_simulator_environment() {
    local variable existing already pid status=0
    local -a pids=()
    for variable in "$@"; do
        already=0
        for existing in "${simulator_environment_variables[@]:-}"; do
            if [[ "$existing" == "$variable" ]]; then
                already=1
                break
            fi
        done
        if [[ "$already" -eq 0 ]]; then
            simulator_environment_variables+=("$variable")
        fi
        xcrun simctl spawn "$simulator_udid" launchctl setenv "$variable" "${!variable}" &
        pids+=("$!")
    done
    for pid in "${pids[@]}"; do
        wait "$pid" || status=1
    done
    return "$status"
}

stop_core_fixture() {
    [[ -n "$core_fixture_dir" ]] || return 0
    [[ ! -f "$core_fixture_dir/logs/sshd.log" ]] || cp "$core_fixture_dir/logs/sshd.log" "$fixture_dir/herdr-core-sshd.log" 2>/dev/null || true
    if [[ -f "$core_fixture_dir/state.json" ]]; then
        "$fixture_python" "$repo_root/scripts/fixtures/herdr-core-ssh.py" stop --root "$core_fixture_dir" || true
    else
        rm -rf -- "$core_fixture_dir"
    fi
    core_fixture_dir=""
}

stop_tmux_fixture() {
    [[ -n "$tmux_fixture_dir" ]] || return 0
    [[ ! -f "$tmux_fixture_dir/logs/sshd.log" ]] || cp "$tmux_fixture_dir/logs/sshd.log" "$fixture_dir/tmux-sshd.log" 2>/dev/null || true
    if [[ -f "$tmux_fixture_dir/state.json" ]]; then
        "$fixture_python" "$repo_root/scripts/fixtures/tmux-ssh.py" stop --root "$tmux_fixture_dir" || true
    else
        rm -rf -- "$tmux_fixture_dir"
    fi
    tmux_fixture_dir=""
}

preserve_failure_diagnostics() {
    local status=$1
    [[ "$status" -ne 0 ]] || return 0
    local dest="$diagnostic_root/fixture"
    mkdir -p "$dest/logs"
    printf '%s\n' "$status" > "$dest/exit-status.txt"
    local log
    for log in "$fixture_dir"/*.log; do
        [[ -f "$log" ]] || continue
        cp "$log" "$dest/logs/" 2>/dev/null || true
    done
    if [[ -d "$app_derived_data_path/Logs/Test" ]]; then
        local name
        name="$(basename "$app_derived_data_path")-Logs-Test"
        mkdir -p "$dest/$name"
        cp -R "$app_derived_data_path/Logs/Test/." "$dest/$name/" 2>/dev/null || true
    fi
    for log in "$fixture_dir"/sshd-*.log "$fixture_dir"/weak-network.log "$fixture_dir"/fake-herdr.log \
        "$fixture_dir"/herdr-core-sshd.log "$fixture_dir"/tmux-sshd.log "$fixture_dir"/stall-server.log; do
        [[ -s "$log" ]] || continue
        echo "===== $log (last 60 lines)" >&2
        tail -n 60 "$log" >&2
    done
}

cleanup() {
    local status=$?
    trap - EXIT INT TERM
    set +e
    local pid
    for pid in "$core_setup_pid" "$tmux_setup_pid" "$app_unpack_pid" "$sim_boot_pid"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" >/dev/null 2>&1 || true
            wait "$pid" 2>/dev/null || true
        fi
    done
    clear_simulator_environment
    stop_core_fixture
    stop_tmux_fixture
    for pid in "$stall_pid" "$fake_herdr_pid" "$weak_network_pid" "${unprivileged_sshd_pids[@]:-}"; do
        if [[ -n "$pid" ]]; then
            kill "$pid" >/dev/null 2>&1
            wait "$pid" 2>/dev/null
        fi
    done
    preserve_failure_diagnostics "$status"
    rm -rf -- "$fixture_dir"
    if [[ -n "$owned_app_build_directory" ]]; then
        rm -rf -- "$owned_app_build_directory"
    fi
    exit "$status"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

find_tmux_executable() {
    local candidate
    tmux_fixture_executable=""
    for candidate in "${HEELER_CI_TMUX:-}" "$(command -v tmux 2>/dev/null || true)" /opt/homebrew/bin/tmux /usr/local/bin/tmux; do
        if [[ -n "$candidate" && -x "$candidate" ]]; then
            tmux_fixture_executable="$candidate"
            return 0
        fi
    done
    echo "tmux is required for tmux E2E" >&2
    exit 1
}

pick_free_port() {
    "$fixture_python" - "${1:-55400}" <<'PYPORT'
import socket, sys

def free(port: int) -> bool:
    for family, host in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")):
        with socket.socket(family, socket.SOCK_STREAM) as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                s.bind((host, port))
            except OSError:
                return False
    return True

start = int(sys.argv[1])
for cand in range(start, start + 128):
    if free(cand):
        print(cand)
        raise SystemExit(0)
raise SystemExit("Could not find a free loopback port")
PYPORT
}

select_simulator() {
    "$fixture_python" - "${HEELER_CI_SIMULATOR_UDID:-}" "${HEELER_CI_SIMULATOR_NAME:-iPhone 17}" "${HEELER_CI_SIMULATOR_OS:-}" <<'PYSIM'
import json, subprocess, sys

pinned, name, requested_os = sys.argv[1], sys.argv[2], sys.argv[3]
devices = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "devices", "available", "--json"]))["devices"]
if pinned:
    state = "Unknown"
    for runtime_devices in devices.values():
        for device in runtime_devices:
            if device.get("udid") == pinned:
                state = device.get("state") or "Unknown"
                break
        if state != "Unknown":
            break
    print(pinned, state)
    raise SystemExit(0)

runtimes = json.loads(subprocess.check_output(["xcrun", "simctl", "list", "runtimes", "--json"]))["runtimes"]
candidates = []
for runtime in runtimes:
    if not runtime.get("isAvailable") or runtime.get("platform") != "iOS":
        continue
    if requested_os and runtime.get("version") != requested_os:
        continue
    version = tuple(int(part) for part in runtime["version"].split("."))
    for device in devices.get(runtime["identifier"], []):
        if device.get("name") == name:
            candidates.append((version, device["udid"], device.get("state") or "Unknown"))
if not candidates:
    raise SystemExit(f"No available simulator matches name={name!r} os={requested_os!r}")
latest = max(v for v, _, _ in candidates)
matching = [(udid, state) for v, udid, state in candidates if v == latest]
udid, state = matching[-1]
print(udid, state)
PYSIM
}

extract_products_archive() {
    local archive=$1 dest=$2
    mkdir -p "$dest"
    case "$archive" in
        *.tar.zst | *.tzst)
            if command -v zstd >/dev/null 2>&1; then
                zstd -dc -- "$archive" | tar -xf - -C "$dest"
            else
                tar --zstd -xf "$archive" -C "$dest"
            fi
            ;;
        *.tar.gz | *.tgz)
            tar -xzf "$archive" -C "$dest"
            ;;
        *)
            local magic
            magic=$(LC_ALL=C od -An -tx1 -N4 -- "$archive" 2>/dev/null | tr -d ' \n')
            case "$magic" in
                28b52ffd)
                    if command -v zstd >/dev/null 2>&1; then
                        zstd -dc -- "$archive" | tar -xf - -C "$dest"
                    else
                        tar --zstd -xf "$archive" -C "$dest"
                    fi
                    ;;
                1f8b*)
                    tar -xzf "$archive" -C "$dest"
                    ;;
                *)
                    tar -xf "$archive" -C "$dest"
                    ;;
            esac
            ;;
    esac
}

find_app_xctestrun() {
    local candidate
    app_base_xctestrun=""
    for candidate in "$app_derived_data_path"/Build/Products/Heeler_*.xctestrun; do
        [[ "$candidate" == *Heeler-ci-active.xctestrun ]] && continue
        if [[ -f "$candidate" ]]; then
            app_base_xctestrun="$candidate"
            return 0
        fi
    done
    return 1
}

wait_for_app_products() {
    if [[ -n "$app_unpack_pid" ]]; then
        wait "$app_unpack_pid"
        app_unpack_pid=""
        find_app_xctestrun
    fi
}

prepare_app_products() {
    wait_for_app_products
    if [[ -z "$app_base_xctestrun" ]] && ! find_app_xctestrun; then
        mkdir -p "$source_packages_dir"
        run_xcodebuild "Build for testing" "$fixture_dir/build-for-testing.log" \
            build-for-testing -project Heeler.xcodeproj -scheme Heeler \
            -derivedDataPath "$app_derived_data_path" \
            -clonedSourcePackagesDirPath "$source_packages_dir" \
            -destination "$simulator_destination" \
            -collect-test-diagnostics never COMPILER_INDEX_STORE_ENABLE=NO
        find_app_xctestrun || true
    fi
}

prepare_active_xctestrun() {
    local parallelizable=${1:-}
    local in_process_parallel=${2:-}
    local output="$app_derived_data_path/Build/Products/Heeler-ci-active.xctestrun"
    "$fixture_python" - "$app_base_xctestrun" "$output" "${HEELER_SSH_E2E_REQUIRED:-}" "$parallelizable" "$in_process_parallel" <<'PYXCTESTRUN'
import os, plistlib, sys
from pathlib import Path

source, dest, required, parallelizable, in_process_parallel = (
    Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4], sys.argv[5]
)
data = plistlib.loads(source.read_bytes())

def patch_target(target):
    env = dict(target.get("EnvironmentVariables") or {})
    env["HEELER_SSH_E2E_REQUIRED"] = required
    target["EnvironmentVariables"] = env
    if parallelizable == "true":
        target["Parallelizable"] = True
    elif parallelizable == "false":
        target["Parallelizable"] = False
    if in_process_parallel == "true":
        target["InProcessParallelizationEnabled"] = True
    elif in_process_parallel == "false":
        target["InProcessParallelizationEnabled"] = False
    test_env = dict(target.get("TestingEnvironmentVariables") or {})
    dyld = test_env.get("DYLD_INSERT_LIBRARIES")
    if isinstance(dyld, str) and dyld:
        kept = [
            entry for entry in dyld.split(":")
            if not entry.startswith("/var/run/com.apple.security.cryptexd/") or os.path.exists(entry)
        ]
        test_env["DYLD_INSERT_LIBRARIES"] = ":".join(kept)
        target["TestingEnvironmentVariables"] = test_env

if isinstance(data.get("TestConfigurations"), list):
    for config in data["TestConfigurations"]:
        for target in config.get("TestTargets") or []:
            if isinstance(target, dict):
                patch_target(target)
else:
    for key, value in data.items():
        if key == "__xctestrun_metadata__" or not isinstance(value, dict):
            continue
        patch_target(value)

dest.write_bytes(plistlib.dumps(data))
PYXCTESTRUN
    printf '%s\n' "$output"
}

boot_simulator() {
    local started=$SECONDS
    if [[ -n "$sim_boot_pid" ]]; then
        wait "$sim_boot_pid" 2>/dev/null || true
        sim_boot_pid=""
    fi
    xcrun simctl bootstatus "$simulator_udid" -b
    echo "==> Simulator ready: $((SECONDS - started))s"
}

run_xcodebuild() {
    local label=$1
    local log=$2
    shift 2
    local started=$SECONDS status=0
    echo "::group::$label"
    if (cd "$repo_root" && xcodebuild "$@") 2>&1 | tee "$log"; then
        status=0
    else
        status=$?
    fi
    echo "::endgroup::"
    echo "==> $label: $((SECONDS - started))s (status $status)"
    return "$status"
}

run_swift_test() {
    local label=$1
    local package_path=$2
    local log=$3
    local expected_skips=$4
    local min_runs=$5
    shift 5
    local started=$SECONDS status=0
    echo "::group::$label"
    if (cd "$repo_root" && swift test --package-path "$package_path" "$@") 2>&1 | tee "$log"; then
        status=0
    else
        status=$?
    fi
    if [[ -n "${HEELER_CI_BUILD_COMPLETE_MARKER:-}" ]] && grep -q 'Build complete!' "$log"; then
        mkdir -p "$(dirname "$HEELER_CI_BUILD_COMPLETE_MARKER")"
        printf 'complete\n' > "$HEELER_CI_BUILD_COMPLETE_MARKER"
    fi
    echo "::endgroup::"
    echo "==> $label: $((SECONDS - started))s (status $status)"
    if [[ "$status" -ne 0 ]]; then
        return "$status"
    fi
    if [[ "$expected_skips" != "-" ]]; then
        local skips
        skips=$(grep -cE '(Test|Suite) .* skipped(\.?[[:space:]]*$|:)' "$log" || true)
        if [[ "$skips" != "$expected_skips" ]]; then
            echo "$label skipped $skips tests; expected $expected_skips skips" >&2
            return 1
        fi
    fi
    local passed_runs
    passed_runs=$(grep -cE 'Test run with [1-9][0-9]* tests in .* passed after ' "$log" || true)
    if (( passed_runs < min_runs )); then
        echo "$label printed $passed_runs passing test runs; expected at least $min_runs" >&2
        return 1
    fi
}

run_app_test_bundle() {
    local label=$1
    local log=$2
    local parallelizable=$3
    local in_process_parallel=$4
    shift 4
    local safe_label
    safe_label=$(printf '%s' "$label" | tr -cs 'A-Za-z0-9._-' '-')
    mkdir -p "$app_derived_data_path/Logs/Test"
    local bundle="$app_derived_data_path/Logs/Test/${safe_label}.xcresult"
    rm -rf -- "$bundle"
    if [[ -n "$app_base_xctestrun" ]]; then
        local active_xctestrun
        active_xctestrun=$(prepare_active_xctestrun "$parallelizable" "$in_process_parallel")
        run_xcodebuild "$label" "$log" \
            test-without-building \
            -xctestrun "$active_xctestrun" \
            -destination "$simulator_destination" \
            -resultBundlePath "$bundle" \
            -collect-test-diagnostics never \
            "$@"
    else
        run_xcodebuild "$label" "$log" \
            test-without-building \
            -disableAutomaticPackageResolution \
            -project Heeler.xcodeproj \
            -scheme Heeler \
            -derivedDataPath "$app_derived_data_path" \
            -clonedSourcePackagesDirPath "$source_packages_dir" \
            -destination "$simulator_destination" \
            -resultBundlePath "$bundle" \
            -collect-test-diagnostics never \
            "$@"
    fi
}

run_ordinary_lane() {
    local -a args=()
    local suite
    for suite in "${e2e_suite_names[@]}"; do
        args+=("-skip-testing:HeelerTests/$suite")
    done
    local parallelizable="false"
    if [[ "$ordinary_workers" =~ ^[0-9]+$ ]] && (( ordinary_workers > 1 )); then
        parallelizable="true"
        args+=(
            -parallel-testing-enabled YES
            -parallel-testing-worker-count "$ordinary_workers"
            -maximum-concurrent-test-simulator-destinations "$ordinary_workers"
        )
    fi
    run_app_test_bundle "Full app test lane" "$fixture_dir/full-lane.log" "$parallelizable" "$ordinary_in_process_parallel" "${args[@]}"
}

run_combined_app_lane() {
    local log="$fixture_dir/ios-simulator.log"
    run_app_test_bundle "iOS Simulator tests" "$log" "false" "false"
    local skips
    skips=$(grep -cE '(Test|Suite) .* skipped(\.?[[:space:]]*$|:)' "$log" || true)
    if [[ "$skips" != "0" ]]; then
        echo "iOS Simulator tests skipped $skips tests; expected 0 skips" >&2
        return 1
    fi
}

wait_for_core_fixture() {
    if [[ -n "$core_setup_pid" ]]; then
        if ! wait "$core_setup_pid"; then
            cat "$fixture_dir/core-setup.log" >&2 || true
            return 1
        fi
        cat "$fixture_dir/core-setup.log"
        core_setup_pid=""
    fi
}

wait_for_tmux_fixture() {
    if [[ -n "$tmux_setup_pid" ]]; then
        if ! wait "$tmux_setup_pid"; then
            cat "$fixture_dir/tmux-setup.log" >&2 || true
            return 1
        fi
        cat "$fixture_dir/tmux-setup.log"
        tmux_setup_pid=""
    fi
}

if [[ "$ci_lane" == macos-unit ]]; then
    export SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH="${SWT_EXPERIMENTAL_MAXIMUM_PARALLELIZATION_WIDTH:-16}"
    run_swift_test "HeelerKit macOS unit tests" "$repo_root/Packages/HeelerKit" \
        "$fixture_dir/macos-unit.log" 0 4 \
        --skip "$macos_e2e_target_regex"
    exit 0
fi

if [[ "$ci_lane" == ios-simulator || "$ci_lane" == app ]]; then
    simulator_selection="$(select_simulator)"
    read -r simulator_udid simulator_state <<< "$simulator_selection"
    simulator_destination="platform=iOS Simulator,id=$simulator_udid"
    echo "==> Selected simulator $simulator_udid ($simulator_state)"

    if [[ "$simulator_state" != Booted && "$simulator_state" != Booting ]]; then
        xcrun simctl boot "$simulator_udid" >/dev/null 2>&1 &
        sim_boot_pid=$!
    fi

    if [[ -n "$app_products_archive" ]]; then
        extract_products_archive "$app_products_archive" "$app_derived_data_path" &
        app_unpack_pid=$!
    fi

    if [[ "$ci_lane" == app && "$ci_app_shard" == ordinary ]]; then
        export HEELER_SSH_E2E_REQUIRED=0
        prepare_app_products
        boot_simulator
        push_simulator_environment HEELER_SSH_E2E_REQUIRED
        run_ordinary_lane
        exit 0
    fi

    find_tmux_executable
    tmux_port="$(pick_free_port 55400)"
    tmux_fixture_dir=$(mktemp -d /tmp/ht-ci.XXXXXX)
    "$fixture_python" "$repo_root/scripts/fixtures/tmux-ssh.py" start \
        --root "$tmux_fixture_dir" --port "$tmux_port" --tmux "$tmux_fixture_executable" \
        > "$fixture_dir/tmux-setup.log" 2>&1 &
    tmux_setup_pid=$!

    prepare_app_products
    boot_simulator
    wait_for_tmux_fixture

    export HEELER_SSH_E2E_REQUIRED=1
    HEELER_TMUX_E2E_CONFIG=$(<"$tmux_fixture_dir/tmux-test-config")
    push_simulator_environment HEELER_SSH_E2E_REQUIRED HEELER_TMUX_E2E_CONFIG
    run_combined_app_lane
    stop_tmux_fixture
    exit 0
fi

need_pq=0
need_cert=0
need_legacy=0
need_restricted=0
need_stall=0
need_streamlocal_policy=0
need_jump=0
need_jump_denied=0
need_pairing=0
need_weak_network=0
need_rsa_client_key=0
need_usage_plugin=0
need_core_fixture=0
need_tmux_fixture=0

case "$ci_lane" in
    package)
        need_pq=1
        need_restricted=1
        need_weak_network=1
        ;;
    macos-session-weak)
        need_pq=1
        need_cert=1
        need_legacy=1
        need_restricted=1
        need_stall=1
        need_jump=1
        need_weak_network=1
        need_rsa_client_key=1
        need_core_fixture=1
        ;;
    macos-transport)
        need_stall=1
        need_streamlocal_policy=1
        need_jump=1
        need_jump_denied=1
        need_pairing=1
        need_rsa_client_key=1
        need_usage_plugin=1
        need_tmux_fixture=1
        ;;
esac

read -r base_port core_port tmux_port < <("$fixture_python" - "${HEELER_CI_PORT_BASE:-55222}" <<'PYPORTS'
import socket, sys

def free(port: int) -> bool:
    for family, host in ((socket.AF_INET, "127.0.0.1"), (socket.AF_INET6, "::1")):
        with socket.socket(family, socket.SOCK_STREAM) as s:
            s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
            try:
                s.bind((host, port))
            except OSError:
                return False
    return True

start = int(sys.argv[1])
base = next(
    (cand for cand in range(start, start + 13 * 16, 13) if all(free(cand + i) for i in range(13))),
    None,
)
if base is None:
    raise SystemExit("Could not find 13 contiguous free loopback ports")
extra = []
for cand in range(55400, 55464):
    if not (base <= cand < base + 13) and free(cand):
        extra.append(cand)
        if len(extra) == 2:
            break
if len(extra) < 2:
    raise SystemExit("Could not find two free auxiliary fixture ports")
print(base, extra[0], extra[1])
PYPORTS
)

modern_port=$((base_port + 0))
legacy_port=$((base_port + 1))
restricted_port=$((base_port + 2))
stall_port=$((base_port + 3))
streamlocal_global_policy_port=$((base_port + 4))
streamlocal_key_policy_port=$((base_port + 5))
jump_target_port=$((base_port + 6))
jump_forwarding_denied_port=$((base_port + 7))
pairing_port=$((base_port + 8))
weak_network_port=$((base_port + 9))
weak_network_control_port=$((base_port + 10))
post_quantum_port=$((base_port + 11))
cert_port=$((base_port + 12))

sftp_server=""
for candidate in /usr/libexec/sftp-server /usr/lib/openssh/sftp-server; do
    if [[ -x "$candidate" ]]; then
        sftp_server="$candidate"
        break
    fi
done
[[ -n "$sftp_server" ]] || { echo "No sftp-server binary found" >&2; exit 1; }

if [[ "$need_tmux_fixture" -eq 1 ]]; then
    find_tmux_executable
fi

start_core_fixture_async() {
    local release_dir="$fixture_dir/herdr-core-0.1.13" target checksum archive cached
    case "$(uname -m)" in
        x86_64) target=macos-x86_64 ;;
        *) target=macos-aarch64 ;;
    esac
    checksum=$(awk -v target="$target" '$2 == target { print $1 }' "$repo_root/scripts/fixtures/herdr-core-archive.sha256")
    mkdir -p "$release_dir" "$core_archive_cache_dir"
    archive="$release_dir/core.tar.gz"
    cached="$core_archive_cache_dir/herdr-core-$checksum.tar.gz"
    if [[ -f "$cached" && "$(shasum -a 256 "$cached" | awk '{print $1}')" == "$checksum" ]]; then
        cp "$cached" "$archive"
    else
        curl --fail --silent --show-error --location --retry 2 --connect-timeout 10 --max-time 120 \
            "https://releases.herdr.dev/core/0.1.13/herdr-core-$target.tar.gz" -o "$archive"
        [[ "$(shasum -a 256 "$archive" | awk '{print $1}')" == "$checksum" ]] || { echo "herdr-core checksum mismatch" >&2; return 1; }
        cp "$archive" "$cached"
    fi
    tar -xzf "$archive" -C "$release_dir" herdr-core
    chmod 700 "$release_dir/herdr-core"
    "$fixture_python" "$repo_root/scripts/fixtures/herdr-core-ssh.py" start \
        --root "$core_fixture_dir" --port "$core_port" --core "$release_dir/herdr-core"
}

if [[ "$need_core_fixture" -eq 1 ]]; then
    core_fixture_dir=$(mktemp -d /tmp/hc-ci.XXXXXX)
    start_core_fixture_async > "$fixture_dir/core-setup.log" 2>&1 &
    core_setup_pid=$!
fi

if [[ "$need_tmux_fixture" -eq 1 ]]; then
    tmux_fixture_dir=$(mktemp -d /tmp/ht-ci.XXXXXX)
    "$fixture_python" "$repo_root/scripts/fixtures/tmux-ssh.py" start \
        --root "$tmux_fixture_dir" --port "$tmux_port" --tmux "$tmux_fixture_executable" \
        > "$fixture_dir/tmux-setup.log" 2>&1 &
    tmux_setup_pid=$!
fi

isolate_fish_home() {
    local home_dir=$1
    local conf_dir="$home_dir/.config/fish/conf.d"
    mkdir -p "$conf_dir"
    local -a search_dirs=(
        /opt/homebrew/share/fish/vendor_conf.d
        /opt/homebrew/etc/fish/conf.d
        /usr/local/share/fish/vendor_conf.d
        /usr/local/etc/fish/conf.d
        /usr/share/fish/vendor_conf.d
        /etc/fish/conf.d
    )
    local user_shell fish_bin prefix resolved_bin
    user_shell="$("$fixture_python" -c 'import os, pwd; print(pwd.getpwuid(os.getuid()).pw_shell)' 2>/dev/null || true)"
    for fish_bin in "$user_shell" "${SHELL:-}" "$(command -v fish 2>/dev/null || true)"; do
        [[ -n "$fish_bin" && "$(basename "$fish_bin")" == fish && -x "$fish_bin" ]] || continue
        prefix="$(cd "$(dirname "$fish_bin")/.." 2>/dev/null && pwd)" || continue
        search_dirs+=("$prefix/share/fish/vendor_conf.d" "$prefix/etc/fish/conf.d")
        resolved_bin="$("$fixture_python" -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$fish_bin" 2>/dev/null || true)"
        if [[ -n "$resolved_bin" && "$resolved_bin" != "$fish_bin" ]]; then
            prefix="$(cd "$(dirname "$resolved_bin")/.." 2>/dev/null && pwd)" || continue
            search_dirs+=("$prefix/share/fish/vendor_conf.d" "$prefix/etc/fish/conf.d")
        fi
    done
    local xdg_dir
    local -a xdg_dirs=()
    if [[ -n "${XDG_DATA_DIRS:-}" ]]; then
        IFS=: read -r -a xdg_dirs <<< "$XDG_DATA_DIRS"
        for xdg_dir in "${xdg_dirs[@]}"; do
            [[ -n "$xdg_dir" ]] && search_dirs+=("$xdg_dir/fish/vendor_conf.d")
        done
    fi
    local dir conf_file target
    for dir in "${search_dirs[@]}"; do
        [[ -d "$dir" ]] || continue
        for conf_file in "$dir"/*.fish; do
            [[ -e "$conf_file" ]] || continue
            target="$conf_dir/$(basename "$conf_file")"
            [[ -e "$target" ]] || : > "$target"
        done
    done
}

chmod 755 "$fixture_dir"
mkdir -p \
    "$fixture_home/.config/herdr/sessions/fixture" \
    "$fixture_home/.codex/skills/fixture" \
    "$fixture_home/.heeler-ci" \
    "$fixture_dir/bin"
isolate_fish_home "$fixture_home"

printf '%s\n' '---' 'name: fixture' 'description: Real SSH fixture skill.' '---' 'Fixture body.' \
    > "$fixture_home/.codex/skills/fixture/SKILL.md"

printf '%s\n' \
    '#!/bin/sh' \
    'stty -echo' \
    'printf "\\033[?1016\\044p\\033[c"' \
    'printf "TTY-OK\\n"' \
    'printf "ARGS:%s\\n" "$*"' \
    'printf "SOCKET:%s\\n" "$HERDR_SOCKET_PATH"' \
    'stty size' \
    'while IFS= read -r line; do' \
    '    case "$line" in' \
    '        __exit__) exit 0 ;;' \
    '        __fail__) printf "herdr: fixture attach failed\\n"; exit 23 ;;' \
    '        __end_race__)' \
    '            printf "END-RACE-READY\\n"; sleep 1' \
    '            printf "END-RACE-BEFORE\\n"; sleep 10' \
    '            printf "END-RACE-AFTER\\n"; continue ;;' \
    '    esac' \
    '    printf "GOT:%s\\n" "$line"' \
    '    stty size' \
    'done' \
    > "$fixture_home/.heeler-ci/fake-attach"
chmod 755 "$fixture_home/.heeler-ci/fake-attach"
ln -s "$fixture_python" "$fixture_home/.heeler-ci/python3"

pairing_node_path=""
if [[ "$need_usage_plugin" -eq 1 || "$need_pairing" -eq 1 ]]; then
    pairing_node_path="$(command -v node)" || { echo "Node is required for app SSH E2E" >&2; exit 1; }
fi
if [[ "$need_usage_plugin" -eq 1 ]]; then
    mkdir -p "$fixture_home/.heeler-ci/usage-plugin"
    cp -R "$repo_root/plugin/src" "$fixture_home/.heeler-ci/usage-plugin/src"
    cp "$repo_root/plugin/package.json" "$fixture_home/.heeler-ci/usage-plugin/package.json"
    ln -s "$pairing_node_path" "$fixture_home/.heeler-ci/usage-node"
fi

printf '%s\n' '#!/bin/sh' 'exit 0' > "$fixture_dir/bin/herdr"
chmod 755 "$fixture_dir/bin/herdr"

fixture_session_path="$fixture_dir/bin:/usr/bin:/bin:/usr/sbin:/sbin"
for entry in "$fixture_dir/bin" /usr/bin /bin /usr/sbin /sbin; do
    [[ ! -x "$entry/socat" ]] || { echo "socat must not exist in $entry" >&2; exit 1; }
done

keygen_pids=()
ssh-keygen -q -t ed25519 -N '' -f "$fixture_dir/host_ed25519" &
keygen_pids+=("$!")
ssh-keygen -q -t ed25519 -N '' -C heeler-ci-device-key -f "$fixture_dir/device_key" &
keygen_pids+=("$!")
if [[ "$need_legacy" -eq 1 ]]; then
    ssh-keygen -q -t rsa -b 3072 -N '' -f "$fixture_dir/host_rsa" &
    keygen_pids+=("$!")
fi
if [[ "$need_jump" -eq 1 || "$need_pairing" -eq 1 ]]; then
    ssh-keygen -q -t ed25519 -N '' -f "$fixture_dir/host_jump_target_ed25519" &
    keygen_pids+=("$!")
fi
if [[ "$need_rsa_client_key" -eq 1 ]]; then
    (
        /usr/bin/openssl genrsa -out "$fixture_dir/rsa_key.pem" 3072 >/dev/null 2>&1
        chmod 600 "$fixture_dir/rsa_key.pem"
        /usr/bin/openssl rsa -in "$fixture_dir/rsa_key.pem" -outform DER -out "$fixture_dir/rsa_key.der" >/dev/null 2>&1
    ) &
    keygen_pids+=("$!")
fi
for pid in "${keygen_pids[@]}"; do
    wait "$pid"
done

device_key_seed="$("$fixture_python" "$repo_root/scripts/fixtures/openssh-ed25519-seed.py" "$fixture_dir/device_key")"
cp "$fixture_dir/device_key.pub" "$fixture_dir/authorized_keys"
user_certificate=""
if [[ "$need_cert" -eq 1 ]]; then
    ssh-keygen -q -t ed25519 -N '' -C heeler-ci-user-ca -f "$fixture_dir/user_ca"
    ssh-keygen -q -s "$fixture_dir/user_ca" -I heeler-ci-cert -n "$fixture_username" -V -1m:+1h "$fixture_dir/device_key.pub"
    user_certificate="$(tr -d '\r\n' < "$fixture_dir/device_key-cert.pub")"
fi

rsa_key_der=""
if [[ "$need_rsa_client_key" -eq 1 ]]; then
    printf '%s heeler-ci-rsa-key\n' "$(ssh-keygen -y -f "$fixture_dir/rsa_key.pem")" >> "$fixture_dir/authorized_keys"
    rsa_key_der="$(base64 < "$fixture_dir/rsa_key.der" | tr -d '\n')"
fi
if [[ "$need_streamlocal_policy" -eq 1 ]]; then
    printf 'no-port-forwarding %s\n' "$(<"$fixture_dir/device_key.pub")" > "$fixture_dir/authorized_keys-no-forwarding"
fi
if [[ "$need_jump" -eq 1 ]]; then
    cp "$fixture_dir/authorized_keys" "$fixture_dir/authorized_keys-jump-target"
fi

pairing_home="$fixture_dir/pairing-home"
pairing_authorized_keys="$pairing_home/.ssh/authorized_keys"
pairing_state_root="$fixture_dir/pairing-state"
if [[ "$need_pairing" -eq 1 ]]; then
    mkdir -p "$pairing_home/.ssh" "$pairing_state_root"
    isolate_fish_home "$pairing_home"
    cp "$fixture_dir/authorized_keys" "$pairing_authorized_keys"
    chmod 700 "$pairing_home/.ssh"
    chmod 600 "$pairing_authorized_keys"
fi

force_command_script="$fixture_dir/force-command.sh"
cat > "$force_command_script" <<EOF
#!/bin/sh
unset MISE_FISH_AUTO_ACTIVATE
PATH="$fixture_session_path"
export PATH
case "\$SSH_ORIGINAL_COMMAND" in
    "$sftp_server") exec "$sftp_server" ;;
    "") exec /bin/sh ;;
    *) exec /bin/sh -c "\$SSH_ORIGINAL_COMMAND" ;;
esac
EOF
chmod 755 "$force_command_script"

write_common_config() {
    local port=$1 host_key=$2 pid_file=$3 auth_keys=${4:-$fixture_dir/authorized_keys}
    printf '%s\n' \
        "Port $port" \
        "ListenAddress 127.0.0.1" \
        "HostKey $host_key" \
        "PidFile $pid_file" \
        "PasswordAuthentication no" \
        "KbdInteractiveAuthentication no" \
        "PubkeyAuthentication yes" \
        "PubkeyAcceptedAlgorithms ssh-ed25519,rsa-sha2-512" \
        "AuthorizedKeysFile $auth_keys" \
        "UsePAM no" \
        "UseDNS no" \
        "MaxStartups 100:30:200" \
        "PerSourceMaxStartups none" \
        "PermitRootLogin no" \
        "AllowUsers $fixture_username" \
        "StrictModes no" \
        "PerSourcePenalties no" \
        "PrintMotd no" \
        "PrintLastLog no" \
        "LogLevel DEBUG1" \
        "Subsystem sftp $sftp_server" \
        "SetEnv HOME=$fixture_home MISE_FISH_AUTO_ACTIVATE=0" \
        "ForceCommand exec $force_command_script"
}

write_pairing_config() {
    printf '%s\n' \
        "Port $pairing_port" \
        "ListenAddress $1" \
        "HostKey $2" \
        "PidFile $3" \
        "PasswordAuthentication no" \
        "KbdInteractiveAuthentication no" \
        "PubkeyAuthentication yes" \
        "AuthorizedKeysFile $pairing_authorized_keys" \
        "UsePAM no" \
        "UseDNS no" \
        "MaxStartups 100:30:200" \
        "PerSourceMaxStartups none" \
        "PermitRootLogin no" \
        "AllowUsers $fixture_username" \
        "StrictModes no" \
        "PerSourcePenalties no" \
        "PrintMotd no" \
        "PrintLastLog no" \
        "LogLevel DEBUG1" \
        "Subsystem sftp $sftp_server" \
        "SetEnv HOME=$pairing_home MISE_FISH_AUTO_ACTIVATE=0"
}

start_sshd() {
    if command -v taskpolicy >/dev/null 2>&1; then
        taskpolicy -t 0 -l 0 /usr/sbin/sshd -D -e -f "$1" > "$2" 2>&1 &
    else
        /usr/sbin/sshd -D -e -f "$1" > "$2" 2>&1 &
    fi
    unprivileged_sshd_pids+=("$!")
}

started_sshds=(modern)
wait_v4_ports=()

{ write_common_config "$modern_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-modern.pid"; echo "KexAlgorithms curve25519-sha256"; } > "$fixture_dir/sshd-modern.conf"

if [[ "$need_pq" -eq 1 ]]; then
    { write_common_config "$post_quantum_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-pq.pid"; echo "KexAlgorithms mlkem768x25519-sha256"; } > "$fixture_dir/sshd-pq.conf"
    started_sshds+=(pq)
    wait_v4_ports+=("$post_quantum_port")
fi
if [[ "$need_cert" -eq 1 ]]; then
    { write_common_config "$cert_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-cert.pid" none | sed '/^PubkeyAcceptedAlgorithms /d'; printf '%s\n' "KexAlgorithms curve25519-sha256" "PubkeyAcceptedAlgorithms ssh-ed25519-cert-v01@openssh.com" "TrustedUserCAKeys $fixture_dir/user_ca.pub"; } > "$fixture_dir/sshd-cert.conf"
    started_sshds+=(cert)
    wait_v4_ports+=("$cert_port")
fi
if [[ "$need_legacy" -eq 1 ]]; then
    { write_common_config "$legacy_port" "$fixture_dir/host_rsa" "$fixture_dir/sshd-legacy.pid"; echo "HostKeyAlgorithms ssh-rsa"; } > "$fixture_dir/sshd-legacy.conf"
    started_sshds+=(legacy)
    wait_v4_ports+=("$legacy_port")
fi
if [[ "$need_restricted" -eq 1 ]]; then
    { write_common_config "$restricted_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-restricted.pid"; printf '%s\n' "KexAlgorithms curve25519-sha256" "MaxSessions 0"; } > "$fixture_dir/sshd-restricted.conf"
    started_sshds+=(restricted)
    wait_v4_ports+=("$restricted_port")
fi
if [[ "$need_streamlocal_policy" -eq 1 ]]; then
    { write_common_config "$streamlocal_global_policy_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-sl-global.pid"; printf '%s\n' "AllowTcpForwarding yes" "AllowStreamLocalForwarding no"; } > "$fixture_dir/sshd-sl-global.conf"
    { write_common_config "$streamlocal_key_policy_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-sl-key.pid" "$fixture_dir/authorized_keys-no-forwarding"; printf '%s\n' "AllowTcpForwarding yes" "AllowStreamLocalForwarding yes"; } > "$fixture_dir/sshd-sl-key.conf"
    started_sshds+=(sl-global sl-key)
    wait_v4_ports+=("$streamlocal_global_policy_port" "$streamlocal_key_policy_port")
fi
if [[ "$need_jump" -eq 1 ]]; then
    { write_common_config "$jump_target_port" "$fixture_dir/host_jump_target_ed25519" "$fixture_dir/sshd-jump.pid" "$fixture_dir/authorized_keys-jump-target"; printf '%s\n' "AllowTcpForwarding yes" "AllowStreamLocalForwarding yes"; } > "$fixture_dir/sshd-jump.conf"
    started_sshds+=(jump)
    wait_v4_ports+=("$jump_target_port")
fi
if [[ "$need_jump_denied" -eq 1 ]]; then
    { write_common_config "$jump_forwarding_denied_port" "$fixture_dir/host_ed25519" "$fixture_dir/sshd-jump-denied.pid"; printf '%s\n' "AllowTcpForwarding no" "AllowStreamLocalForwarding yes"; } > "$fixture_dir/sshd-jump-denied.conf"
    started_sshds+=(jump-denied)
    wait_v4_ports+=("$jump_forwarding_denied_port")
fi
if [[ "$need_pairing" -eq 1 ]]; then
    write_pairing_config 127.0.0.1 "$fixture_dir/host_ed25519" "$fixture_dir/sshd-pairing.pid" > "$fixture_dir/sshd-pairing.conf"
    write_pairing_config ::1 "$fixture_dir/host_jump_target_ed25519" "$fixture_dir/sshd-pairing-v6.pid" > "$fixture_dir/sshd-pairing-v6.conf"
    started_sshds+=(pairing pairing-v6)
fi

streamlocal_socket="$fixture_home/.config/herdr/herdr.sock"
streamlocal_stale_socket="$fixture_home/.heeler-ci/stale.sock"
streamlocal_wake_failure_socket="$fixture_home/.heeler-ci/stale-wake-failure.sock"
streamlocal_missing_socket="$fixture_home/.heeler-ci/missing.sock"
streamlocal_count_file="$fixture_home/.heeler-ci/streamlocal-count"
ln -s "$streamlocal_socket" "$fixture_home/.config/herdr/sessions/fixture/herdr.sock"

"$fixture_python" "$repo_root/scripts/fixtures/fake-herdr-streamlocal.py" \
    --socket "$streamlocal_socket" \
    --stale-socket "$streamlocal_stale_socket" \
    --stale-socket "$streamlocal_wake_failure_socket" \
    --count-file "$streamlocal_count_file" \
    > "$fixture_dir/fake-herdr.log" 2>&1 &
fake_herdr_pid=$!

if [[ "$need_weak_network" -eq 1 ]]; then
    "$fixture_python" -u "$repo_root/scripts/fixtures/weak-network-proxy.py" \
        --listen-port "$weak_network_port" \
        --control-port "$weak_network_control_port" \
        --target-host 127.0.0.1 \
        --target-port "$modern_port" \
        > "$fixture_dir/weak-network.log" 2>&1 &
    weak_network_pid=$!
    wait_v4_ports+=("$weak_network_port")
fi

if [[ "$need_stall" -eq 1 ]]; then
    "$fixture_python" -u -c '
import socket, sys
s = socket.socket()
s.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
s.bind(("127.0.0.1", int(sys.argv[1])))
s.listen()
conns = []
while True:
    c, _ = s.accept()
    conns.append(c)
' "$stall_port" > "$fixture_dir/stall-server.log" 2>&1 &
    stall_pid=$!
    wait_v4_ports+=("$stall_port")
fi

for name in "${started_sshds[@]}"; do
    start_sshd "$fixture_dir/sshd-$name.conf" "$fixture_dir/sshd-$name.log"
done

wait_pairing_arg=""
if [[ "$need_pairing" -eq 1 ]]; then
    wait_pairing_arg="$pairing_port"
fi
wait_weak_control_arg=""
if [[ "$need_weak_network" -eq 1 ]]; then
    wait_weak_control_arg="$weak_network_control_port"
fi

"$fixture_python" - "$modern_port" "$wait_pairing_arg" "$wait_weak_control_arg" \
    "$streamlocal_socket" "$streamlocal_stale_socket" "$streamlocal_wake_failure_socket" \
    "${wait_v4_ports[@]}" <<'PYWAIT'
import json, os, socket, sys, time

modern_port = int(sys.argv[1])
pairing_port = int(sys.argv[2]) if sys.argv[2] else None
weak_control_port = int(sys.argv[3]) if sys.argv[3] else None
pending_paths = set(sys.argv[4:7])
pending_v4 = {int(p) for p in sys.argv[7:] if p}
pending_weak_control = weak_control_port is not None
pending_banners = {(socket.AF_INET, "127.0.0.1", modern_port)}
if pairing_port is not None:
    pending_banners.add((socket.AF_INET, "127.0.0.1", pairing_port))
    pending_banners.add((socket.AF_INET6, "::1", pairing_port))

def probe_banner(family: int, host: str, port: int, timeout: float) -> bool:
    try:
        with socket.socket(family, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            s.connect((host, port))
            return s.recv(64).startswith(b"SSH-")
    except OSError:
        return False

def probe_weak_control(port: int, timeout: float) -> bool:
    try:
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(timeout)
            s.connect(("127.0.0.1", port))
            s.sendall(b'{"command":"stats"}\n')
            data = bytearray()
            while b"\n" not in data:
                chunk = s.recv(4096)
                if not chunk:
                    return False
                data.extend(chunk)
            return json.loads(data.split(b"\n", 1)[0]).get("ok") is True
    except (OSError, ValueError):
        return False

deadline = time.monotonic() + 20.0
while time.monotonic() < deadline:
    for port in list(pending_v4):
        with socket.socket(socket.AF_INET, socket.SOCK_STREAM) as s:
            s.settimeout(0.5)
            if s.connect_ex(("127.0.0.1", port)) == 0:
                pending_v4.discard(port)
    for target in list(pending_banners):
        remaining = max(0.1, min(2.0, deadline - time.monotonic()))
        if probe_banner(target[0], target[1], target[2], remaining):
            pending_banners.discard(target)
    if pending_weak_control:
        remaining = max(0.1, min(2.0, deadline - time.monotonic()))
        if probe_weak_control(weak_control_port, remaining):
            pending_weak_control = False
    for path in list(pending_paths):
        if os.path.exists(path):
            pending_paths.discard(path)
    if not pending_v4 and not pending_banners and not pending_weak_control and not pending_paths:
        raise SystemExit(0)
    time.sleep(0.1)
raise SystemExit("Timed out waiting for SSH fixture daemons to listen")
PYWAIT

export HEELER_SSH_E2E_REQUIRED=1
export HEELER_SSH_E2E_HOST=127.0.0.1
export HEELER_SSH_E2E_PORT="$modern_port"
export HEELER_SSH_E2E_PQ_PORT="$post_quantum_port"
export HEELER_SSH_E2E_LEGACY_PORT="$legacy_port"
export HEELER_SSH_E2E_RESTRICTED_PORT="$restricted_port"
export HEELER_SSH_E2E_STALL_PORT="$stall_port"
export HEELER_SSH_E2E_USERNAME="$fixture_username"
export HEELER_SSH_E2E_DEVICE_KEY_SEED="$device_key_seed"
export HEELER_SSH_E2E_STREAMLOCAL_SOCKET="$streamlocal_socket"
export HEELER_SSH_E2E_WEAK_PORT="$weak_network_port"
export HEELER_SSH_E2E_WEAK_CONTROL_PORT="$weak_network_control_port"

json_legacy_port=null
[[ "$need_legacy" -eq 1 ]] && json_legacy_port="$legacy_port"
json_restricted_port=null
[[ "$need_restricted" -eq 1 ]] && json_restricted_port="$restricted_port"
json_stall_port=null
[[ "$need_stall" -eq 1 ]] && json_stall_port="$stall_port"
json_cert_port=null
json_user_certificate=null
if [[ "$need_cert" -eq 1 ]]; then
    json_cert_port="$cert_port"
    json_user_certificate="\"$user_certificate\""
fi
json_weak_port=null
json_weak_control_port=null
if [[ "$need_weak_network" -eq 1 ]]; then
    json_weak_port="$weak_network_port"
    json_weak_control_port="$weak_network_control_port"
fi

fixture_configuration_base64=$(printf \
    '{"host":"127.0.0.1","port":%s,"legacyPort":%s,"restrictedPort":%s,"stallPort":%s,"certPort":%s,"userCertificate":%s,"globalPolicyPort":%s,"keyPolicyPort":%s,"weakNetworkPort":%s,"weakNetworkControlPort":%s,"username":"%s","deviceKeySeed":"%s","rsaKeyDER":"%s","passwordFixture":null,"streamLocalSocketPath":"%s","socketPath":"%s","staleSocketPath":"%s","wakeFailureStaleSocketPath":"%s","missingSocketPath":"%s","countFilePath":"%s","homePath":"%s"}' \
    "$modern_port" "$json_legacy_port" "$json_restricted_port" "$json_stall_port" \
    "$json_cert_port" "$json_user_certificate" \
    "$streamlocal_global_policy_port" "$streamlocal_key_policy_port" \
    "$json_weak_port" "$json_weak_control_port" \
    "$fixture_username" "$device_key_seed" "$rsa_key_der" \
    "$streamlocal_socket" "$streamlocal_socket" "$streamlocal_stale_socket" \
    "$streamlocal_wake_failure_socket" "$streamlocal_missing_socket" \
    "$streamlocal_count_file" "$fixture_home" | base64 | tr -d '\n')

jump_fixture_configuration_base64=$(printf \
    '{"host":"127.0.0.1","jumpPort":%s,"forwardingDeniedPort":%s,"targetHost":"127.0.0.1","targetPort":%s,"outerStallPort":%s,"innerStallHost":"127.0.0.1","innerStallPort":%s,"username":"%s","deviceKeySeed":"%s","socketPath":"%s"}' \
    "$modern_port" "$jump_forwarding_denied_port" "$jump_target_port" \
    "$stall_port" "$stall_port" "$fixture_username" "$device_key_seed" "$streamlocal_socket" | base64 | tr -d '\n')

pairing_fixture_configuration_base64=""
if [[ "$need_pairing" -eq 1 ]]; then
    pairing_fixture_configuration_base64=$(printf \
        '{"host":"127.0.0.1","port":%s,"mismatchedHostAddress":"::1","username":"%s","deviceKeySeed":"%s","nodePath":"%s","acceptScriptPath":"%s","homePath":"%s","authorizedKeysPath":"%s","localStateRoot":"%s","remoteStateRoot":"%s"}' \
        "$pairing_port" "$fixture_username" "$device_key_seed" "$pairing_node_path" \
        "$repo_root/plugin/src/pair-accept.js" "$pairing_home" "$pairing_authorized_keys" \
        "$pairing_state_root" "$pairing_state_root" | base64 | tr -d '\n')
fi

case "$ci_lane" in
    package)
        run_swift_test "HeelerSSH package E2E" "$repo_root/Packages/HeelerSSH" \
            "$fixture_dir/package-e2e.log" 0 1
        ;;
    macos-session-weak)
        export HEELER_SSH_E2E_CONFIG="$fixture_configuration_base64"
        export HEELER_SSH_JUMP_E2E_CONFIG="$jump_fixture_configuration_base64"
        run_swift_test "HeelerSSH package E2E" "$repo_root/Packages/HeelerSSH" \
            "$fixture_dir/package-e2e.log" 0 1
        run_swift_test "HeelerTransport session and weak-network E2E" "$repo_root/Packages/HeelerKit" \
            "$fixture_dir/session-weak-transport.log" 2 1 \
            --filter "$macos_session_weak_transport_filter"
        wait_for_core_fixture
        export HEELER_CORE_E2E_CONFIG="$(<"$core_fixture_dir/core-test-config")"
        run_swift_test "HeelerDomain weak-network and herdr-core E2E" "$repo_root/Packages/HeelerKit" \
            "$fixture_dir/session-weak-domain.log" 0 1 \
            --filter "$macos_session_weak_domain_filter"
        stop_core_fixture
        ;;
    macos-transport)
        export HEELER_SSH_E2E_CONFIG="$fixture_configuration_base64"
        export HEELER_SSH_JUMP_E2E_CONFIG="$jump_fixture_configuration_base64"
        export HEELER_PAIRING_E2E_CONFIG="$pairing_fixture_configuration_base64"
        wait_for_tmux_fixture
        export HEELER_TMUX_E2E_CONFIG="$(<"$tmux_fixture_dir/tmux-test-config")"
        run_swift_test "HeelerKit transport E2E" "$repo_root/Packages/HeelerKit" \
            "$fixture_dir/transport-e2e.log" 0 2 \
            --parallel \
            --filter '^Heeler(Transport|Domain)E2ETests\.' \
            --skip "$macos_session_weak_filter"
        stop_tmux_fixture
        ;;
esac
