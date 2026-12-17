#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TIER="${IGNITE_TEST_TIER:-all}"
ATTEMPTS="${IGNITE_TEST_ATTEMPTS:-1}"
CONTINUE_AFTER_FAILURE="${IGNITE_TEST_CONTINUE_AFTER_FAILURE:-0}"
CJPM_BIN="${IGNITE_TEST_CJPM_BIN:-cjpm}"
RUN_DIR="${IGNITE_TEST_OUTPUT_DIR:-}"
TIER2_RUNNER="${ROOT}/scripts/ci/run-tier2-socket-wire.sh"
TIER3_RUNNER="${ROOT}/scripts/ci/run-tier3-h2spec.sh"
SAMPLE_SMOKE_RUNNER="${ROOT}/scripts/ci/run-sample-smoke.sh"
H2SPEC_BIN="${IGNITE_TEST_H2SPEC_BIN:-}"
TMP_ROOT="${IGNITE_TEST_TMP_ROOT:-${TMPDIR:-/tmp}}"
TMP_ROOT="${TMP_ROOT%/}"

usage() {
  cat <<'EOF'
Usage: scripts/ci/run-tiered-tests.sh [options]

Options:
  --tier <0|1|2|3|4|all>    0: build + test compile; 1: serial src/tests;
                            2: manifest-driven real socket/wire suites;
                            3: fixed-version complete h2spec profile;
                            4: Golden Path sample smoke (build + run + assert);
                            all: accepted Tier 0 + Tier 1 baseline
  --attempts <N>            Clean-target attempts per stage (default: 1)
  --continue-after-failure  Continue collecting attempts/stages after a failure
  --output-dir <path>       New, non-existing result directory
  -h, --help                Show this help

The runner never retries implicitly. A failure remains the final run status even
when later attempts pass. Every attempt gets its own target directory and raw log.
EOF
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --tier)
      [[ "$#" -ge 2 ]] || { echo "[tiered-tests] --tier requires a value" >&2; exit 2; }
      TIER="$2"
      shift 2
      ;;
    --attempts)
      [[ "$#" -ge 2 ]] || { echo "[tiered-tests] --attempts requires a value" >&2; exit 2; }
      ATTEMPTS="$2"
      shift 2
      ;;
    --continue-after-failure)
      CONTINUE_AFTER_FAILURE=1
      shift
      ;;
    --output-dir)
      [[ "$#" -ge 2 ]] || { echo "[tiered-tests] --output-dir requires a value" >&2; exit 2; }
      RUN_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[tiered-tests] unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

case "${TIER}" in
  0|1|2|3|4|all) ;;
  *) echo "[tiered-tests] tier must be 0, 1, 2, 3, 4, or all" >&2; exit 2 ;;
esac

if [[ ! "${ATTEMPTS}" =~ ^[1-9][0-9]*$ ]]; then
  echo "[tiered-tests] attempts must be a positive integer" >&2
  exit 2
fi

if [[ "${CONTINUE_AFTER_FAILURE}" != "0" && "${CONTINUE_AFTER_FAILURE}" != "1" ]]; then
  echo "[tiered-tests] continue-after-failure must be 0 or 1" >&2
  exit 2
fi

SHORT_SHA="$(git -C "${ROOT}" rev-parse --short=12 HEAD 2>/dev/null || echo no-git)"
if [[ -z "${RUN_DIR}" ]]; then
  RUN_DIR="${TMP_ROOT}/ignite-tiered-tests/$(date -u +%Y%m%dT%H%M%SZ)-${SHORT_SHA}-$$"
fi

if [[ -e "${RUN_DIR}" ]]; then
  echo "[tiered-tests] refusing to reuse result directory: ${RUN_DIR}" >&2
  exit 2
fi

mkdir -p "$(dirname "${RUN_DIR}")"
mkdir "${RUN_DIR}"
mkdir -p "${RUN_DIR}/attempts" "${RUN_DIR}/targets"

SUMMARY="${RUN_DIR}/summary.tsv"
printf 'stage\tattempt\tstatus\texit_code\tduration_seconds\ttarget_dir\traw_log\n' >"${SUMMARY}"

{
  echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "root=${ROOT}"
  echo "git_head=$(git -C "${ROOT}" rev-parse HEAD 2>/dev/null || echo unavailable)"
  echo "git_branch=$(git -C "${ROOT}" branch --show-current 2>/dev/null || echo unavailable)"
  echo "git_status_begin"
  git -C "${ROOT}" status --short --branch 2>&1 || true
  echo "git_status_end"
  echo "tier=${TIER}"
  echo "attempts=${ATTEMPTS}"
  echo "continue_after_failure=${CONTINUE_AFTER_FAILURE}"
  echo "cjpm_bin=${CJPM_BIN}"
  echo "CANGJIE_HOME=${CANGJIE_HOME:-unset}"
  echo "CANGJIE_STDX_PATH=${CANGJIE_STDX_PATH:-unset}"
  echo "uname=$(uname -a 2>&1)"
  echo "cjc_version_begin"
  cjc -v 2>&1 || true
  echo "cjc_version_end"
  echo "cjpm_version_begin"
  "${CJPM_BIN}" --version 2>&1 || true
  echo "cjpm_version_end"
} >"${RUN_DIR}/environment.txt"

write_command() {
  local output="$1"
  shift
  {
    printf 'cd %q\n' "${ROOT}"
    printf '%q ' "$@"
    printf '\n'
  } >"${output}"
}

preserve_first_failure() {
  local stage="$1"
  local attempt="$2"
  local exit_code="$3"
  local duration="$4"
  local target_dir="$5"
  local attempt_dir="$6"

  if [[ -d "${RUN_DIR}/first-failure" ]]; then
    return
  fi

  mkdir "${RUN_DIR}/first-failure"
  cp "${attempt_dir}/command.txt" "${RUN_DIR}/first-failure/command.txt"
  cp "${attempt_dir}/raw.log" "${RUN_DIR}/first-failure/raw.log"
  cp "${RUN_DIR}/environment.txt" "${RUN_DIR}/first-failure/environment.txt"
  {
    echo "stage=${stage}"
    echo "attempt=${attempt}"
    echo "exit_code=${exit_code}"
    echo "duration_seconds=${duration}"
    echo "target_dir=${target_dir}"
    echo "captured_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } >"${RUN_DIR}/first-failure/metadata.txt"
}

run_stage_attempt() {
  local stage="$1"
  local attempt="$2"
  local attempt_dir="${RUN_DIR}/attempts/${stage}-${attempt}"
  local target_dir="${RUN_DIR}/targets/${stage}-${attempt}"
  local raw_log="${attempt_dir}/raw.log"
  local started_at
  local finished_at
  local duration
  local exit_code
  local status
  local -a command

  mkdir -p "${attempt_dir}" "${target_dir}"

  case "${stage}" in
    tier0-build)
      command=("${CJPM_BIN}" build --target-dir "${target_dir}")
      ;;
    tier0-test-compile)
      command=("${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color --target-dir "${target_dir}" src/tests)
      ;;
    tier1-tests)
      command=("${CJPM_BIN}" test --parallel 1 --no-progress --no-color --timeout-each=120s --target-dir "${target_dir}" src/tests)
      ;;
    tier2-socket-wire)
      command=("${TIER2_RUNNER}" --target-dir "${target_dir}" --output-dir "${attempt_dir}/socket-wire")
      ;;
    tier3-h2spec)
      command=("${TIER3_RUNNER}" --target-dir "${target_dir}" --output-dir "${attempt_dir}/h2spec" --profile complete)
      if [[ -n "${H2SPEC_BIN}" ]]; then
        command+=(--h2spec-bin "${H2SPEC_BIN}")
      fi
      ;;
    tier-sample-smoke)
      # Golden Path only. native_*_hardening/** and h2wire/** stay out: they are
      # CI harness and a preview path, not first-run samples.
      command=("${SAMPLE_SMOKE_RUNNER}" --output-dir "${attempt_dir}/sample-smoke")
      ;;
    *)
      echo "[tiered-tests] internal error: unknown stage ${stage}" >&2
      return 2
      ;;
  esac

  write_command "${attempt_dir}/command.txt" "${command[@]}"
  started_at="$(date +%s)"
  echo "[tiered-tests] stage=${stage} attempt=${attempt}/${ATTEMPTS} target=${target_dir}"
  (
    cd "${ROOT}"
    "${command[@]}"
  ) 2>&1 | tee "${raw_log}"
  exit_code="${PIPESTATUS[0]}"
  finished_at="$(date +%s)"
  duration="$((finished_at - started_at))"

  if [[ "${exit_code}" -eq 0 ]]; then
    status="PASS"
  else
    status="FAIL"
  fi

  {
    echo "stage=${stage}"
    echo "attempt=${attempt}"
    echo "status=${status}"
    echo "exit_code=${exit_code}"
    echo "duration_seconds=${duration}"
    echo "target_dir=${target_dir}"
    echo "raw_log=${raw_log}"
  } >"${attempt_dir}/metadata.txt"

  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "${stage}" "${attempt}" "${status}" "${exit_code}" "${duration}" "${target_dir}" "${raw_log}" >>"${SUMMARY}"

  if [[ "${exit_code}" -ne 0 ]]; then
    preserve_first_failure "${stage}" "${attempt}" "${exit_code}" "${duration}" "${target_dir}" "${attempt_dir}"
  fi

  return "${exit_code}"
}

case "${TIER}" in
  0) STAGES=(tier0-build tier0-test-compile) ;;
  1) STAGES=(tier1-tests) ;;
  2) STAGES=(tier2-socket-wire) ;;
  3) STAGES=(tier3-h2spec) ;;
  4) STAGES=(tier-sample-smoke) ;;
  all) STAGES=(tier0-build tier0-test-compile tier1-tests) ;;
esac

HAD_FAILURE=0
STOP_REQUESTED=0
for stage in "${STAGES[@]}"; do
  for ((attempt = 1; attempt <= ATTEMPTS; attempt++)); do
    if ! run_stage_attempt "${stage}" "${attempt}"; then
      HAD_FAILURE=1
      if [[ "${CONTINUE_AFTER_FAILURE}" != "1" ]]; then
        STOP_REQUESTED=1
        break
      fi
    fi
  done
  if [[ "${STOP_REQUESTED}" -eq 1 ]]; then
    break
  fi
done

if [[ "${HAD_FAILURE}" -ne 0 ]]; then
  FIRST_FAILURE_RESULT="${RUN_DIR}/first-failure"
else
  FIRST_FAILURE_RESULT="none"
fi

{
  echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "result_dir=${RUN_DIR}"
  echo "summary=${SUMMARY}"
  echo "first_failure=${FIRST_FAILURE_RESULT}"
} >"${RUN_DIR}/result.txt"

if [[ "${HAD_FAILURE}" -ne 0 ]]; then
  echo "FAILED" >"${RUN_DIR}/FAILED"
  echo "[tiered-tests] FAILED; first failure: ${RUN_DIR}/first-failure" >&2
  echo "[tiered-tests] summary: ${SUMMARY}" >&2
  exit 1
fi

echo "COMPLETE" >"${RUN_DIR}/COMPLETE"
echo "[tiered-tests] COMPLETE; summary: ${SUMMARY}"
