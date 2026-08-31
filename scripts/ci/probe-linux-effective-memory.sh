#!/usr/bin/env bash
set -euo pipefail

OUTPUT=""
MEMINFO=/proc/meminfo
PROC_SELF_CGROUP=/proc/self/cgroup
CGROUP_ROOT=/sys/fs/cgroup
CGROUP_PATH=""
MIN_ASSIGNED_MIB=8192
MIN_AVAILABLE_MIB=6144
TEST_MODE=0
TEST_HOST_TOTAL_MIB=""
TEST_HOST_AVAILABLE_MIB=""
PREDICATE_COUNT=0
LEDGER_TMP=""

usage() {
  cat <<'USAGE'
Usage: probe-linux-effective-memory.sh --output <new-file> [options]

Options:
  --cgroup-root <dir>          cgroup-v2 root (default /sys/fs/cgroup)
  --cgroup-path <dir>          explicit starting cgroup; otherwise derive it
                               from /proc/self/cgroup
  --meminfo <file>             host memory source (default /proc/meminfo)
  --proc-self-cgroup <file>    membership source (default /proc/self/cgroup)
  --min-assigned-mib <n>       unchanged start threshold (default 8192)
  --min-available-mib <n>      unchanged start threshold (default 6144)

Test-only options require --test-mode and never affect production callers:
  --test-host-total-mib <n>
  --test-host-available-mib <n>

The output is an append-only predicate ledger. PASS exits 0; a fully recorded
REFUSED result exits 42. No host state is mutated.
USAGE
}

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output) [[ "$#" -ge 2 ]] || exit 2; OUTPUT="$2"; shift 2 ;;
    --cgroup-root) [[ "$#" -ge 2 ]] || exit 2; CGROUP_ROOT="$2"; shift 2 ;;
    --cgroup-path) [[ "$#" -ge 2 ]] || exit 2; CGROUP_PATH="$2"; shift 2 ;;
    --meminfo) [[ "$#" -ge 2 ]] || exit 2; MEMINFO="$2"; shift 2 ;;
    --proc-self-cgroup) [[ "$#" -ge 2 ]] || exit 2; PROC_SELF_CGROUP="$2"; shift 2 ;;
    --min-assigned-mib) [[ "$#" -ge 2 ]] || exit 2; MIN_ASSIGNED_MIB="$2"; shift 2 ;;
    --min-available-mib) [[ "$#" -ge 2 ]] || exit 2; MIN_AVAILABLE_MIB="$2"; shift 2 ;;
    --test-mode) TEST_MODE=1; shift ;;
    --test-host-total-mib) [[ "$#" -ge 2 ]] || exit 2; TEST_HOST_TOTAL_MIB="$2"; shift 2 ;;
    --test-host-available-mib) [[ "$#" -ge 2 ]] || exit 2; TEST_HOST_AVAILABLE_MIB="$2"; shift 2 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "[effective-memory-probe] unknown option: $1" >&2; usage >&2; exit 2 ;;
  esac
done

is_uint() { [[ "${1:-}" =~ ^[0-9]+$ ]]; }
canonical_path() {
  if command -v realpath >/dev/null 2>&1; then
    realpath "$1"
  elif readlink -f "$1" >/dev/null 2>&1; then
    readlink -f "$1"
  else
    (cd -P "$(dirname "$1")" && printf '%s/%s\n' "$PWD" "$(basename "$1")")
  fi
}
safe_value() {
  local value="${1:-unavailable}"
  value="${value//$'\n'/ }"
  value="${value//$'\r'/ }"
  printf '%s\n' "${value}"
}
append_predicate() {
  local name="$1" decision="$2" observed="$3" threshold="$4" index
  PREDICATE_COUNT=$((PREDICATE_COUNT + 1))
  printf -v index '%03d' "${PREDICATE_COUNT}"
  {
    printf 'predicate_%s_name=%s\n' "${index}" "$(safe_value "${name}")"
    printf 'predicate_%s_decision=%s\n' "${index}" "${decision}"
    printf 'predicate_%s_observed=%s\n' "${index}" "$(safe_value "${observed}")"
    printf 'predicate_%s_threshold=%s\n' "${index}" "$(safe_value "${threshold}")"
  } >>"${LEDGER_TMP}"
}
finish() {
  local status="$1" reason="$2" first_failed="$3" exit_code="$4"
  {
    echo "predicate_count=${PREDICATE_COUNT}"
    echo "first_failed_predicate=${first_failed}"
    echo "failure_reason=${reason}"
    echo "status=${status}"
  } >>"${LEDGER_TMP}"
  mv "${LEDGER_TMP}" "${OUTPUT}"
  exit "${exit_code}"
}
pass_predicate() { append_predicate "$1" PASS "$2" "$3"; }
refuse_predicate() {
  append_predicate "$1" REFUSED "$3" "$4"
  finish REFUSED "$2" "$1" 42
}

[[ -n "${OUTPUT}" && ! -e "${OUTPUT}" && -d "$(dirname "${OUTPUT}")" ]] || {
  echo '[effective-memory-probe] --output must name a new file in an existing directory' >&2
  exit 2
}
is_uint "${MIN_ASSIGNED_MIB}" && is_uint "${MIN_AVAILABLE_MIB}" || exit 2
[[ "${MIN_ASSIGNED_MIB}" -gt 0 && "${MIN_AVAILABLE_MIB}" -gt 0 ]] || exit 2
if [[ -n "${TEST_HOST_TOTAL_MIB}${TEST_HOST_AVAILABLE_MIB}" && "${TEST_MODE}" != 1 ]]; then
  echo '[effective-memory-probe] test host values require --test-mode' >&2
  exit 2
fi

LEDGER_TMP="${OUTPUT}.tmp.$$"
trap 'rm -f "${LEDGER_TMP:-}"' EXIT
{
  echo 'receipt_schema=ignite-linux-effective-memory-preflight-v1'
  echo 'probe_mutates_host=false'
  echo "test_mode=${TEST_MODE}"
  echo "minimum_assigned_memory_mib=${MIN_ASSIGNED_MIB}"
  echo "minimum_available_memory_mib=${MIN_AVAILABLE_MIB}"
} >"${LEDGER_TMP}"

host_total="${TEST_HOST_TOTAL_MIB}"
host_available="${TEST_HOST_AVAILABLE_MIB}"
if [[ "${TEST_MODE}" == 1 && -n "${host_total}" && -n "${host_available}" ]]; then
  pass_predicate host_meminfo_readable synthetic test-mode
else
  [[ -r "${MEMINFO}" ]] || refuse_predicate host_meminfo_readable host-meminfo-unreadable "${MEMINFO}" readable
  pass_predicate host_meminfo_readable "${MEMINFO}" readable
  host_total="$(awk '/^MemTotal:/ { print int($2 / 1024); found=1; exit } END { if (!found) exit 1 }' "${MEMINFO}" 2>/dev/null || true)"
  host_available="$(awk '/^MemAvailable:/ { print int($2 / 1024); found=1; exit } END { if (!found) exit 1 }' "${MEMINFO}" 2>/dev/null || true)"
fi
if ! is_uint "${host_total}" || ! is_uint "${host_available}"; then
  refuse_predicate host_memory_value_shape host-memory-values-invalid "total=${host_total:-missing},available=${host_available:-missing}" unsigned-mib
fi
pass_predicate host_memory_value_shape "total=${host_total},available=${host_available}" unsigned-mib
{
  echo "host_total_memory_mib=${host_total}"
  echo "host_available_memory_mib=${host_available}"
} >>"${LEDGER_TMP}"

root_real="$(canonical_path "${CGROUP_ROOT}" 2>/dev/null || true)"
[[ -n "${root_real}" && -d "${root_real}" ]] || refuse_predicate cgroup_root_directory cgroup-root-missing "${CGROUP_ROOT}" existing-directory
pass_predicate cgroup_root_directory "${root_real}" existing-directory

if [[ -z "${CGROUP_PATH}" ]]; then
  [[ -r "${PROC_SELF_CGROUP}" ]] || refuse_predicate cgroup_membership_readable cgroup-membership-unreadable "${PROC_SELF_CGROUP}" readable
  pass_predicate cgroup_membership_readable "${PROC_SELF_CGROUP}" readable
  relative="$(awk -F: '$1 == "0" { print $3; found=1; exit } END { if (!found) exit 1 }' "${PROC_SELF_CGROUP}" 2>/dev/null || true)"
  [[ "${relative}" == /* ]] || refuse_predicate cgroup_membership_shape cgroup-membership-invalid "${relative:-missing}" absolute-cgroup-v2-path
  pass_predicate cgroup_membership_shape "${relative}" absolute-cgroup-v2-path
  if [[ "${relative}" == / ]]; then CGROUP_PATH="${root_real}"; else CGROUP_PATH="${root_real}${relative}"; fi
fi

path_real="$(canonical_path "${CGROUP_PATH}" 2>/dev/null || true)"
case "${path_real}" in
  "${root_real}"|"${root_real}"/*) ;;
  *) refuse_predicate cgroup_path_boundary cgroup-path-outside-root "${path_real:-unresolvable}" "${root_real}" ;;
esac
[[ -d "${path_real}" ]] || refuse_predicate cgroup_memory_path_directory cgroup-memory-path-missing "${path_real}" existing-directory
pass_predicate cgroup_memory_path_directory "${path_real}" existing-directory

effective_assigned="${host_total}"
effective_available="${host_available}"
cgroup_assigned=unlimited
cgroup_remaining=unlimited
trace=""
path="${path_real}"
ancestor_count=0
while :; do
  ancestor_count=$((ancestor_count + 1))
  [[ -r "${path}/memory.current" ]] || refuse_predicate cgroup_memory_current_readable cgroup-memory-current-unreadable "${path}/memory.current" readable
  current="$(sed -n '1p' "${path}/memory.current" 2>/dev/null || true)"
  pass_predicate cgroup_memory_current_readable "${path}/memory.current" readable
  is_uint "${current}" || refuse_predicate cgroup_memory_current_shape cgroup-memory-current-invalid "path=${path},value=${current:-missing}" unsigned-bytes
  pass_predicate cgroup_memory_current_shape "path=${path},value=${current}" unsigned-bytes

  [[ -r "${path}/memory.max" ]] || refuse_predicate cgroup_memory_max_readable cgroup-memory-max-unreadable "${path}/memory.max" readable
  max="$(sed -n '1p' "${path}/memory.max" 2>/dev/null || true)"
  pass_predicate cgroup_memory_max_readable "${path}/memory.max" readable
  if [[ "${max}" != max ]] && ! is_uint "${max}"; then
    refuse_predicate cgroup_memory_max_shape cgroup-memory-max-invalid "path=${path},value=${max:-missing}" 'max-or-unsigned-bytes'
  fi
  pass_predicate cgroup_memory_max_shape "path=${path},value=${max}" 'max-or-unsigned-bytes'
  if [[ "${max}" != max && "${max}" -lt "${current}" ]]; then
    refuse_predicate cgroup_memory_accounting_order cgroup-memory-accounting-inconsistent "path=${path},max=${max},current=${current}" 'max>=current'
  fi
  pass_predicate cgroup_memory_accounting_order "path=${path},max=${max},current=${current}" 'max>=current-or-unlimited'
  trace+="${path}:max=${max},current=${current};"
  if [[ "${max}" != max ]]; then
    assigned=$((max / 1048576))
    remaining=$(((max - current) / 1048576))
    if [[ "${cgroup_assigned}" == unlimited || "${assigned}" -lt "${cgroup_assigned}" ]]; then cgroup_assigned="${assigned}"; fi
    if [[ "${cgroup_remaining}" == unlimited || "${remaining}" -lt "${cgroup_remaining}" ]]; then cgroup_remaining="${remaining}"; fi
    [[ "${assigned}" -lt "${effective_assigned}" ]] && effective_assigned="${assigned}"
    [[ "${remaining}" -lt "${effective_available}" ]] && effective_available="${remaining}"
  fi
  [[ "${path}" == "${root_real}" ]] && break
  next="$(dirname "${path}")"
  case "${next}" in "${root_real}"|"${root_real}"/*) ;; *) refuse_predicate cgroup_parent_boundary cgroup-parent-path-invalid "${next}" "${root_real}" ;; esac
  [[ "${next}" != "${path}" ]] || refuse_predicate cgroup_parent_progress cgroup-parent-path-invalid "${path}" strict-parent
  path="${next}"
done

{
  echo "cgroup_ancestor_count=${ancestor_count}"
  echo "cgroup_assigned_memory_mib=${cgroup_assigned}"
  echo "cgroup_remaining_memory_mib=${cgroup_remaining}"
  echo "cgroup_memory_limit_trace=$(safe_value "${trace}")"
  echo "effective_assigned_memory_mib=${effective_assigned}"
  echo "effective_available_memory_mib=${effective_available}"
} >>"${LEDGER_TMP}"

if [[ "${effective_assigned}" -lt "${MIN_ASSIGNED_MIB}" ]]; then
  refuse_predicate effective_assigned_memory_minimum assigned-memory "${effective_assigned}" ">=${MIN_ASSIGNED_MIB}MiB"
fi
pass_predicate effective_assigned_memory_minimum "${effective_assigned}" ">=${MIN_ASSIGNED_MIB}MiB"
if [[ "${effective_available}" -lt "${MIN_AVAILABLE_MIB}" ]]; then
  refuse_predicate effective_available_memory_minimum available-memory "${effective_available}" ">=${MIN_AVAILABLE_MIB}MiB"
fi
pass_predicate effective_available_memory_minimum "${effective_available}" ">=${MIN_AVAILABLE_MIB}MiB"
finish PASS none none 0
