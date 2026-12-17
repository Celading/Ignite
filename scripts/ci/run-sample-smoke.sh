#!/usr/bin/env bash
# Golden Path sample smoke.
#
# The tiered runner only ever exercised `src/tests`; `manual/samples/**` had no
# tier, which is how six first-run defects stayed live for months while the
# suite stayed green. This smoke builds and *runs* the seven Golden Path
# samples and asserts on real HTTP output.
#
# Deliberately excluded: `native_*_hardening/**` and `h2wire/**`. Those are
# load-bearing CI harness (probes the stability runners call into) and a
# preview-only path; they are not first-run samples and must not be dragged in.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CJPM_BIN="${IGNITE_SAMPLE_CJPM_BIN:-cjpm}"
RUNNER="${ROOT}/manual/samples/_shared/run_server_sample.sh"
OUTPUT_DIR=""
READY_TIMEOUT_SECONDS="${IGNITE_SAMPLE_SMOKE_READY_TIMEOUT:-60}"

usage() {
  cat <<'USAGE'
usage: run-sample-smoke.sh [options]

  --output-dir <dir>   directory for summary.tsv, per-sample logs and first-failure
  --runner <path>      override manual/samples/_shared/run_server_sample.sh
  --timeout <seconds>  readiness timeout per sample (default 60)

Run it after `cjpm build`, or let it build once itself. Requires a working
Cangjie toolchain plus curl and nc.
USAGE
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --output-dir) OUTPUT_DIR="${2:-}"; shift 2 ;;
    --runner) RUNNER="${2:-}"; shift 2 ;;
    --timeout) READY_TIMEOUT_SECONDS="${2:-}"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[sample-smoke] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ -n "${OUTPUT_DIR}" ]] || { echo "[sample-smoke] --output-dir is required" >&2; exit 2; }
mkdir -p "${OUTPUT_DIR}"
SUMMARY="${OUTPUT_DIR}/summary.tsv"
: > "${SUMMARY}"
printf 'sample\tport\tprobe\texpected\tobserved\tstatus\n' >> "${SUMMARY}"

VERSION="$(sed -n 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\(.*\)"$/\1/p' "${ROOT}/cjpm.toml" | head -n 1)"
[[ -n "${VERSION}" ]] || { echo "[sample-smoke] cannot read version from cjpm.toml" >&2; exit 2; }
echo "[sample-smoke] ignite version ${VERSION}"

HAD_FAILURE=0
FAILURE_DIR="${OUTPUT_DIR}/first-failure"

record_failure() {
  local sample="$1" detail="$2"
  if [[ "${HAD_FAILURE}" -eq 0 ]]; then
    mkdir -p "${FAILURE_DIR}"
    {
      echo "sample=${sample}"
      echo "version=${VERSION}"
      echo "detail=${detail}"
    } > "${FAILURE_DIR}/metadata.txt"
  fi
  HAD_FAILURE=1
}

wait_for_port() {
  local port="$1" deadline=$(( SECONDS + READY_TIMEOUT_SECONDS ))
  while (( SECONDS < deadline )); do
    if nc -z 127.0.0.1 "${port}" >/dev/null 2>&1; then
      return 0
    fi
    sleep 1
  done
  return 1
}

stop_sample() {
  local bin="$1" pid="$2"
  pkill -f "${bin}" >/dev/null 2>&1 || true
  kill "${pid}" >/dev/null 2>&1 || true
  wait "${pid}" 2>/dev/null || true
}

# run_sample <name> <source> <port> <probe-path> <expect-substring> [extra-curl-args...]
run_sample() {
  local name="$1" source="$2" port="$3" path="$4" expect="$5"
  shift 5
  local bin="${OUTPUT_DIR}/bin/${name}"
  local log="${OUTPUT_DIR}/${name}.log"
  mkdir -p "${OUTPUT_DIR}/bin"

  IGNITE_SAMPLE_SKIP_BUILD=1 "${RUNNER}" "${source}" "${bin}" > "${log}" 2>&1 &
  local pid=$!

  if ! wait_for_port "${port}"; then
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${name}" "${port}" "${path}" "${expect}" "no-listener" "FAIL" >> "${SUMMARY}"
    record_failure "${name}" "port ${port} never opened within ${READY_TIMEOUT_SECONDS}s (see ${log})"
    stop_sample "${bin}" "${pid}"
    return 1
  fi

  local body code body_tsv
  body="$(curl -s -m 10 -w $'\n%{http_code}' "$@" "http://127.0.0.1:${port}${path}" 2>/dev/null)"
  code="$(printf '%s' "${body}" | tail -n 1)"
  body="$(printf '%s' "${body}" | sed '$d')"
  # Multi-line bodies (HTML, pretty JSON) must not break the TSV row.
  body_tsv="${body//$'\n'/ }"
  body_tsv="${body_tsv//$'\t'/ }"
  body_tsv="${body_tsv//$'\r'/ }"

  local status="PASS"
  if [[ "${code}" != "200" ]]; then
    status="FAIL"
  elif [[ -n "${expect}" ]] && [[ "${body}" != *"${expect}"* ]] && [[ "${body//[[:space:]]/}" != *"${expect}"* ]]; then
    # Second form tolerates pretty-printed JSON (`"version": "0.9.0"`), which
    # would otherwise need a whitespace-sensitive expectation per sample.
    status="FAIL"
  fi

  local observed="${code}"
  if [[ "${status}" == "FAIL" ]]; then
    observed="${code} ${body_tsv:0:80}"
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${name}" "${port}" "${path}" "${expect}" "${observed}" "${status}" >> "${SUMMARY}"
    record_failure "${name}" "GET ${path} -> ${code}, body did not match '${expect}' (see ${log})"
  else
    printf '%s\t%s\t%s\t%s\t%s\t%s\n' "${name}" "${port}" "${path}" "${expect}" "${observed}" "${status}" >> "${SUMMARY}"
  fi

  stop_sample "${bin}" "${pid}"
  [[ "${status}" == "PASS" ]]
}

# run_client <name>
run_client() {
  local name="client"
  local log="${OUTPUT_DIR}/${name}.log"
  if [[ ! -x "${ROOT}/manual/samples/client/run_demo.sh" ]]; then
    printf '%s\t-\t%s\t%s\t%s\t%s\n' "${name}" "run_demo.sh" "11 steps" "missing" "FAIL" >> "${SUMMARY}"
    record_failure "${name}" "run_demo.sh missing or not executable"
    return 1
  fi

  IGNITE_SAMPLE_SKIP_BUILD=1 IGNITE_STDX_STATIC="${IGNITE_STDX_STATIC:-}" \
    "${ROOT}/manual/samples/client/run_demo.sh" > "${log}" 2>&1
  local exit_code=$?

  local steps
  steps="$(grep -c '^=== Step ' "${log}" 2>/dev/null || true)"
  [[ -n "${steps}" ]] || steps=0

  if [[ "${exit_code}" -eq 0 && "${steps}" -eq 11 ]] && grep -q '=== Step 10: Encrypted request ===' "${log}" \
     && grep -q 'POST /secure-echo -> 200' "${log}"; then
    printf '%s\t-\t%s\t%s\t%s\t%s\n' "${name}" "run_demo.sh" "11 steps + step10 200" "steps=${steps} exit=0" "PASS" >> "${SUMMARY}"
    return 0
  fi

  printf '%s\t-\t%s\t%s\t%s\t%s\n' "${name}" "run_demo.sh" "11 steps + step10 200" "steps=${steps} exit=${exit_code}" "FAIL" >> "${SUMMARY}"
  record_failure "${name}" "run_demo.sh exit=${exit_code} steps=${steps} (see ${log})"
  return 1
}

python3 "${ROOT}/scripts/ci/check-version.py" || exit 1

echo "[sample-smoke] building ignite package once"
if ! ( cd "${ROOT}" && "${CJPM_BIN}" build ) > "${OUTPUT_DIR}/build.log" 2>&1; then
  echo "[sample-smoke] ignite package build failed; see ${OUTPUT_DIR}/build.log" >&2
  record_failure "build" "cjpm build failed"
  exit 1
fi

run_sample hello       manual/samples/hello/main.cj       18808 /                       "Hello Ignite ${VERSION}" || true
run_sample api         manual/samples/api/main.cj         18809 /todos                  '"items":[]'             || true
run_sample ignitekit   manual/samples/ignitekit/main.cj   18810 /web/index.html         '<html'                  || true
run_sample swagger     manual/samples/swagger/main.cj     18811 /swagger/json           "\"version\":\"${VERSION}\"" || true
run_sample files       manual/samples/files/main.cj       18812 /view                   ''                       || true
run_sample middleware  manual/samples/middleware/main.cj  18813 /api/health             'requestId'              || true
run_client || true

echo
echo "[sample-smoke] summary (${SUMMARY})"
# awk, not `read`: an empty `expected` field would let bash collapse consecutive
# tabs and shift every later column.
awk -F'\t' 'NR > 1 { printf "  %-11s %-6s %-18s %s\n", $1, $2, $3, $6 }' "${SUMMARY}"

if [[ "${HAD_FAILURE}" -ne 0 ]]; then
  echo "[sample-smoke] FAILED; first failure: ${FAILURE_DIR}" >&2
  exit 1
fi

echo "[sample-smoke] COMPLETE; all Golden Path samples passed"
