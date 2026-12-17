#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
MANIFEST="${IGNITE_TIER2_SUITE_MANIFEST:-${ROOT}/scripts/ci/testing/tier2-socket-wire-suites.tsv}"
CJPM_BIN="${IGNITE_TEST_CJPM_BIN:-cjpm}"
TARGET_DIR=""
OUTPUT_DIR=""

usage() {
  cat <<'EOF'
Usage: scripts/ci/run-tier2-socket-wire.sh --target-dir <path> --output-dir <path>

Runs each exact suite in the versioned Tier 2 socket/wire manifest against one
shared attempt-local target. The output directory must not already exist.
EOF
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --target-dir)
      [[ "$#" -ge 2 ]] || { echo "[tier2-socket-wire] --target-dir requires a value" >&2; exit 2; }
      TARGET_DIR="$2"
      shift 2
      ;;
    --output-dir)
      [[ "$#" -ge 2 ]] || { echo "[tier2-socket-wire] --output-dir requires a value" >&2; exit 2; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[tier2-socket-wire] unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -n "${TARGET_DIR}" ]] || { echo "[tier2-socket-wire] --target-dir is required" >&2; exit 2; }
[[ -n "${OUTPUT_DIR}" ]] || { echo "[tier2-socket-wire] --output-dir is required" >&2; exit 2; }
[[ -f "${MANIFEST}" ]] || { echo "[tier2-socket-wire] manifest not found: ${MANIFEST}" >&2; exit 2; }

if [[ -e "${OUTPUT_DIR}" ]]; then
  echo "[tier2-socket-wire] refusing to reuse output directory: ${OUTPUT_DIR}" >&2
  exit 2
fi

manifest_error="$(awk -F '\t' '
  NR == 1 {
    if ($1 != "surface" || $2 != "suite" || $3 != "source" || NF != 3) {
      print "invalid header"
      exit
    }
    next
  }
  NF != 3 || $1 == "" || $2 == "" || $3 == "" {
    print "invalid row " NR
    exit
  }
  seen_surface[$1]++ { print "duplicate surface " $1; exit }
  seen_suite[$2]++ { print "duplicate suite " $2; exit }
  END { if (NR < 2) print "manifest has no suite rows" }
' "${MANIFEST}")"
if [[ -n "${manifest_error}" ]]; then
  echo "[tier2-socket-wire] ${manifest_error}" >&2
  exit 2
fi

mkdir -p "${TARGET_DIR}"
mkdir -p "$(dirname "${OUTPUT_DIR}")"
mkdir "${OUTPUT_DIR}"
SUMMARY="${OUTPUT_DIR}/summary.tsv"
printf 'surface\tsuite\tstatus\texit_code\tduration_seconds\tsource\traw_log\n' >"${SUMMARY}"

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
  local surface="$1"
  local suite="$2"
  local source="$3"
  local exit_code="$4"
  local duration="$5"
  local suite_dir="$6"

  if [[ -d "${OUTPUT_DIR}/first-failure" ]]; then
    return
  fi

  mkdir "${OUTPUT_DIR}/first-failure"
  cp "${suite_dir}/command.txt" "${OUTPUT_DIR}/first-failure/command.txt"
  cp "${suite_dir}/raw.log" "${OUTPUT_DIR}/first-failure/raw.log"
  {
    echo "surface=${surface}"
    echo "suite=${suite}"
    echo "source=${source}"
    echo "exit_code=${exit_code}"
    echo "duration_seconds=${duration}"
    echo "target_dir=${TARGET_DIR}"
    echo "captured_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  } >"${OUTPUT_DIR}/first-failure/metadata.txt"
}

HAD_FAILURE=0
SUITE_COUNT=0
while IFS=$'\t' read -r surface suite source; do
  if [[ "${surface}" == "surface" ]]; then
    continue
  fi

  if [[ ! "${surface}" =~ ^[a-z0-9][a-z0-9-]*$ ]] || \
     [[ ! "${suite}" =~ ^[A-Za-z][A-Za-z0-9_]*TestSuite$ ]] || \
     [[ ! "${source}" =~ ^src/tests/[A-Za-z0-9_]+_test\.cj$ ]] || \
     [[ ! -f "${ROOT}/${source}" ]] || \
     ! grep -Fq "public class ${suite}" "${ROOT}/${source}"; then
    echo "[tier2-socket-wire] invalid manifest mapping: ${surface} ${suite} ${source}" >&2
    exit 2
  fi

  SUITE_COUNT="$((SUITE_COUNT + 1))"
  suite_dir="${OUTPUT_DIR}/$(printf '%02d' "${SUITE_COUNT}")-${surface}"
  mkdir "${suite_dir}"
  raw_log="${suite_dir}/raw.log"
  command=("${CJPM_BIN}" test --parallel 1 --no-progress --no-color --timeout-each=120s --target-dir "${TARGET_DIR}" src/tests --filter "${suite}")
  write_command "${suite_dir}/command.txt" "${command[@]}"

  started_at="$(date +%s)"
  echo "[tier2-socket-wire] surface=${surface} suite=${suite}"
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
    HAD_FAILURE=1
    preserve_first_failure "${surface}" "${suite}" "${source}" "${exit_code}" "${duration}" "${suite_dir}"
  fi

  {
    echo "surface=${surface}"
    echo "suite=${suite}"
    echo "source=${source}"
    echo "status=${status}"
    echo "exit_code=${exit_code}"
    echo "duration_seconds=${duration}"
    echo "target_dir=${TARGET_DIR}"
    echo "raw_log=${raw_log}"
  } >"${suite_dir}/metadata.txt"
  printf '%s\t%s\t%s\t%s\t%s\t%s\t%s\n' \
    "${surface}" "${suite}" "${status}" "${exit_code}" "${duration}" "${source}" "${raw_log}" >>"${SUMMARY}"
done <"${MANIFEST}"

if [[ "${SUITE_COUNT}" -eq 0 ]]; then
  echo "[tier2-socket-wire] manifest produced no suite rows" >&2
  exit 2
fi

{
  echo "suite_count=${SUITE_COUNT}"
  echo "manifest=${MANIFEST}"
  echo "target_dir=${TARGET_DIR}"
  echo "summary=${SUMMARY}"
} >"${OUTPUT_DIR}/result.txt"

if [[ "${HAD_FAILURE}" -ne 0 ]]; then
  echo "FAILED" >"${OUTPUT_DIR}/FAILED"
  echo "[tier2-socket-wire] FAILED; first failure: ${OUTPUT_DIR}/first-failure" >&2
  exit 1
fi

echo "COMPLETE" >"${OUTPUT_DIR}/COMPLETE"
echo "[tier2-socket-wire] COMPLETE; suites=${SUITE_COUNT} summary=${SUMMARY}"
