#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
PROBE="${ROOT}/scripts/ci/probe-linux-effective-memory.sh"
TMP_ROOT="$(mktemp -d /tmp/ignite-hq0971-memory-preflight-test.XXXXXX)"

cleanup() {
  case "${TMP_ROOT}" in /tmp/ignite-hq0971-memory-preflight-test.*) rm -rf "${TMP_ROOT}" ;; esac
}
trap cleanup EXIT
fail() { echo "[effective-memory-preflight-test] FAILED: $*" >&2; exit 1; }
field() {
  local file="$1" key="$2"
  awk -F= -v key="${key}" '$1 == key { sub(/^[^=]*=/, ""); print; found=1; exit } END { if (!found) exit 1 }' "${file}"
}
make_level() {
  local path="$1" max="$2" current="$3"
  mkdir -p "${path}"
  printf '%s\n' "${max}" >"${path}/memory.max"
  printf '%s\n' "${current}" >"${path}/memory.current"
}
run_case() {
  local name="$1" expected_rc="$2" expected_status="$3" expected_predicate="$4"
  shift 4
  local output="${TMP_ROOT}/${name}.txt" rc
  set +e
  bash "${PROBE}" --output "${output}" --test-mode \
    --test-host-total-mib 16384 --test-host-available-mib 12288 "$@"
  rc=$?
  set -e
  [[ "${rc}" -eq "${expected_rc}" ]] || fail "${name}: rc=${rc}, expected=${expected_rc}"
  [[ "$(field "${output}" status)" == "${expected_status}" ]] || fail "${name}: status mismatch"
  [[ "$(field "${output}" first_failed_predicate)" == "${expected_predicate}" ]] || fail "${name}: predicate mismatch"
  [[ "$(field "${output}" minimum_assigned_memory_mib)" == 8192 ]] || fail "${name}: assigned threshold drifted"
  [[ "$(field "${output}" minimum_available_memory_mib)" == 6144 ]] || fail "${name}: available threshold drifted"
  echo "[effective-memory-preflight-test] PASS ${name} status=${expected_status} predicate=${expected_predicate}"
}

pass_root="${TMP_ROOT}/pass-cgroup"
make_level "${pass_root}" 17179869184 1073741824
run_case pass 0 PASS none --cgroup-root "${pass_root}" --cgroup-path "${pass_root}"
[[ "$(field "${TMP_ROOT}/pass.txt" effective_assigned_memory_mib)" == 16384 ]] || fail 'pass: assigned truth mismatch'
[[ "$(field "${TMP_ROOT}/pass.txt" effective_available_memory_mib)" == 12288 ]] || fail 'pass: available truth mismatch'

nested_root="${TMP_ROOT}/nested-cgroup"
make_level "${nested_root}" 12884901888 1073741824
make_level "${nested_root}/tenant" max 536870912
run_case nested-pass 0 PASS none --cgroup-root "${nested_root}" --cgroup-path "${nested_root}/tenant"
[[ "$(field "${TMP_ROOT}/nested-pass.txt" cgroup_ancestor_count)" == 2 ]] || fail 'nested-pass: ancestor trace incomplete'

low_root="${TMP_ROOT}/low-cgroup"
make_level "${low_root}" 17179869184 12884901888
run_case below-available 42 REFUSED effective_available_memory_minimum --cgroup-root "${low_root}" --cgroup-path "${low_root}"
[[ "$(field "${TMP_ROOT}/below-available.txt" failure_reason)" == available-memory ]] || fail 'below-available: reason mismatch'
grep -Fq 'predicate_006_decision=PASS' "${TMP_ROOT}/below-available.txt" || fail 'below-available: prior predicate proof missing'

missing_root="${TMP_ROOT}/missing-current"
mkdir -p "${missing_root}"
printf 'max\n' >"${missing_root}/memory.max"
run_case missing-current 42 REFUSED cgroup_memory_current_readable --cgroup-root "${missing_root}" --cgroup-path "${missing_root}"

bad_max_root="${TMP_ROOT}/bad-max"
make_level "${bad_max_root}" malformed 1
run_case malformed-max 42 REFUSED cgroup_memory_max_shape --cgroup-root "${bad_max_root}" --cgroup-path "${bad_max_root}"

inconsistent_root="${TMP_ROOT}/inconsistent"
make_level "${inconsistent_root}" 1024 2048
run_case inconsistent-accounting 42 REFUSED cgroup_memory_accounting_order --cgroup-root "${inconsistent_root}" --cgroup-path "${inconsistent_root}"

outside_root="${TMP_ROOT}/outside"
make_level "${outside_root}" max 1
run_case outside-boundary 42 REFUSED cgroup_path_boundary --cgroup-root "${pass_root}" --cgroup-path "${outside_root}"

echo '[effective-memory-preflight-test] PASS all cases'
