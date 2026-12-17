#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUT="${IGNITE_STABILITY_OUTPUT_DIR:-}"
CJPM_BIN="${IGNITE_STABILITY_CJPM_BIN:-cjpm}"
H1_PROBE="${IGNITE_STABILITY_H1_PROBE:-${ROOT}/manual/samples/native_h1_small_heap_hardening/probe.sh}"
TLS_PROBE="${IGNITE_STABILITY_TLS_PROBE:-${ROOT}/manual/samples/native_tls_pool_hardening/probe.sh}"
SKIP_COMPILE="${IGNITE_STABILITY_SKIP_COMPILE:-0}"

usage() {
  echo 'Usage: scripts/ci/run-stability-receipt.sh --output-dir <new-dir> [--skip-compile]'
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir) [[ "$#" -ge 2 ]] || exit 2; OUT="$2"; shift 2 ;;
    --skip-compile) SKIP_COMPILE=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[stability-receipt] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "${OUT}" && ! -e "${OUT}" ]] || {
  echo '[stability-receipt] --output-dir must name a new directory' >&2
  exit 2
}
[[ "${SKIP_COMPILE}" == "0" || "${SKIP_COMPILE}" == "1" ]] || exit 2

mkdir -p "${OUT}/stages"
SUMMARY="${OUT}/summary.tsv"
printf 'stage\tstatus\texit_code\tduration_seconds\tlog\n' >"${SUMMARY}"

{
  echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "git_head=$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || echo unavailable)"
  echo "git_status_begin"
  git -C "${ROOT}" status --short --branch 2>&1 || true
  echo "git_status_end"
  echo "host=$(uname -a 2>&1)"
  echo "skip_compile=${SKIP_COMPILE}"
  echo "cjc_version_begin"
  cjc -v 2>&1 || true
  echo "cjc_version_end"
  echo "cjpm_version_begin"
  "${CJPM_BIN}" --version 2>&1 || true
  echo "cjpm_version_end"
  echo "cjpm_lock_begin"
  if [[ -f "${ROOT}/cjpm.lock" ]]; then
    if command -v sha256sum >/dev/null 2>&1; then
      sha256sum "${ROOT}/cjpm.lock"
    else
      shasum -a 256 "${ROOT}/cjpm.lock"
    fi
    sed -n '1,80p' "${ROOT}/cjpm.lock"
  else
    echo unavailable
  fi
  echo "cjpm_lock_end"
} >"${OUT}/environment.txt"

write_command() {
  local path="$1"
  shift
  { printf 'cd %q\n' "${ROOT}"; printf '%q ' "$@"; printf '\n'; } >"${path}"
}

preserve_first_failure() {
  local stage="$1" exit_code="$2" duration="$3" stage_dir="$4"
  [[ -d "${OUT}/first-failure" ]] && return
  mkdir "${OUT}/first-failure"
  cp "${stage_dir}/command.txt" "${OUT}/first-failure/command.txt"
  cp "${stage_dir}/raw.log" "${OUT}/first-failure/raw.log"
  cp "${OUT}/environment.txt" "${OUT}/first-failure/environment.txt"
  printf '%s\n' "stage=${stage}" "exit_code=${exit_code}" \
    "duration_seconds=${duration}" "captured_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
    >"${OUT}/first-failure/metadata.txt"
}

validate_stage() {
  local stage="$1" stage_dir="$2"
  case "${stage}" in
    native-h1-small-heap)
      local summary="${stage_dir}/receipt/summary.txt"
      [[ -f "${summary}" ]] || return 1
      [[ "$(grep -c 'errors=0' "${summary}")" -eq 2 ]] || return 1
      [[ "$(grep -c 'threadBefore=.*threadPeak=.*threadAfter=' "${summary}")" -eq 2 ]] || return 1
      ;;
    native-tls-pool)
      local summary="${stage_dir}/receipt/summary.txt"
      [[ -f "${summary}" ]] || return 1
      [[ "$(grep -c 'status=0' "${summary}")" -eq 2 ]] || return 1
      [[ "$(grep -c 'baselineThread=.*peakThread=.*settledThread=' "${summary}")" -eq 2 ]] || return 1
      ;;
    native-h2-connection-churn)
      grep -Fq 'testRepeatedConnectionChurnSettlesEverySocketTurn' "${stage_dir}/raw.log"
      ;;
    client-fault-baseline)
      grep -Fq 'ClientFaultBaselineTestSuite' "${stage_dir}/raw.log"
      ;;
  esac
}

run_stage() {
  local stage="$1" stage_dir="${OUT}/stages/$1" started finished duration exit_code status
  shift
  mkdir -p "${stage_dir}"
  write_command "${stage_dir}/command.txt" "$@"
  started="$(date +%s)"
  echo "[stability-receipt] START stage=${stage}"
  set +e
  (cd "${ROOT}" && "$@") 2>&1 | tee "${stage_dir}/raw.log"
  exit_code="${PIPESTATUS[0]}"
  set -e
  if [[ "${exit_code}" -eq 0 ]] && ! validate_stage "${stage}" "${stage_dir}"; then
    echo "[stability-receipt] receipt validation failed stage=${stage}" | tee -a "${stage_dir}/raw.log" >&2
    exit_code=65
  fi
  finished="$(date +%s)"
  duration="$((finished - started))"
  if [[ "${exit_code}" -eq 0 ]]; then status=PASS; else status=FAIL; fi
  printf '%s\t%s\t%s\t%s\t%s\n' "${stage}" "${status}" "${exit_code}" "${duration}" \
    "stages/${stage}/raw.log" >>"${SUMMARY}"
  [[ "${exit_code}" -eq 0 ]] || preserve_first_failure "${stage}" "${exit_code}" "${duration}" "${stage_dir}"
  echo "[stability-receipt] END stage=${stage} status=${status} exit=${exit_code} duration=${duration}s"
}

finalize_receipt() {
  local packet_status
  if [[ -d "${OUT}/first-failure" ]]; then
    echo FAILED >"${OUT}/FAILED"
    packet_status=FAILED
  else
    echo COMPLETE >"${OUT}/COMPLETE"
    packet_status=COMPLETE
  fi

  {
    echo "status=${packet_status}"
    echo "stages_total=4"
    echo "stages_passed=$(awk -F '\t' 'NR > 1 && $1 != "test-compile" && $2 == "PASS" { count += 1 } END { print count + 0 }' "${SUMMARY}")"
    if [[ -d "${OUT}/first-failure" ]]; then
      echo "first_failure=${OUT}/first-failure"
    else
      echo 'first_failure=none'
    fi
    echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } >"${OUT}/result.txt"

  (
    cd "${OUT}"
    find . -type f ! -name portable-checksums.sha256 -print | LC_ALL=C sort | while IFS= read -r file; do
      if command -v sha256sum >/dev/null 2>&1; then sha256sum "${file}"; else shasum -a 256 "${file}"; fi
    done >portable-checksums.sha256
  )

  echo "[stability-receipt] ${packet_status}; result=${OUT}/result.txt"
  [[ "${packet_status}" == COMPLETE ]]
}

set -e
if [[ "${SKIP_COMPILE}" == "0" ]]; then
  echo '[stability-receipt] compiling test packages once'
  compile_dir="${OUT}/stages/test-compile"
  mkdir -p "${compile_dir}"
  write_command "${compile_dir}/command.txt" "${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color src/tests
  compile_started="$(date +%s)"
  set +e
  (cd "${ROOT}" && "${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color src/tests) \
    2>&1 | tee "${compile_dir}/raw.log"
  compile_exit="${PIPESTATUS[0]}"
  set -e
  compile_duration="$(( $(date +%s) - compile_started ))"
  if [[ "${compile_exit}" -ne 0 ]]; then
    printf 'test-compile\tFAIL\t%s\t%s\tstages/test-compile/raw.log\n' \
      "${compile_exit}" "${compile_duration}" >>"${SUMMARY}"
    preserve_first_failure test-compile "${compile_exit}" "${compile_duration}" "${compile_dir}"
    finalize_receipt
    exit $?
  fi
  printf 'test-compile\tPASS\t0\t%s\tstages/test-compile/raw.log\n' \
    "${compile_duration}" >>"${SUMMARY}"
else
  echo '[stability-receipt] compile skipped by caller contract' >"${OUT}/compile.log"
fi

run_stage native-h1-small-heap env \
  IGNITE_HQ0856_OUT="${OUT}/stages/native-h1-small-heap/receipt" \
  IGNITE_HQ0856_SKIP_BUILD=1 bash "${H1_PROBE}" native-h1-small-heap
run_stage native-tls-pool env \
  IGNITE_NATIVE_TLS_POOL_OUT="${OUT}/stages/native-tls-pool/receipt" \
  IGNITE_NATIVE_TLS_POOL_SKIP_BUILD=1 bash "${TLS_PROBE}" native-tls-pool
run_stage native-h2-connection-churn "${CJPM_BIN}" test --skip-build --parallel 1 \
  --no-progress --no-color --no-capture-output --timeout-each=120s \
  --filter NativeH2RuntimeInternalTestSuite.testRepeatedConnectionChurnSettlesEverySocketTurn
run_stage client-fault-baseline "${CJPM_BIN}" test --skip-build --parallel 1 \
  --no-progress --no-color --no-capture-output --timeout-each=120s \
  --filter ClientFaultBaselineTestSuite

finalize_receipt
