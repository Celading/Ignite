#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-platform-receipt.sh"
SELFTEST_TMP_ROOT="${TMPDIR:-/tmp}"
SELFTEST_TMP_ROOT="${SELFTEST_TMP_ROOT%/}"
SELFTEST_ROOT="$(mktemp -d "${SELFTEST_TMP_ROOT}/ignite-platform-receipt-selftest.XXXXXX")"
DIRTY_SENTINEL="${ROOT}/.ignite-platform-receipt-selftest-dirty.$$"

cleanup() {
  if [[ "${DIRTY_SENTINEL}" == "${ROOT}"/.ignite-platform-receipt-selftest-dirty.* ]]; then
    rm -f "${DIRTY_SENTINEL}"
  fi
  if [[ "${SELFTEST_ROOT}" == "${SELFTEST_TMP_ROOT}"/ignite-platform-receipt-selftest.* ]]; then
    rm -rf "${SELFTEST_ROOT}"
  fi
}
trap cleanup EXIT INT TERM

MOCK_CJC="${SELFTEST_ROOT}/mock-cjc.sh"
MOCK_TIERED="${SELFTEST_ROOT}/mock-tiered.sh"

cat >"${MOCK_CJC}" <<'EOF'
#!/usr/bin/env bash
echo "Cangjie Compiler: selftest"
echo "Target: ${IGNITE_PLATFORM_MOCK_TARGET:-aarch64-apple-darwin}"
EOF
chmod +x "${MOCK_CJC}"

cat >"${MOCK_TIERED}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
output_dir=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir) output_dir="$2"; shift 2 ;;
    *) shift ;;
  esac
done
[[ -n "${output_dir}" ]]
mkdir -p "${output_dir}"
printf 'mock environment\n' >"${output_dir}/environment.txt"
printf 'stage\tstatus\nmock\tPASS\n' >"${output_dir}/summary.tsv"
printf 'first_failure=none\n' >"${output_dir}/result.txt"
if [[ "${IGNITE_PLATFORM_MOCK_FAIL:-0}" == "1" ]]; then
  echo "FAILED" >"${output_dir}/FAILED"
  echo "MOCK_PLATFORM_FIRST_FAILURE" >&2
  exit 23
fi
echo "COMPLETE" >"${output_dir}/COMPLETE"
echo "MOCK_PLATFORM_PASS"
EOF
chmod +x "${MOCK_TIERED}"

"${RUNNER}" --help >/dev/null

# The dirty-tree gate must be deterministic on a committed checkout. Relying
# on the implementation patch itself being dirty makes the self-test turn
# green before commit and red after commit.
: >"${DIRTY_SENTINEL}"
set +e
IGNITE_PLATFORM_CJC_BIN="${MOCK_CJC}" \
IGNITE_PLATFORM_TIERED_RUNNER="${MOCK_TIERED}" \
  "${RUNNER}" \
    --platform-id macos-arm64 \
    --expected-target aarch64-apple-darwin \
    --output-dir "${SELFTEST_ROOT}/dirty" \
    >"${SELFTEST_ROOT}/dirty.log" 2>&1
dirty_exit="$?"
set -e
[[ "${dirty_exit}" -eq 2 ]]
grep -q 'worktree is not clean' "${SELFTEST_ROOT}/dirty.log"

set +e
IGNITE_PLATFORM_ALLOW_DIRTY=1 \
IGNITE_PLATFORM_MOCK_TARGET=x86_64-apple-darwin \
IGNITE_PLATFORM_CJC_BIN="${MOCK_CJC}" \
IGNITE_PLATFORM_TIERED_RUNNER="${MOCK_TIERED}" \
  "${RUNNER}" \
    --platform-id macos-arm64 \
    --expected-target aarch64-apple-darwin \
    --output-dir "${SELFTEST_ROOT}/mismatch" \
    >"${SELFTEST_ROOT}/mismatch.log" 2>&1
mismatch_exit="$?"
set -e
[[ "${mismatch_exit}" -eq 2 ]]
grep -q 'compiler target mismatch' "${SELFTEST_ROOT}/mismatch.log"

SUCCESS_DIR="${SELFTEST_ROOT}/success"
IGNITE_PLATFORM_ALLOW_DIRTY=1 \
IGNITE_PLATFORM_CJC_BIN="${MOCK_CJC}" \
IGNITE_PLATFORM_TIERED_RUNNER="${MOCK_TIERED}" \
  "${RUNNER}" \
    --platform-id macos-arm64 \
    --expected-target aarch64-apple-darwin \
    --output-dir "${SUCCESS_DIR}"

[[ -f "${SUCCESS_DIR}/SELFTEST_COMPLETE" ]]
[[ ! -e "${SUCCESS_DIR}/COMPLETE" ]]
[[ ! -e "${SUCCESS_DIR}/FAILED" ]]
[[ -f "${SUCCESS_DIR}/tiered/COMPLETE" ]]
[[ -f "${SUCCESS_DIR}/checksums.sha256" ]]
grep -q '^status=PLATFORM_SELFTEST_PASS$' "${SUCCESS_DIR}/result.txt"
grep -q '^actual_target=aarch64-apple-darwin$' "${SUCCESS_DIR}/environment.txt"
grep -q '^package_install_device=NOT_EXECUTED$' "${SUCCESS_DIR}/result.txt"

FAILURE_DIR="${SELFTEST_ROOT}/failure"
set +e
IGNITE_PLATFORM_ALLOW_DIRTY=1 \
IGNITE_PLATFORM_MOCK_FAIL=1 \
IGNITE_PLATFORM_CJC_BIN="${MOCK_CJC}" \
IGNITE_PLATFORM_TIERED_RUNNER="${MOCK_TIERED}" \
  "${RUNNER}" \
    --platform-id macos-arm64 \
    --expected-target aarch64-apple-darwin \
    --output-dir "${FAILURE_DIR}" \
    >"${SELFTEST_ROOT}/failure.log" 2>&1
failure_exit="$?"
set -e

[[ "${failure_exit}" -eq 1 ]]
[[ -f "${FAILURE_DIR}/FAILED" ]]
[[ ! -e "${FAILURE_DIR}/COMPLETE" ]]
[[ -f "${FAILURE_DIR}/tiered/FAILED" ]]
grep -q '^status=PLATFORM_ACCEPTANCE_FAIL$' "${FAILURE_DIR}/result.txt"
grep -q 'MOCK_PLATFORM_FIRST_FAILURE' "${FAILURE_DIR}/raw.log"

echo "[platform-receipt-selftest] PASS"
