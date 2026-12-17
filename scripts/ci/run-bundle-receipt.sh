#!/usr/bin/env bash
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PLATFORM_ID="macos-arm64"
EXPECTED_TARGET="aarch64-apple-darwin"
RUN_DIR=""
HAP_BIN="${IGNITE_BUNDLE_HAP_BIN:-hap}"
CJC_BIN="${IGNITE_BUNDLE_CJC_BIN:-cjc}"
GIT_BIN="${IGNITE_BUNDLE_GIT_BIN:-git}"
ALLOW_DIRTY="${IGNITE_BUNDLE_ALLOW_DIRTY:-0}"
OPENSSL_LIB="${IGNITE_BUNDLE_OPENSSL_LIB:-}"
PROJECTION="source"
TMP_ROOT="${IGNITE_BUNDLE_TMP_ROOT:-${TMPDIR:-/tmp}}"
TMP_ROOT="${TMP_ROOT%/}"

usage() {
  cat <<'EOF'
Usage: scripts/ci/run-bundle-receipt.sh [options]

Optional:
  --platform-id <id>       Receipt label (default: macos-arm64)
  --expected-target <id>   Exact native target (default: aarch64-apple-darwin)
  --output-dir <path>      New, non-existing result directory
  --openssl-lib <path>     Optional verified OpenSSL directory; enables bounded
                           HapCLI child environment repair
  --projection <mode>      source or center (default: source)
  -h, --help               Show this help

The runner accepts a clean Git checkpoint, requires the declared target to match
the native compiler target, exports it to an isolated directory,
normalizes the three known Preview Git dependencies to their center versions in
that copy only, asks HapCLI/CJPM to validate the package, creates a test-free source
archive, extracts it, and builds a minimal external consumer against the extracted
package. Source mode retains every non-test implementation file. Center mode
applies the tracked package include/exclude projection and requires the extracted
consumer build to prove that manifest's dependency closure.
It does not edit cjpm.toml, upload a package, query public indexing, install a
binary, sign an artifact, or certify another platform.
EOF
}

run_hap() {
  local action="$1"
  shift
  local args=("${action}" "$@")
  if [[ -n "${OPENSSL_LIB}" ]]; then
    args+=(--env-fix --openssl-lib "${OPENSSL_LIB}")
  fi
  "${HAP_BIN}" "${args[@]}"
}

fail_receipt() {
  local status="$1"
  local detail="$2"
  {
    echo "status=${status}"
    echo "detail=${detail}"
    echo "platform_id=${PLATFORM_ID}"
    echo "target=${EXPECTED_TARGET}"
  } >"${RUN_DIR}/result.txt"
  echo "FAILED" >"${RUN_DIR}/FAILED"
  echo "[bundle-receipt] FAILED: ${detail}; result: ${RUN_DIR}" >&2
  exit 1
}

checksum_file() {
  local path="$1"
  if command -v sha256sum >/dev/null 2>&1; then
    sha256sum "${path}"
  else
    shasum -a 256 "${path}"
  fi
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --platform-id) [[ "$#" -ge 2 ]] || exit 2; PLATFORM_ID="$2"; shift 2 ;;
    --expected-target) [[ "$#" -ge 2 ]] || exit 2; EXPECTED_TARGET="$2"; shift 2 ;;
    --output-dir) [[ "$#" -ge 2 ]] || exit 2; RUN_DIR="$2"; shift 2 ;;
    --openssl-lib) [[ "$#" -ge 2 ]] || exit 2; OPENSSL_LIB="$2"; shift 2 ;;
    --projection) [[ "$#" -ge 2 ]] || exit 2; PROJECTION="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[bundle-receipt] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

[[ "${PLATFORM_ID}" =~ ^[a-z0-9][a-z0-9._-]*$ ]] || { echo "[bundle-receipt] invalid platform id" >&2; exit 2; }
[[ "${EXPECTED_TARGET}" =~ ^[A-Za-z0-9][A-Za-z0-9._-]*$ ]] || { echo "[bundle-receipt] invalid target" >&2; exit 2; }
[[ "${ALLOW_DIRTY}" == "0" || "${ALLOW_DIRTY}" == "1" ]] || { echo "[bundle-receipt] IGNITE_BUNDLE_ALLOW_DIRTY must be 0 or 1" >&2; exit 2; }
[[ "${PROJECTION}" == "source" || "${PROJECTION}" == "center" ]] || { echo "[bundle-receipt] projection must be source or center" >&2; exit 2; }
command -v "${HAP_BIN}" >/dev/null 2>&1 || { echo "[bundle-receipt] HapCLI is unavailable: ${HAP_BIN}" >&2; exit 2; }
command -v "${CJC_BIN}" >/dev/null 2>&1 || { echo "[bundle-receipt] cjc is unavailable: ${CJC_BIN}" >&2; exit 2; }
command -v "${GIT_BIN}" >/dev/null 2>&1 || { echo "[bundle-receipt] git is unavailable: ${GIT_BIN}" >&2; exit 2; }
if [[ -n "${OPENSSL_LIB}" && ! -d "${OPENSSL_LIB}" ]]; then
  echo "[bundle-receipt] explicitly requested OpenSSL library directory is unavailable: ${OPENSSL_LIB}" >&2
  exit 2
fi

GIT_ROOT="$(${GIT_BIN} -C "${ROOT}" rev-parse --show-toplevel 2>/dev/null || true)"
[[ "${GIT_ROOT}" == "${ROOT}" ]] || { echo "[bundle-receipt] repository root mismatch" >&2; exit 2; }
GIT_STATUS="$(${GIT_BIN} -C "${ROOT}" status --porcelain --untracked-files=all 2>&1)"
if [[ -n "${GIT_STATUS}" && "${ALLOW_DIRTY}" != "1" ]]; then
  echo "[bundle-receipt] worktree is not clean; distributable receipts require one exact checkpoint" >&2
  exit 2
fi
if [[ "${ALLOW_DIRTY}" == "1" ]]; then
  echo "[bundle-receipt] dirty mode is self-test-only and cannot emit an accepted receipt" >&2
fi

CJC_VERSION="$(${CJC_BIN} -v 2>&1)"
ACTUAL_TARGET="$(printf '%s\n' "${CJC_VERSION}" | sed -n 's/^Target:[[:space:]]*//p' | head -n 1)"
[[ "${ACTUAL_TARGET}" == "${EXPECTED_TARGET}" ]] || {
  echo "[bundle-receipt] compiler target mismatch: expected=${EXPECTED_TARGET} actual=${ACTUAL_TARGET:-missing}" >&2
  exit 2
}
grep -Fq "[target.${EXPECTED_TARGET}]" "${ROOT}/cjpm.toml" || {
  echo "[bundle-receipt] expected target is not declared in cjpm.toml: ${EXPECTED_TARGET}" >&2
  exit 2
}

SHORT_SHA="$(${GIT_BIN} -C "${ROOT}" rev-parse --short=12 HEAD)"
if [[ -z "${RUN_DIR}" ]]; then
  RUN_DIR="${TMP_ROOT}/ignite-bundle-receipts/$(date -u +%Y%m%dT%H%M%SZ)-${PLATFORM_ID}-${SHORT_SHA}-$$"
fi
[[ ! -e "${RUN_DIR}" ]] || { echo "[bundle-receipt] refusing to reuse result directory: ${RUN_DIR}" >&2; exit 2; }
mkdir -p "$(dirname "${RUN_DIR}")"
mkdir "${RUN_DIR}"
mkdir "${RUN_DIR}/work"

SOURCE_DIR="${RUN_DIR}/work/source"
PACKAGE_PARENT="${RUN_DIR}/work/package"
EXTRACT_DIR="${RUN_DIR}/work/extracted"
CONSUMER_DIR="${RUN_DIR}/work/consumer"
mkdir "${SOURCE_DIR}" "${PACKAGE_PARENT}" "${EXTRACT_DIR}" "${CONSUMER_DIR}"

{
  echo "started_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "platform_id=${PLATFORM_ID}"
  echo "expected_target=${EXPECTED_TARGET}"
  echo "actual_target=${ACTUAL_TARGET}"
  echo "git_head=$(${GIT_BIN} -C "${ROOT}" rev-parse HEAD)"
  echo "git_branch=$(${GIT_BIN} -C "${ROOT}" branch --show-current)"
  echo "git_dirty_allowed=${ALLOW_DIRTY}"
  echo "projection=${PROJECTION}"
  echo "openssl_lib=${OPENSSL_LIB:-not-set}"
  if [[ -n "${OPENSSL_LIB}" ]]; then
    echo "hap_env_fix_enabled=1"
  else
    echo "hap_env_fix_enabled=0"
  fi
  echo "hap_bin=${HAP_BIN}"
  printf '%s\n' "${CJC_VERSION}"
} >"${RUN_DIR}/environment.txt"

${GIT_BIN} -C "${ROOT}" archive HEAD | tar -xf - -C "${SOURCE_DIR}"
ARCHIVE_PIPE=("${PIPESTATUS[@]}")
[[ "${ARCHIVE_PIPE[0]}" -eq 0 && "${ARCHIVE_PIPE[1]}" -eq 0 ]] || fail_receipt "SOURCE_EXPORT_FAIL" "git archive export failed"
if [[ "${ALLOW_DIRTY}" == "1" ]]; then
  cp "${ROOT}/cjpm.toml" "${SOURCE_DIR}/cjpm.toml"
fi

normalize_dependency() {
  local name="$1"
  local expected="$2"
  local replacement="$3"
  [[ "$(grep -Fxc "${expected}" "${SOURCE_DIR}/cjpm.toml")" -eq 1 ]] || fail_receipt "DEPENDENCY_NORMALIZATION_FAIL" "unexpected ${name} dependency shape"
  sed -i.bak "s|^${expected}$|${replacement}|" "${SOURCE_DIR}/cjpm.toml"
  rm -f "${SOURCE_DIR}/cjpm.toml.bak"
}

normalize_dependency "jinguissl" '  jinguissl = { git = "https://gitcode.com/cinyu/jinguiSSL.git" }' '  jinguissl = { version = "0.7.7" }'
normalize_dependency "seajson" '  seajson = { git = "https://gitcode.com/CjKu/SeaJson.git" }' '  seajson = { version = "1.5.1" }'
normalize_dependency "lisi" '  lisi = { git = "https://gitcode.com/cinyu/lisi.git", branch = "lio-j002-provider-contract-v1" }' '  lisi = { version = "0.1.14" }'

echo "[bundle-receipt] validating isolated center-shaped package"
(
  cd "${SOURCE_DIR}"
  run_hap bundle --project "${SOURCE_DIR}" --skip-lint
) >"${RUN_DIR}/bundle.log" 2>&1
BUNDLE_EXIT="$?"
[[ "${BUNDLE_EXIT}" -eq 0 ]] || fail_receipt "BUNDLE_VALIDATION_FAIL" "HapCLI/CJPM bundle validation failed"

VERSION="$(sed -n 's/^[[:space:]]*version[[:space:]]*=[[:space:]]*"\([^"]*\)".*/\1/p' "${SOURCE_DIR}/cjpm.toml" | head -n 1)"
[[ -n "${VERSION}" ]] || fail_receipt "SOURCE_ARCHIVE_FAIL" "package version is missing"
PACKAGE_NAME="ignite-${VERSION}"
PACKAGE_DIR="${PACKAGE_PARENT}/${PACKAGE_NAME}"
mkdir "${PACKAGE_DIR}"

if [[ "${PROJECTION}" == "source" ]]; then
  {
    echo "src/tests"
    (
      cd "${SOURCE_DIR}"
      find src -type f \( -name '*_test.cj' -o -name '*_internal_test.cj' \) -print
    )
  } | sort -u >"${RUN_DIR}/exclude-paths.txt"
  ARTIFACT_SUFFIX="source"
else
  awk '
    /^[[:space:]]*include[[:space:]]*=[[:space:]]*\[/ { in_include = 1 }
    in_include {
      rest = $0
      while (match(rest, /"[^"]+"/)) {
        print substr(rest, RSTART + 1, RLENGTH - 2)
        rest = substr(rest, RSTART + RLENGTH)
      }
      if ($0 ~ /\]/) { exit }
    }
  ' "${SOURCE_DIR}/cjpm.toml" | sort -u >"${RUN_DIR}/include-paths.txt"
  [[ "$(tr '\n' ' ' <"${RUN_DIR}/include-paths.txt")" == "LICENSE README.md src " ]] || fail_receipt "CENTER_PROJECTION_FAIL" "tracked include projection changed from the audited package shape"
  awk '
    /^[[:space:]]*exclude[[:space:]]*=[[:space:]]*\[/ { in_exclude = 1 }
    in_exclude {
      rest = $0
      while (match(rest, /"[^"]+"/)) {
        print substr(rest, RSTART + 1, RLENGTH - 2)
        rest = substr(rest, RSTART + RLENGTH)
      }
      if ($0 ~ /\]/) { exit }
    }
  ' "${SOURCE_DIR}/cjpm.toml" | sort -u >"${RUN_DIR}/exclude-paths.txt"
  [[ -s "${RUN_DIR}/exclude-paths.txt" ]] || fail_receipt "CENTER_PROJECTION_FAIL" "manifest exclude projection is empty or unreadable"
  ARTIFACT_SUFFIX="center-projection"
fi
(
  cd "${SOURCE_DIR}"
  tar -cf - -X "${RUN_DIR}/exclude-paths.txt" cjpm.toml README.md LICENSE src
) | tar -xf - -C "${PACKAGE_DIR}"
PACKAGE_PIPE=("${PIPESTATUS[@]}")
[[ "${PACKAGE_PIPE[0]}" -eq 0 && "${PACKAGE_PIPE[1]}" -eq 0 ]] || fail_receipt "SOURCE_ARCHIVE_FAIL" "package include/exclude projection failed"

ARTIFACT="${RUN_DIR}/${PACKAGE_NAME}-${ARTIFACT_SUFFIX}.tar.gz"
tar -czf "${ARTIFACT}" -C "${PACKAGE_PARENT}" "${PACKAGE_NAME}" || fail_receipt "SOURCE_ARCHIVE_FAIL" "tarball creation failed"
tar -tzf "${ARTIFACT}" >"${RUN_DIR}/archive-members.txt" || fail_receipt "SOURCE_ARCHIVE_FAIL" "tarball listing failed"
if grep -E '/(\.git|_helper|\.hapData|target|testdata|manual|scripts)(/|$)|/cjpm\.lock$|_test\.cj$|_internal_test\.cj$' "${RUN_DIR}/archive-members.txt" >/dev/null; then
  fail_receipt "SOURCE_ARCHIVE_POLICY_FAIL" "forbidden internal, helper, target, or test residue entered the archive"
fi
checksum_file "${ARTIFACT}" >"${RUN_DIR}/artifact.sha256" || fail_receipt "SOURCE_ARCHIVE_FAIL" "artifact checksum failed"

tar -xzf "${ARTIFACT}" -C "${EXTRACT_DIR}" || fail_receipt "CONSUMER_EXTRACT_FAIL" "artifact extraction failed"
EXTRACTED_PACKAGE="${EXTRACT_DIR}/${PACKAGE_NAME}"
[[ -f "${EXTRACTED_PACKAGE}/cjpm.toml" && -d "${EXTRACTED_PACKAGE}/src" ]] || fail_receipt "CONSUMER_EXTRACT_FAIL" "extracted package shape is incomplete"

mkdir "${CONSUMER_DIR}/src"
TARGET_CONFIG="${RUN_DIR}/target-config.toml"
awk -v target="${EXPECTED_TARGET}" '
  BEGIN {
    exact = "[target." target "]"
    prefix = "[target." target "."
    capture = 0
  }
  /^\[target\./ {
    if ($0 == exact || index($0, prefix) == 1) {
      capture = 1
    } else if (capture) {
      exit
    }
  }
  capture { print }
' "${SOURCE_DIR}/cjpm.toml" >"${TARGET_CONFIG}"
grep -Fq "[target.${EXPECTED_TARGET}]" "${TARGET_CONFIG}" || fail_receipt "CONSUMER_TARGET_PROJECTION_FAIL" "selected target configuration could not be projected"
{
  echo '[package]'
  echo '  cjc-version = "1.0.0"'
  echo '  name = "ignite_bundle_consumer"'
  echo '  version = "0.1.0"'
  echo '  output-type = "executable"'
  echo '  src-dir = "src"'
  echo
  echo '[dependencies]'
  printf '  ignite = { path = "%s" }\n' "${EXTRACTED_PACKAGE}"
  echo
  cat "${TARGET_CONFIG}"
} >"${CONSUMER_DIR}/cjpm.toml"
{
  echo 'package ignite_bundle_consumer'
  echo
  echo 'import ignite.*'
  echo
  echo 'main(): Unit {'
  echo '    let app = App()'
  echo '    app.get("/", { ctx =>'
  echo '        ctx.json(#"{"message":"bundle-consumer-ok"}"#)'
  echo '    })'
  echo '    println("ignite-bundle-consumer-ok")'
  echo '}'
} >"${CONSUMER_DIR}/src/main.cj"

echo "[bundle-receipt] building isolated external consumer"
(
  cd "${CONSUMER_DIR}"
  run_hap build --project "${CONSUMER_DIR}"
) >"${RUN_DIR}/consumer-build.log" 2>&1
CONSUMER_EXIT="$?"
[[ "${CONSUMER_EXIT}" -eq 0 ]] || fail_receipt "CONSUMER_BUILD_FAIL" "external consumer build failed"

if [[ "${ALLOW_DIRTY}" == "1" ]]; then
  STATUS="BUNDLE_SELFTEST_PASS"
  MARKER="SELFTEST_COMPLETE"
else
  STATUS="BUNDLE_ACCEPTANCE_PASS"
  MARKER="COMPLETE"
fi
{
  echo "finished_utc=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "status=${STATUS}"
  echo "platform_id=${PLATFORM_ID}"
  echo "target=${EXPECTED_TARGET}"
  echo "projection=${PROJECTION}"
  echo "git_head=$(${GIT_BIN} -C "${ROOT}" rev-parse HEAD)"
  echo "bundle_validation=PASS"
  echo "source_archive=PASS"
  echo "external_consumer_build=PASS"
  if [[ -n "${OPENSSL_LIB}" ]]; then
    echo "hap_child_env_repair=EXECUTED"
  else
    echo "hap_child_env_repair=NOT_REQUESTED"
  fi
  echo "artifact=${ARTIFACT}"
  if [[ "${PROJECTION}" == "center" ]]; then
    echo "center_manifest_dependency_closure=PASS"
  else
    echo "center_manifest_dependency_closure=NOT_PROVEN"
  fi
  echo "center_upload=NOT_EXECUTED"
  echo "public_index=NOT_QUERIED"
  echo "install_sign_device=NOT_EXECUTED"
} >"${RUN_DIR}/result.txt"

{
  checksum_file "${RUN_DIR}/environment.txt"
  checksum_file "${RUN_DIR}/bundle.log"
  if [[ -f "${RUN_DIR}/include-paths.txt" ]]; then
    checksum_file "${RUN_DIR}/include-paths.txt"
  fi
  checksum_file "${RUN_DIR}/archive-members.txt"
  checksum_file "${RUN_DIR}/artifact.sha256"
  checksum_file "${RUN_DIR}/consumer-build.log"
  checksum_file "${RUN_DIR}/result.txt"
} >"${RUN_DIR}/checksums.sha256" || fail_receipt "RECEIPT_INTEGRITY_FAIL" "receipt checksum generation failed"

echo "${MARKER}" >"${RUN_DIR}/${MARKER}"
echo "[bundle-receipt] ${MARKER}; result: ${RUN_DIR}"
