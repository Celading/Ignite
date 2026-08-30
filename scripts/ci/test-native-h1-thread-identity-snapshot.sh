#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
HELPER="${ROOT}/manual/samples/native_h1_small_heap_hardening/thread_identity.sh"
TMP_ROOT="$(mktemp -d "${TMPDIR:-/tmp}/ignite-h1-thread-identity-selftest.XXXXXX")"
trap 'rm -rf "${TMP_ROOT}"' EXIT INT TERM

# shellcheck source=/dev/null
source "${HELPER}"

cat >"${TMP_ROOT}/before.sample" <<'EOF'
Call graph:
    89 Thread_100   DispatchQueue_1: com.apple.main-thread  (serial)
    89 Thread_101: gc-pool-t1
    89 Thread_102: schmon
    89 Thread_103: schd-worker
EOF
cat >"${TMP_ROOT}/after.sample" <<'EOF'
Call graph:
    89 Thread_100   DispatchQueue_1: com.apple.main-thread  (serial)
    89 Thread_101: gc-pool-t1
    89 Thread_102: schmon
    89 Thread_103: schd-worker
    89 Thread_104: schd-worker
EOF

hq0856_normalize_darwin_thread_sample "${TMP_ROOT}/before.sample" readiness \
  "${TMP_ROOT}/before.tsv"
hq0856_normalize_darwin_thread_sample "${TMP_ROOT}/after.sample" warmup \
  "${TMP_ROOT}/after.tsv"
[[ "$(awk 'END { print NR - 1 }' "${TMP_ROOT}/before.tsv")" -eq 4 ]]
grep -Fq $'readiness\tThread_100\tsampled\tDispatchQueue_1: com.apple.main-thread\tapplication-main' \
  "${TMP_ROOT}/before.tsv"
grep -Fq $'readiness\tThread_101\tsampled\tgc-pool-t1\tcangjie-runtime' \
  "${TMP_ROOT}/before.tsv"

hq0856_diff_thread_identity_snapshots readiness warmup \
  "${TMP_ROOT}/before.tsv" "${TMP_ROOT}/after.tsv" "${TMP_ROOT}/diff.tsv"
[[ "$(awk 'END { print NR - 1 }' "${TMP_ROOT}/diff.tsv")" -eq 1 ]]
grep -Fq $'readiness\twarmup\tadded\tThread_104\tsampled\tschd-worker\tcangjie-runtime' \
  "${TMP_ROOT}/diff.tsv"

printf '%s\n' 'Call graph without a parseable thread row' >"${TMP_ROOT}/malformed.sample"
set +e
hq0856_normalize_darwin_thread_sample "${TMP_ROOT}/malformed.sample" malformed \
  "${TMP_ROOT}/malformed.tsv"
malformed_exit="$?"
set -e
[[ "${malformed_exit}" -ne 0 ]]
[[ "$(awk 'END { print NR + 0 }' "${TMP_ROOT}/malformed.tsv")" -eq 1 ]]

[[ "$(hq0856_thread_owner schd-worker)" == "cangjie-runtime" ]]
[[ "$(hq0856_thread_owner app-worker)" == "unknown" ]]

assert_probe_policy_rejected() {
  local expected="$1"
  shift
  local log="${TMP_ROOT}/${expected}.log"
  set +e
  env "$@" bash "${ROOT}/manual/samples/native_h1_small_heap_hardening/probe.sh" \
    >"${log}" 2>&1
  local exit_code="$?"
  set -e
  [[ "${exit_code}" -eq 2 ]]
  grep -Fq "${expected}" "${log}"
}

assert_probe_policy_rejected 'THREAD_IDENTITY_DIAGNOSTIC must be 0 or 1' \
  IGNITE_HQ0856_THREAD_IDENTITY_DIAGNOSTIC=invalid
assert_probe_policy_rejected 'HEAP_PROFILE must be both, 256mb or 512mb' \
  IGNITE_HQ0856_HEAP_PROFILE=invalid

echo '[native-h1-thread-identity-selftest] PASS Darwin normalization, malformed fail-closed, owner classification, set diff and policy validation'
