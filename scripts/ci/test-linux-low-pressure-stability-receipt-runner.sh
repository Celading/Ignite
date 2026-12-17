#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-linux-low-pressure-stability-receipt.sh"
MOCK_CYCLE="${ROOT}/scripts/ci/testing/mock-long-window-cycle.sh"
MOCK_CJPM="${ROOT}/scripts/ci/testing/mock-stability-cjpm.sh"
MOCK_COMPILE="${ROOT}/scripts/ci/testing/mock-linux-low-pressure-compile-once.sh"
MOCK_LAUNCH_HOLD="${ROOT}/scripts/ci/testing/mock-launch-hold.sh"
HEAD_COMMIT="$(git -C "${ROOT}" rev-parse HEAD)"
TMP_ROOT="$(mktemp -d /tmp/ignite-hq0970-controller-test.XXXXXX)"
LAST_OUT=""

cleanup() {
  case "${TMP_ROOT}" in /tmp/ignite-hq0970-controller-test.*) rm -rf "${TMP_ROOT}" ;; esac
}
trap cleanup EXIT

fail() {
  echo "[linux-low-pressure-test] FAILED: $*" >&2
  exit 1
}

verify_checksums() {
  local root="$1"
  [[ -f "${root}/portable-checksums.sha256" ]] || return 1
  (
    cd "${root}"
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum -c portable-checksums.sha256 >/dev/null
    else
      shasum -a 256 -c portable-checksums.sha256 >/dev/null
    fi
  )
}

field() {
  local file="$1" key="$2"
  awk -F= -v key="${key}" '$1 == key { sub(/^[^=]*=/, ""); print; found=1; exit } END { if (!found) exit 1 }' "${file}"
}

assert_path_component() {
  local value="$1" component="$2" label="$3"
  case ":${value}:" in
    *":${component}:"*) return 0 ;;
  esac
  fail "${label}: PATH is missing ${component}"
}

assert_pid_gone() {
  local pid="$1" label="$2"
  for _ in $(seq 1 50); do
    if ! kill -0 "${pid}" 2>/dev/null; then return 0; fi
    sleep 0.1
  done
  fail "${label}: pid ${pid} remained alive"
}

run_finalization_signal_case() {
  local name="$1" marker_env="$2" delay_env="$3"
  local out="${TMP_ROOT}/${name}" marker="${TMP_ROOT}/${name}.marker" controller_pid rc marker_count
  env \
    IGNITE_LOW_PRESSURE_TEST_MODE=1 \
    IGNITE_LOW_PRESSURE_TEST_ALLOW_DIRTY=1 \
    IGNITE_LOW_PRESSURE_TEST_DURATION_SECONDS=6 \
    IGNITE_LOW_PRESSURE_TEST_MAX_OVERRUN_SECONDS=8 \
    IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS=2 \
    IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS=2 \
    IGNITE_LOW_PRESSURE_TEST_WATCHDOG_INTERVAL_SECONDS=1 \
    IGNITE_LOW_PRESSURE_CYCLE_RUNNER="${MOCK_CYCLE}" \
    IGNITE_LOW_PRESSURE_COMPILE_RUNNER="${MOCK_COMPILE}" \
    IGNITE_LOW_PRESSURE_CJPM_BIN="${MOCK_CJPM}" \
    IGNITE_LOW_PRESSURE_CJC_BIN=/usr/bin/true \
    IGNITE_LOW_PRESSURE_TEST_TOOL_BIN=/usr/bin/true \
    "${marker_env}=${marker}" \
    "${delay_env}=10" \
    bash "${RUNNER}" --output-dir "${out}" --expected-head "${HEAD_COMMIT}" \
    >"${TMP_ROOT}/${name}.console.log" 2>&1 &
  controller_pid="$!"
  for _ in $(seq 1 200); do
    [[ -f "${marker}" ]] && break
    kill -0 "${controller_pid}" 2>/dev/null || break
    sleep 0.1
  done
  [[ -f "${marker}" ]] || fail "${name}: finalization seam was not reached"
  kill -TERM "${controller_pid}"
  set +e
  wait "${controller_pid}"
  rc=$?
  set -e
  [[ "${rc}" -eq 143 ]] || fail "${name}: rc=${rc}, expected=143"
  [[ -f "${out}/RESOURCE_ABORT" ]] || fail "${name}: RESOURCE_ABORT marker missing"
  [[ "$(field "${out}/result.txt" reason)" == signal-TERM ]] || fail "${name}: reason mismatch"
  [[ "$(field "${out}/result.txt" cgroup_cleanup_status)" == simulated ]] || fail "${name}: cgroup cleanup was incomplete"
  marker_count="$(find "${out}" -maxdepth 1 -type f \( -name COMPLETE -o -name SYNTHETIC_COMPLETE -o -name REFUSED -o -name RESOURCE_ABORT -o -name PRODUCT_FAILURE \) | wc -l | tr -d ' ')"
  [[ "${marker_count}" -eq 1 ]] || fail "${name}: expected exactly one terminal marker"
  verify_checksums "${out}" || fail "${name}: portable checksum verification failed"
  echo "[linux-low-pressure-test] PASS ${name} class=RESOURCE_ABORT rc=143"
}

run_case() {
  local name="$1" expected_class="$2" expected_rc="$3"
  shift 3
  local out="${TMP_ROOT}/${name}" rc marker_count
  set +e
  env \
    IGNITE_LOW_PRESSURE_TEST_MODE=1 \
    IGNITE_LOW_PRESSURE_TEST_ALLOW_DIRTY=1 \
    IGNITE_LOW_PRESSURE_TEST_DURATION_SECONDS=6 \
    IGNITE_LOW_PRESSURE_TEST_MAX_OVERRUN_SECONDS=8 \
    IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS=2 \
    IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS=2 \
    IGNITE_LOW_PRESSURE_TEST_WATCHDOG_INTERVAL_SECONDS=1 \
    IGNITE_LOW_PRESSURE_CYCLE_RUNNER="${MOCK_CYCLE}" \
    IGNITE_LOW_PRESSURE_COMPILE_RUNNER="${MOCK_COMPILE}" \
    IGNITE_LOW_PRESSURE_CJPM_BIN="${MOCK_CJPM}" \
    IGNITE_LOW_PRESSURE_CJC_BIN=/usr/bin/true \
    IGNITE_LOW_PRESSURE_TEST_TOOL_BIN=/usr/bin/true \
    IGNITE_STABILITY_MOCK_REQUIRE_PARALLEL_ONE=1 \
    "$@" \
    bash "${RUNNER}" --output-dir "${out}" --expected-head "${HEAD_COMMIT}" \
    >"${TMP_ROOT}/${name}.console.log" 2>&1
  rc=$?
  set -e
  [[ "${rc}" -eq "${expected_rc}" ]] || {
    tail -120 "${TMP_ROOT}/${name}.console.log" >&2 || true
    fail "${name}: rc=${rc}, expected=${expected_rc}"
  }
  [[ -f "${out}/${expected_class}" ]] || fail "${name}: missing ${expected_class} marker"
  [[ "$(field "${out}/result.txt" status)" == "${expected_class}" ]] || fail "${name}: result status mismatch"
  marker_count="$(find "${out}" -maxdepth 1 -type f \( -name COMPLETE -o -name SYNTHETIC_COMPLETE -o -name REFUSED -o -name RESOURCE_ABORT -o -name PRODUCT_FAILURE \) | wc -l | tr -d ' ')"
  [[ "${marker_count}" -eq 1 ]] || fail "${name}: expected exactly one terminal marker"
  [[ ! -e "${out}/ABORTED" ]] || fail "${name}: legacy ABORTED marker leaked"
  verify_checksums "${out}" || fail "${name}: portable checksum verification failed"
  LAST_OUT="${out}"
  echo "[linux-low-pressure-test] PASS ${name} class=${expected_class} rc=${rc}"
}

run_case complete SYNTHETIC_COMPLETE 0 IGNITE_LOW_PRESSURE_TEST_ONLINE_CPUS=1
complete_out="${LAST_OUT}"
[[ "$(field "${complete_out}/result.txt" receipt_schema)" == ignite-linux-low-pressure-stability-synthetic-v1 ]] || fail 'complete: synthetic schema missing'
[[ "$(field "${complete_out}/result.txt" acceptance_eligible)" == false ]] || fail 'complete: synthetic receipt became acceptance eligible'
[[ "$(field "${complete_out}/result.txt" simulated_terminal_class)" == COMPLETE ]] || fail 'complete: simulated class mismatch'
[[ ! -e "${complete_out}/COMPLETE" ]] || fail 'complete: production COMPLETE marker leaked from test mode'
[[ "$(field "${complete_out}/environment.txt" cpu_max)" == '50000 100000' ]] || fail 'complete: one-CPU quota is not 50%'
[[ "$(field "${complete_out}/environment.txt" allocated_cpu_quota_us)" == 100000 ]] || fail 'complete: allocated CPU quota evidence drifted'
[[ "$(field "${complete_out}/result.txt" child_cpu_quota_us)" == 50000 ]] || fail 'complete: child CPU quota result drifted'
[[ "$(field "${complete_out}/result.txt" tool_truth_status)" == PASS ]] || fail 'complete: terminal tool truth was not explicit'
[[ "$(field "${complete_out}/tool-truth-end.txt" status)" == PASS ]] || fail 'complete: tool truth ledger missing'
[[ "$(field "${complete_out}/result.txt" cycles_completed)" -ge 2 ]] || fail 'complete: minimum cycles missing'
active="$(field "${complete_out}/result.txt" active_seconds_total)"
cooldown="$(field "${complete_out}/result.txt" cooldown_seconds_total)"
[[ "${active}" -gt 0 ]] || fail 'complete: active time was not observed'
[[ "${cooldown}" -gt 0 ]] || fail 'complete: cooldown time was not observed'
[[ "${cooldown}" -ge "${active}" ]] || fail 'complete: cooldown shorter than active time'
[[ "$(field "${complete_out}/result.txt" observed_paired_duty_percent)" -le 50 ]] || fail 'complete: paired duty exceeded 50%'
[[ "$(field "${complete_out}/environment.txt" compile_runner_realpath)" == "${MOCK_COMPILE}" ]] || fail 'complete: compile runner binding drifted'
grep -Fq 'MOCK_LOW_PRESSURE_COMPILE_PASS' "${complete_out}/compile.log" || fail 'complete: mock compile receipt missing'
[[ -x "${complete_out}/artifacts/native-h1-small-heap-server" ]] || fail 'complete: prebuilt H1 sample missing'
contract="${complete_out}/cycles/cycle-0001/contract.env"
[[ "$(field "${contract}" skip_compile)" == 1 ]] || fail 'complete: cycle did not skip compile'
[[ "$(field "${contract}" cjpm_bin)" == "${MOCK_CJPM}" ]] || fail 'complete: outer cjpm binding drifted'
[[ "$(field "${contract}" tls_cjpm_bin)" == "${MOCK_CJPM}" ]] || fail 'complete: TLS cjpm binding drifted'
[[ "$(field "${contract}" sample_run_prebuilt)" == 1 ]] || fail 'complete: H1 did not use the prebuilt binary'
[[ "$(field "${contract}" sample_skip_build)" == 1 ]] || fail 'complete: H1 build was not disabled in the cycle'
[[ "$(field "${contract}" sample_compile_only)" == 0 ]] || fail 'complete: H1 cycle remained in compile-only mode'
[[ "$(field "${contract}" sample_cjpm_bin)" == "${MOCK_CJPM}" ]] || fail 'complete: sample cjpm binding drifted'
[[ "$(field "${contract}" sample_cjc_bin)" == /usr/bin/true ]] || fail 'complete: sample cjc binding drifted'
[[ "$(field "${contract}" h1_server_bin)" == "${complete_out}/artifacts/native-h1-small-heap-server" ]] || fail 'complete: H1 prebuilt path drifted'
[[ "$(field "${contract}" tmpdir)" == "${complete_out}/work-tmp" ]] || fail 'complete: TMPDIR escaped the receipt root'
contract_path="$(field "${contract}" path)"
assert_path_component "${contract_path}" "$(dirname "${MOCK_CJPM}")" 'complete'
assert_path_component "${contract_path}" /usr/bin 'complete'
[[ "$(field "${contract}" h1_rounds)" == 20 ]] || fail 'complete: H1 rounds drifted'
[[ "$(field "${contract}" h1_warmup_rounds)" == 20 ]] || fail 'complete: H1 warm-up drifted'
[[ "$(field "${contract}" h1_stable_windows)" == 2 ]] || fail 'complete: H1 stable windows drifted'
[[ "$(field "${contract}" h1_max_windows)" == 4 ]] || fail 'complete: H1 max windows drifted'
[[ "$(field "${contract}" h1_thread_settle_allowance)" == 1 ]] || fail 'complete: H1 thread allowance drifted'
[[ "$(field "${contract}" h1_thread_stable_samples)" == 3 ]] || fail 'complete: H1 stable sample count drifted'
[[ "$(field "${contract}" h1_thread_max_attempts)" == 12 ]] || fail 'complete: H1 thread max attempts drifted'
[[ "$(field "${contract}" h1_thread_sample_interval_seconds)" == 0.25 ]] || fail 'complete: H1 sample interval drifted'
[[ "$(field "${contract}" h1_thread_identity_diagnostic)" == 0 ]] || fail 'complete: H1 identity diagnostic was not disabled'
[[ "$(field "${contract}" h1_heap_profile)" == both ]] || fail 'complete: H1 heap profile drifted'
[[ "$(field "${contract}" tls_turns)" == 128 ]] || fail 'complete: TLS turns drifted'
[[ "$(field "${contract}" tls_thread_settle_allowance)" == 1 ]] || fail 'complete: TLS thread allowance drifted'
grep -Eq '^heap=256mb requests=220 errors=0 warmupRoundsPerWindow=20 warmupWindows=[234] warmupStableWindows=2 warmupMaxWindows=4 requestRoundShape=hold2\+poll8\+large1 threadSettleAllowance=1 ' \
  "${complete_out}/cycles/cycle-0001/stages/native-h1-small-heap/receipt/summary.txt" || fail 'complete: frozen H1 256 MiB contract missing'
grep -Eq '^heap=512mb requests=220 errors=0 warmupRoundsPerWindow=20 warmupWindows=[234] warmupStableWindows=2 warmupMaxWindows=4 requestRoundShape=hold2\+poll8\+large1 threadSettleAllowance=1 ' \
  "${complete_out}/cycles/cycle-0001/stages/native-h1-small-heap/receipt/summary.txt" || fail 'complete: frozen H1 512 MiB contract missing'
grep -Fq 'heap=256mb status=0 turnsPerProtocol=128 threadSettleAllowance=1 ' \
  "${complete_out}/cycles/cycle-0001/stages/native-tls-pool/receipt/summary.txt" || fail 'complete: frozen TLS 256 MiB contract missing'
grep -Fq 'heap=512mb status=0 turnsPerProtocol=128 threadSettleAllowance=1 ' \
  "${complete_out}/cycles/cycle-0001/stages/native-tls-pool/receipt/summary.txt" || fail 'complete: frozen TLS 512 MiB contract missing'
[[ "$(field "${complete_out}/cycles/cycle-0001/result.txt" status)" == COMPLETE ]] || fail 'complete: inner result status drifted'
[[ "$(field "${complete_out}/cycles/cycle-0001/result.txt" stages_total)" == 4 ]] || fail 'complete: inner stage total drifted'
[[ "$(field "${complete_out}/cycles/cycle-0001/result.txt" stages_passed)" == 4 ]] || fail 'complete: inner passed count drifted'
[[ "$(field "${complete_out}/cycles/cycle-0001/result.txt" first_failure)" == none ]] || fail 'complete: inner first failure drifted'

run_case cpu-readback-refused REFUSED 42 IGNITE_LOW_PRESSURE_TEST_CPU_MAX_READBACK='25000 100000'
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cgroup-or-quota-unavailable ]] || fail 'CPU readback refusal reason mismatch'

run_case start-memory-refused REFUSED 42 IGNITE_LOW_PRESSURE_TEST_HOST_AVAILABLE_MIB=4096
[[ "$(field "${LAST_OUT}/result.txt" reason)" == resource-gate-available-memory ]] || fail 'start memory refusal reason mismatch'
[[ "$(field "${LAST_OUT}/memory-preflight.txt" first_failed_predicate)" == effective_available_memory_minimum ]] || fail 'start memory refusal predicate missing'
[[ "$(field "${LAST_OUT}/memory-preflight.txt" effective_available_memory_mib)" == 4096 ]] || fail 'start memory refusal observation missing'

run_case malformed-memory-max-refused REFUSED 42 IGNITE_LOW_PRESSURE_TEST_PARENT_MEMORY_MAX_BYTES=malformed
[[ "$(field "${LAST_OUT}/result.txt" reason)" == resource-gate-cgroup-memory-max-invalid ]] || fail 'malformed memory.max refusal reason mismatch'
[[ "$(field "${LAST_OUT}/memory-preflight.txt" first_failed_predicate)" == cgroup_memory_max_shape ]] || fail 'malformed memory.max predicate missing'

run_case lock-refused REFUSED 42 IGNITE_LOW_PRESSURE_TEST_LOCK_BUSY=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == exclusive-lock-busy ]] || fail 'lock refusal reason mismatch'

run_case compile-failure PRODUCT_FAILURE 1 IGNITE_STABILITY_MOCK_FAIL_COMPILE=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == compile-once ]] || fail 'compile failure reason mismatch'

compile_descendant="${TMP_ROOT}/compile-timeout-descendant.pid"
run_case compile-timeout RESOURCE_ABORT 43 \
  IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS=1 \
  IGNITE_STABILITY_MOCK_COMPILE_SLEEP_SECONDS=8 \
  IGNITE_STABILITY_MOCK_DESCENDANT_PID_FILE="${compile_descendant}"
[[ "$(field "${LAST_OUT}/result.txt" reason)" == compile-timeout ]] || fail 'compile timeout reason mismatch'
if [[ -f "${compile_descendant}" ]]; then
  descendant_pid="$(sed -n '1p' "${compile_descendant}")"
  assert_pid_gone "${descendant_pid}" 'compile timeout descendant cleanup'
fi

run_case cycle-failure PRODUCT_FAILURE 1 IGNITE_LONG_WINDOW_MOCK_FAIL_CYCLE=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1 ]] || fail 'cycle failure reason mismatch'

run_case cycle-timeout RESOURCE_ABORT 43 \
  IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS=1 \
  IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=8
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1-timeout ]] || fail 'cycle timeout reason mismatch'

run_case live-memory-abort RESOURCE_ABORT 43 \
  IGNITE_LOW_PRESSURE_TEST_LIVE_EFFECTIVE_MIB=1024 \
  IGNITE_LOW_PRESSURE_TEST_LOW_MEMORY_SAMPLES_REQUIRED=3
[[ "$(field "${LAST_OUT}/result.txt" reason)" == memory-floor ]] || fail 'live memory abort reason mismatch'

run_case oom-abort RESOURCE_ABORT 43 IGNITE_LOW_PRESSURE_TEST_OOM_AFTER_SAMPLE=2
[[ "$(field "${LAST_OUT}/result.txt" reason)" == oom-event ]] || fail 'OOM abort reason mismatch'

run_case ancestor-oom-abort RESOURCE_ABORT 43 IGNITE_LOW_PRESSURE_TEST_PARENT_OOM_AFTER_SAMPLE=2
[[ "$(field "${LAST_OUT}/result.txt" reason)" == oom-event ]] || fail 'ancestor OOM abort reason mismatch'
[[ "$(field "${LAST_OUT}/result.txt" oom_trigger_path)" == "$(field "${LAST_OUT}/environment.txt" cgroup_parent)" ]] || fail 'ancestor OOM trigger path mismatch'

run_case terminal-ancestor-oom RESOURCE_ABORT 43 IGNITE_LOW_PRESSURE_TEST_TERMINAL_PARENT_OOM=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == oom-event ]] || fail 'terminal ancestor OOM reason mismatch'
[[ "$(field "${LAST_OUT}/result.txt" oom_trigger_path)" == "$(field "${LAST_OUT}/environment.txt" cgroup_parent)" ]] || fail 'terminal ancestor OOM trigger path mismatch'

run_case disk-abort RESOURCE_ABORT 43 IGNITE_LOW_PRESSURE_TEST_LIVE_DISK_MIB=1024
[[ "$(field "${LAST_OUT}/result.txt" reason)" == disk-floor ]] || fail 'disk abort reason mismatch'

run_case missing-complete PRODUCT_FAILURE 1 IGNITE_LONG_WINDOW_MOCK_MISSING_COMPLETE=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1 ]] || fail 'missing COMPLETE reason mismatch'

run_case corrupt-inner-checksum PRODUCT_FAILURE 1 IGNITE_LONG_WINDOW_MOCK_CORRUPT_CHECKSUM=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1-checksum ]] || fail 'corrupt checksum reason mismatch'

run_case bad-resource-shape PRODUCT_FAILURE 1 IGNITE_LONG_WINDOW_MOCK_BAD_RESOURCE_SHAPE=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1-resource-shape ]] || fail 'resource-shape reason mismatch'

run_case weakened-workload PRODUCT_FAILURE 1 IGNITE_LONG_WINDOW_MOCK_WEAKEN_WORKLOAD=1
[[ "$(field "${LAST_OUT}/result.txt" reason)" == cycle-1-resource-shape ]] || fail 'weakened workload was not rejected'

cycle_descendant="${TMP_ROOT}/cycle-descendant.pid"
run_case cycle-descendant RESOURCE_ABORT 43 \
  IGNITE_LONG_WINDOW_MOCK_LEAVE_DESCENDANT=1 \
  IGNITE_LONG_WINDOW_MOCK_DESCENDANT_PID_FILE="${cycle_descendant}"
[[ "$(field "${LAST_OUT}/result.txt" reason)" == process-tree-unsettled ]] || fail 'cycle descendant settlement reason mismatch'
if [[ -f "${cycle_descendant}" ]]; then
  descendant_pid="$(sed -n '1p' "${cycle_descendant}")"
  assert_pid_gone "${descendant_pid}" 'cycle descendant cleanup'
fi

if grep -Fq 'IGNITE_LOW_PRESSURE_TEST_FORCE_CONTROLLER_ERROR' "${RUNNER}"; then
  run_case controller-error PRODUCT_FAILURE 1 IGNITE_LOW_PRESSURE_TEST_FORCE_CONTROLLER_ERROR=1
else
  echo '[linux-low-pressure-test] SKIP controller-error: controller hook not exposed'
fi

signal_out="${TMP_ROOT}/signal-abort"
signal_marker="${TMP_ROOT}/signal-cycle-started"
signal_pid_file="${TMP_ROOT}/signal-cycle.pid"
env \
  IGNITE_LOW_PRESSURE_TEST_MODE=1 \
  IGNITE_LOW_PRESSURE_TEST_ALLOW_DIRTY=1 \
  IGNITE_LOW_PRESSURE_TEST_DURATION_SECONDS=20 \
  IGNITE_LOW_PRESSURE_TEST_MAX_OVERRUN_SECONDS=4 \
  IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS=2 \
  IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS=10 \
  IGNITE_LOW_PRESSURE_TEST_WATCHDOG_INTERVAL_SECONDS=1 \
  IGNITE_LOW_PRESSURE_CYCLE_RUNNER="${MOCK_CYCLE}" \
  IGNITE_LOW_PRESSURE_COMPILE_RUNNER="${MOCK_COMPILE}" \
  IGNITE_LOW_PRESSURE_CJPM_BIN="${MOCK_CJPM}" \
  IGNITE_LOW_PRESSURE_CJC_BIN=/usr/bin/true \
  IGNITE_LOW_PRESSURE_TEST_TOOL_BIN=/usr/bin/true \
  IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS=20 \
  IGNITE_LONG_WINDOW_MOCK_STARTED_FILE="${signal_marker}" \
  IGNITE_LONG_WINDOW_MOCK_PID_FILE="${signal_pid_file}" \
  bash "${RUNNER}" --output-dir "${signal_out}" --expected-head "${HEAD_COMMIT}" \
  >"${TMP_ROOT}/signal-abort.console.log" 2>&1 &
controller_pid="$!"
for _ in $(seq 1 100); do
  [[ -f "${signal_marker}" ]] && break
  kill -0 "${controller_pid}" 2>/dev/null || break
  sleep 0.1
done
[[ -f "${signal_marker}" ]] || fail 'signal: cycle never started'
kill -TERM "${controller_pid}"
set +e
wait "${controller_pid}"
signal_rc=$?
set -e
[[ "${signal_rc}" -eq 143 ]] || fail "signal: rc=${signal_rc}, expected=143"
[[ -f "${signal_out}/RESOURCE_ABORT" ]] || fail 'signal: RESOURCE_ABORT marker missing'
[[ "$(field "${signal_out}/result.txt" reason)" == signal-TERM ]] || fail 'signal: reason mismatch'
verify_checksums "${signal_out}" || fail 'signal: portable checksum verification failed'
if [[ -f "${signal_pid_file}" ]]; then
  signal_child="$(sed -n '1p' "${signal_pid_file}")"
  assert_pid_gone "${signal_child}" 'signal cycle cleanup'
fi
echo '[linux-low-pressure-test] PASS signal-abort class=RESOURCE_ABORT rc=143'

launch_signal_out="${TMP_ROOT}/launch-signal-abort"
launch_signal_marker="${TMP_ROOT}/launch-handshake.marker"
launch_signal_child_file="${TMP_ROOT}/launch-handshake-child.pid"
env \
  IGNITE_LOW_PRESSURE_TEST_MODE=1 \
  IGNITE_LOW_PRESSURE_TEST_ALLOW_DIRTY=1 \
  IGNITE_LOW_PRESSURE_TEST_DURATION_SECONDS=20 \
  IGNITE_LOW_PRESSURE_TEST_MAX_OVERRUN_SECONDS=8 \
  IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS=2 \
  IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS=2 \
  IGNITE_LOW_PRESSURE_TEST_WATCHDOG_INTERVAL_SECONDS=1 \
  IGNITE_LOW_PRESSURE_CYCLE_RUNNER="${MOCK_CYCLE}" \
  IGNITE_LOW_PRESSURE_COMPILE_RUNNER="${MOCK_COMPILE}" \
  IGNITE_LOW_PRESSURE_CJPM_BIN="${MOCK_CJPM}" \
  IGNITE_LOW_PRESSURE_CJC_BIN=/usr/bin/true \
  IGNITE_LOW_PRESSURE_TEST_TOOL_BIN=/usr/bin/true \
  IGNITE_LOW_PRESSURE_TEST_TRUE_BIN="${MOCK_LAUNCH_HOLD}" \
  IGNITE_LOW_PRESSURE_TEST_LAUNCH_HANDSHAKE_MARKER="${launch_signal_marker}" \
  IGNITE_LOW_PRESSURE_TEST_LAUNCH_CHILD_PID_FILE="${launch_signal_child_file}" \
  IGNITE_LOW_PRESSURE_TEST_LAUNCH_ASSIGN_DELAY_SECONDS=10 \
  bash "${RUNNER}" --output-dir "${launch_signal_out}" --expected-head "${HEAD_COMMIT}" \
  >"${TMP_ROOT}/launch-signal-abort.console.log" 2>&1 &
launch_controller_pid="$!"
for _ in $(seq 1 100); do
  [[ -f "${launch_signal_marker}" ]] && break
  kill -0 "${launch_controller_pid}" 2>/dev/null || break
  sleep 0.1
done
[[ -f "${launch_signal_marker}" && -f "${launch_signal_child_file}" ]] || fail 'launch signal: handshake seam was not reached'
kill -TERM "${launch_controller_pid}"
set +e
wait "${launch_controller_pid}"
launch_signal_rc=$?
set -e
[[ "${launch_signal_rc}" -eq 143 ]] || fail "launch signal: rc=${launch_signal_rc}, expected=143"
[[ -f "${launch_signal_out}/RESOURCE_ABORT" ]] || fail 'launch signal: RESOURCE_ABORT marker missing'
[[ "$(field "${launch_signal_out}/result.txt" reason)" == signal-TERM ]] || fail 'launch signal: reason mismatch'
verify_checksums "${launch_signal_out}" || fail 'launch signal: portable checksum verification failed'
launch_child_pid="$(sed -n '1p' "${launch_signal_child_file}")"
assert_pid_gone "${launch_child_pid}" 'launch signal child cleanup'
echo '[linux-low-pressure-test] PASS launch-signal-abort class=RESOURCE_ABORT rc=143'

run_finalization_signal_case finalization-latch-signal \
  IGNITE_LOW_PRESSURE_TEST_FINALIZATION_LATCH_MARKER \
  IGNITE_LOW_PRESSURE_TEST_FINALIZATION_LATCH_DELAY_SECONDS
run_finalization_signal_case finalization-checksum-signal \
  IGNITE_LOW_PRESSURE_TEST_FINAL_CHECKSUM_MARKER \
  IGNITE_LOW_PRESSURE_TEST_FINAL_CHECKSUM_DELAY_SECONDS

grep -Fq '"${CJPM_BIN}" test --skip-build --parallel 1' "${ROOT}/manual/samples/native_tls_pool_hardening/probe.sh" || fail 'TLS probe run path is not jobs=1 bound'
grep -Fq '"${CJPM_BIN}" test --no-run --parallel 1' "${ROOT}/manual/samples/native_tls_pool_hardening/probe.sh" || fail 'TLS probe compile path is not jobs=1 bound'

echo '[linux-low-pressure-test] PASS all deterministic controller cases'
