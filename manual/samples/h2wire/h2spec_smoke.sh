#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
H2SPEC_BIN="${IGNITE_H2SPEC_BIN:-$(command -v h2spec || true)}"
H2SPEC_DISPLAY_BIN="${H2SPEC_BIN:-h2spec}"
HOST="${IGNITE_H2SPEC_HOST:-localhost}"
PORT="${IGNITE_H2SPEC_PORT:-18444}"
TARGET_PATH="${IGNITE_H2SPEC_PATH:-/}"
PROFILE="${IGNITE_H2SPEC_PROFILE:-generic}"
PREPARE_ONLY="${IGNITE_H2SPEC_PREPARE_ONLY:-0}"
SKIP_GUARD="${IGNITE_H2SPEC_SKIP_GUARD:-0}"
SKIP_SERVER="${IGNITE_H2SPEC_SKIP_SERVER:-0}"
READY_ATTEMPTS="${IGNITE_H2SPEC_READY_ATTEMPTS:-300}"
STRICT_MODE="${IGNITE_H2SPEC_STRICT:-0}"
DRYRUN_MODE="${IGNITE_H2SPEC_DRYRUN:-0}"
OUTPUT_DIR="${IGNITE_H2SPEC_OUTPUT_DIR:-/private/tmp/ignite-h2spec-smoke/$(date -u +%Y%m%dT%H%M%SZ)-$$}"
SERVER_BIN="${IGNITE_H2SPEC_SERVER_BIN:-${OUTPUT_DIR}/ignite-h2spec-server}"
SERVER_LOG="${OUTPUT_DIR}/server.log"
SERVER_READY_FILE="${OUTPUT_DIR}/server.ready"
H2SPEC_LOG="${OUTPUT_DIR}/h2spec.log"
JUNIT_REPORT="${OUTPUT_DIR}/h2spec.junit.xml"
H2SPEC_CMD=()
READY_PROBE="${ROOT}/scripts/ci/wait-h2spec-server-ready.sh"

if [[ -n "${IGNITE_H2SPEC_SPECS+x}" ]]; then
  PROFILE="custom"
  SPECS_RAW="${IGNITE_H2SPEC_SPECS}"
else
  case "${PROFILE}" in
    complete) SPECS_RAW="" ;;
    generic) SPECS_RAW="generic" ;;
    *) echo "[sample/h2wire] profile must be complete or generic" >&2; exit 2 ;;
  esac
fi

if [[ ! "${READY_ATTEMPTS}" =~ ^[1-9][0-9]*$ ]]; then
  echo "[sample/h2wire] IGNITE_H2SPEC_READY_ATTEMPTS must be a positive integer" >&2
  exit 2
fi

if [[ -e "${OUTPUT_DIR}" ]]; then
  echo "[sample/h2wire] refusing to reuse result directory: ${OUTPUT_DIR}" >&2
  exit 2
fi
mkdir -p "$(dirname "${OUTPUT_DIR}")"
mkdir "${OUTPUT_DIR}"

cleanup() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "${SERVER_PID}" >/dev/null 2>&1 || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT

assemble_h2spec_cmd() {
  local -a specs=()
  H2SPEC_CMD=("${H2SPEC_DISPLAY_BIN}" -h "${HOST}" -p "${PORT}" -t -k -P "${TARGET_PATH}" -j "${JUNIT_REPORT}")
  if [[ "${STRICT_MODE}" == "1" ]]; then
    H2SPEC_CMD+=(--strict)
  fi
  if [[ "${DRYRUN_MODE}" == "1" ]]; then
    H2SPEC_CMD+=(--dryrun)
  fi

  if [[ -n "${SPECS_RAW}" ]]; then
    IFS=' ' read -r -a specs <<<"${SPECS_RAW}"
    for spec in "${specs[@]}"; do
      if [[ -n "${spec}" ]]; then
        H2SPEC_CMD+=("${spec}")
      fi
    done
  fi
}

print_prepare_summary() {
  assemble_h2spec_cmd
  printf '[sample/h2wire] prepare-only summary\n'
  printf '[sample/h2wire] profile=%s guard-first=%s host=%s port=%s path=%s specs=%s\n' \
    "${PROFILE}" \
    "$([[ "${SKIP_GUARD}" == "1" ]] && printf 'no' || printf 'yes')" \
    "${HOST}" "${PORT}" "${TARGET_PATH}" "${SPECS_RAW}"
  printf '[sample/h2wire] h2spec command:'
  printf ' %q' "${H2SPEC_CMD[@]}"
  printf '\n'
}

if [[ "${PREPARE_ONLY}" == "1" ]]; then
  print_prepare_summary
  exit 0
fi

if [[ -z "${H2SPEC_BIN}" ]]; then
  echo "[sample/h2wire] h2spec is required for this smoke path." >&2
  echo "[sample/h2wire] install h2spec and re-run, or set IGNITE_H2SPEC_PREPARE_ONLY=1 to inspect the staged command." >&2
  exit 1
fi

if [[ -z "${IGNITE_SAMPLE_TLS_CERT:-}" && -f "${ROOT}/testdata/tls/server-cert-a.pem" ]]; then
  export IGNITE_SAMPLE_TLS_CERT="${ROOT}/testdata/tls/server-cert-a.pem"
fi
if [[ -z "${IGNITE_SAMPLE_TLS_KEY:-}" && -f "${ROOT}/testdata/tls/server-key-a.pem" ]]; then
  export IGNITE_SAMPLE_TLS_KEY="${ROOT}/testdata/tls/server-key-a.pem"
fi
export IGNITE_H2_FIXTURE_MULTIPLIER="${IGNITE_H2_FIXTURE_MULTIPLIER:-1}"

if [[ "${SKIP_GUARD}" != "1" ]]; then
  IGNITE_H2_TLS_GUARD_ONLY=1 "${ROOT}/manual/samples/h2wire/probe.sh"
fi

if [[ "${SKIP_SERVER}" != "1" ]]; then
  if [[ -n "${IGNITE_H2SPEC_SKIP_BUILD+x}" ]]; then
    SERVER_SKIP_BUILD="${IGNITE_H2SPEC_SKIP_BUILD}"
  elif [[ "${SKIP_GUARD}" != "1" ]]; then
    SERVER_SKIP_BUILD=1
  else
    SERVER_SKIP_BUILD=0
  fi

  # Compile before the readiness window starts. Otherwise a slow Cangjie compile
  # can be misreported as a listener-startup failure.
  IGNITE_SAMPLE_SKIP_BUILD="${SERVER_SKIP_BUILD}" IGNITE_SAMPLE_COMPILE_ONLY=1 \
    IGNITE_SAMPLE_OUTPUT_BIN="${SERVER_BIN}" \
    "${ROOT}/manual/samples/h2wire/run.sh" >"${SERVER_LOG}" 2>&1

  IGNITE_SAMPLE_RUN_PREBUILT=1 IGNITE_SAMPLE_OUTPUT_BIN="${SERVER_BIN}" \
    IGNITE_H2_READY_FILE="${SERVER_READY_FILE}" \
    "${ROOT}/manual/samples/h2wire/run.sh" >>"${SERVER_LOG}" 2>&1 &
  SERVER_PID="$!"

  if ! "${READY_PROBE}" "${SERVER_PID}" "${SERVER_READY_FILE}" "${PORT}" "${READY_ATTEMPTS}"; then
    echo "[sample/h2wire] server never reached the bound marker for h2spec." >&2
    echo "[sample/h2wire] inspect ${SERVER_LOG}" >&2
    sed -n '1,160p' "${SERVER_LOG}" >&2
    exit 1
  fi
else
  : >"${SERVER_LOG}"
fi

assemble_h2spec_cmd
printf '%q ' "${H2SPEC_CMD[@]}" >"${OUTPUT_DIR}/command.txt"
printf '\n' >>"${OUTPUT_DIR}/command.txt"
set +e
"${H2SPEC_CMD[@]}" 2>&1 | tee "${H2SPEC_LOG}"
h2spec_exit="${PIPESTATUS[0]}"
set -e

if [[ "${h2spec_exit}" -ne 0 ]]; then
  echo "[sample/h2wire] h2spec exited ${h2spec_exit}; evidence: ${OUTPUT_DIR}" >&2
  exit "${h2spec_exit}"
fi

echo "[sample/h2wire] h2spec smoke passed. evidence: ${OUTPUT_DIR}"
