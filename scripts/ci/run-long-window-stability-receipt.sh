#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${IGNITE_LONG_WINDOW_OUTPUT_DIR:-}"
DURATION_SECONDS="${IGNITE_LONG_WINDOW_DURATION_SECONDS:-3600}"
MIN_CYCLES="${IGNITE_LONG_WINDOW_MIN_CYCLES:-2}"
HEARTBEAT_SECONDS="${IGNITE_LONG_WINDOW_HEARTBEAT_SECONDS:-15}"
MAX_OVERRUN_SECONDS="${IGNITE_LONG_WINDOW_MAX_OVERRUN_SECONDS:-600}"
MIN_AVAILABLE_MEMORY_MIB="${IGNITE_LONG_WINDOW_MIN_AVAILABLE_MEMORY_MIB:-2048}"
MIN_FREE_DISK_MIB="${IGNITE_LONG_WINDOW_MIN_FREE_DISK_MIB:-2048}"
MAX_SETTLED_RSS_GROWTH_KIB="${IGNITE_LONG_WINDOW_MAX_SETTLED_RSS_GROWTH_KIB:-32768}"
MAX_SETTLED_FD_GROWTH="${IGNITE_LONG_WINDOW_MAX_SETTLED_FD_GROWTH:-2}"
MAX_SETTLED_TCP_GROWTH="${IGNITE_LONG_WINDOW_MAX_SETTLED_TCP_GROWTH:-1}"
MAX_SETTLED_THREAD_GROWTH="${IGNITE_LONG_WINDOW_MAX_SETTLED_THREAD_GROWTH:-1}"
CJPM_BIN="${IGNITE_LONG_WINDOW_CJPM_BIN:-cjpm}"
CYCLE_RUNNER="${IGNITE_LONG_WINDOW_CYCLE_RUNNER:-${ROOT}/scripts/ci/run-stability-receipt.sh}"
SKIP_COMPILE="${IGNITE_LONG_WINDOW_SKIP_COMPILE:-0}"
SKIP_RESOURCE_GATE="${IGNITE_LONG_WINDOW_SKIP_RESOURCE_GATE:-0}"

ACTIVE_PID=""
ABORT_SIGNAL=""
FINALIZED=0

usage() {
  cat <<'USAGE'
Usage: scripts/ci/run-long-window-stability-receipt.sh --output-dir <new-dir>
       [--duration-seconds <n>] [--min-cycles <n>] [--heartbeat-seconds <n>]
       [--max-overrun-seconds <n>] [--skip-compile]

The target duration is checked between complete four-stage cycles. A running
cycle may overrun it, but is terminated after max-overrun-seconds. INT/TERM
produce an ABORTED receipt and terminate the active child tree.
USAGE
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir) [[ "$#" -ge 2 ]] || exit 2; OUT="$2"; shift 2 ;;
    --duration-seconds) [[ "$#" -ge 2 ]] || exit 2; DURATION_SECONDS="$2"; shift 2 ;;
    --min-cycles) [[ "$#" -ge 2 ]] || exit 2; MIN_CYCLES="$2"; shift 2 ;;
    --heartbeat-seconds) [[ "$#" -ge 2 ]] || exit 2; HEARTBEAT_SECONDS="$2"; shift 2 ;;
    --max-overrun-seconds) [[ "$#" -ge 2 ]] || exit 2; MAX_OVERRUN_SECONDS="$2"; shift 2 ;;
    --skip-compile) SKIP_COMPILE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[long-window-stability] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

is_positive_integer() { [[ "$1" =~ ^[1-9][0-9]*$ ]]; }
is_non_negative_integer() { [[ "$1" =~ ^[0-9]+$ ]]; }

[[ -n "${OUT}" && ! -e "${OUT}" ]] || {
  echo '[long-window-stability] --output-dir must name a new directory' >&2
  exit 2
}
for value in "${DURATION_SECONDS}" "${MIN_CYCLES}" "${HEARTBEAT_SECONDS}" \
  "${MIN_AVAILABLE_MEMORY_MIB}" "${MIN_FREE_DISK_MIB}"; do
  is_positive_integer "${value}" || {
    echo "[long-window-stability] expected positive integer, got: ${value}" >&2
    exit 2
  }
done
for value in "${MAX_OVERRUN_SECONDS}" "${MAX_SETTLED_RSS_GROWTH_KIB}" \
  "${MAX_SETTLED_FD_GROWTH}" "${MAX_SETTLED_TCP_GROWTH}" \
  "${MAX_SETTLED_THREAD_GROWTH}"; do
  is_non_negative_integer "${value}" || exit 2
done
[[ "${SKIP_COMPILE}" =~ ^[01]$ && "${SKIP_RESOURCE_GATE}" =~ ^[01]$ ]] || exit 2

mkdir -p "${OUT}/cycles"
SUMMARY="${OUT}/cycles.tsv"
TREND="${OUT}/resource-trend.tsv"
JOURNAL="${OUT}/journal.log"
printf 'cycle\tstatus\texit_code\tstarted_epoch\tfinished_epoch\tduration_seconds\treceipt\n' >"${SUMMARY}"
printf 'cycle\tstage\theap\tsettled_rss_kib\tsettled_fd\tsettled_tcp\tsettled_thread\n' >"${TREND}"
: >"${JOURNAL}"

log() {
  printf '[long-window-stability] %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*" | tee -a "${JOURNAL}"
}

descendants() {
  local parent="$1" child
  while IFS= read -r child; do
    [[ -n "${child}" ]] || continue
    descendants "${child}"
    printf '%s\n' "${child}"
  done < <(pgrep -P "${parent}" 2>/dev/null || true)
}

stop_active_tree() {
  [[ -n "${ACTIVE_PID}" ]] || return 0
  local pid
  while IFS= read -r pid; do kill -TERM "${pid}" 2>/dev/null || true; done < <(descendants "${ACTIVE_PID}")
  kill -TERM "${ACTIVE_PID}" 2>/dev/null || true
  local waited=0
  while kill -0 "${ACTIVE_PID}" 2>/dev/null && [[ "${waited}" -lt 5 ]]; do
    sleep 1
    waited=$((waited + 1))
  done
  if kill -0 "${ACTIVE_PID}" 2>/dev/null; then
    while IFS= read -r pid; do kill -KILL "${pid}" 2>/dev/null || true; done < <(descendants "${ACTIVE_PID}")
    kill -KILL "${ACTIVE_PID}" 2>/dev/null || true
  fi
}

request_abort() {
  ABORT_SIGNAL="$1"
  log "ABORT requested signal=${ABORT_SIGNAL} active_pid=${ACTIVE_PID:-none}"
  stop_active_tree
}
trap 'request_abort INT' INT
trap 'request_abort TERM' TERM
trap 'request_abort HUP' HUP
trap 'stop_active_tree' EXIT

available_memory_mib() {
  if [[ -r /proc/meminfo ]]; then
    awk '/^MemAvailable:/ { print int($2 / 1024); found=1 } END { if (!found) exit 1 }' /proc/meminfo
  elif [[ "$(uname -s 2>/dev/null || true)" == Darwin ]] && command -v vm_stat >/dev/null 2>&1; then
    vm_stat | awk '
      /page size of/ { gsub("[^0-9]", "", $8); page=$8 }
      /Pages free:/ { gsub("[^0-9]", "", $3); free=$3 }
      /Pages inactive:/ { gsub("[^0-9]", "", $3); inactive=$3 }
      /Pages speculative:/ { gsub("[^0-9]", "", $3); speculative=$3 }
      END { if (page > 0) print int((free + inactive + speculative) * page / 1048576); else exit 1 }'
  else
    return 1
  fi
}

resource_gate() {
  if [[ "${SKIP_RESOURCE_GATE}" == 1 ]]; then
    printf 'resource_gate=skipped-by-explicit-test-contract\n' >"${OUT}/resource-gate.txt"
    return 0
  fi
  local memory disk
  memory="$(available_memory_mib 2>/dev/null || true)"
  disk="$(df -Pk "${OUT}" | awk 'NR == 2 { print int($4 / 1024) }')"
  {
    echo "available_memory_mib=${memory:-unavailable}"
    echo "minimum_available_memory_mib=${MIN_AVAILABLE_MEMORY_MIB}"
    echo "free_disk_mib=${disk:-unavailable}"
    echo "minimum_free_disk_mib=${MIN_FREE_DISK_MIB}"
  } >"${OUT}/resource-gate.txt"
  [[ "${memory}" =~ ^[0-9]+$ && "${disk}" =~ ^[0-9]+$ ]] || return 1
  [[ "${memory}" -ge "${MIN_AVAILABLE_MEMORY_MIB}" && "${disk}" -ge "${MIN_FREE_DISK_MIB}" ]]
}

write_environment() {
  {
    echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "git_head=$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || echo unavailable)"
    echo "git_status_begin"
    git -C "${ROOT}" status --short --branch 2>&1 || true
    echo "git_status_end"
    echo "host=$(uname -a 2>&1)"
    echo "duration_seconds=${DURATION_SECONDS}"
    echo "min_cycles=${MIN_CYCLES}"
    echo "heartbeat_seconds=${HEARTBEAT_SECONDS}"
    echo "max_overrun_seconds=${MAX_OVERRUN_SECONDS}"
    echo "skip_compile=${SKIP_COMPILE}"
    echo "cycle_runner=${CYCLE_RUNNER}"
    echo "trend_limits=rssKiB:${MAX_SETTLED_RSS_GROWTH_KIB},fd:${MAX_SETTLED_FD_GROWTH},tcp:${MAX_SETTLED_TCP_GROWTH},thread:${MAX_SETTLED_THREAD_GROWTH}"
    cjc -v 2>&1 || true
    "${CJPM_BIN}" --version 2>&1 || true
  } >"${OUT}/environment.txt"
}

portable_checksums() {
  (
    cd "${OUT}" || exit 1
    find . -type f ! -name portable-checksums.sha256 -print | LC_ALL=C sort | while IFS= read -r file; do
      if command -v sha256sum >/dev/null 2>&1; then sha256sum "${file}"; else shasum -a 256 "${file}"; fi
    done >portable-checksums.sha256
  )
}

finalize() {
  local status="$1" reason="$2" exit_code="$3"
  [[ "${FINALIZED}" == 0 ]] || return "${exit_code}"
  FINALIZED=1
  rm -f "${OUT}/COMPLETE" "${OUT}/FAILED" "${OUT}/ABORTED" "${OUT}/TIMED_OUT" "${OUT}/REFUSED"
  echo "${status}" >"${OUT}/${status}"
  local now elapsed cycles
  now="$(date +%s)"
  elapsed="$((now - START_EPOCH))"
  cycles="$(awk -F '\t' 'NR > 1 && $2 == "PASS" { count += 1 } END { print count + 0 }' "${SUMMARY}")"
  {
    echo "status=${status}"
    echo "reason=${reason}"
    echo "cycles_completed=${cycles}"
    echo "target_duration_seconds=${DURATION_SECONDS}"
    echo "elapsed_seconds=${elapsed}"
    echo "abort_signal=${ABORT_SIGNAL:-none}"
    echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } >"${OUT}/result.txt"
  log "${status} reason=${reason} cycles=${cycles} elapsed=${elapsed}s result=${OUT}/result.txt"
  portable_checksums
  return "${exit_code}"
}

field_value() {
  local line="$1" name="$2" token
  for token in ${line}; do
    case "${token}" in "${name}"=*) printf '%s\n' "${token#*=}"; return 0 ;; esac
  done
  return 1
}

append_resource_rows() {
  local cycle="$1" receipt="$2" stage summary line heap rss fd tcp thread
  for stage in native-h1-small-heap native-tls-pool; do
    summary="${receipt}/stages/${stage}/receipt/summary.txt"
    [[ -f "${summary}" ]] || return 1
    while IFS= read -r line; do
      [[ "${line}" == heap=* ]] || continue
      heap="$(field_value "${line}" heap)" || return 1
      if [[ "${stage}" == native-h1-small-heap ]]; then
        rss="$(field_value "${line}" rssAfterKiB)" || return 1
        fd="$(field_value "${line}" fdAfter)" || return 1
        tcp="$(field_value "${line}" tcpAfter)" || return 1
        thread="$(field_value "${line}" threadAfter)" || return 1
      else
        rss="$(field_value "${line}" settledRssKiB)" || return 1
        fd="$(field_value "${line}" settledFd)" || return 1
        tcp="$(field_value "${line}" settledTcp)" || return 1
        thread="$(field_value "${line}" settledThread)" || return 1
      fi
      [[ "${rss}" =~ ^[0-9]+$ && "${fd}" =~ ^[0-9]+$ && "${tcp}" =~ ^[0-9]+$ && "${thread}" =~ ^[0-9]+$ ]] || return 1
      printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${stage}" "${heap}" "${rss}" "${fd}" "${tcp}" "${thread}" >>"${TREND}"
    done <"${summary}"
  done
}

validate_trend() {
  local completed="$1"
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

PACKET_START_EPOCH="$(date +%s)"
START_EPOCH="${PACKET_START_EPOCH}"
write_environment

if ! resource_gate; then
  log "REFUSED resource gate did not meet safe defaults"
  finalize REFUSED resource-gate 42
  exit $?
fi

if [[ "${SKIP_COMPILE}" == 0 ]]; then
  log 'START compile-once'
  set +e
  # Compile the ROOT package scope, because that is the scope the stage probes
  # run with `--skip-build --filter` (e.g. NativeTlsPoolPressureInternalTestSuite
  # lives in src/client/, not in src/tests). Compiling `src/tests` here left the
  # root-scope unittest binary unbuilt, so every filtered case was reported as
  # SKIPPED and cjpm exited non-zero — the "cycle-1 aborted at native-tls-pool"
  # residual that was misattributed to the toolchain.
  (cd "${ROOT}" && "${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color) >"${OUT}/compile.log" 2>&1
  compile_exit="$?"
  set -e
  if [[ "${compile_exit}" -ne 0 ]]; then
    finalize FAILED compile-once "${compile_exit}"
    exit $?
  fi
  log 'END compile-once status=PASS'
else
  echo 'compile skipped by caller contract' >"${OUT}/compile.log"
fi

# Compile/setup time is receipt evidence but is not part of the requested load
# window. Start the monotonic wall window only after the one allowed compile.
START_EPOCH="$(date +%s)"
TARGET_EPOCH="$((START_EPOCH + DURATION_SECONDS))"
HARD_EPOCH="$((TARGET_EPOCH + MAX_OVERRUN_SECONDS))"
printf 'window_started_utc=%s\nwindow_started_epoch=%s\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${START_EPOCH}" >"${OUT}/window.txt"

cycle=0
while :; do
  now="$(date +%s)"
  if [[ "${cycle}" -ge "${MIN_CYCLES}" && "${now}" -ge "${TARGET_EPOCH}" ]]; then break; fi
  if [[ "${now}" -ge "${HARD_EPOCH}" ]]; then
    finalize TIMED_OUT deadline-before-minimum-cycles 124
    exit $?
  fi
  cycle=$((cycle + 1))
  cycle_dir="${OUT}/cycles/cycle-$(printf '%04d' "${cycle}")"
  cycle_log="${OUT}/cycles/cycle-$(printf '%04d' "${cycle}").log"
  cycle_started="$(date +%s)"
  log "START cycle=${cycle} elapsed=$((cycle_started - START_EPOCH))s target=${DURATION_SECONDS}s"
  set +e
  (
    set -o pipefail
    IGNITE_STABILITY_SKIP_COMPILE=1 bash "${CYCLE_RUNNER}" --skip-compile --output-dir "${cycle_dir}" 2>&1 | tee "${cycle_log}"
    exit "${PIPESTATUS[0]}"
  ) &
  ACTIVE_PID="$!"
  while kill -0 "${ACTIVE_PID}" 2>/dev/null; do
    if [[ -n "${ABORT_SIGNAL}" ]]; then stop_active_tree; break; fi
    now="$(date +%s)"
    if [[ "${now}" -ge "${HARD_EPOCH}" ]]; then
      log "TIMEOUT cycle=${cycle} hard_deadline_reached"
      stop_active_tree
      break
    fi
    log "HEARTBEAT cycle=${cycle} elapsed=$((now - START_EPOCH))s child=${ACTIVE_PID}"
    sleep "${HEARTBEAT_SECONDS}"
  done
  wait "${ACTIVE_PID}" 2>/dev/null
  cycle_exit="$?"
  ACTIVE_PID=""
  set -e
  cycle_finished="$(date +%s)"

  if [[ -n "${ABORT_SIGNAL}" ]]; then
    printf '%s\tABORTED\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_exit}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
    abort_exit=143; [[ "${ABORT_SIGNAL}" == INT ]] && abort_exit=130
    finalize ABORTED "signal-${ABORT_SIGNAL}" "${abort_exit}"
    exit $?
  fi
  if [[ "${cycle_finished}" -ge "${HARD_EPOCH}" && "${cycle_exit}" -ne 0 ]]; then
    printf '%s\tTIMED_OUT\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_exit}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
    finalize TIMED_OUT cycle-overrun 124
    exit $?
  fi
  if [[ "${cycle_exit}" -ne 0 || ! -f "${cycle_dir}/COMPLETE" ]]; then
    printf '%s\tFAIL\t%s\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_exit}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
    finalize FAILED "cycle-${cycle}" 1
    exit $?
  fi
  if ! (cd "${cycle_dir}" && if command -v sha256sum >/dev/null 2>&1; then sha256sum -c portable-checksums.sha256 >/dev/null; else shasum -a 256 -c portable-checksums.sha256 >/dev/null; fi); then
    printf '%s\tFAIL\t66\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
    finalize FAILED "cycle-${cycle}-checksum" 66
    exit $?
  fi
  if ! append_resource_rows "${cycle}" "${cycle_dir}"; then
    printf '%s\tFAIL\t65\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
    finalize FAILED "cycle-${cycle}-resource-shape" 65
    exit $?
  fi
  printf '%s\tPASS\t0\t%s\t%s\t%s\t%s\n' "${cycle}" "${cycle_started}" "${cycle_finished}" "$((cycle_finished-cycle_started))" "cycles/$(basename "${cycle_dir}")" >>"${SUMMARY}"
  log "END cycle=${cycle} status=PASS duration=$((cycle_finished-cycle_started))s"
done

if ! validate_trend "${cycle}"; then
  finalize FAILED resource-trend 67
  exit $?
fi
finalize COMPLETE bounded-duration-and-trend-gates-passed 0
exit $?
