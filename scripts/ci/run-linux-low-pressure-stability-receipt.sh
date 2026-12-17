#!/usr/bin/env bash
set -Eeuo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${IGNITE_LOW_PRESSURE_OUTPUT_DIR:-}"
EXPECTED_HEAD="${IGNITE_LOW_PRESSURE_EXPECTED_HEAD:-}"
CJPM_BIN="${IGNITE_LOW_PRESSURE_CJPM_BIN:-cjpm}"
CJC_BIN="${IGNITE_LOW_PRESSURE_CJC_BIN:-cjc}"
CYCLE_RUNNER="${IGNITE_LOW_PRESSURE_CYCLE_RUNNER:-${ROOT}/scripts/ci/run-stability-receipt.sh}"
COMPILE_RUNNER="${IGNITE_LOW_PRESSURE_COMPILE_RUNNER:-${ROOT}/scripts/ci/run-linux-low-pressure-compile-once.sh}"
MEMORY_PREFLIGHT_PROBE="${ROOT}/scripts/ci/probe-linux-effective-memory.sh"
H1_PROBE="${IGNITE_LOW_PRESSURE_H1_PROBE:-${ROOT}/manual/samples/native_h1_small_heap_hardening/probe.sh}"
TLS_PROBE="${IGNITE_LOW_PRESSURE_TLS_PROBE:-${ROOT}/manual/samples/native_tls_pool_hardening/probe.sh}"
TEST_MODE="${IGNITE_LOW_PRESSURE_TEST_MODE:-0}"
CGROUP_PARENT_REQUESTED="${IGNITE_LOW_PRESSURE_CGROUP_PARENT:-}"

if [[ "${TEST_MODE}" == 1 ]]; then
  DURATION_SECONDS="${IGNITE_LOW_PRESSURE_TEST_DURATION_SECONDS:-8}"
  MIN_CYCLES="${IGNITE_LOW_PRESSURE_TEST_MIN_CYCLES:-2}"
  HEARTBEAT_SECONDS="${IGNITE_LOW_PRESSURE_TEST_HEARTBEAT_SECONDS:-1}"
  MAX_OVERRUN_SECONDS="${IGNITE_LOW_PRESSURE_TEST_MAX_OVERRUN_SECONDS:-4}"
  COMPILE_TIMEOUT_SECONDS="${IGNITE_LOW_PRESSURE_TEST_COMPILE_TIMEOUT_SECONDS:-3}"
  CYCLE_TIMEOUT_SECONDS="${IGNITE_LOW_PRESSURE_TEST_CYCLE_TIMEOUT_SECONDS:-3}"
  WATCHDOG_INTERVAL_SECONDS="${IGNITE_LOW_PRESSURE_TEST_WATCHDOG_INTERVAL_SECONDS:-1}"
  LOW_MEMORY_SAMPLES_REQUIRED="${IGNITE_LOW_PRESSURE_TEST_LOW_MEMORY_SAMPLES_REQUIRED:-3}"
  MIN_ASSIGNED_MEMORY_MIB="${IGNITE_LOW_PRESSURE_TEST_MIN_ASSIGNED_MEMORY_MIB:-8192}"
  MIN_START_AVAILABLE_MIB="${IGNITE_LOW_PRESSURE_TEST_MIN_START_AVAILABLE_MIB:-6144}"
  LIVE_MEMORY_FLOOR_MIB="${IGNITE_LOW_PRESSURE_TEST_LIVE_MEMORY_FLOOR_MIB:-1536}"
  MIN_START_DISK_MIB="${IGNITE_LOW_PRESSURE_TEST_MIN_START_DISK_MIB:-12288}"
  LIVE_DISK_FLOOR_MIB="${IGNITE_LOW_PRESSURE_TEST_LIVE_DISK_FLOOR_MIB:-2048}"
else
  DURATION_SECONDS=3600
  MIN_CYCLES=2
  HEARTBEAT_SECONDS=15
  MAX_OVERRUN_SECONDS=300
  COMPILE_TIMEOUT_SECONDS=1800
  CYCLE_TIMEOUT_SECONDS=300
  WATCHDOG_INTERVAL_SECONDS=2
  LOW_MEMORY_SAMPLES_REQUIRED=3
  MIN_ASSIGNED_MEMORY_MIB=8192
  MIN_START_AVAILABLE_MIB=6144
  LIVE_MEMORY_FLOOR_MIB=1536
  MIN_START_DISK_MIB=12288
  LIVE_DISK_FLOOR_MIB=2048
fi

if [[ "${TEST_MODE}" == 0 ]]; then
  CYCLE_RUNNER="${ROOT}/scripts/ci/run-stability-receipt.sh"
  COMPILE_RUNNER="${ROOT}/scripts/ci/run-linux-low-pressure-compile-once.sh"
  H1_PROBE="${ROOT}/manual/samples/native_h1_small_heap_hardening/probe.sh"
  TLS_PROBE="${ROOT}/manual/samples/native_tls_pool_hardening/probe.sh"
fi

MAX_NORMALIZED_LOAD=1.5
CPU_PERIOD_US=100000
MAX_CPU_QUOTA_US=100000
PIDS_MAX=512
NICE_LEVEL=10
H1_ROUNDS=20
H1_WARMUP_ROUNDS=20
H1_WARMUP_STABLE_WINDOWS=2
H1_WARMUP_MAX_WINDOWS=4
H1_THREAD_SETTLE_ALLOWANCE=1
H1_THREAD_STABLE_SAMPLES=3
H1_THREAD_MAX_ATTEMPTS=12
H1_THREAD_SAMPLE_INTERVAL_SECONDS=0.25
TLS_TURNS=128
TLS_THREAD_SETTLE_ALLOWANCE=1
MAX_SETTLED_RSS_GROWTH_KIB=32768
MAX_SETTLED_FD_GROWTH=2
MAX_SETTLED_TCP_GROWTH=1
MAX_SETTLED_THREAD_GROWTH=1

FINALIZED=0
FINAL_EXIT_CODE=74
PRODUCT_EXIT_CODE=none
ACTIVE_PID=""
ACTIVE_PGID=""
ACTIVE_PHASE=""
ABORT_SIGNAL=""
CGROUP_PARENT=""
CGROUP_PATH=""
CGROUP_CREATED=0
CGROUP_CLEANUP_STATUS=not-started
LOCK_STATUS=not-started
RESOURCE_ABORT_REASON=""
RESOURCE_GATE_REASON=unknown
LOW_MEMORY_STREAK=0
WATCHDOG_SAMPLE_INDEX=0
LOWEST_EFFECTIVE_AVAILABLE_MIB=unavailable
OOM_BASE=0
OOM_KILL_BASE=0
OOM_LAST=0
OOM_KILL_LAST=0
OOM_TRIGGER_PATH=none
OOM_BASELINE_SCOPE_COUNT=0
CGROUP_CPU_USAGE_USEC=unavailable
CGROUP_CPU_NR_THROTTLED=unavailable
CGROUP_CPU_THROTTLED_USEC=unavailable
CGROUP_MEMORY_PEAK_BYTES=unavailable
CGROUP_PIDS_PEAK=unavailable
ALLOCATED_CPU_QUOTA_US=unavailable
TOOL_TRUTH_STATUS=not-run
RUN_STARTED=0
WINDOW_STARTED=0
PACKET_START_MONO=0
WINDOW_START_MONO=0
TARGET_MONO=0
HARD_MONO=0
ACTIVE_SECONDS_TOTAL=0
COOLDOWN_SECONDS_TOTAL=0
GUARD_IDLE_SECONDS_TOTAL=0
CONTROLLED_EXIT=0
CONTROLLED_REASON=none
CONTROLLED_DURATION=0
CONTROLLER_ERROR_RECORDED=0
LAUNCH_IN_PROGRESS=0
DEFERRED_SIGNAL=""
DEFERRED_SIGNAL_EXIT=0
FINALIZATION_IN_PROGRESS=0
FINALIZATION_PENDING_SIGNAL=""
FINALIZATION_PENDING_EXIT=0
FINALIZATION_SIGNAL_APPLIED=0
FINALIZATION_CHECKSUM_SEAM_DONE=0

usage() {
  cat <<'USAGE'
Usage: scripts/ci/run-linux-low-pressure-stability-receipt.sh \
  --output-dir <new-dir> --expected-head <40-hex-commit>

This Linux-only controller has a fixed HQ-0970/HQ-0971 production contract: one
3600-second wall-clock window, one compile, one cycle at a time, cgroup-v2
CPU quota, live memory/OOM/disk watchdogs, and equal active/cooldown duty.
Production thresholds cannot be weakened through command-line options.
USAGE
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir) [[ "$#" -ge 2 ]] || exit 2; OUT="$2"; shift 2 ;;
    --expected-head) [[ "$#" -ge 2 ]] || exit 2; EXPECTED_HEAD="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[linux-low-pressure] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

is_positive_integer() { [[ "${1:-}" =~ ^[1-9][0-9]*$ ]]; }
is_non_negative_integer() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }

[[ "${TEST_MODE}" == 0 || "${TEST_MODE}" == 1 ]] || {
  echo '[linux-low-pressure] IGNITE_LOW_PRESSURE_TEST_MODE must be 0 or 1' >&2
  exit 2
}
[[ -n "${OUT}" && ! -e "${OUT}" ]] || {
  echo '[linux-low-pressure] --output-dir must name a new directory' >&2
  exit 2
}
[[ "${EXPECTED_HEAD}" =~ ^[0-9a-f]{40}$ ]] || {
  echo '[linux-low-pressure] --expected-head must be one lowercase 40-hex commit' >&2
  exit 2
}
for value in "${DURATION_SECONDS}" "${MIN_CYCLES}" "${HEARTBEAT_SECONDS}" \
  "${COMPILE_TIMEOUT_SECONDS}" "${CYCLE_TIMEOUT_SECONDS}" \
  "${WATCHDOG_INTERVAL_SECONDS}" "${LOW_MEMORY_SAMPLES_REQUIRED}" \
  "${MIN_ASSIGNED_MEMORY_MIB}" "${MIN_START_AVAILABLE_MIB}" \
  "${LIVE_MEMORY_FLOOR_MIB}" "${MIN_START_DISK_MIB}" \
  "${LIVE_DISK_FLOOR_MIB}"; do
  is_positive_integer "${value}" || {
    echo "[linux-low-pressure] expected positive integer, got: ${value}" >&2
    exit 2
  }
done
is_non_negative_integer "${MAX_OVERRUN_SECONDS}" || exit 2

mkdir -p "${OUT}/cycles" "${OUT}/telemetry" "${OUT}/artifacts" "${OUT}/work-tmp"
H1_SAMPLE_BIN="${OUT}/artifacts/native-h1-small-heap-server"
SUMMARY="${OUT}/cycles.tsv"
TREND="${OUT}/resource-trend.tsv"
WATCHDOG="${OUT}/watchdog.tsv"
OOM_BASELINES="${OUT}/oom-baselines.tsv"
JOURNAL="${OUT}/journal.log"
CONTROLLER_EVENTS="${OUT}/controller-events.tsv"
FIRST_FAILURE="${OUT}/first-failure"
printf 'cycle\tstatus\texit_code\tstarted_monotonic\tfinished_monotonic\tactive_seconds\tcooldown_seconds\treceipt\n' >"${SUMMARY}"
printf 'cycle\tstage\theap\tsettled_rss_kib\tsettled_fd\tsettled_tcp\tsettled_thread\n' >"${TREND}"
printf 'sample\tphase\tmonotonic\thost_available_mib\tcgroup_remaining_mib\teffective_available_mib\tdisk_free_mib\tmax_oom_delta\tmax_oom_kill_delta\tmemory_current_bytes\tpids_current\n' >"${WATCHDOG}"
printf 'cgroup_path\tevents_file\toom_baseline\toom_kill_baseline\n' >"${OOM_BASELINES}"
printf 'utc\tphase\tevent\tdetail\n' >"${CONTROLLER_EVENTS}"
: >"${JOURNAL}"

utc_now() { date -u +%Y-%m-%dT%H:%M:%SZ; }

log() {
  printf '[linux-low-pressure] %s %s\n' "$(utc_now)" "$*" | tee -a "${JOURNAL}"
}

event() {
  local phase="${1:-unknown}" name="${2:-unknown}" detail="${3:-none}"
  printf '%s\t%s\t%s\t%s\n' "$(utc_now)" "${phase}" "${name}" "${detail//$'\t'/ }" >>"${CONTROLLER_EVENTS}"
}

monotonic_seconds() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    date +%s
    return
  fi
  awk '{ print int($1); found=1 } END { if (!found) exit 1 }' /proc/uptime
}

portable_sha256() {
  local path="${1:-}"
  if [[ -n "${HASH_REAL:-}" && "${HASH_MODE:-}" == sha256sum ]]; then
    "${HASH_REAL}" "${path}" | awk '{ print $1 }'
  elif [[ -n "${HASH_REAL:-}" && "${HASH_MODE:-}" == shasum ]]; then
    "${HASH_REAL}" -a 256 "${path}" | awk '{ print $1 }'
  elif command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${path}" | awk '{ print $1 }'
  else
    shasum -a 256 "${path}" | awk '{ print $1 }'
  fi
}

canonical_path() {
  local path="${1:-}"
  if command -v realpath >/dev/null 2>&1; then
    realpath "${path}"
  elif readlink -f "${path}" >/dev/null 2>&1; then
    readlink -f "${path}"
  else
    (cd -P "$(dirname "${path}")" && printf '%s/%s\n' "$PWD" "$(basename "${path}")")
  fi
}

resolve_command() {
  local requested="${1:-}" result
  result="$(command -v "${requested}" 2>/dev/null || true)"
  if [[ -n "${result}" && "${result}" != */* ]]; then
    result="$(type -P "${requested}" 2>/dev/null || true)"
  fi
  [[ -n "${result}" ]] || return 1
  canonical_path "${result}"
}

record_first_failure() {
  local scope="${1:-controller}" phase="${2:-unknown}" reason="${3:-unknown}" exit_code="${4:-1}" log_path="${5:-}"
  [[ ! -d "${FIRST_FAILURE}" ]] || return 0
  mkdir -p "${FIRST_FAILURE}"
  {
    echo "scope=${scope}"
    echo "phase=${phase}"
    echo "reason=${reason}"
    echo "exit_code=${exit_code}"
    echo "captured_utc=$(utc_now)"
    echo "active_pid=${ACTIVE_PID:-none}"
    echo "active_pgid=${ACTIVE_PGID:-none}"
    echo "cgroup_path=${CGROUP_PATH:-unavailable}"
  } >"${FIRST_FAILURE}/metadata.txt"
  if [[ -n "${log_path}" && -f "${log_path}" ]]; then
    cp "${log_path}" "${FIRST_FAILURE}/raw.log" 2>/dev/null || true
  fi
  cp "${JOURNAL}" "${FIRST_FAILURE}/journal-at-failure.log" 2>/dev/null || true
  if [[ -f "${OUT}/environment.txt" ]]; then
    cp "${OUT}/environment.txt" "${FIRST_FAILURE}/environment.txt" 2>/dev/null || true
  fi
  if [[ -f "${OUT}/resource-gate.txt" ]]; then
    cp "${OUT}/resource-gate.txt" "${FIRST_FAILURE}/resource-gate.txt" 2>/dev/null || true
  fi
}

record_controller_error() {
  local exit_code="${1:-1}" line="${2:-unknown}" command="${3:-unknown}"
  [[ "${FINALIZED}" == 0 ]] || return 0
  CONTROLLER_ERROR_RECORDED=1
  event controller error "exit=${exit_code} line=${line} command=${command}"
  record_first_failure controller controller-error "line-${line}" "${exit_code}" "${JOURNAL}"
}
trap 'record_controller_error "$?" "$LINENO" "$BASH_COMMAND"' ERR

stop_active_scope() {
  [[ -n "${ACTIVE_PID}" ]] || return 0
  local attempts=0
  event "${ACTIVE_PHASE:-unknown}" stop-requested "pid=${ACTIVE_PID} pgid=${ACTIVE_PGID:-none}"
  if [[ -n "${ACTIVE_PID}" ]]; then
    if [[ -n "${ACTIVE_PGID}" ]]; then
      kill -TERM -- "-${ACTIVE_PGID}" 2>/dev/null || true
    else
      kill -TERM "${ACTIVE_PID}" 2>/dev/null || true
    fi
    while kill -0 "${ACTIVE_PID}" 2>/dev/null && [[ "${attempts}" -lt 10 ]]; do
      sleep 0.2
      attempts=$((attempts + 1))
    done
    if kill -0 "${ACTIVE_PID}" 2>/dev/null; then
      if [[ -n "${ACTIVE_PGID}" ]]; then
        kill -KILL -- "-${ACTIVE_PGID}" 2>/dev/null || true
      else
        kill -KILL "${ACTIVE_PID}" 2>/dev/null || true
      fi
    fi
    if [[ "${TEST_MODE}" == 0 && -n "${CGROUP_PATH}" && -w "${CGROUP_PATH}/cgroup.kill" ]]; then
      printf '1\n' >"${CGROUP_PATH}/cgroup.kill" 2>/dev/null || true
    fi
    wait "${ACTIVE_PID}" 2>/dev/null || true
    if [[ "${TEST_MODE}" == 1 ]]; then
      attempts=0
      while [[ "${attempts}" -lt 20 ]] && kill -0 -- "-${ACTIVE_PGID}" 2>/dev/null; do
        sleep 0.1
        attempts=$((attempts + 1))
      done
      if kill -0 -- "-${ACTIVE_PGID}" 2>/dev/null; then
        kill -KILL -- "-${ACTIVE_PGID}" 2>/dev/null || true
        return 1
      fi
    fi
  fi
}

snapshot_cgroup() {
  local label="${1:-snapshot}" file name
  file="${OUT}/telemetry/cgroup-${label}.txt"
  : >"${file}"
  echo "cgroup_path=${CGROUP_PATH:-unavailable}" >>"${file}"
  echo "cgroup_parent=${CGROUP_PARENT:-unavailable}" >>"${file}"
  for name in cpu.max cpu.stat cpu.pressure memory.max memory.current memory.peak memory.events memory.events.local memory.pressure pids.max pids.current pids.peak pids.events io.stat io.pressure cgroup.events; do
    echo "${name}_begin" >>"${file}"
    if [[ -n "${CGROUP_PATH}" && -r "${CGROUP_PATH}/${name}" ]]; then
      sed -n '1,120p' "${CGROUP_PATH}/${name}" >>"${file}" 2>&1 || true
    else
      echo unavailable >>"${file}"
    fi
    echo "${name}_end" >>"${file}"
  done
  for name in cpu.max cpu.stat cpu.pressure memory.max memory.current memory.peak memory.events memory.events.local memory.pressure pids.max pids.current pids.peak io.stat io.pressure cgroup.subtree_control; do
    echo "parent_${name}_begin" >>"${file}"
    if [[ -n "${CGROUP_PARENT}" && -r "${CGROUP_PARENT}/${name}" ]]; then
      sed -n '1,120p' "${CGROUP_PARENT}/${name}" >>"${file}" 2>&1 || true
    else
      echo unavailable >>"${file}"
    fi
    echo "parent_${name}_end" >>"${file}"
  done
}

capture_cgroup_metrics() {
  local value
  value="$(read_event_value_strict "${CGROUP_PATH}/cpu.stat" usage_usec 2>/dev/null || true)"
  [[ "${value}" =~ ^[0-9]+$ ]] || return 1
  CGROUP_CPU_USAGE_USEC="${value}"
  value="$(read_event_value_strict "${CGROUP_PATH}/cpu.stat" nr_throttled 2>/dev/null || true)"
  [[ "${value}" =~ ^[0-9]+$ ]] || return 1
  CGROUP_CPU_NR_THROTTLED="${value}"
  value="$(read_event_value_strict "${CGROUP_PATH}/cpu.stat" throttled_usec 2>/dev/null || true)"
  [[ "${value}" =~ ^[0-9]+$ ]] || return 1
  CGROUP_CPU_THROTTLED_USEC="${value}"
  value="$(sed -n '1p' "${CGROUP_PATH}/memory.peak" 2>/dev/null || true)"
  [[ "${value}" =~ ^[0-9]+$ ]] || return 1
  CGROUP_MEMORY_PEAK_BYTES="${value}"
  value="$(sed -n '1p' "${CGROUP_PATH}/pids.peak" 2>/dev/null || true)"
  if [[ "${value}" =~ ^[0-9]+$ ]]; then CGROUP_PIDS_PEAK="${value}"; else CGROUP_PIDS_PEAK=unavailable; fi
}

cleanup_cgroup() {
  [[ "${CGROUP_CREATED}" == 1 ]] || { CGROUP_CLEANUP_STATUS=not-created; return 0; }
  local evidence_failed=0 removed=0
  stop_active_scope
  capture_cgroup_metrics || { evidence_failed=1; event cleanup telemetry-error cgroup-metrics || true; }
  snapshot_cgroup final || { evidence_failed=1; event cleanup telemetry-error cgroup-snapshot || true; }
  if [[ "${TEST_MODE}" == 1 ]]; then
    CGROUP_CLEANUP_STATUS=simulated
    [[ "${evidence_failed}" -eq 0 ]]
    return
  fi
  local attempts=0
  while [[ -r "${CGROUP_PATH}/cgroup.events" ]] && grep -Fq 'populated 1' "${CGROUP_PATH}/cgroup.events" && [[ "${attempts}" -lt 20 ]]; do
    printf '1\n' >"${CGROUP_PATH}/cgroup.kill" 2>/dev/null || true
    sleep 0.1
    attempts=$((attempts + 1))
  done
  if rmdir "${CGROUP_PATH}" 2>/dev/null; then
    CGROUP_CLEANUP_STATUS=removed
    removed=1
  else
    CGROUP_CLEANUP_STATUS=failed
  fi
  [[ "${removed}" -eq 1 && "${evidence_failed}" -eq 0 ]]
}

portable_checksums() {
  if [[ "${TEST_MODE}" == 1 && "${FINALIZATION_CHECKSUM_SEAM_DONE}" == 0 && \
    -n "${IGNITE_LOW_PRESSURE_TEST_FINAL_CHECKSUM_MARKER:-}" ]]; then
    FINALIZATION_CHECKSUM_SEAM_DONE=1
    : >"${IGNITE_LOW_PRESSURE_TEST_FINAL_CHECKSUM_MARKER}"
    sleep "${IGNITE_LOW_PRESSURE_TEST_FINAL_CHECKSUM_DELAY_SECONDS:-10}"
  fi
  (
    cd "${OUT}" || exit 1
    local list=.portable-checksum-files.tmp file digest expected actual
    find . -type f ! -name portable-checksums.sha256 ! -name "${list}" -print | LC_ALL=C sort >"${list}" || exit 1
    : >portable-checksums.sha256 || exit 1
    while IFS= read -r file; do
      digest="$(portable_sha256 "${file}")" || exit 1
      [[ "${digest}" =~ ^[0-9a-f]{64}$ ]] || exit 1
      printf '%s  %s\n' "${digest}" "${file}" >>portable-checksums.sha256 || exit 1
    done <"${list}"
    expected="$(wc -l <"${list}" | tr -d ' ')" || exit 1
    actual="$(wc -l <portable-checksums.sha256 | tr -d ' ')" || exit 1
    rm -f "${list}" || exit 1
    [[ "${expected}" == "${actual}" ]] || exit 1
    verify_portable_checksums "${OUT}" || exit 1
  )
}

write_terminal_receipt() {
  local status="${1:-PRODUCT_FAILURE}" reason="${2:-unknown}" exit_code="${3:-1}"
  local now elapsed cycles duty_percent window_elapsed window_active_percent lock_end git_end git_dirty_end
  local reported_status="${status}" schema=ignite-linux-low-pressure-stability-v1 acceptance_eligible=false
  if [[ "${TEST_MODE}" == 1 ]]; then
    schema=ignite-linux-low-pressure-stability-synthetic-v1
    if [[ "${status}" == COMPLETE ]]; then reported_status=SYNTHETIC_COMPLETE; fi
  elif [[ "${status}" == COMPLETE ]]; then
    acceptance_eligible=true
  fi
  rm -f "${OUT}/COMPLETE" "${OUT}/SYNTHETIC_COMPLETE" "${OUT}/REFUSED" "${OUT}/RESOURCE_ABORT" "${OUT}/PRODUCT_FAILURE"
  echo "${reported_status}" >"${OUT}/${reported_status}" || return 1
  now="$(monotonic_seconds 2>/dev/null || echo "${PACKET_START_MONO}")" || return 1
  elapsed=$((now - PACKET_START_MONO))
  window_elapsed=0
  if [[ "${WINDOW_STARTED}" == 1 ]]; then window_elapsed=$((now - WINDOW_START_MONO)); fi
  cycles="$(awk -F '\t' 'NR > 1 && $2 == "PASS" { count += 1 } END { print count + 0 }' "${SUMMARY}")" || return 1
  if [[ $((ACTIVE_SECONDS_TOTAL + COOLDOWN_SECONDS_TOTAL)) -gt 0 ]]; then
    duty_percent=$((ACTIVE_SECONDS_TOTAL * 100 / (ACTIVE_SECONDS_TOTAL + COOLDOWN_SECONDS_TOTAL)))
  else
    duty_percent=0
  fi
  if [[ "${window_elapsed}" -gt 0 ]]; then
    window_active_percent=$((ACTIVE_SECONDS_TOTAL * 100 / window_elapsed))
  else
    window_active_percent=0
  fi
  lock_end="$(lock_hash)" || return 1
  git_end="$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || echo unavailable)" || return 1
  git_dirty_end="$(git -C "${ROOT}" status --porcelain 2>/dev/null | wc -l | tr -d ' ')" || return 1
  {
    echo "receipt_schema=${schema}"
    echo "status=${reported_status}"
    echo "test_mode=${TEST_MODE}"
    echo "acceptance_eligible=${acceptance_eligible}"
    if [[ "${TEST_MODE}" == 1 ]]; then
      echo "simulated_terminal_class=${status}"
    else
      echo "terminal_class=${status}"
    fi
    echo "reason=${reason}"
    echo "exit_code=${exit_code}"
    echo "product_exit_code=${PRODUCT_EXIT_CODE}"
    echo "expected_git_head=${EXPECTED_HEAD}"
    echo "actual_git_head=${git_end}"
    echo "git_dirty_paths_end=${git_dirty_end}"
    echo "cycles_completed=${cycles}"
    echo "target_wall_seconds=${DURATION_SECONDS}"
    echo "packet_monotonic_elapsed_seconds=${elapsed}"
    echo "window_monotonic_elapsed_seconds=${window_elapsed}"
    echo "active_seconds_total=${ACTIVE_SECONDS_TOTAL}"
    echo "cooldown_seconds_total=${COOLDOWN_SECONDS_TOTAL}"
    echo "guard_idle_seconds_total=${GUARD_IDLE_SECONDS_TOTAL}"
    echo "observed_paired_duty_percent=${duty_percent}"
    echo "observed_window_active_percent=${window_active_percent}"
    echo 'maximum_paired_duty_percent=50'
    echo "lowest_effective_available_mib=${LOWEST_EFFECTIVE_AVAILABLE_MIB}"
    echo "oom_delta=${OOM_LAST}"
    echo "oom_kill_delta=${OOM_KILL_LAST}"
    echo "oom_trigger_path=${OOM_TRIGGER_PATH}"
    echo "oom_baseline_scope_count=${OOM_BASELINE_SCOPE_COUNT}"
    echo "cgroup_cpu_usage_usec=${CGROUP_CPU_USAGE_USEC}"
    echo "cgroup_cpu_nr_throttled=${CGROUP_CPU_NR_THROTTLED}"
    echo "cgroup_cpu_throttled_usec=${CGROUP_CPU_THROTTLED_USEC}"
    echo "cgroup_memory_peak_bytes=${CGROUP_MEMORY_PEAK_BYTES}"
    echo "cgroup_pids_peak=${CGROUP_PIDS_PEAK}"
    echo "allocated_cpu_quota_us=${ALLOCATED_CPU_QUOTA_US}"
    echo "child_cpu_quota_us=${CPU_QUOTA_US:-unavailable}"
    echo "tool_truth_status=${TOOL_TRUTH_STATUS}"
    echo "abort_signal=${ABORT_SIGNAL:-none}"
    echo "cgroup_cleanup_status=${CGROUP_CLEANUP_STATUS}"
    echo "lock_status=${LOCK_STATUS}"
    echo "lock_file=${LOCK_FILE:-unavailable}"
    echo "dependency_lock_sha256_end=${lock_end}"
    echo "finished_utc=$(utc_now)"
  } >"${OUT}/result.txt" || return 1
  event finalize terminal "status=${reported_status} reason=${reason} exit=${exit_code}" || return 1
  log "${reported_status} reason=${reason} cycles=${cycles} active=${ACTIVE_SECONDS_TOTAL}s cooldown=${COOLDOWN_SECONDS_TOTAL}s guardIdle=${GUARD_IDLE_SECONDS_TOTAL}s return=${OUT}" || return 1
}

finalize() {
  local status="${1:-PRODUCT_FAILURE}" reason="${2:-unknown}" exit_code="${3:-1}"
  local final_now checksum_round=0 checksum_ok=0
  [[ "${FINALIZED}" == 0 ]] || return "${exit_code}"
  FINALIZATION_IN_PROGRESS=1 FINALIZED=1
  trap - ERR
  trap 'request_abort INT 130' INT
  trap 'request_abort TERM 143' TERM
  trap 'request_abort HUP 129' HUP
  if [[ "${TEST_MODE}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_FINALIZATION_LATCH_MARKER:-}" ]]; then
    : >"${IGNITE_LOW_PRESSURE_TEST_FINALIZATION_LATCH_MARKER}"
    sleep "${IGNITE_LOW_PRESSURE_TEST_FINALIZATION_LATCH_DELAY_SECONDS:-10}"
  fi
  stop_active_scope
  ACTIVE_PID=""
  ACTIVE_PGID=""
  if [[ "${status}" == COMPLETE && "${CGROUP_CREATED}" == 1 ]]; then
    ACTIVE_PHASE=terminal-final
    if ! sample_resources terminal-final; then
      status=RESOURCE_ABORT
      reason="${RESOURCE_ABORT_REASON}"
      exit_code=43
      record_first_failure resource terminal-final "${reason}" 43 "${JOURNAL}"
      log "RESOURCE_ABORT phase=terminal-final reason=${reason} sample=${WATCHDOG_SAMPLE_INDEX}"
    fi
  fi
  if ! cleanup_cgroup; then
    status=RESOURCE_ABORT
    reason=cgroup-cleanup
    exit_code=43
    record_first_failure resource cleanup cgroup-cleanup 43 "${JOURNAL}"
  fi
  if fold_finalization_signal; then
    status=RESOURCE_ABORT
    reason="signal-${FOLDED_SIGNAL}"
    exit_code="${FOLDED_SIGNAL_EXIT}"
  fi
  if [[ "${status}" == COMPLETE && "${WINDOW_STARTED}" == 1 ]]; then
    final_now="$(monotonic_seconds 2>/dev/null || echo $((HARD_MONO + 1)))"
    if [[ "${final_now}" -gt "${HARD_MONO}" ]]; then
      status=RESOURCE_ABORT
      reason=overall-overrun-finalization
      exit_code=43
      record_first_failure resource finalize "${reason}" 43 "${JOURNAL}"
    fi
  fi
  if ! write_terminal_receipt "${status}" "${reason}" "${exit_code}"; then
    printf '[linux-low-pressure] terminal receipt write failed\n' >&2
    return 74
  fi
  while [[ "${checksum_round}" -lt 4 ]]; do
    checksum_round=$((checksum_round + 1))
    checksum_ok=0
    if portable_checksums; then checksum_ok=1; fi
    if [[ "${checksum_ok}" == 0 ]]; then
      if fold_finalization_signal; then
        status=RESOURCE_ABORT
        reason="signal-${FOLDED_SIGNAL}"
        exit_code="${FOLDED_SIGNAL_EXIT}"
      else
        status=PRODUCT_FAILURE
        reason=portable-checksum-generation
        exit_code=74
        PRODUCT_EXIT_CODE=74
        record_first_failure controller finalize "${reason}" "${exit_code}" "${JOURNAL}"
      fi
      write_terminal_receipt "${status}" "${reason}" "${exit_code}" || return 74
      continue
    fi
    trap '' INT TERM HUP
    if [[ -z "${FINALIZATION_PENDING_SIGNAL}" ]]; then break; fi
    trap 'request_abort INT 130' INT
    trap 'request_abort TERM 143' TERM
    trap 'request_abort HUP 129' HUP
    if fold_finalization_signal; then
      status=RESOURCE_ABORT
      reason="signal-${FOLDED_SIGNAL}"
      exit_code="${FOLDED_SIGNAL_EXIT}"
    fi
    write_terminal_receipt "${status}" "${reason}" "${exit_code}" || return 74
    checksum_ok=0
  done
  [[ "${checksum_ok}" == 1 && -z "${FINALIZATION_PENDING_SIGNAL}" ]] || return 74
  FINALIZATION_IN_PROGRESS=0
  FINAL_EXIT_CODE="${exit_code}"
  return 0
}

on_exit() {
  local exit_code="${1:-1}"
  trap - EXIT ERR INT TERM HUP
  if [[ "${FINALIZED}" == 0 ]]; then
    [[ "${exit_code}" -ne 0 ]] || exit_code=1
    record_first_failure controller controller-exit unclassified "${exit_code}" "${JOURNAL}"
    if ! finalize PRODUCT_FAILURE controller-unclassified "${exit_code}"; then exit 74; fi
    exit "${FINAL_EXIT_CODE}"
  fi
}
trap 'on_exit "$?"' EXIT

request_abort() {
  local signal="${1:-TERM}" exit_code="${2:-143}"
  if [[ "${LAUNCH_IN_PROGRESS}" == 1 ]]; then
    if [[ -z "${DEFERRED_SIGNAL}" ]]; then
      DEFERRED_SIGNAL="${signal}"
      DEFERRED_SIGNAL_EXIT="${exit_code}"
      log "ABORT deferred signal=${signal} phase=${ACTIVE_PHASE:-none} launchCritical=1"
    fi
    return 0
  fi
  if [[ "${FINALIZATION_IN_PROGRESS}" == 1 ]]; then
    if [[ "${FINALIZATION_SIGNAL_APPLIED}" == 0 && -z "${FINALIZATION_PENDING_SIGNAL}" ]]; then
      FINALIZATION_PENDING_SIGNAL="${signal}"
      FINALIZATION_PENDING_EXIT="${exit_code}"
      printf '[linux-low-pressure] deferred signal=%s during terminal finalization\n' "${signal}" >&2
    fi
    return 0
  fi
  ABORT_SIGNAL="${signal}"
  log "ABORT requested signal=${signal} phase=${ACTIVE_PHASE:-none}"
  stop_active_scope
  record_first_failure operator "${ACTIVE_PHASE:-none}" "signal-${signal}" "${exit_code}" "${JOURNAL}"
  if ! finalize RESOURCE_ABORT "signal-${signal}" "${exit_code}"; then exit 74; fi
  exit "${FINAL_EXIT_CODE}"
}
trap 'request_abort INT 130' INT
trap 'request_abort TERM 143' TERM
trap 'request_abort HUP 129' HUP

finish_launch_critical() {
  local signal exit_code
  LAUNCH_IN_PROGRESS=0
  if [[ -n "${DEFERRED_SIGNAL}" ]]; then
    signal="${DEFERRED_SIGNAL}"
    exit_code="${DEFERRED_SIGNAL_EXIT}"
    DEFERRED_SIGNAL=""
    DEFERRED_SIGNAL_EXIT=0
    request_abort "${signal}" "${exit_code}"
  fi
}

fold_finalization_signal() {
  local signal exit_code
  [[ -n "${FINALIZATION_PENDING_SIGNAL}" ]] || return 1
  signal="${FINALIZATION_PENDING_SIGNAL}"
  exit_code="${FINALIZATION_PENDING_EXIT}"
  FINALIZATION_PENDING_SIGNAL=""
  FINALIZATION_PENDING_EXIT=0
  ABORT_SIGNAL="${signal}"
  if [[ "${FINALIZATION_SIGNAL_APPLIED}" == 0 ]]; then
    record_first_failure operator terminal-finalize "signal-${signal}" "${exit_code}" "${JOURNAL}"
    event terminal-finalize deferred-signal "signal=${signal} exit=${exit_code}"
    log "ABORT applied signal=${signal} phase=terminal-finalize"
    FINALIZATION_SIGNAL_APPLIED=1
  fi
  FOLDED_SIGNAL="${signal}"
  FOLDED_SIGNAL_EXIT="${exit_code}"
  return 0
}

refuse() {
  local reason="${1:-preflight}"
  record_first_failure preflight preflight "${reason}" 42 "${JOURNAL}"
  if ! finalize REFUSED "${reason}" 42; then exit 74; fi
  exit "${FINAL_EXIT_CODE}"
}

resource_abort() {
  local reason="${1:-resource-watchdog}"
  record_first_failure resource "${ACTIVE_PHASE:-watchdog}" "${reason}" 43 "${JOURNAL}"
  if ! finalize RESOURCE_ABORT "${reason}" 43; then exit 74; fi
  exit "${FINAL_EXIT_CODE}"
}

product_failure() {
  local reason="${1:-product}" exit_code="${2:-1}" log_path="${3:-${JOURNAL}}"
  PRODUCT_EXIT_CODE="${exit_code}"
  record_first_failure product "${ACTIVE_PHASE:-unknown}" "${reason}" "${exit_code}" "${log_path}"
  if ! finalize PRODUCT_FAILURE "${reason}" 1; then exit 74; fi
  exit "${FINAL_EXIT_CODE}"
}

lock_hash() {
  if [[ -f "${ROOT}/cjpm.lock" ]]; then portable_sha256 "${ROOT}/cjpm.lock"; else echo absent; fi
}

read_event_value() {
  local file="${1:-}" key="${2:-}" value
  value="$(awk -v key="${key}" '$1 == key { print $2; found=1; exit } END { if (!found) print 0 }' "${file}" 2>/dev/null || echo 0)"
  [[ "${value}" =~ ^[0-9]+$ ]] || value=0
  printf '%s\n' "${value}"
}

read_event_value_strict() {
  local file="${1:-}" key="${2:-}" value
  [[ -r "${file}" ]] || return 1
  value="$(awk -v key="${key}" '$1 == key && $2 ~ /^[0-9]+$/ { print $2; found=1; exit } END { if (!found) exit 1 }' "${file}" 2>/dev/null)" || return 1
  [[ "${value}" =~ ^[0-9]+$ ]] || return 1
  printf '%s\n' "${value}"
}

capture_oom_baselines() {
  local path="${CGROUP_PATH}" next events oom oom_kill count=0
  : >"${OOM_BASELINES}" || return 1
  printf 'cgroup_path\tevents_file\toom_baseline\toom_kill_baseline\n' >>"${OOM_BASELINES}" || return 1
  while :; do
    events="${path}/memory.events"
    oom="$(read_event_value_strict "${events}" oom 2>/dev/null || true)"
    oom_kill="$(read_event_value_strict "${events}" oom_kill 2>/dev/null || true)"
    [[ "${oom}" =~ ^[0-9]+$ && "${oom_kill}" =~ ^[0-9]+$ ]] || return 1
    printf '%s\t%s\t%s\t%s\n' "${path}" "${events}" "${oom}" "${oom_kill}" >>"${OOM_BASELINES}" || return 1
    count=$((count + 1))
    if [[ "${TEST_MODE}" == 1 && "${path}" == "${CGROUP_PARENT}" ]]; then break; fi
    [[ "${path}" == /sys/fs/cgroup ]] && break
    next="$(dirname "${path}")"
    if [[ "${TEST_MODE}" == 1 ]]; then
      [[ "${next}" == "${CGROUP_PARENT}" ]] || return 1
    else
      [[ "${next}" == /sys/fs/cgroup || "${next}" == /sys/fs/cgroup/* ]] || return 1
    fi
    [[ "${next}" != "${path}" ]] || return 1
    path="${next}"
  done
  [[ "${count}" -ge 2 ]] || return 1
  OOM_BASELINE_SCOPE_COUNT="${count}"
  OOM_BASE=0
  OOM_KILL_BASE=0
  OOM_LAST=0
  OOM_KILL_LAST=0
  OOM_TRIGGER_PATH=none
}

read_oom_deltas() {
  local path events oom_base oom_kill_base oom oom_kill oom_delta oom_kill_delta
  local max_oom=0 max_oom_kill=0 trigger=none count=0
  while IFS=$'\t' read -r path events oom_base oom_kill_base; do
    [[ "${path}" != cgroup_path ]] || continue
    oom="$(read_event_value_strict "${events}" oom 2>/dev/null || true)"
    oom_kill="$(read_event_value_strict "${events}" oom_kill 2>/dev/null || true)"
    [[ "${oom}" =~ ^[0-9]+$ && "${oom_kill}" =~ ^[0-9]+$ ]] || return 1
    if [[ "${TEST_MODE}" == 1 && "${RUN_STARTED}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_OOM_AFTER_SAMPLE:-}" && \
      "${WATCHDOG_SAMPLE_INDEX}" -ge "${IGNITE_LOW_PRESSURE_TEST_OOM_AFTER_SAMPLE}" && "${path}" == "${CGROUP_PATH}" ]]; then
      oom=$((oom_base + 1))
      oom_kill=$((oom_kill_base + 1))
    fi
    if [[ "${TEST_MODE}" == 1 && "${RUN_STARTED}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_PARENT_OOM_AFTER_SAMPLE:-}" && \
      "${WATCHDOG_SAMPLE_INDEX}" -ge "${IGNITE_LOW_PRESSURE_TEST_PARENT_OOM_AFTER_SAMPLE}" && "${path}" == "${CGROUP_PARENT}" ]]; then
      oom=$((oom_base + 1))
      oom_kill=$((oom_kill_base + 1))
    fi
    if [[ "${TEST_MODE}" == 1 && "${RUN_STARTED}" == 1 && \
      "${IGNITE_LOW_PRESSURE_TEST_TERMINAL_PARENT_OOM:-0}" == 1 && \
      "${ACTIVE_PHASE}" == terminal-final && "${path}" == "${CGROUP_PARENT}" ]]; then
      oom=$((oom_base + 1))
      oom_kill=$((oom_kill_base + 1))
    fi
    [[ "${oom}" -ge "${oom_base}" && "${oom_kill}" -ge "${oom_kill_base}" ]] || return 1
    oom_delta=$((oom - oom_base))
    oom_kill_delta=$((oom_kill - oom_kill_base))
    if [[ "${oom_delta}" -gt "${max_oom}" ]]; then max_oom="${oom_delta}"; trigger="${path}"; fi
    if [[ "${oom_kill_delta}" -gt "${max_oom_kill}" ]]; then max_oom_kill="${oom_kill_delta}"; trigger="${path}"; fi
    count=$((count + 1))
  done <"${OOM_BASELINES}"
  [[ "${count}" -eq "${OOM_BASELINE_SCOPE_COUNT}" ]] || return 1
  OOM_LAST="${max_oom}"
  OOM_KILL_LAST="${max_oom_kill}"
  OOM_TRIGGER_PATH="${trigger}"
}

read_host_memory() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    HOST_TOTAL_MIB="${IGNITE_LOW_PRESSURE_TEST_HOST_TOTAL_MIB:-16384}"
    HOST_AVAILABLE_MIB="${IGNITE_LOW_PRESSURE_TEST_HOST_AVAILABLE_MIB:-12288}"
    return 0
  fi
  HOST_TOTAL_MIB="$(awk '/^MemTotal:/ { print int($2 / 1024); found=1 } END { if (!found) exit 1 }' /proc/meminfo 2>/dev/null || true)"
  HOST_AVAILABLE_MIB="$(awk '/^MemAvailable:/ { print int($2 / 1024); found=1 } END { if (!found) exit 1 }' /proc/meminfo 2>/dev/null || true)"
  [[ "${HOST_TOTAL_MIB}" =~ ^[0-9]+$ && "${HOST_AVAILABLE_MIB}" =~ ^[0-9]+$ ]]
}

read_effective_cgroup_memory() {
  local path="${CGROUP_PARENT}" max current assigned remaining next
  CGROUP_ASSIGNED_MIB=unlimited
  CGROUP_REMAINING_MIB=unlimited
  CGROUP_MEMORY_LIMIT_TRACE=""
  while :; do
    max="$(sed -n '1p' "${path}/memory.max" 2>/dev/null || true)"
    current="$(sed -n '1p' "${path}/memory.current" 2>/dev/null || true)"
    [[ "${current}" =~ ^[0-9]+$ ]] || return 1
    CGROUP_MEMORY_LIMIT_TRACE+="${path}:max=${max},current=${current};"
    if [[ "${max}" != max ]]; then
      [[ "${max}" =~ ^[0-9]+$ && "${max}" -ge "${current}" ]] || return 1
      assigned=$((max / 1048576))
      remaining=$(((max - current) / 1048576))
      if [[ "${CGROUP_ASSIGNED_MIB}" == unlimited || "${assigned}" -lt "${CGROUP_ASSIGNED_MIB}" ]]; then
        CGROUP_ASSIGNED_MIB="${assigned}"
      fi
      if [[ "${CGROUP_REMAINING_MIB}" == unlimited || "${remaining}" -lt "${CGROUP_REMAINING_MIB}" ]]; then
        CGROUP_REMAINING_MIB="${remaining}"
      fi
    fi
    [[ "${TEST_MODE}" == 1 || "${path}" == /sys/fs/cgroup ]] && break
    next="$(dirname "${path}")"
    [[ "${next}" == /sys/fs/cgroup || "${next}" == /sys/fs/cgroup/* ]] || return 1
    [[ "${next}" != "${path}" ]] || break
    path="${next}"
  done
}

compute_memory_truth() {
  read_host_memory || return 1
  read_effective_cgroup_memory || return 1
  ASSIGNED_MEMORY_MIB="${HOST_TOTAL_MIB}"
  EFFECTIVE_AVAILABLE_MIB="${HOST_AVAILABLE_MIB}"
  if [[ "${CGROUP_ASSIGNED_MIB}" != unlimited && "${CGROUP_ASSIGNED_MIB}" -lt "${ASSIGNED_MEMORY_MIB}" ]]; then
    ASSIGNED_MEMORY_MIB="${CGROUP_ASSIGNED_MIB}"
  fi
  if [[ "${CGROUP_REMAINING_MIB}" != unlimited && "${CGROUP_REMAINING_MIB}" -lt "${EFFECTIVE_AVAILABLE_MIB}" ]]; then
    EFFECTIVE_AVAILABLE_MIB="${CGROUP_REMAINING_MIB}"
  fi
  if [[ "${RUN_STARTED}" == 1 && "${TEST_MODE}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_LIVE_EFFECTIVE_MIB:-}" ]]; then
    EFFECTIVE_AVAILABLE_MIB="${IGNITE_LOW_PRESSURE_TEST_LIVE_EFFECTIVE_MIB}"
  fi
  [[ "${ASSIGNED_MEMORY_MIB}" =~ ^[0-9]+$ && "${EFFECTIVE_AVAILABLE_MIB}" =~ ^[0-9]+$ ]]
}

read_disk_truth() {
  if [[ "${RUN_STARTED}" == 1 && "${TEST_MODE}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_LIVE_DISK_MIB:-}" ]]; then
    OUTPUT_DISK_MIB="${IGNITE_LOW_PRESSURE_TEST_LIVE_DISK_MIB}"
    WORK_DISK_MIB="${IGNITE_LOW_PRESSURE_TEST_LIVE_DISK_MIB}"
  elif [[ "${TEST_MODE}" == 1 ]]; then
    OUTPUT_DISK_MIB="${IGNITE_LOW_PRESSURE_TEST_START_OUTPUT_DISK_MIB:-${IGNITE_LOW_PRESSURE_TEST_START_DISK_MIB:-20000}}"
    WORK_DISK_MIB="${IGNITE_LOW_PRESSURE_TEST_START_WORK_DISK_MIB:-${IGNITE_LOW_PRESSURE_TEST_START_DISK_MIB:-20000}}"
  else
    OUTPUT_DISK_MIB="$(df -Pk "${OUT}" | awk 'NR == 2 { print int($4 / 1024); found=1 } END { if (!found) exit 1 }')" || return 1
    WORK_DISK_MIB="$(df -Pk "${ROOT}" | awk 'NR == 2 { print int($4 / 1024); found=1 } END { if (!found) exit 1 }')" || return 1
  fi
  [[ "${OUTPUT_DISK_MIB}" =~ ^[0-9]+$ && "${WORK_DISK_MIB}" =~ ^[0-9]+$ ]] || return 1
  EFFECTIVE_DISK_MIB="${OUTPUT_DISK_MIB}"
  [[ "${WORK_DISK_MIB}" -lt "${EFFECTIVE_DISK_MIB}" ]] && EFFECTIVE_DISK_MIB="${WORK_DISK_MIB}"
  return 0
}

load_one() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_LOAD1:-0.00}"
  else
    awk '{ print $1; found=1 } END { if (!found) exit 1 }' /proc/loadavg
  fi
}

count_cpu_list() {
  local list="${1:-}"
  awk -v list="${list}" 'BEGIN {
    if (list == "") exit 1
    count=0; n=split(list, groups, ",")
    for (i=1; i<=n; i++) {
      if (groups[i] ~ /^[0-9]+$/) count += 1
      else if (groups[i] ~ /^[0-9]+-[0-9]+$/) {
        split(groups[i], bounds, "-")
        if (bounds[2] < bounds[1]) exit 1
        count += bounds[2] - bounds[1] + 1
      } else exit 1
    }
    print count
  }'
}

online_cpu_count() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_ONLINE_CPUS:-2}"
  else
    local online cpuset cpuset_count
    online="$(getconf _NPROCESSORS_ONLN)" || return 1
    cpuset="$(sed -n '1p' "${CGROUP_PARENT}/cpuset.cpus.effective" 2>/dev/null || true)"
    if [[ -n "${cpuset}" ]]; then
      cpuset_count="$(count_cpu_list "${cpuset}" 2>/dev/null || true)"
      [[ "${cpuset_count}" =~ ^[1-9][0-9]*$ ]] || return 1
      [[ "${cpuset_count}" -lt "${online}" ]] && online="${cpuset_count}"
    fi
    printf '%s\n' "${online}"
  fi
}

prepare_fake_cgroup_parent() {
  CGROUP_PARENT="${IGNITE_LOW_PRESSURE_TEST_CGROUP_PARENT:-${OUT}/fake-cgroup-parent}"
  mkdir -p "${CGROUP_PARENT}"
  printf 'cpu io memory pids\n' >"${CGROUP_PARENT}/cgroup.controllers"
  printf 'cpu io memory pids\n' >"${CGROUP_PARENT}/cgroup.subtree_control"
  printf '0-1\n' >"${CGROUP_PARENT}/cpuset.cpus.effective"
  printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_PARENT_CPU_MAX:-max 100000}" >"${CGROUP_PARENT}/cpu.max"
  printf 'usage_usec 0\nuser_usec 0\nsystem_usec 0\nnr_periods 0\nnr_throttled 0\nthrottled_usec 0\n' >"${CGROUP_PARENT}/cpu.stat"
  printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PARENT}/cpu.pressure"
  printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_PARENT_MEMORY_MAX_BYTES:-17179869184}" >"${CGROUP_PARENT}/memory.max"
  printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_PARENT_MEMORY_CURRENT_BYTES:-1073741824}" >"${CGROUP_PARENT}/memory.current"
  printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_PARENT_MEMORY_CURRENT_BYTES:-1073741824}" >"${CGROUP_PARENT}/memory.peak"
  printf 'oom 0\noom_kill 0\n' >"${CGROUP_PARENT}/memory.events"
  printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PARENT}/memory.pressure"
  printf '512\n' >"${CGROUP_PARENT}/pids.max"
  printf '1\n' >"${CGROUP_PARENT}/pids.current"
  printf '1\n' >"${CGROUP_PARENT}/pids.peak"
  : >"${CGROUP_PARENT}/io.stat"
  printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PARENT}/io.pressure"
}

resolve_cgroup_parent() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    prepare_fake_cgroup_parent
    CGROUP_PARENT_SOURCE=synthetic
    return 0
  fi
  [[ -r /proc/self/cgroup && -d /sys/fs/cgroup && -r /sys/fs/cgroup/cgroup.controllers ]] || return 1
  local candidate relative
  if [[ -n "${CGROUP_PARENT_REQUESTED}" ]]; then
    [[ "${CGROUP_PARENT_REQUESTED}" == /sys/fs/cgroup || "${CGROUP_PARENT_REQUESTED}" == /sys/fs/cgroup/* ]] || return 1
    candidate="$(canonical_path "${CGROUP_PARENT_REQUESTED}" 2>/dev/null || true)"
    CGROUP_PARENT_SOURCE=explicit-delegated
  elif [[ -w /sys/fs/cgroup ]]; then
    candidate=/sys/fs/cgroup
    CGROUP_PARENT_SOURCE=writable-cgroup2-root
  else
    relative="$(awk -F: '$1 == "0" { print $3; found=1; exit } END { if (!found) exit 1 }' /proc/self/cgroup 2>/dev/null || true)"
    [[ "${relative}" == / ]] || return 1
    candidate=/sys/fs/cgroup
    CGROUP_PARENT_SOURCE=self-at-cgroup2-root
  fi
  [[ -n "${candidate}" && -d "${candidate}" && -w "${candidate}" ]] || return 1
  CGROUP_PARENT="${candidate}"
  if [[ "${CGROUP_PARENT}" != /sys/fs/cgroup ]] && grep -Fxq "$$" "${CGROUP_PARENT}/cgroup.procs" 2>/dev/null; then
    return 1
  fi
  return 0
}

prepare_cgroup() {
  resolve_cgroup_parent || return 1
  local controller subtree
  controller="$(tr ' ' '\n' <"${CGROUP_PARENT}/cgroup.controllers" 2>/dev/null || true)"
  subtree="$(tr ' ' '\n' <"${CGROUP_PARENT}/cgroup.subtree_control" 2>/dev/null || true)"
  for required in cpu memory pids io; do
    grep -Fxq "${required}" <<<"${controller}" || return 1
    grep -Fxq "${required}" <<<"${subtree}" || return 1
  done
  CGROUP_PATH="${CGROUP_PARENT}/ignite-hq0970-$$"
  mkdir "${CGROUP_PATH}" || return 1
  CGROUP_CREATED=1
  if [[ "${TEST_MODE}" == 1 ]]; then
    printf 'max 100000\n' >"${CGROUP_PATH}/cpu.max"
    printf 'usage_usec 0\nuser_usec 0\nsystem_usec 0\nnr_periods 0\nnr_throttled 0\nthrottled_usec 0\n' >"${CGROUP_PATH}/cpu.stat"
    printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PATH}/cpu.pressure"
    printf 'max\n' >"${CGROUP_PATH}/memory.max"
    printf '0\n' >"${CGROUP_PATH}/memory.current"
    printf '0\n' >"${CGROUP_PATH}/memory.peak"
    printf 'oom 0\noom_kill 0\n' >"${CGROUP_PATH}/memory.events"
    printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PATH}/memory.pressure"
    printf 'max\n' >"${CGROUP_PATH}/pids.max"
    printf '0\n' >"${CGROUP_PATH}/pids.current"
    printf '0\n' >"${CGROUP_PATH}/pids.peak"
    : >"${CGROUP_PATH}/pids.events"
    : >"${CGROUP_PATH}/io.stat"
    printf 'some avg10=0.00 avg60=0.00 avg300=0.00 total=0\nfull avg10=0.00 avg60=0.00 avg300=0.00 total=0\n' >"${CGROUP_PATH}/io.pressure"
    printf 'populated 0\nfrozen 0\n' >"${CGROUP_PATH}/cgroup.events"
    : >"${CGROUP_PATH}/cgroup.procs"
    : >"${CGROUP_PATH}/cgroup.kill"
    : >"${CGROUP_PATH}/memory.oom.group"
  fi
  for required in cpu.max cpu.stat memory.current memory.peak memory.events pids.max pids.current cgroup.procs cgroup.kill memory.oom.group; do
    [[ -e "${CGROUP_PATH}/${required}" ]] || return 1
  done
  local cpus cpu_path parent_cpu_max parent_quota parent_period base_quota normalized_parent next
  cpus="$(online_cpu_count 2>/dev/null || true)"
  [[ "${cpus}" =~ ^[1-9][0-9]*$ ]] || return 1
  base_quota=$((cpus * CPU_PERIOD_US))
  cpu_path="${CGROUP_PARENT}"
  while :; do
    parent_cpu_max="$(sed -n '1p' "${cpu_path}/cpu.max" 2>/dev/null || true)"
    read -r parent_quota parent_period <<<"${parent_cpu_max}"
    [[ "${parent_period:-}" =~ ^[1-9][0-9]*$ ]] || return 1
    if [[ "${parent_quota}" != max ]]; then
      [[ "${parent_quota}" =~ ^[1-9][0-9]*$ ]] || return 1
      normalized_parent=$((parent_quota * CPU_PERIOD_US / parent_period))
      [[ "${normalized_parent}" -lt "${base_quota}" ]] && base_quota="${normalized_parent}"
    fi
    [[ "${TEST_MODE}" == 1 || "${cpu_path}" == /sys/fs/cgroup ]] && break
    next="$(dirname "${cpu_path}")"
    [[ "${next}" == /sys/fs/cgroup || "${next}" == /sys/fs/cgroup/* ]] || return 1
    [[ "${next}" != "${cpu_path}" ]] || break
    cpu_path="${next}"
  done
  CPU_QUOTA_US=$((base_quota / 2))
  [[ "${CPU_QUOTA_US}" -gt "${MAX_CPU_QUOTA_US}" ]] && CPU_QUOTA_US="${MAX_CPU_QUOTA_US}"
  [[ "${CPU_QUOTA_US}" -ge 1000 ]] || return 1
  printf '%s %s\n' "${CPU_QUOTA_US}" "${CPU_PERIOD_US}" >"${CGROUP_PATH}/cpu.max" || return 1
  if [[ -e "${CGROUP_PATH}/cpu.max.burst" ]]; then
    printf '0\n' >"${CGROUP_PATH}/cpu.max.burst" || return 1
    [[ "$(sed -n '1p' "${CGROUP_PATH}/cpu.max.burst")" == 0 ]] || return 1
  fi
  printf '%s\n' "${PIDS_MAX}" >"${CGROUP_PATH}/pids.max" || return 1
  printf '1\n' >"${CGROUP_PATH}/memory.oom.group" || return 1
  if [[ "${TEST_MODE}" == 1 && -n "${IGNITE_LOW_PRESSURE_TEST_CPU_MAX_READBACK:-}" ]]; then
    printf '%s\n' "${IGNITE_LOW_PRESSURE_TEST_CPU_MAX_READBACK}" >"${CGROUP_PATH}/cpu.max"
  fi
  [[ "$(sed -n '1p' "${CGROUP_PATH}/cpu.max")" == "${CPU_QUOTA_US} ${CPU_PERIOD_US}" ]] || return 1
  [[ "$(sed -n '1p' "${CGROUP_PATH}/pids.max")" == "${PIDS_MAX}" ]] || return 1
  ALLOCATED_CPU_UNITS="$(awk -v quota="${base_quota}" -v period="${CPU_PERIOD_US}" 'BEGIN { printf "%.3f", quota / period }')"
  ALLOCATED_CPU_QUOTA_US="${base_quota}"
  return 0
}

ledger_field() {
  local file="${1:-}" key="${2:-}"
  awk -F= -v key="${key}" '$1 == key { sub(/^[^=]*=/, ""); print; found=1; exit } END { if (!found) exit 1 }' "${file}"
}

resource_gate() {
  local disk load memory_ledger="${OUT}/memory-preflight.txt" memory_exit memory_root
  RESOURCE_GATE_REASON=unknown
  {
    echo 'receipt_schema=ignite-linux-low-pressure-resource-gate-v2'
    echo 'status=STARTED'
  } >"${OUT}/resource-gate.txt"
  if [[ "${TEST_MODE}" == 1 ]]; then
    memory_root="${CGROUP_PARENT}"
    if bash "${MEMORY_PREFLIGHT_PROBE_REAL}" --output "${memory_ledger}" \
      --cgroup-root "${memory_root}" --cgroup-path "${CGROUP_PARENT}" \
      --min-assigned-mib "${MIN_ASSIGNED_MEMORY_MIB}" \
      --min-available-mib "${MIN_START_AVAILABLE_MIB}" --test-mode \
      --test-host-total-mib "${IGNITE_LOW_PRESSURE_TEST_HOST_TOTAL_MIB:-16384}" \
      --test-host-available-mib "${IGNITE_LOW_PRESSURE_TEST_HOST_AVAILABLE_MIB:-12288}"; then
      memory_exit=0
    else
      memory_exit=$?
    fi
  else
    memory_root=/sys/fs/cgroup
    if bash "${MEMORY_PREFLIGHT_PROBE_REAL}" --output "${memory_ledger}" \
      --cgroup-root "${memory_root}" --cgroup-path "${CGROUP_PARENT}" \
      --min-assigned-mib "${MIN_ASSIGNED_MEMORY_MIB}" \
      --min-available-mib "${MIN_START_AVAILABLE_MIB}"; then
      memory_exit=0
    else
      memory_exit=$?
    fi
  fi
  {
    echo 'memory_preflight_receipt=memory-preflight.txt'
    echo "memory_preflight_status=$(ledger_field "${memory_ledger}" status 2>/dev/null || echo unavailable)"
    echo "memory_preflight_first_failed_predicate=$(ledger_field "${memory_ledger}" first_failed_predicate 2>/dev/null || echo unavailable)"
  } >>"${OUT}/resource-gate.txt"
  if [[ "${memory_exit}" -ne 0 ]]; then
    RESOURCE_GATE_REASON="$(ledger_field "${memory_ledger}" failure_reason 2>/dev/null || echo memory-observation)"
    return 1
  fi
  HOST_TOTAL_MIB="$(ledger_field "${memory_ledger}" host_total_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  HOST_AVAILABLE_MIB="$(ledger_field "${memory_ledger}" host_available_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  CGROUP_ASSIGNED_MIB="$(ledger_field "${memory_ledger}" cgroup_assigned_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  CGROUP_REMAINING_MIB="$(ledger_field "${memory_ledger}" cgroup_remaining_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  CGROUP_MEMORY_LIMIT_TRACE="$(ledger_field "${memory_ledger}" cgroup_memory_limit_trace)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  ASSIGNED_MEMORY_MIB="$(ledger_field "${memory_ledger}" effective_assigned_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  EFFECTIVE_AVAILABLE_MIB="$(ledger_field "${memory_ledger}" effective_available_memory_mib)" || { RESOURCE_GATE_REASON=memory-ledger-shape; return 1; }
  read_disk_truth || { RESOURCE_GATE_REASON=disk-observation; return 1; }
  disk="${EFFECTIVE_DISK_MIB}"
  load="$(load_one 2>/dev/null || true)"
  {
    echo "host_total_memory_mib=${HOST_TOTAL_MIB}"
    echo "host_available_memory_mib=${HOST_AVAILABLE_MIB}"
    echo "cgroup_assigned_memory_mib=${CGROUP_ASSIGNED_MIB}"
    echo "cgroup_remaining_memory_mib=${CGROUP_REMAINING_MIB}"
    echo "cgroup_memory_limit_trace=${CGROUP_MEMORY_LIMIT_TRACE}"
    echo "effective_assigned_memory_mib=${ASSIGNED_MEMORY_MIB}"
    echo "effective_available_memory_mib=${EFFECTIVE_AVAILABLE_MIB}"
    echo "minimum_assigned_memory_mib=${MIN_ASSIGNED_MEMORY_MIB}"
    echo "minimum_start_available_mib=${MIN_START_AVAILABLE_MIB}"
    echo "output_free_disk_mib=${OUTPUT_DISK_MIB}"
    echo "work_free_disk_mib=${WORK_DISK_MIB}"
    echo "effective_free_disk_mib=${disk:-unavailable}"
    echo "minimum_start_disk_mib=${MIN_START_DISK_MIB}"
    echo "load1=${load:-unavailable}"
    echo "allocated_cpu_units=${ALLOCATED_CPU_UNITS:-unavailable}"
    echo "maximum_normalized_load=${MAX_NORMALIZED_LOAD}"
    echo "selected_work_volume=${OUT}"
  } >>"${OUT}/resource-gate.txt"
  [[ "${disk}" =~ ^[0-9]+$ && "${load}" =~ ^[0-9]+([.][0-9]+)?$ ]] || { RESOURCE_GATE_REASON=load-or-disk-shape; return 1; }
  [[ "${ASSIGNED_MEMORY_MIB}" -ge "${MIN_ASSIGNED_MEMORY_MIB}" ]] || { RESOURCE_GATE_REASON=assigned-memory; return 1; }
  [[ "${EFFECTIVE_AVAILABLE_MIB}" -ge "${MIN_START_AVAILABLE_MIB}" ]] || { RESOURCE_GATE_REASON=available-memory; return 1; }
  [[ "${disk}" -ge "${MIN_START_DISK_MIB}" ]] || { RESOURCE_GATE_REASON=disk-capacity; return 1; }
  awk -v load="${load}" -v cpus="${ALLOCATED_CPU_UNITS}" -v maximum="${MAX_NORMALIZED_LOAD}" \
    'BEGIN { if (cpus <= 0 || load / cpus > maximum) exit 1 }' || { RESOURCE_GATE_REASON=normalized-load; return 1; }
  RESOURCE_GATE_REASON=pass
  echo 'status=PASS' >>"${OUT}/resource-gate.txt"
}

sample_resources() {
  local phase="${1:-unknown}" now disk oom oom_kill memory_current pids_current cgroup_remaining
  WATCHDOG_SAMPLE_INDEX=$((WATCHDOG_SAMPLE_INDEX + 1))
  compute_memory_truth || { RESOURCE_ABORT_REASON=memory-observation-unavailable; return 1; }
  read_disk_truth || { RESOURCE_ABORT_REASON=disk-observation-unavailable; return 1; }
  disk="${EFFECTIVE_DISK_MIB}"
  [[ "${disk}" =~ ^[0-9]+$ ]] || { RESOURCE_ABORT_REASON=disk-observation-unavailable; return 1; }
  read_oom_deltas || { RESOURCE_ABORT_REASON=oom-observation-unavailable; return 1; }
  oom="${OOM_LAST}"
  oom_kill="${OOM_KILL_LAST}"
  memory_current="$(sed -n '1p' "${CGROUP_PATH}/memory.current" 2>/dev/null || echo unavailable)"
  pids_current="$(sed -n '1p' "${CGROUP_PATH}/pids.current" 2>/dev/null || echo unavailable)"
  [[ "${memory_current}" =~ ^[0-9]+$ ]] || { RESOURCE_ABORT_REASON=memory-current-observation-unavailable; return 1; }
  [[ "${pids_current}" =~ ^[0-9]+$ ]] || { RESOURCE_ABORT_REASON=pids-observation-unavailable; return 1; }
  cgroup_remaining="${CGROUP_REMAINING_MIB}"
  now="$(monotonic_seconds)"
  if [[ "${LOWEST_EFFECTIVE_AVAILABLE_MIB}" == unavailable || "${EFFECTIVE_AVAILABLE_MIB}" -lt "${LOWEST_EFFECTIVE_AVAILABLE_MIB}" ]]; then
    LOWEST_EFFECTIVE_AVAILABLE_MIB="${EFFECTIVE_AVAILABLE_MIB}"
  fi
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "${WATCHDOG_SAMPLE_INDEX}" "${phase}" "${now}" "${HOST_AVAILABLE_MIB}" \
    "${cgroup_remaining}" "${EFFECTIVE_AVAILABLE_MIB}" "${disk}" "${oom}" \
    "${oom_kill}" "${memory_current}" "${pids_current}" >>"${WATCHDOG}"
  if [[ "${oom}" -gt 0 || "${oom_kill}" -gt 0 ]]; then
    RESOURCE_ABORT_REASON=oom-event
    return 1
  fi
  if [[ "${disk}" -lt "${LIVE_DISK_FLOOR_MIB}" ]]; then
    RESOURCE_ABORT_REASON=disk-floor
    return 1
  fi
  if [[ "${EFFECTIVE_AVAILABLE_MIB}" -lt "${LIVE_MEMORY_FLOOR_MIB}" ]]; then
    LOW_MEMORY_STREAK=$((LOW_MEMORY_STREAK + 1))
  else
    LOW_MEMORY_STREAK=0
  fi
  if [[ "${LOW_MEMORY_STREAK}" -ge "${LOW_MEMORY_SAMPLES_REQUIRED}" ]]; then
    RESOURCE_ABORT_REASON=memory-floor
    return 1
  fi
  return 0
}

write_environment() {
  {
    if [[ "${TEST_MODE}" == 1 ]]; then
      echo 'receipt_schema=ignite-linux-low-pressure-stability-synthetic-v1'
      echo 'acceptance_eligible=false'
    else
      echo 'receipt_schema=ignite-linux-low-pressure-stability-v1'
      echo 'acceptance_eligible=pending-terminal-gates'
    fi
    echo "started_utc=$(utc_now)"
    echo 'platform=linux-x86_64'
    echo "test_mode=${TEST_MODE}"
    echo 'monotonic_clock=/proc/uptime'
    [[ "${TEST_MODE}" == 1 ]] && echo 'monotonic_clock_effective=test-wall-clock'
    echo "expected_git_head=${EXPECTED_HEAD}"
    echo "actual_git_head=${ACTUAL_HEAD}"
    echo "git_clean=${GIT_CLEAN}"
    echo "git_status_begin"
    git -C "${ROOT}" status --short --branch 2>&1 || true
    echo "git_status_end"
    echo "duration_seconds=${DURATION_SECONDS}"
    echo "min_cycles=${MIN_CYCLES}"
    echo "heartbeat_seconds=${HEARTBEAT_SECONDS}"
    echo "max_overrun_seconds=${MAX_OVERRUN_SECONDS}"
    echo "compile_timeout_seconds=${COMPILE_TIMEOUT_SECONDS}"
    echo "cycle_timeout_seconds=${CYCLE_TIMEOUT_SECONDS}"
    echo "watchdog_interval_seconds=${WATCHDOG_INTERVAL_SECONDS}"
    echo "low_memory_samples_required=${LOW_MEMORY_SAMPLES_REQUIRED}"
    echo "live_memory_floor_mib=${LIVE_MEMORY_FLOOR_MIB}"
    echo "live_disk_floor_mib=${LIVE_DISK_FLOOR_MIB}"
    echo "cpu_max=${CPU_QUOTA_US} ${CPU_PERIOD_US}"
    echo "allocated_cpu_units=${ALLOCATED_CPU_UNITS}"
    echo "allocated_cpu_quota_us=${ALLOCATED_CPU_QUOTA_US}"
    echo "nice=${NICE_LEVEL}"
    echo 'ionice=idle'
    echo 'jobs=1'
    echo 'application_concurrency_max=3'
    echo 'target_active_duty_percent=50'
    echo "h1_rounds=${H1_ROUNDS}"
    echo "h1_warmup_rounds=${H1_WARMUP_ROUNDS}"
    echo "h1_warmup_stable_windows=${H1_WARMUP_STABLE_WINDOWS}"
    echo "h1_warmup_max_windows=${H1_WARMUP_MAX_WINDOWS}"
    echo "h1_thread_settle_allowance=${H1_THREAD_SETTLE_ALLOWANCE}"
    echo "h1_thread_stable_samples=${H1_THREAD_STABLE_SAMPLES}"
    echo "h1_thread_max_attempts=${H1_THREAD_MAX_ATTEMPTS}"
    echo "h1_thread_sample_interval_seconds=${H1_THREAD_SAMPLE_INTERVAL_SECONDS}"
    echo "tls_turns=${TLS_TURNS}"
    echo "tls_thread_settle_allowance=${TLS_THREAD_SETTLE_ALLOWANCE}"
    echo "h1_prebuilt_sample=${H1_SAMPLE_BIN}"
    echo "work_tmp=${OUT}/work-tmp"
    echo "exclusive_lock_file=${LOCK_FILE}"
    echo "cgroup_parent=${CGROUP_PARENT}"
    echo "cgroup_parent_source=${CGROUP_PARENT_SOURCE}"
    echo "cgroup_path=${CGROUP_PATH}"
    echo "runner_realpath=${RUNNER_REAL}"
    echo "runner_sha256=${RUNNER_HASH_BEFORE}"
    echo "cycle_runner_realpath=${CYCLE_RUNNER_REAL}"
    echo "cycle_runner_sha256=${CYCLE_RUNNER_HASH_BEFORE}"
    echo "compile_runner_realpath=${COMPILE_RUNNER_REAL}"
    echo "compile_runner_sha256=${COMPILE_RUNNER_HASH_BEFORE}"
    echo "memory_preflight_probe_realpath=${MEMORY_PREFLIGHT_PROBE_REAL}"
    echo "memory_preflight_probe_sha256=${MEMORY_PREFLIGHT_PROBE_HASH_BEFORE}"
    echo "h1_probe_realpath=${H1_PROBE_REAL}"
    echo "h1_probe_sha256=${H1_PROBE_HASH_BEFORE}"
    echo "tls_probe_realpath=${TLS_PROBE_REAL}"
    echo "tls_probe_sha256=${TLS_PROBE_HASH_BEFORE}"
    echo "cjpm_realpath=${CJPM_REAL}"
    echo "cjpm_sha256=${CJPM_HASH_BEFORE}"
    echo "cjc_realpath=${CJC_REAL}"
    echo "cjc_sha256=${CJC_HASH_BEFORE}"
    echo "setsid_realpath=${SETSID_REAL}"
    echo "setsid_sha256=${SETSID_HASH_BEFORE}"
    if [[ "${TEST_MODE}" == 1 ]]; then
      echo "test_setsid_realpath=${TEST_SETSID_REAL}"
      echo "test_setsid_sha256=${TEST_SETSID_HASH_BEFORE}"
    fi
    echo "nice_realpath=${NICE_REAL}"
    echo "nice_sha256=${NICE_HASH_BEFORE}"
    echo "ionice_realpath=${IONICE_REAL}"
    echo "ionice_sha256=${IONICE_HASH_BEFORE}"
    echo "flock_realpath=${FLOCK_REAL}"
    echo "flock_sha256=${FLOCK_HASH_BEFORE}"
    echo "true_realpath=${TRUE_REAL}"
    echo "true_sha256=${TRUE_HASH_BEFORE}"
    echo "tee_realpath=${TEE_REAL}"
    echo "tee_sha256=${TEE_HASH_BEFORE}"
    echo "curl_realpath=${CURL_REAL}"
    echo "curl_sha256=${CURL_HASH_BEFORE}"
    echo "lsof_realpath=${LSOF_REAL}"
    echo "lsof_sha256=${LSOF_HASH_BEFORE}"
    echo "pgrep_realpath=${PGREP_REAL}"
    echo "pgrep_sha256=${PGREP_HASH_BEFORE}"
    echo "ps_realpath=${PS_REAL}"
    echo "ps_sha256=${PS_HASH_BEFORE}"
    echo "probe_path=${PROBE_PATH}"
    echo "hash_tool_realpath=${HASH_REAL}"
    echo "hash_tool_sha256=${HASH_HASH_BEFORE}"
    echo "dependency_lock_sha256_before=${LOCK_BEFORE}"
    echo "host=$(uname -a 2>&1)"
    echo "cjc_version_begin"
    "${CJC_REAL}" -v 2>&1 || true
    echo "cjc_version_end"
    echo "cjpm_version_begin"
    "${CJPM_REAL}" --version 2>&1 || true
    echo "cjpm_version_end"
  } >"${OUT}/environment.txt"
}

verify_tool_truth() {
  [[ "$(portable_sha256 "${RUNNER_REAL}")" == "${RUNNER_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${CYCLE_RUNNER_REAL}")" == "${CYCLE_RUNNER_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${COMPILE_RUNNER_REAL}")" == "${COMPILE_RUNNER_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${MEMORY_PREFLIGHT_PROBE_REAL}")" == "${MEMORY_PREFLIGHT_PROBE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${H1_PROBE_REAL}")" == "${H1_PROBE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${TLS_PROBE_REAL}")" == "${TLS_PROBE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${CJPM_REAL}")" == "${CJPM_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${CJC_REAL}")" == "${CJC_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${SETSID_REAL}")" == "${SETSID_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${NICE_REAL}")" == "${NICE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${IONICE_REAL}")" == "${IONICE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${FLOCK_REAL}")" == "${FLOCK_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${TRUE_REAL}")" == "${TRUE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${TEE_REAL}")" == "${TEE_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${CURL_REAL}")" == "${CURL_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${LSOF_REAL}")" == "${LSOF_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${PGREP_REAL}")" == "${PGREP_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${PS_REAL}")" == "${PS_HASH_BEFORE}" ]] || return 1
  [[ "$(portable_sha256 "${HASH_REAL}")" == "${HASH_HASH_BEFORE}" ]] || return 1
  if [[ "${TEST_MODE}" == 1 ]]; then
    [[ "$(portable_sha256 "${TEST_SETSID_REAL}")" == "${TEST_SETSID_HASH_BEFORE}" ]] || return 1
  fi
  [[ -n "${H1_SAMPLE_HASH_BEFORE:-}" && -x "${H1_SAMPLE_BIN}" ]] || return 1
  [[ "$(portable_sha256 "${H1_SAMPLE_BIN}")" == "${H1_SAMPLE_HASH_BEFORE}" ]] || return 1
  {
    echo 'status=PASS'
    echo "verified_utc=$(utc_now)"
    echo "runner_sha256=${RUNNER_HASH_BEFORE}"
    echo "cycle_runner_sha256=${CYCLE_RUNNER_HASH_BEFORE}"
    echo "compile_runner_sha256=${COMPILE_RUNNER_HASH_BEFORE}"
    echo "memory_preflight_probe_sha256=${MEMORY_PREFLIGHT_PROBE_HASH_BEFORE}"
    echo "h1_probe_sha256=${H1_PROBE_HASH_BEFORE}"
    echo "tls_probe_sha256=${TLS_PROBE_HASH_BEFORE}"
    echo "cjpm_sha256=${CJPM_HASH_BEFORE}"
    echo "cjc_sha256=${CJC_HASH_BEFORE}"
    echo "setsid_sha256=${SETSID_HASH_BEFORE}"
    echo "nice_sha256=${NICE_HASH_BEFORE}"
    echo "ionice_sha256=${IONICE_HASH_BEFORE}"
    echo "flock_sha256=${FLOCK_HASH_BEFORE}"
    echo "true_sha256=${TRUE_HASH_BEFORE}"
    echo "tee_sha256=${TEE_HASH_BEFORE}"
    echo "curl_sha256=${CURL_HASH_BEFORE}"
    echo "lsof_sha256=${LSOF_HASH_BEFORE}"
    echo "pgrep_sha256=${PGREP_HASH_BEFORE}"
    echo "ps_sha256=${PS_HASH_BEFORE}"
    echo "hash_tool_sha256=${HASH_HASH_BEFORE}"
    echo "h1_prebuilt_sample_sha256=${H1_SAMPLE_HASH_BEFORE}"
  } >"${OUT}/tool-truth-end.txt" || return 1
  TOOL_TRUTH_STATUS=PASS
}

attach_pid_to_cgroup() {
  local pid="${1:-}"
  printf '%s\n' "${pid}" >"${CGROUP_PATH}/cgroup.procs" || return 1
  if [[ "${TEST_MODE}" == 1 ]]; then return 0; fi
  grep -Fxq "${pid}" "${CGROUP_PATH}/cgroup.procs"
}

launch_controlled() {
  local phase="${1:-unknown}" log_path="${2:-${OUT}/unknown.log}"
  shift 2
  ACTIVE_PHASE="${phase}"
  ACTIVE_PID=""
  ACTIVE_PGID=""
  : >"${log_path}"
  event "${phase}" launch-start "command=$1"
  if [[ "${TEST_MODE}" == 1 ]]; then
    LAUNCH_IN_PROGRESS=1
    "${TEST_SETSID_REAL}" -MPOSIX -e 'POSIX::setsid() >= 0 or die "setsid failed: $!\n"; exec @ARGV or die "exec failed: $!\n"' -- "$@" >>"${log_path}" 2>&1 &
    if [[ -n "${IGNITE_LOW_PRESSURE_TEST_LAUNCH_HANDSHAKE_MARKER:-}" ]]; then
      : >"${IGNITE_LOW_PRESSURE_TEST_LAUNCH_HANDSHAKE_MARKER}"
    fi
    if [[ -n "${IGNITE_LOW_PRESSURE_TEST_LAUNCH_CHILD_PID_FILE:-}" ]]; then
      printf '%s\n' "$!" >"${IGNITE_LOW_PRESSURE_TEST_LAUNCH_CHILD_PID_FILE}"
    fi
    if [[ -n "${IGNITE_LOW_PRESSURE_TEST_LAUNCH_ASSIGN_DELAY_SECONDS:-}" ]]; then
      sleep "${IGNITE_LOW_PRESSURE_TEST_LAUNCH_ASSIGN_DELAY_SECONDS}"
    fi
    ACTIVE_PID="$!"
    ACTIVE_PGID="${ACTIVE_PID}"
    if ! attach_pid_to_cgroup "${ACTIVE_PID}"; then
      finish_launch_critical
      return 1
    fi
    finish_launch_critical
    return 0
  fi
  LAUNCH_IN_PROGRESS=1
  "${SETSID_REAL}" "${NICE_REAL}" -n "${NICE_LEVEL}" "${IONICE_REAL}" -c 3 \
    bash -c 'tee_bin="$1"; log_path="$2"; shift 2; kill -STOP "$$"; set -o pipefail; "$@" 2>&1 | "${tee_bin}" -a "${log_path}"; exit "${PIPESTATUS[0]}"' \
    bash "${TEE_REAL}" "${log_path}" "$@" &
  ACTIVE_PID="$!"
  local attempt=0 state observed_pgid
  while [[ "${attempt}" -lt 50 ]]; do
    state="$("${PS_REAL}" -o state= -p "${ACTIVE_PID}" 2>/dev/null | tr -d ' ' || true)"
    [[ "${state}" == *T* ]] && break
    if ! kill -0 "${ACTIVE_PID}" 2>/dev/null; then
      wait "${ACTIVE_PID}" 2>/dev/null || true
      ACTIVE_PID=""
      finish_launch_critical
      return 1
    fi
    sleep 0.1
    attempt=$((attempt + 1))
  done
  if [[ "${state:-}" != *T* ]]; then
    kill -KILL "${ACTIVE_PID}" 2>/dev/null || true
    wait "${ACTIVE_PID}" 2>/dev/null || true
    ACTIVE_PID=""
    finish_launch_critical
    return 1
  fi
  observed_pgid="$("${PS_REAL}" -o pgid= -p "${ACTIVE_PID}" 2>/dev/null | tr -d ' ' || true)"
  if [[ "${observed_pgid}" != "${ACTIVE_PID}" ]]; then
    kill -KILL "${ACTIVE_PID}" 2>/dev/null || true
    wait "${ACTIVE_PID}" 2>/dev/null || true
    ACTIVE_PID=""
    finish_launch_critical
    return 1
  fi
  ACTIVE_PGID="${observed_pgid}"
  if ! attach_pid_to_cgroup "${ACTIVE_PID}"; then
    finish_launch_critical
    return 1
  fi
  local observed_nice observed_ionice
  observed_nice="$("${PS_REAL}" -o ni= -p "${ACTIVE_PID}" 2>/dev/null | tr -d ' ' || true)"
  observed_ionice="$("${IONICE_REAL}" -p "${ACTIVE_PID}" 2>/dev/null || true)"
  if [[ ! "${observed_nice}" =~ ^-?[0-9]+$ || "${observed_nice}" -lt "${NICE_LEVEL}" || "${observed_ionice}" != *idle* ]]; then
    finish_launch_critical
    return 1
  fi
  finish_launch_critical
  kill -CONT "${ACTIVE_PID}" || return 1
  event "${phase}" launch-complete "pid=${ACTIVE_PID} pgid=${ACTIVE_PGID} nice=${observed_nice} ionice=${observed_ionice}"
}

controlled_scope_populated() {
  if [[ "${TEST_MODE}" == 1 ]]; then
    kill -0 -- "-${ACTIVE_PGID}" 2>/dev/null
  else
    grep -Fq 'populated 1' "${CGROUP_PATH}/cgroup.events" 2>/dev/null
  fi
}

settle_controlled_scope() {
  local attempts=0
  while controlled_scope_populated && [[ "${attempts}" -lt 20 ]]; do
    sleep 0.1
    attempts=$((attempts + 1))
  done
  ! controlled_scope_populated
}

run_controlled_phase() {
  local phase="${1:-unknown}" timeout_seconds="${2:-0}" log_path="${3:-${OUT}/unknown.log}" absolute_hard="${4:-0}"
  shift 4
  local started now deadline next_heartbeat child_exit timed_out=0 resource_stopped=0
  RESOURCE_ABORT_REASON=""
  started="$(monotonic_seconds)"
  deadline=$((started + timeout_seconds))
  if [[ "${absolute_hard}" -gt 0 && "${absolute_hard}" -lt "${deadline}" ]]; then deadline="${absolute_hard}"; fi
  next_heartbeat="${started}"
  log "START phase=${phase} timeout=${timeout_seconds}s"
  if ! launch_controlled "${phase}" "${log_path}" "$@"; then
    stop_active_scope
    CONTROLLED_EXIT=70
    CONTROLLED_REASON=control-launch
    CONTROLLED_DURATION=0
    return 70
  fi
  while kill -0 "${ACTIVE_PID}" 2>/dev/null; do
    now="$(monotonic_seconds)"
    if ! sample_resources "${phase}"; then
      resource_stopped=1
      log "RESOURCE_ABORT phase=${phase} reason=${RESOURCE_ABORT_REASON} sample=${WATCHDOG_SAMPLE_INDEX}"
      stop_active_scope
      break
    fi
    if [[ "${now}" -ge "${deadline}" ]]; then
      timed_out=1
      log "TIMEOUT phase=${phase} monotonic=${now} deadline=${deadline}"
      stop_active_scope
      break
    fi
    if [[ "${now}" -ge "${next_heartbeat}" ]]; then
      log "HEARTBEAT phase=${phase} elapsed=$((now - started))s child=${ACTIVE_PID} effectiveAvailableMiB=${EFFECTIVE_AVAILABLE_MIB}"
      next_heartbeat=$((now + HEARTBEAT_SECONDS))
    fi
    sleep "${WATCHDOG_INTERVAL_SECONDS}"
  done
  if wait "${ACTIVE_PID}" 2>/dev/null; then child_exit=0; else child_exit="$?"; fi
  now="$(monotonic_seconds)"
  CONTROLLED_DURATION=$((now - started))
  if [[ "${resource_stopped}" == 0 ]] && ! sample_resources "${phase}-final"; then
    resource_stopped=1
    log "RESOURCE_ABORT phase=${phase} reason=${RESOURCE_ABORT_REASON} sample=${WATCHDOG_SAMPLE_INDEX} final=1"
    stop_active_scope || true
  fi
  if [[ "${resource_stopped}" == 0 ]] && ! settle_controlled_scope; then
    resource_stopped=1
    RESOURCE_ABORT_REASON=process-tree-unsettled
    log "RESOURCE_ABORT phase=${phase} reason=${RESOURCE_ABORT_REASON}"
    stop_active_scope || true
  fi
  ACTIVE_PID=""
  ACTIVE_PGID=""
  snapshot_cgroup "${phase}-end"
  if [[ "${resource_stopped}" == 1 ]]; then
    CONTROLLED_EXIT=43
    CONTROLLED_REASON="${RESOURCE_ABORT_REASON}"
    return 43
  fi
  if [[ "${timed_out}" == 1 ]]; then
    CONTROLLED_EXIT=124
    CONTROLLED_REASON="${phase}-timeout"
    return 124
  fi
  CONTROLLED_EXIT="${child_exit}"
  CONTROLLED_REASON=child-exit
  log "END phase=${phase} exit=${child_exit} duration=${CONTROLLED_DURATION}s"
  return "${child_exit}"
}

field_value() {
  local line="${1:-}" name="${2:-}" token
  for token in ${line}; do
    case "${token}" in "${name}"=*) printf '%s\n' "${token#*=}"; return 0 ;; esac
  done
  return 1
}

append_resource_rows() {
  local cycle="${1:-}" receipt="${2:-}" stage summary line heap rss fd tcp thread
  local requests errors warmup_rounds warmup_windows warmup_stable warmup_max shape allowance
  local status turns inner_result inner_status inner_total inner_passed inner_failure
  local stage_rows seen_256 seen_512
  inner_result="${receipt}/result.txt"
  [[ -f "${inner_result}" && ! -e "${receipt}/FAILED" && ! -d "${receipt}/first-failure" ]] || return 1
  inner_status="$(awk -F= '$1 == "status" { print $2; found=1; exit } END { if (!found) exit 1 }' "${inner_result}")" || return 1
  inner_total="$(awk -F= '$1 == "stages_total" { print $2; found=1; exit } END { if (!found) exit 1 }' "${inner_result}")" || return 1
  inner_passed="$(awk -F= '$1 == "stages_passed" { print $2; found=1; exit } END { if (!found) exit 1 }' "${inner_result}")" || return 1
  inner_failure="$(awk -F= '$1 == "first_failure" { print $2; found=1; exit } END { if (!found) exit 1 }' "${inner_result}")" || return 1
  [[ "${inner_status}" == COMPLETE && "${inner_total}" == 4 && "${inner_passed}" == 4 && "${inner_failure}" == none ]] || return 1
  for stage in native-h1-small-heap native-tls-pool; do
    summary="${receipt}/stages/${stage}/receipt/summary.txt"
    [[ -f "${summary}" ]] || return 1
    stage_rows=0
    seen_256=0
    seen_512=0
    while IFS= read -r line; do
      [[ "${line}" == heap=* ]] || continue
      heap="$(field_value "${line}" heap)" || return 1
      case "${heap}" in
        256mb) [[ "${seen_256}" -eq 0 ]] || return 1; seen_256=1 ;;
        512mb) [[ "${seen_512}" -eq 0 ]] || return 1; seen_512=1 ;;
        *) return 1 ;;
      esac
      if [[ "${stage}" == native-h1-small-heap ]]; then
        requests="$(field_value "${line}" requests)" || return 1
        errors="$(field_value "${line}" errors)" || return 1
        warmup_rounds="$(field_value "${line}" warmupRoundsPerWindow)" || return 1
        warmup_windows="$(field_value "${line}" warmupWindows)" || return 1
        warmup_stable="$(field_value "${line}" warmupStableWindows)" || return 1
        warmup_max="$(field_value "${line}" warmupMaxWindows)" || return 1
        shape="$(field_value "${line}" requestRoundShape)" || return 1
        allowance="$(field_value "${line}" threadSettleAllowance)" || return 1
        [[ "${requests}" == 220 && "${errors}" == 0 && "${warmup_rounds}" == 20 && \
          "${warmup_windows}" =~ ^[0-9]+$ && "${warmup_windows}" -ge 2 && "${warmup_windows}" -le 4 && \
          "${warmup_stable}" == 2 && "${warmup_max}" == 4 && \
          "${shape}" == hold2+poll8+large1 && "${allowance}" == 1 ]] || return 1
        rss="$(field_value "${line}" rssAfterKiB)" || return 1
        fd="$(field_value "${line}" fdAfter)" || return 1
        tcp="$(field_value "${line}" tcpAfter)" || return 1
        thread="$(field_value "${line}" threadAfter)" || return 1
      else
        status="$(field_value "${line}" status)" || return 1
        turns="$(field_value "${line}" turnsPerProtocol)" || return 1
        allowance="$(field_value "${line}" threadSettleAllowance)" || return 1
        [[ "${status}" == 0 && "${turns}" == 128 && "${allowance}" == 1 ]] || return 1
        rss="$(field_value "${line}" settledRssKiB)" || return 1
        fd="$(field_value "${line}" settledFd)" || return 1
        tcp="$(field_value "${line}" settledTcp)" || return 1
        thread="$(field_value "${line}" settledThread)" || return 1
      fi
      [[ "${rss}" =~ ^[0-9]+$ && "${fd}" =~ ^[0-9]+$ && "${tcp}" =~ ^[0-9]+$ && "${thread}" =~ ^[0-9]+$ ]] || return 1
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${stage}" "${heap}" "${rss}" "${fd}" "${tcp}" "${thread}" >>"${TREND}"
      stage_rows=$((stage_rows + 1))
    done <"${summary}"
    [[ "${stage_rows}" -eq 2 && "${seen_256}" -eq 1 && "${seen_512}" -eq 1 ]] || return 1
  done
}

verify_portable_checksums() {
  local root="${1:-}"
  if [[ "${HASH_MODE:-}" == sha256sum && -n "${HASH_REAL:-}" ]]; then
    (cd "${root}" && "${HASH_REAL}" -c portable-checksums.sha256 >/dev/null)
  elif [[ "${HASH_MODE:-}" == shasum && -n "${HASH_REAL:-}" ]]; then
    (cd "${root}" && "${HASH_REAL}" -a 256 -c portable-checksums.sha256 >/dev/null)
  elif command -v sha256sum >/dev/null 2>&1; then
    (cd "${root}" && sha256sum -c portable-checksums.sha256 >/dev/null)
  else
    (cd "${root}" && shasum -a 256 -c portable-checksums.sha256 >/dev/null)
  fi
}

validate_trend() {
  local completed="${1:-0}"
  awk -F '\t' -v cycles="${completed}" -v rss_limit="${MAX_SETTLED_RSS_GROWTH_KIB}" \
    -v fd_limit="${MAX_SETTLED_FD_GROWTH}" -v tcp_limit="${MAX_SETTLED_TCP_GROWTH}" \
    -v thread_limit="${MAX_SETTLED_THREAD_GROWTH}" '
    NR == 1 { next }
    {
      key=$2 "|" $3; rows[key] += 1
      if (!(key in first_rss)) {
        first_rss[key]=$4; first_fd[key]=$5; first_tcp[key]=$6; first_thread[key]=$7
        max_rss[key]=$4; max_fd[key]=$5; max_tcp[key]=$6; max_thread[key]=$7
      }
      if ($4 > max_rss[key]) max_rss[key]=$4
      if ($5 > max_fd[key]) max_fd[key]=$5
      if ($6 > max_tcp[key]) max_tcp[key]=$6
      if ($7 > max_thread[key]) max_thread[key]=$7
    }
    END {
      expected_keys=4; keys=0; bad=0
      for (key in rows) {
        keys += 1
        printf "%s cycles=%d settledGrowth rssKiB=%d fd=%d tcp=%d thread=%d\n", key, rows[key], max_rss[key]-first_rss[key], max_fd[key]-first_fd[key], max_tcp[key]-first_tcp[key], max_thread[key]-first_thread[key]
        if (rows[key] != cycles || max_rss[key]-first_rss[key] > rss_limit || max_fd[key]-first_fd[key] > fd_limit || max_tcp[key]-first_tcp[key] > tcp_limit || max_thread[key]-first_thread[key] > thread_limit) bad=1
      }
      if (keys != expected_keys) bad=1
      exit bad
    }' "${TREND}" >"${OUT}/resource-trend-verdict.txt"
}

run_cooldown() {
  local cycle="${1:-0}" requested="${2:-0}" started now next_heartbeat
  started="$(monotonic_seconds)"
  next_heartbeat="${started}"
  log "START cooldown cycle=${cycle} requested=${requested}s"
  while :; do
    now="$(monotonic_seconds)"
    [[ $((now - started)) -ge "${requested}" ]] && break
    [[ "${now}" -ge "${HARD_MONO}" ]] && { RESOURCE_ABORT_REASON=overall-overrun; return 1; }
    if ! sample_resources "cooldown-${cycle}"; then return 1; fi
    if [[ "${now}" -ge "${next_heartbeat}" ]]; then
      log "HEARTBEAT cooldown cycle=${cycle} elapsed=$((now - started))s effectiveAvailableMiB=${EFFECTIVE_AVAILABLE_MIB}"
      next_heartbeat=$((now + HEARTBEAT_SECONDS))
    fi
    sleep "${WATCHDOG_INTERVAL_SECONDS}"
  done
  COOLDOWN_ACTUAL=$(( $(monotonic_seconds) - started ))
  log "END cooldown cycle=${cycle} actual=${COOLDOWN_ACTUAL}s"
}

run_guard_idle() {
  local started now next_heartbeat
  started="$(monotonic_seconds)"
  next_heartbeat="${started}"
  log "START guard-idle until=${TARGET_MONO}"
  while :; do
    now="$(monotonic_seconds)"
    [[ "${now}" -ge "${TARGET_MONO}" ]] && break
    [[ "${now}" -lt "${HARD_MONO}" ]] || { RESOURCE_ABORT_REASON=overall-overrun; return 1; }
    if ! sample_resources guard-idle; then return 1; fi
    if [[ "${now}" -ge "${next_heartbeat}" ]]; then
      log "HEARTBEAT guard-idle remaining=$((TARGET_MONO - now))s effectiveAvailableMiB=${EFFECTIVE_AVAILABLE_MIB}"
      next_heartbeat=$((now + HEARTBEAT_SECONDS))
    fi
    sleep "${WATCHDOG_INTERVAL_SECONDS}"
  done
  GUARD_IDLE_SECONDS_TOTAL=$((GUARD_IDLE_SECONDS_TOTAL + $(monotonic_seconds) - started))
  log "END guard-idle actual=${GUARD_IDLE_SECONDS_TOTAL}s"
}

verify_cgroup_contract() {
  [[ "$(sed -n '1p' "${CGROUP_PATH}/cpu.max" 2>/dev/null || true)" == "${CPU_QUOTA_US} ${CPU_PERIOD_US}" ]] || return 1
  [[ "$(sed -n '1p' "${CGROUP_PATH}/pids.max" 2>/dev/null || true)" == "${PIDS_MAX}" ]] || return 1
  if [[ -e "${CGROUP_PATH}/cpu.max.burst" ]]; then
    [[ "$(sed -n '1p' "${CGROUP_PATH}/cpu.max.burst" 2>/dev/null || true)" == 0 ]] || return 1
  fi
}

PACKET_START_MONO="$(monotonic_seconds 2>/dev/null || echo 0)"
event preflight start "test_mode=${TEST_MODE}"

if [[ "${TEST_MODE}" == 0 ]]; then
  [[ "$(uname -s 2>/dev/null || true)" == Linux ]] || refuse platform-not-linux
  [[ "$(uname -m 2>/dev/null || true)" == x86_64 ]] || refuse platform-not-x86_64
  [[ -r /proc/uptime ]] || refuse monotonic-clock-unavailable
fi

ACTUAL_HEAD="$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || true)"
[[ "${ACTUAL_HEAD}" == "${EXPECTED_HEAD}" ]] || refuse git-head-mismatch
OUT_REAL="$(canonical_path "${OUT}" 2>/dev/null || true)"
[[ -n "${OUT_REAL}" ]] || refuse output-path-unresolvable
if [[ "${TEST_MODE}" == 0 ]]; then
  case "${OUT_REAL}" in "${ROOT}"|"${ROOT}"/*) refuse output-inside-worktree ;; esac
fi
GIT_DIRTY_COUNT="$(git -C "${ROOT}" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
GIT_CLEAN=true
if [[ "${GIT_DIRTY_COUNT}" -ne 0 ]]; then
  GIT_CLEAN=false
  [[ "${TEST_MODE}" == 1 && "${IGNITE_LOW_PRESSURE_TEST_ALLOW_DIRTY:-0}" == 1 ]] || refuse git-dirty
fi

[[ -f "${CYCLE_RUNNER}" && -f "${COMPILE_RUNNER}" && -f "${MEMORY_PREFLIGHT_PROBE}" && -f "${H1_PROBE}" && -f "${TLS_PROBE}" ]] || refuse input-file-missing
RUNNER_REAL="$(canonical_path "${BASH_SOURCE[0]}")"
CYCLE_RUNNER_REAL="$(canonical_path "${CYCLE_RUNNER}" 2>/dev/null || true)"
COMPILE_RUNNER_REAL="$(canonical_path "${COMPILE_RUNNER}" 2>/dev/null || true)"
MEMORY_PREFLIGHT_PROBE_REAL="$(canonical_path "${MEMORY_PREFLIGHT_PROBE}" 2>/dev/null || true)"
H1_PROBE_REAL="$(canonical_path "${H1_PROBE}" 2>/dev/null || true)"
TLS_PROBE_REAL="$(canonical_path "${TLS_PROBE}" 2>/dev/null || true)"
CJPM_REAL="$(resolve_command "${CJPM_BIN}" || true)"
CJC_REAL="$(resolve_command "${CJC_BIN}" || true)"
if [[ "${TEST_MODE}" == 1 ]]; then
  TEST_TOOL_REAL="$(resolve_command "${IGNITE_LOW_PRESSURE_TEST_TOOL_BIN:-true}" || true)"
  TEST_SETSID_REAL="$(resolve_command "${IGNITE_LOW_PRESSURE_TEST_SETSID_BIN:-perl}" || true)"
  SETSID_REAL="${TEST_TOOL_REAL}"
  NICE_REAL="${TEST_TOOL_REAL}"
  IONICE_REAL="${TEST_TOOL_REAL}"
  FLOCK_REAL="${TEST_TOOL_REAL}"
  TRUE_REAL="$(resolve_command "${IGNITE_LOW_PRESSURE_TEST_TRUE_BIN:-${TEST_TOOL_REAL}}" || true)"
  TEE_REAL="${TEST_TOOL_REAL}"
  CURL_REAL="${TEST_TOOL_REAL}"
  LSOF_REAL="${TEST_TOOL_REAL}"
  PGREP_REAL="${TEST_TOOL_REAL}"
  PS_REAL="${TEST_TOOL_REAL}"
else
  SETSID_REAL="$(resolve_command setsid || true)"
  NICE_REAL="$(resolve_command nice || true)"
  IONICE_REAL="$(resolve_command ionice || true)"
  FLOCK_REAL="$(resolve_command flock || true)"
  TRUE_REAL="$(resolve_command true || true)"
  TEE_REAL="$(resolve_command tee || true)"
  CURL_REAL="$(resolve_command curl || true)"
  LSOF_REAL="$(resolve_command lsof || true)"
  PGREP_REAL="$(resolve_command pgrep || true)"
  PS_REAL="$(resolve_command ps || true)"
fi
if command -v sha256sum >/dev/null 2>&1; then
  HASH_REAL="$(resolve_command sha256sum || true)"
  HASH_MODE=sha256sum
else
  HASH_REAL="$(resolve_command shasum || true)"
  HASH_MODE=shasum
fi
for path in "${RUNNER_REAL}" "${CYCLE_RUNNER_REAL}" "${COMPILE_RUNNER_REAL}" "${MEMORY_PREFLIGHT_PROBE_REAL}" "${H1_PROBE_REAL}" "${TLS_PROBE_REAL}" \
  "${CJPM_REAL}" "${CJC_REAL}" "${SETSID_REAL}" "${NICE_REAL}" "${IONICE_REAL}" \
  "${FLOCK_REAL}" "${TRUE_REAL}" "${TEE_REAL}" "${CURL_REAL}" "${LSOF_REAL}" \
  "${PGREP_REAL}" "${PS_REAL}" "${HASH_REAL}"; do
  [[ -n "${path}" && -f "${path}" ]] || refuse required-tool-missing
done
if [[ "${TEST_MODE}" == 1 ]]; then [[ -n "${TEST_SETSID_REAL}" && -f "${TEST_SETSID_REAL}" ]] || refuse required-test-tool-missing; fi
RUNNER_HASH_BEFORE="$(portable_sha256 "${RUNNER_REAL}")"
CYCLE_RUNNER_HASH_BEFORE="$(portable_sha256 "${CYCLE_RUNNER_REAL}")"
COMPILE_RUNNER_HASH_BEFORE="$(portable_sha256 "${COMPILE_RUNNER_REAL}")"
MEMORY_PREFLIGHT_PROBE_HASH_BEFORE="$(portable_sha256 "${MEMORY_PREFLIGHT_PROBE_REAL}")"
H1_PROBE_HASH_BEFORE="$(portable_sha256 "${H1_PROBE_REAL}")"
TLS_PROBE_HASH_BEFORE="$(portable_sha256 "${TLS_PROBE_REAL}")"
CJPM_HASH_BEFORE="$(portable_sha256 "${CJPM_REAL}")"
CJC_HASH_BEFORE="$(portable_sha256 "${CJC_REAL}")"
SETSID_HASH_BEFORE="$(portable_sha256 "${SETSID_REAL}")"
NICE_HASH_BEFORE="$(portable_sha256 "${NICE_REAL}")"
IONICE_HASH_BEFORE="$(portable_sha256 "${IONICE_REAL}")"
FLOCK_HASH_BEFORE="$(portable_sha256 "${FLOCK_REAL}")"
TRUE_HASH_BEFORE="$(portable_sha256 "${TRUE_REAL}")"
TEE_HASH_BEFORE="$(portable_sha256 "${TEE_REAL}")"
CURL_HASH_BEFORE="$(portable_sha256 "${CURL_REAL}")"
LSOF_HASH_BEFORE="$(portable_sha256 "${LSOF_REAL}")"
PGREP_HASH_BEFORE="$(portable_sha256 "${PGREP_REAL}")"
PS_HASH_BEFORE="$(portable_sha256 "${PS_REAL}")"
HASH_HASH_BEFORE="$(portable_sha256 "${HASH_REAL}")"
if [[ "${TEST_MODE}" == 1 ]]; then TEST_SETSID_HASH_BEFORE="$(portable_sha256 "${TEST_SETSID_REAL}")"; fi
PROBE_PATH="$(dirname "${CJPM_REAL}"):$(dirname "${CJC_REAL}"):$(dirname "${CURL_REAL}"):$(dirname "${LSOF_REAL}"):$(dirname "${PGREP_REAL}"):$(dirname "${PS_REAL}"):${PATH}"

if [[ "${TEST_MODE}" == 1 ]]; then
  LOCK_FILE=synthetic
  [[ "${IGNITE_LOW_PRESSURE_TEST_LOCK_BUSY:-0}" == 0 ]] || refuse exclusive-lock-busy
  LOCK_STATUS=simulated-acquired
else
  LOCK_FILE=/run/lock/ignite-hq0970-low-pressure.lock
  [[ -d /run/lock && ! -L "${LOCK_FILE}" && ( ! -e "${LOCK_FILE}" || -f "${LOCK_FILE}" ) ]] || refuse exclusive-lock-path
  exec 9>>"${LOCK_FILE}" || refuse exclusive-lock-open
  LOCK_FD_REAL="$(canonical_path "/proc/$$/fd/9" 2>/dev/null || true)"
  LOCK_FILE_REAL="$(canonical_path "${LOCK_FILE}" 2>/dev/null || true)"
  [[ -n "${LOCK_FD_REAL}" && "${LOCK_FD_REAL}" == "${LOCK_FILE_REAL}" ]] || refuse exclusive-lock-identity
  "${FLOCK_REAL}" -n 9 || refuse exclusive-lock-busy
  LOCK_STATUS=acquired
fi

prepare_cgroup || refuse cgroup-or-quota-unavailable
snapshot_cgroup configured
LOCK_BEFORE="$(lock_hash)"
capture_oom_baselines || refuse cgroup-memory-events-unreadable
write_environment
if ! resource_gate; then
  echo "refusal_reason=${RESOURCE_GATE_REASON}" >>"${OUT}/resource-gate.txt"
  echo 'status=REFUSED' >>"${OUT}/resource-gate.txt"
  refuse "resource-gate-${RESOURCE_GATE_REASON}"
fi
ACTIVE_PHASE=control-plane-smoke
if ! run_controlled_phase control-plane-smoke 30 "${OUT}/control-plane-smoke.log" 0 "${TRUE_REAL}"; then
  refuse "control-plane-smoke-${CONTROLLED_REASON}"
fi
if [[ "${TEST_MODE}" == 1 && "${IGNITE_LOW_PRESSURE_TEST_FORCE_CONTROLLER_ERROR:-0}" == 1 ]]; then
  false
fi
event preflight complete "cpu.max=${CPU_QUOTA_US}/${CPU_PERIOD_US} memory=${EFFECTIVE_AVAILABLE_MIB}MiB"

RUN_STARTED=1
ACTIVE_PHASE=compile
if run_controlled_phase compile "${COMPILE_TIMEOUT_SECONDS}" "${OUT}/compile.log" 0 \
  env TMPDIR="${OUT}/work-tmp" PATH="${PROBE_PATH}" \
  bash "${COMPILE_RUNNER_REAL}" --cjpm "${CJPM_REAL}" --cjc "${CJC_REAL}" --sample-bin "${H1_SAMPLE_BIN}"; then
  compile_exit=0
else
  compile_exit="$?"
fi
if [[ "${compile_exit}" -eq 43 || "${compile_exit}" -eq 124 ]]; then resource_abort "${CONTROLLED_REASON}"; fi
[[ "${compile_exit}" -ne 70 ]] || resource_abort control-launch
[[ "${compile_exit}" -eq 0 ]] || product_failure compile-once "${compile_exit}" "${OUT}/compile.log"
[[ -x "${H1_SAMPLE_BIN}" ]] || product_failure compile-artifact-missing 73 "${OUT}/compile.log"
H1_SAMPLE_HASH_BEFORE="$(portable_sha256 "${H1_SAMPLE_BIN}" 2>/dev/null || true)"
[[ "${H1_SAMPLE_HASH_BEFORE}" =~ ^[0-9a-f]{64}$ ]] || product_failure compile-artifact-hash 73 "${OUT}/compile.log"
{
  echo "sample_realpath=$(canonical_path "${H1_SAMPLE_BIN}")"
  echo "sample_sha256=${H1_SAMPLE_HASH_BEFORE}"
  echo "compile_runner_realpath=${COMPILE_RUNNER_REAL}"
  echo "compile_runner_sha256=${COMPILE_RUNNER_HASH_BEFORE}"
  echo 'compile_count=1'
} >"${OUT}/compile-artifacts.txt"
LOCK_AFTER_COMPILE="$(lock_hash)"
[[ "${LOCK_AFTER_COMPILE}" == "${LOCK_BEFORE}" ]] || product_failure dependency-lock-drift-after-compile 1 "${OUT}/compile.log"

WINDOW_START_MONO="$(monotonic_seconds)"
WINDOW_STARTED=1
TARGET_MONO=$((WINDOW_START_MONO + DURATION_SECONDS))
HARD_MONO=$((TARGET_MONO + MAX_OVERRUN_SECONDS))
{
  echo "window_started_utc=$(utc_now)"
  echo "window_started_monotonic=${WINDOW_START_MONO}"
  echo "target_monotonic=${TARGET_MONO}"
  echo "hard_monotonic=${HARD_MONO}"
} >"${OUT}/window.txt"

cycle=0
while :; do
  now="$(monotonic_seconds)"
  if [[ "${cycle}" -ge "${MIN_CYCLES}" && "${now}" -ge "${TARGET_MONO}" ]]; then break; fi
  [[ "${now}" -lt "${HARD_MONO}" ]] || resource_abort overall-overrun-before-minimum-cycles
  if [[ $((HARD_MONO - now)) -lt $((2 * (CYCLE_TIMEOUT_SECONDS + WATCHDOG_INTERVAL_SECONDS))) ]]; then
    if [[ "${cycle}" -lt "${MIN_CYCLES}" ]]; then
      resource_abort insufficient-time-for-minimum-cycles
    fi
    ACTIVE_PHASE=guard-idle
    if ! run_guard_idle; then resource_abort "${RESOURCE_ABORT_REASON}"; fi
    break
  fi
  cycle=$((cycle + 1))
  cycle_name="cycle-$(printf '%04d' "${cycle}")"
  cycle_dir="${OUT}/cycles/${cycle_name}"
  cycle_log="${OUT}/cycles/${cycle_name}.log"
  cycle_started="$(monotonic_seconds)"
  ACTIVE_PHASE="cycle-${cycle}"
  if run_controlled_phase "cycle-${cycle}" "${CYCLE_TIMEOUT_SECONDS}" "${cycle_log}" "${HARD_MONO}" \
    env TMPDIR="${OUT}/work-tmp" PATH="${PROBE_PATH}" \
    IGNITE_STABILITY_SKIP_COMPILE=1 \
    IGNITE_STABILITY_CJPM_BIN="${CJPM_REAL}" \
    IGNITE_STABILITY_H1_PROBE="${H1_PROBE_REAL}" \
    IGNITE_STABILITY_TLS_PROBE="${TLS_PROBE_REAL}" \
    IGNITE_SAMPLE_RUN_PREBUILT=1 \
    IGNITE_SAMPLE_SKIP_BUILD=1 \
    IGNITE_SAMPLE_COMPILE_ONLY=0 \
    IGNITE_SAMPLE_CJPM_BIN="${CJPM_REAL}" \
    IGNITE_SAMPLE_CJC_BIN="${CJC_REAL}" \
    IGNITE_HQ0856_SERVER_BIN="${H1_SAMPLE_BIN}" \
    IGNITE_HQ0856_ROUNDS="${H1_ROUNDS}" \
    IGNITE_HQ0856_WARMUP_ROUNDS="${H1_WARMUP_ROUNDS}" \
    IGNITE_HQ0856_WARMUP_STABLE_WINDOWS="${H1_WARMUP_STABLE_WINDOWS}" \
    IGNITE_HQ0856_WARMUP_MAX_WINDOWS="${H1_WARMUP_MAX_WINDOWS}" \
    IGNITE_HQ0856_THREAD_SETTLE_ALLOWANCE="${H1_THREAD_SETTLE_ALLOWANCE}" \
    IGNITE_HQ0856_THREAD_STABLE_SAMPLES="${H1_THREAD_STABLE_SAMPLES}" \
    IGNITE_HQ0856_THREAD_MAX_ATTEMPTS="${H1_THREAD_MAX_ATTEMPTS}" \
    IGNITE_HQ0856_THREAD_SAMPLE_INTERVAL_SECONDS="${H1_THREAD_SAMPLE_INTERVAL_SECONDS}" \
    IGNITE_HQ0856_THREAD_IDENTITY_DIAGNOSTIC=0 \
    IGNITE_HQ0856_HEAP_PROFILE=both \
    IGNITE_NATIVE_TLS_POOL_TURNS="${TLS_TURNS}" \
    IGNITE_NATIVE_TLS_POOL_THREAD_SETTLE_ALLOWANCE="${TLS_THREAD_SETTLE_ALLOWANCE}" \
    IGNITE_NATIVE_TLS_POOL_CJPM_BIN="${CJPM_REAL}" \
    bash "${CYCLE_RUNNER_REAL}" --skip-compile --output-dir "${cycle_dir}"; then
    cycle_exit=0
  else
    cycle_exit="$?"
  fi
  cycle_finished="$(monotonic_seconds)"
  cycle_active="${CONTROLLED_DURATION}"
  [[ "${cycle_active}" -gt 0 ]] || cycle_active=$((cycle_finished - cycle_started))
  [[ "${cycle_active}" -gt 0 ]] || cycle_active=1
  if [[ "${cycle_exit}" -eq 43 || "${cycle_exit}" -eq 70 || "${cycle_exit}" -eq 124 ]]; then
    printf '%s\tRESOURCE_ABORT\t%s\t%s\t%s\t%s\t0\t%s\n' "${cycle}" "${cycle_exit}" "${cycle_started}" "${cycle_finished}" "${cycle_active}" "cycles/${cycle_name}" >>"${SUMMARY}"
    resource_abort "${CONTROLLED_REASON}"
  fi
  if [[ "${cycle_exit}" -ne 0 || ! -f "${cycle_dir}/COMPLETE" ]]; then
    printf '%s\tPRODUCT_FAILURE\t%s\t%s\t%s\t%s\t0\t%s\n' "${cycle}" "${cycle_exit}" "${cycle_started}" "${cycle_finished}" "${cycle_active}" "cycles/${cycle_name}" >>"${SUMMARY}"
    product_failure "cycle-${cycle}" "${cycle_exit}" "${cycle_log}"
  fi
  verify_portable_checksums "${cycle_dir}" || product_failure "cycle-${cycle}-checksum" 66 "${cycle_log}"
  append_resource_rows "${cycle}" "${cycle_dir}" || product_failure "cycle-${cycle}-resource-shape" 65 "${cycle_log}"
  ACTIVE_SECONDS_TOTAL=$((ACTIVE_SECONDS_TOTAL + cycle_active))
  COOLDOWN_ACTUAL=0
  ACTIVE_PHASE="cooldown-${cycle}"
  if ! run_cooldown "${cycle}" "${cycle_active}"; then resource_abort "${RESOURCE_ABORT_REASON}"; fi
  COOLDOWN_SECONDS_TOTAL=$((COOLDOWN_SECONDS_TOTAL + COOLDOWN_ACTUAL))
  printf '%s\tPASS\t0\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_started}" "${cycle_finished}" "${cycle_active}" "${COOLDOWN_ACTUAL}" "cycles/${cycle_name}" >>"${SUMMARY}"
done

validate_trend "${cycle}" || product_failure resource-trend 67 "${OUT}/resource-trend-verdict.txt"
[[ "${cycle}" -ge "${MIN_CYCLES}" ]] || product_failure minimum-cycles 68 "${JOURNAL}"
[[ "${COOLDOWN_SECONDS_TOTAL}" -ge "${ACTIVE_SECONDS_TOTAL}" ]] || product_failure paired-duty 69 "${JOURNAL}"
FINAL_NOW="$(monotonic_seconds)"
[[ "${FINAL_NOW}" -ge "${TARGET_MONO}" ]] || product_failure wall-clock-short 70 "${JOURNAL}"
[[ "${FINAL_NOW}" -le "${HARD_MONO}" ]] || resource_abort overall-overrun
[[ "${CONTROLLER_ERROR_RECORDED}" -eq 0 ]] || product_failure controller-error-recorded 71 "${JOURNAL}"
verify_cgroup_contract || resource_abort cgroup-contract-drift
verify_tool_truth || product_failure tool-truth-drift 72 "${JOURNAL}"
LOCK_END="$(lock_hash)"
[[ "${LOCK_END}" == "${LOCK_BEFORE}" ]] || product_failure dependency-lock-drift-at-end 1 "${JOURNAL}"
FINAL_HEAD="$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || true)"
[[ "${FINAL_HEAD}" == "${EXPECTED_HEAD}" ]] || product_failure git-head-drift 1 "${JOURNAL}"
FINAL_DIRTY="$(git -C "${ROOT}" status --porcelain 2>/dev/null | wc -l | tr -d ' ')"
if [[ "${TEST_MODE}" == 0 ]]; then [[ "${FINAL_DIRTY}" -eq 0 ]] || product_failure git-dirty-at-end 1 "${JOURNAL}"; fi
if finalize COMPLETE wall-clock-duty-and-stability-gates-passed 0; then
  exit "${FINAL_EXIT_CODE}"
else
  exit 74
fi
