#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
RUNNER="${ROOT}/scripts/ci/run-bundle-receipt.sh"
SELFTEST_ROOT="$(mktemp -d /private/tmp/ignite-bundle-receipt-selftest.XXXXXX)"
DIRTY_SENTINEL="${ROOT}/.ignite-bundle-receipt-selftest-dirty.$$"

cleanup() {
  if [[ "${DIRTY_SENTINEL}" == "${ROOT}"/.ignite-bundle-receipt-selftest-dirty.* ]]; then
    rm -f "${DIRTY_SENTINEL}"
  fi
  if [[ "${SELFTEST_ROOT}" == /private/tmp/ignite-bundle-receipt-selftest.* ]]; then
    rm -rf "${SELFTEST_ROOT}"
  fi
}
trap cleanup EXIT INT TERM

MOCK_CJC="${SELFTEST_ROOT}/mock-cjc.sh"
MOCK_HAP="${SELFTEST_ROOT}/mock-hap.sh"

cat >"${MOCK_CJC}" <<'EOF'
#!/usr/bin/env bash
echo "Cangjie Compiler: selftest"
echo "Target: ${IGNITE_BUNDLE_MOCK_TARGET:-aarch64-apple-darwin}"
EOF
chmod +x "${MOCK_CJC}"

cat >"${MOCK_HAP}" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
action="${1:-}"
if [[ "${IGNITE_BUNDLE_MOCK_FAIL_ACTION:-}" == "${action}" ]]; then
  echo "MOCK_${action}_FAIL" >&2
  exit 31
fi
case "${action}" in
  bundle)
    grep -Fq 'jinguissl = { version = "0.7.7" }' cjpm.toml
    grep -Fq 'seajson = { version = "1.5.1" }' cjpm.toml
    grep -Fq 'lisi = { version = "0.1.14" }' cjpm.toml
    ;;
  build)
    grep -Fq 'import ignite.*' src/main.cj
    dependency_path="$(sed -n 's/.*ignite = { path = "\([^"]*\)" }.*/\1/p' cjpm.toml)"
    [[ -f "${dependency_path}/cjpm.toml" ]]
    [[ -d "${dependency_path}/src" ]]
    for required in \
      server_engine_legacy_closeout_diagnostics.cj \
      server_engine_legacy_runtime_concurrency_gates.cj \
      server_engine_legacy_default_flip_gates_01.cj \
      server_engine_legacy_default_flip_gates_02.cj \
      server_engine_legacy_default_path_gates_01.cj \
      server_engine_legacy_default_path_gates_02.cj \
      server_engine_legacy_default_path_gates_03.cj \
      server_engine_legacy_default_path_gates_04.cj; do
      [[ -f "${dependency_path}/src/${required}" ]]
    done
    ;;
  *) exit 32 ;;
esac
EOF
chmod +x "${MOCK_HAP}"

"${RUNNER}" --help >/dev/null

: >"${DIRTY_SENTINEL}"
set +e
IGNITE_BUNDLE_CJC_BIN="${MOCK_CJC}" \
IGNITE_BUNDLE_HAP_BIN="${MOCK_HAP}" \
  "${RUNNER}" --output-dir "${SELFTEST_ROOT}/dirty" >"${SELFTEST_ROOT}/dirty.log" 2>&1
DIRTY_EXIT="$?"
set -e
[[ "${DIRTY_EXIT}" -eq 2 ]]
grep -q 'worktree is not clean' "${SELFTEST_ROOT}/dirty.log"

set +e
IGNITE_BUNDLE_ALLOW_DIRTY=1 \
IGNITE_BUNDLE_MOCK_TARGET=x86_64-apple-darwin \
IGNITE_BUNDLE_CJC_BIN="${MOCK_CJC}" \
IGNITE_BUNDLE_HAP_BIN="${MOCK_HAP}" \
  "${RUNNER}" --output-dir "${SELFTEST_ROOT}/mismatch" >"${SELFTEST_ROOT}/mismatch.log" 2>&1
MISMATCH_EXIT="$?"
set -e
[[ "${MISMATCH_EXIT}" -eq 2 ]]
grep -q 'compiler target mismatch' "${SELFTEST_ROOT}/mismatch.log"

SUCCESS_DIR="${SELFTEST_ROOT}/success"
IGNITE_BUNDLE_ALLOW_DIRTY=1 \
IGNITE_BUNDLE_CJC_BIN="${MOCK_CJC}" \
IGNITE_BUNDLE_HAP_BIN="${MOCK_HAP}" \
  "${RUNNER}" --output-dir "${SUCCESS_DIR}"

[[ -f "${SUCCESS_DIR}/SELFTEST_COMPLETE" ]]
[[ ! -e "${SUCCESS_DIR}/COMPLETE" ]]
[[ -f "${SUCCESS_DIR}/ignite-0.8.17-source.tar.gz" ]]
[[ -f "${SUCCESS_DIR}/artifact.sha256" ]]
[[ -f "${SUCCESS_DIR}/checksums.sha256" ]]
grep -q '^status=BUNDLE_SELFTEST_PASS$' "${SUCCESS_DIR}/result.txt"
grep -q '^external_consumer_build=PASS$' "${SUCCESS_DIR}/result.txt"
grep -q '^center_upload=NOT_EXECUTED$' "${SUCCESS_DIR}/result.txt"
grep -q 'ignite-0.8.17/cjpm.toml' "${SUCCESS_DIR}/archive-members.txt"
! grep -Eq '/(manual|testdata|scripts|target|_helper|\.git)(/|$)' "${SUCCESS_DIR}/archive-members.txt"

CENTER_SUCCESS_DIR="${SELFTEST_ROOT}/center-success"
IGNITE_BUNDLE_ALLOW_DIRTY=1 \
IGNITE_BUNDLE_CJC_BIN="${MOCK_CJC}" \
IGNITE_BUNDLE_HAP_BIN="${MOCK_HAP}" \
  "${RUNNER}" --projection center --output-dir "${CENTER_SUCCESS_DIR}"

[[ -f "${CENTER_SUCCESS_DIR}/SELFTEST_COMPLETE" ]]
[[ -f "${CENTER_SUCCESS_DIR}/ignite-0.8.17-center-projection.tar.gz" ]]
[[ -f "${CENTER_SUCCESS_DIR}/include-paths.txt" ]]
[[ "$(tr '\n' ' ' <"${CENTER_SUCCESS_DIR}/include-paths.txt")" == "LICENSE README.md src " ]]
grep -q '^projection=center$' "${CENTER_SUCCESS_DIR}/result.txt"
grep -q '^center_manifest_dependency_closure=PASS$' "${CENTER_SUCCESS_DIR}/result.txt"
grep -q '^center_upload=NOT_EXECUTED$' "${CENTER_SUCCESS_DIR}/result.txt"
! grep -Eq '/(manual|testdata|scripts|target|_helper|\.git)(/|$)' "${CENTER_SUCCESS_DIR}/archive-members.txt"

FAILURE_DIR="${SELFTEST_ROOT}/failure"
set +e
IGNITE_BUNDLE_ALLOW_DIRTY=1 \
IGNITE_BUNDLE_MOCK_FAIL_ACTION=build \
IGNITE_BUNDLE_CJC_BIN="${MOCK_CJC}" \
IGNITE_BUNDLE_HAP_BIN="${MOCK_HAP}" \
  "${RUNNER}" --output-dir "${FAILURE_DIR}" >"${SELFTEST_ROOT}/failure.log" 2>&1
FAILURE_EXIT="$?"
set -e
[[ "${FAILURE_EXIT}" -eq 1 ]]
[[ -f "${FAILURE_DIR}/FAILED" ]]
[[ ! -e "${FAILURE_DIR}/COMPLETE" ]]
grep -q '^status=CONSUMER_BUILD_FAIL$' "${FAILURE_DIR}/result.txt"
grep -q 'MOCK_build_FAIL' "${FAILURE_DIR}/consumer-build.log"

echo "[bundle-receipt-selftest] PASS"
