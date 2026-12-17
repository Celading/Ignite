#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
OUTPUT_DIR=""
TARGET_DIR=""
PROFILE="complete"
H2SPEC_BIN="${IGNITE_H2SPEC_BIN:-$(command -v h2spec || true)}"
EXPECTED_VERSION="2.6.0"
SMOKE_RUNNER="${ROOT}/manual/samples/h2wire/h2spec_smoke.sh"

usage() {
  cat <<'EOF'
Usage: scripts/ci/run-tier3-h2spec.sh [options]

Options:
  --output-dir <path>    New, non-existing result directory (required)
  --target-dir <path>    Attempt-local server binary directory (required)
  --profile <name>       complete (146 cases) or generic (44 cases)
  --h2spec-bin <path>    h2spec executable; must report Version: 2.6.0
  -h, --help             Show this help

The complete profile intentionally passes no section selector to h2spec. A
missing or version-mismatched tool is an explicit tool failure, never a pass.
EOF
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir)
      [[ "$#" -ge 2 ]] || { echo "[tier3-h2spec] --output-dir requires a value" >&2; exit 2; }
      OUTPUT_DIR="$2"
      shift 2
      ;;
    --target-dir)
      [[ "$#" -ge 2 ]] || { echo "[tier3-h2spec] --target-dir requires a value" >&2; exit 2; }
      TARGET_DIR="$2"
      shift 2
      ;;
    --profile)
      [[ "$#" -ge 2 ]] || { echo "[tier3-h2spec] --profile requires a value" >&2; exit 2; }
      PROFILE="$2"
      shift 2
      ;;
    --h2spec-bin)
      [[ "$#" -ge 2 ]] || { echo "[tier3-h2spec] --h2spec-bin requires a value" >&2; exit 2; }
      H2SPEC_BIN="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[tier3-h2spec] unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -n "${OUTPUT_DIR}" ]] || { echo "[tier3-h2spec] --output-dir is required" >&2; exit 2; }
[[ -n "${TARGET_DIR}" ]] || { echo "[tier3-h2spec] --target-dir is required" >&2; exit 2; }
case "${PROFILE}" in
  complete|generic) ;;
  *) echo "[tier3-h2spec] profile must be complete or generic" >&2; exit 2 ;;
esac

if [[ -e "${OUTPUT_DIR}" ]]; then
  echo "[tier3-h2spec] refusing to reuse result directory: ${OUTPUT_DIR}" >&2
  exit 2
fi

mkdir -p "$(dirname "${OUTPUT_DIR}")" "${TARGET_DIR}"
mkdir "${OUTPUT_DIR}"
COMMAND_FILE="${OUTPUT_DIR}/command.txt"
RAW_LOG="${OUTPUT_DIR}/raw.log"
METADATA="${OUTPUT_DIR}/metadata.txt"
SMOKE_DIR="${OUTPUT_DIR}/smoke"
SERVER_BIN="${TARGET_DIR}/ignite-h2spec-server"

write_metadata() {
  local status="$1"
  local exit_code="$2"
  local duration="$3"
  {
    echo "profile=${PROFILE}"
    echo "status=${status}"
    echo "exit_code=${exit_code}"
    echo "duration_seconds=${duration}"
    echo "target_dir=${TARGET_DIR}"
    echo "server_bin=${SERVER_BIN}"
    echo "h2spec_bin=${H2SPEC_BIN:-unavailable}"
    echo "h2spec_expected_version=${EXPECTED_VERSION}"
    echo "h2spec_version=${H2SPEC_VERSION:-unavailable}"
    echo "smoke_dir=${SMOKE_DIR}"
  } >"${METADATA}"
}

preserve_first_failure() {
  [[ -d "${OUTPUT_DIR}/first-failure" ]] && return
  mkdir "${OUTPUT_DIR}/first-failure"
  cp "${COMMAND_FILE}" "${OUTPUT_DIR}/first-failure/command.txt" 2>/dev/null || true
  cp "${RAW_LOG}" "${OUTPUT_DIR}/first-failure/raw.log" 2>/dev/null || true
  cp "${METADATA}" "${OUTPUT_DIR}/first-failure/metadata.txt" 2>/dev/null || true
  if [[ -d "${SMOKE_DIR}" ]]; then
    cp "${SMOKE_DIR}/server.log" "${OUTPUT_DIR}/first-failure/server.log" 2>/dev/null || true
    cp "${SMOKE_DIR}/server.ready" "${OUTPUT_DIR}/first-failure/server.ready" 2>/dev/null || true
    cp "${SMOKE_DIR}/h2spec.log" "${OUTPUT_DIR}/first-failure/h2spec.log" 2>/dev/null || true
  fi
}

if [[ -z "${H2SPEC_BIN}" || ! -x "${H2SPEC_BIN}" ]]; then
  printf 'IGNITE_H2SPEC_BIN=%q %q\n' "${H2SPEC_BIN:-unavailable}" "${SMOKE_RUNNER}" >"${COMMAND_FILE}"
  echo "[tier3-h2spec] h2spec is unavailable; install the fixed ${EXPECTED_VERSION} tool or pass --h2spec-bin." | tee "${RAW_LOG}" >&2
  H2SPEC_VERSION="unavailable"
  write_metadata "TOOL_MISSING" 127 0
  touch "${OUTPUT_DIR}/TOOL_MISSING"
  preserve_first_failure
  exit 127
fi

H2SPEC_VERSION="$("${H2SPEC_BIN}" --version 2>&1)"
printf '%s\n' "${H2SPEC_VERSION}" >"${OUTPUT_DIR}/h2spec-version.txt"
if [[ "${H2SPEC_VERSION}" != *"Version: ${EXPECTED_VERSION} "* && "${H2SPEC_VERSION}" != "Version: ${EXPECTED_VERSION}" ]]; then
  printf 'IGNITE_H2SPEC_BIN=%q %q\n' "${H2SPEC_BIN}" "${SMOKE_RUNNER}" >"${COMMAND_FILE}"
  echo "[tier3-h2spec] expected h2spec ${EXPECTED_VERSION}, got: ${H2SPEC_VERSION}" | tee "${RAW_LOG}" >&2
  write_metadata "TOOL_VERSION_MISMATCH" 2 0
  touch "${OUTPUT_DIR}/TOOL_VERSION_MISMATCH"
  preserve_first_failure
  exit 2
fi

COMMAND=(
  env
  "IGNITE_H2SPEC_BIN=${H2SPEC_BIN}"
  "IGNITE_H2SPEC_PROFILE=${PROFILE}"
  "IGNITE_H2SPEC_OUTPUT_DIR=${SMOKE_DIR}"
  "IGNITE_H2SPEC_SERVER_BIN=${SERVER_BIN}"
  "${SMOKE_RUNNER}"
)
printf '%q ' "${COMMAND[@]}" >"${COMMAND_FILE}"
printf '\n' >>"${COMMAND_FILE}"

started_at="$(date +%s)"
(
  cd "${ROOT}"
  "${COMMAND[@]}"
) 2>&1 | tee "${RAW_LOG}"
exit_code="${PIPESTATUS[0]}"
finished_at="$(date +%s)"
duration="$((finished_at - started_at))"

if [[ "${exit_code}" -eq 0 ]]; then
  missing_artifact=""
  for artifact in command.txt server.log h2spec.log h2spec.junit.xml; do
    if [[ ! -f "${SMOKE_DIR}/${artifact}" ]]; then
      missing_artifact="${artifact}"
      break
    fi
  done
  if [[ -z "${missing_artifact}" ]]; then
    write_metadata "CONFORMANCE_PASS" 0 "${duration}"
    touch "${OUTPUT_DIR}/COMPLETE"
    echo "[tier3-h2spec] COMPLETE profile=${PROFILE}; evidence=${OUTPUT_DIR}"
    exit 0
  fi
  exit_code=3
  echo "[tier3-h2spec] successful child exit lacked required artifact: ${missing_artifact}" >>"${RAW_LOG}"
fi

if [[ -f "${SMOKE_DIR}/h2spec.log" ]]; then
  failure_status="CONFORMANCE_FAIL"
else
  failure_status="PRE_H2SPEC_HARNESS_FAIL"
fi
write_metadata "${failure_status}" "${exit_code}" "${duration}"
touch "${OUTPUT_DIR}/FAILED"
preserve_first_failure
echo "[tier3-h2spec] FAILED profile=${PROFILE}; first failure=${OUTPUT_DIR}/first-failure" >&2
exit "${exit_code}"
