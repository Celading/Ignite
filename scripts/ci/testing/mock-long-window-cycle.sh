#!/usr/bin/env bash
set -euo pipefail

out=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --output-dir) out="$2"; shift 2 ;;
    --skip-compile) shift ;;
    *) exit 2 ;;
  esac
done
[[ -n "${out}" ]] || exit 2
sleep_pid=""
cleanup_sleep() {
  if [[ -n "${sleep_pid}" ]]; then
    kill "${sleep_pid}" 2>/dev/null || true
    wait "${sleep_pid}" 2>/dev/null || true
  fi
}
trap cleanup_sleep EXIT TERM INT HUP
cycle="${out##*-}"
cycle="$((10#${cycle}))"
mkdir -p "${out}/stages/native-h1-small-heap/receipt" "${out}/stages/native-tls-pool/receipt"
echo "cycle=${cycle}" >"${IGNITE_LONG_WINDOW_MOCK_STARTED_FILE:-${out}/started.marker}"
if [[ -n "${IGNITE_LONG_WINDOW_MOCK_PID_FILE:-}" ]]; then
  printf '%s\n' "$$" >"${IGNITE_LONG_WINDOW_MOCK_PID_FILE}"
fi
{
  echo "skip_compile=${IGNITE_STABILITY_SKIP_COMPILE:-unset}"
  echo "cjpm_bin=${IGNITE_STABILITY_CJPM_BIN:-unset}"
  echo "tls_cjpm_bin=${IGNITE_NATIVE_TLS_POOL_CJPM_BIN:-unset}"
  echo "sample_run_prebuilt=${IGNITE_SAMPLE_RUN_PREBUILT:-unset}"
  echo "sample_skip_build=${IGNITE_SAMPLE_SKIP_BUILD:-unset}"
  echo "sample_compile_only=${IGNITE_SAMPLE_COMPILE_ONLY:-unset}"
  echo "sample_cjpm_bin=${IGNITE_SAMPLE_CJPM_BIN:-unset}"
  echo "sample_cjc_bin=${IGNITE_SAMPLE_CJC_BIN:-unset}"
  echo "h1_server_bin=${IGNITE_HQ0856_SERVER_BIN:-unset}"
  echo "tmpdir=${TMPDIR:-unset}"
  echo "path=${PATH:-unset}"
  echo "h1_rounds=${IGNITE_HQ0856_ROUNDS:-unset}"
  echo "h1_warmup_rounds=${IGNITE_HQ0856_WARMUP_ROUNDS:-unset}"
  echo "h1_stable_windows=${IGNITE_HQ0856_WARMUP_STABLE_WINDOWS:-unset}"
  echo "h1_max_windows=${IGNITE_HQ0856_WARMUP_MAX_WINDOWS:-unset}"
  echo "h1_thread_settle_allowance=${IGNITE_HQ0856_THREAD_SETTLE_ALLOWANCE:-unset}"
  echo "h1_thread_stable_samples=${IGNITE_HQ0856_THREAD_STABLE_SAMPLES:-unset}"
  echo "h1_thread_max_attempts=${IGNITE_HQ0856_THREAD_MAX_ATTEMPTS:-unset}"
  echo "h1_thread_sample_interval_seconds=${IGNITE_HQ0856_THREAD_SAMPLE_INTERVAL_SECONDS:-unset}"
  echo "h1_thread_identity_diagnostic=${IGNITE_HQ0856_THREAD_IDENTITY_DIAGNOSTIC:-unset}"
  echo "h1_heap_profile=${IGNITE_HQ0856_HEAP_PROFILE:-unset}"
  echo "tls_turns=${IGNITE_NATIVE_TLS_POOL_TURNS:-unset}"
  echo "tls_thread_settle_allowance=${IGNITE_NATIVE_TLS_POOL_THREAD_SETTLE_ALLOWANCE:-unset}"
} >"${out}/contract.env"
sleep "${IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS:-0}" &
sleep_pid="$!"
wait "${sleep_pid}"
sleep_pid=""
if [[ "${IGNITE_LONG_WINDOW_MOCK_FAIL_CYCLE:-0}" -eq "${cycle}" ]]; then
  echo FAILED >"${out}/FAILED"
  echo "status=FAILED" >"${out}/result.txt"
  exit "${IGNITE_LONG_WINDOW_MOCK_EXIT_CODE:-29}"
fi
growth=$(((cycle - 1) * ${IGNITE_LONG_WINDOW_MOCK_RSS_GROWTH_STEP:-1}))
h1_requests=220
if [[ "${IGNITE_LONG_WINDOW_MOCK_WEAKEN_WORKLOAD:-0}" == 1 ]]; then
  h1_requests=219
fi
printf '%s\n' \
  "heap=256mb requests=${h1_requests} errors=0 warmupRoundsPerWindow=20 warmupWindows=2 warmupStableWindows=2 warmupMaxWindows=4 requestRoundShape=hold2+poll8+large1 threadSettleAllowance=1 rssAfterKiB=$((100+growth)) fdAfter=10 tcpAfter=1 threadAfter=4" \
  "heap=512mb requests=${h1_requests} errors=0 warmupRoundsPerWindow=20 warmupWindows=4 warmupStableWindows=2 warmupMaxWindows=4 requestRoundShape=hold2+poll8+large1 threadSettleAllowance=1 rssAfterKiB=$((110+growth)) fdAfter=10 tcpAfter=1 threadAfter=4" \
  >"${out}/stages/native-h1-small-heap/receipt/summary.txt"
printf '%s\n' \
  "heap=256mb status=0 turnsPerProtocol=128 threadSettleAllowance=1 settledRssKiB=$((120+growth)) settledFd=10 settledTcp=0 settledThread=4" \
  "heap=512mb status=0 turnsPerProtocol=128 threadSettleAllowance=1 settledRssKiB=$((130+growth)) settledFd=10 settledTcp=0 settledThread=4" \
  >"${out}/stages/native-tls-pool/receipt/summary.txt"
if [[ "${IGNITE_LONG_WINDOW_MOCK_BAD_RESOURCE_SHAPE:-0}" == 1 ]]; then
  : >"${out}/stages/native-tls-pool/receipt/summary.txt"
fi
if [[ "${IGNITE_LONG_WINDOW_MOCK_MISSING_COMPLETE:-0}" != 1 ]]; then
  echo COMPLETE >"${out}/COMPLETE"
fi
printf '%s\n' \
  'status=COMPLETE' \
  'stages_total=4' \
  'stages_passed=4' \
  'first_failure=none' \
  >"${out}/result.txt"
(
  cd "${out}"
  find . -type f ! -name portable-checksums.sha256 -print | LC_ALL=C sort | while IFS= read -r file; do
    if command -v sha256sum >/dev/null 2>&1; then sha256sum "${file}"; else shasum -a 256 "${file}"; fi
  done >portable-checksums.sha256
)
if [[ "${IGNITE_LONG_WINDOW_MOCK_CORRUPT_CHECKSUM:-0}" == 1 ]]; then
  echo corrupted >>"${out}/result.txt"
fi
if [[ "${IGNITE_LONG_WINDOW_MOCK_LEAVE_DESCENDANT:-0}" == 1 ]]; then
  sleep "${IGNITE_LONG_WINDOW_MOCK_DESCENDANT_SLEEP_SECONDS:-60}" &
  printf '%s\n' "$!" >"${IGNITE_LONG_WINDOW_MOCK_DESCENDANT_PID_FILE:-${out}/descendant.pid}"
fi
