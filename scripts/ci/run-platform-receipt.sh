#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLATFORM_ID=""
EXPECTED_TARGET=""
RUN_DIR=""
TIERED_RUNNER="${IGNITE_PLATFORM_TIERED_RUNNER:-${ROOT}/scripts/ci/run-tiered-tests.sh}"
CJC_BIN="${IGNITE_PLATFORM_CJC_BIN:-cjc}"
GIT_BIN="${IGNITE_PLATFORM_GIT_BIN:-git}"
ALLOW_DIRTY="${IGNITE_PLATFORM_ALLOW_DIRTY:-0}"
TMP_ROOT="${IGNITE_PLATFORM_TMP_ROOT:-${TMPDIR:-/tmp}}"
TMP_ROOT="${TMP_ROOT%/}"

usage() {
  cat <<'EOF'
Usage: scripts/ci/run-platform-receipt.sh [options]

Required:
  --platform-id <id>       Stable receipt label, for example macos-arm64
  --expected-target <id>   Exact native Cangjie target triple

Optional:
  --output-dir <path>      New, non-existing result directory
  -h, --help               Show this help

The runner accepts only a clean Git checkpoint, requires the target to exist in
cjpm.toml, requires `cjc -v` to report that exact native target, then delegates
the accepted Tier 0 + Tier 1 runner. It does not prove package/install/device,
cross-compilation, distribution certification, or release readiness.
EOF
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --platform-id)
      [[ "$#" -ge 2 ]] || { echo "[platform-receipt] --platform-id requires a value" >&2; exit 2; }
      PLATFORM_ID="$2"
      shift 2
      ;;
    --expected-target)
      [[ "$#" -ge 2 ]] || { echo "[platform-receipt] --expected-target requires a value" >&2; exit 2; }
      EXPECTED_TARGET="$2"
      shift 2
      ;;
    --output-dir)
      [[ "$#" -ge 2 ]] || { echo "[platform-receipt] --output-dir requires a value" >&2; exit 2; }
      RUN_DIR="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "[platform-receipt] unknown option: $1" >&2
      usage >&2
      exit 2
      ;;
  esac
done

[[ -n "${PLATFORM_ID}" ]] || { echo "[platform-receipt] --platform-id is required" >&2; exit 2; }
[[ -n "${EXPECTED_TARGET}" ]] || { echo "[platform-receipt] --expected-target is required" >&2; exit 2; }
[[ "${PLATFORM_ID}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || {
  echo "[platform-receipt] platform id must use lowercase letters, digits, dot, underscore, or dash" >&2
  exit 2
}
[[ "${EXPECTED_TARGET}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || {
  echo "[platform-receipt] invalid expected target" >&2
  exit 2
}
[[ "${ALLOW_DIRTY}" == "0" || "${ALLOW_DIRTY}" == "1" ]] || {
  echo "[platform-receipt] IGNITE_PLATFORM_ALLOW_DIRTY must be 0 or 1" >&2
  exit 2
}
[[ -x "${TIERED_RUNNER}" ]] || { echo "[platform-receipt] tiered runner is not executable: ${TIERED_RUNNER}" >&2; exit 2; }
command -v "${CJC_BIN}" >/dev/null 2>&1 || { echo "[platform-receipt] cjc command is unavailable: ${CJC_BIN}" >&2; exit 2; }
command -v "${GIT_BIN}" >/dev/null 2>&1 || { echo "[platform-receipt] git command is unavailable: ${GIT_BIN}" >&2; exit 2; }

GIT_ROOT="$(${GIT_BIN} -C "${ROOT}" rev-parse --show-toplevel 2>/dev/null || true)"
[[ "${GIT_ROOT}" == "${ROOT}" ]] || { echo "[platform-receipt] repository root mismatch" >&2; exit 2; }

GIT_STATUS="$(${GIT_BIN} -C "${ROOT}" status --porcelain --untracked-files=all 2>&1)"
if [[ -n "${GIT_STATUS}" && "${ALLOW_DIRTY}" != "1" ]]; then
  echo "[platform-receipt] worktree is not clean; native receipts require one exact checkpoint" >&2
  exit 2
fi
if [[ "${ALLOW_DIRTY}" == "1" ]]; then
  echo "[platform-receipt] dirty mode is self-test-only and cannot emit an accepted receipt" >&2
fi

if ! grep -Fq "[target.${EXPECTED_TARGET}]" "${ROOT}/cjpm.toml"; then
  echo "[platform-receipt] expected target is not declared in cjpm.toml: ${EXPECTED_TARGET}" >&2
  exit 2
fi

CJC_VERSION="$(${CJC_BIN} -v 2>&1)"
ACTUAL_TARGET="$(printf '%s\n' "${CJC_VERSION}" | sed -n 's/^Target:[[:space:]]*//p' | head -n 1)"
[[ -n "${ACTUAL_TARGET}" ]] || { echo "[platform-receipt] cjc did not report a Target line" >&2; exit 2; }
if [[ "${ACTUAL_TARGET}" != "${EXPECTED_TARGET}" ]]; then
  echo "[platform-receipt] compiler target mismatch: expected=${EXPECTED_TARGET} actual=${ACTUAL_TARGET}" >&2
  exit 2
fi

SHORT_SHA="$(${GIT_BIN} -C "${ROOT}" rev-parse --short=12 HEAD 2>/dev/null || echo no-git)"
if [[ -z "${RUN_DIR}" ]]; then
  RUN_DIR="${TMP_ROOT}/ignite-platform-receipts/$(date -u +%Y%m%dT%H%M%SZ)-${PLATFORM_ID}-${SHORT_SHA}-$$"
fi
if [[ -e "${RUN_DIR}" ]]; then
  echo "[platform-receipt] refusing to reuse result directory: ${RUN_DIR}" >&2
  exit 2
fi

mkdir -p "$(dirname "${RUN_DIR}")"
mkdir "${RUN_DIR}"

{
  echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "platform_id=${PLATFORM_ID}"
  echo "expected_target=${EXPECTED_TARGET}"
  echo "actual_target=${ACTUAL_TARGET}"
  echo "git_head=$(${GIT_BIN} -C "${ROOT}" rev-parse HEAD)"
  echo "git_branch=$(${GIT_BIN} -C "${ROOT}" branch --show-current)"
  echo "git_dirty_allowed=${ALLOW_DIRTY}"
  echo "uname=$(uname -a 2>&1)"
  echo "CANGJIE_HOME=${CANGJIE_HOME:-unset}"
  echo "CANGJIE_STDX_PATH=${CANGJIE_STDX_PATH:-unset}"
  echo "cjc_version_begin"
  printf '%s\n' "${CJC_VERSION}"
  echo "cjc_version_end"
  echo "cjpm_version_begin"
  cjpm --version 2>&1 || true
  echo "cjpm_version_end"
} >"${RUN_DIR}/environment.txt"

{
  printf 'cd %q\n' "${ROOT}"
  printf '%q ' "${TIERED_RUNNER}" --tier all --output-dir "${RUN_DIR}/tiered"
  printf '\n'
} >"${RUN_DIR}/command.txt"

echo "[platform-receipt] platform=${PLATFORM_ID} target=${EXPECTED_TARGET} head=${SHORT_SHA}"
(
  cd "${ROOT}"
  "${TIERED_RUNNER}" --tier all --output-dir "${RUN_DIR}/tiered"
) 2>&1 | tee "${RUN_DIR}/raw.log"
PIPE_STATUS=("${PIPESTATUS[@]}")
TIERED_EXIT="${PIPE_STATUS[0]}"
TEE_EXIT="${PIPE_STATUS[1]}"

if [[ "${TIERED_EXIT}" -ne 0 || "${TEE_EXIT}" -ne 0 || ! -f "${RUN_DIR}/tiered/COMPLETE" ]]; then
  {
    echo "status=PLATFORM_ACCEPTANCE_FAIL"
    echo "tiered_exit=${TIERED_EXIT}"
    echo "tee_exit=${TEE_EXIT}"
    echo "tiered_result=${RUN_DIR}/tiered"
  } >"${RUN_DIR}/result.txt"
  echo "FAILED" >"${RUN_DIR}/FAILED"
  echo "[platform-receipt] FAILED; delegated evidence: ${RUN_DIR}/tiered" >&2
  exit 1
fi

if [[ "${ALLOW_DIRTY}" == "1" ]]; then
  RECEIPT_STATUS="PLATFORM_SELFTEST_PASS"
  COMPLETE_MARKER="SELFTEST_COMPLETE"
else
  RECEIPT_STATUS="PLATFORM_ACCEPTANCE_PASS"
  COMPLETE_MARKER="COMPLETE"
fi

{
  echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "status=${RECEIPT_STATUS}"
  echo "platform_id=${PLATFORM_ID}"
  echo "target=${EXPECTED_TARGET}"
  echo "git_head=$(${GIT_BIN} -C "${ROOT}" rev-parse HEAD)"
  echo "tiered_status=COMPLETE"
  echo "tiered_result=${RUN_DIR}/tiered"
  echo "package_install_device=NOT_EXECUTED"
  echo "distribution_certification=NOT_CLAIMED"
} >"${RUN_DIR}/result.txt"

checksum_file() {
  local path="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${path}"
  else
    shasum -a 256 "${path}"
  fi
}

if ! {
  checksum_file "${RUN_DIR}/environment.txt"
  checksum_file "${RUN_DIR}/command.txt"
  checksum_file "${RUN_DIR}/raw.log"
  checksum_file "${RUN_DIR}/result.txt"
  checksum_file "${RUN_DIR}/tiered/environment.txt"
  checksum_file "${RUN_DIR}/tiered/summary.tsv"
  checksum_file "${RUN_DIR}/tiered/result.txt"
  checksum_file "${RUN_DIR}/tiered/COMPLETE"
} >"${RUN_DIR}/checksums.sha256"; then
  {
    echo "status=PLATFORM_RECEIPT_INTEGRITY_FAIL"
    echo "platform_id=${PLATFORM_ID}"
    echo "target=${EXPECTED_TARGET}"
  } >"${RUN_DIR}/result.txt"
  echo "FAILED" >"${RUN_DIR}/FAILED"
  echo "[platform-receipt] FAILED; receipt checksum generation failed" >&2
  exit 1
fi

echo "${COMPLETE_MARKER}" >"${RUN_DIR}/${COMPLETE_MARKER}"
echo "[platform-receipt] ${COMPLETE_MARKER}; result: ${RUN_DIR}"
