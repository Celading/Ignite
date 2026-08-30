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
cycle="${out##*-}"
cycle="$((10#${cycle}))"
mkdir -p "${out}/stages/native-h1-small-heap/receipt" "${out}/stages/native-tls-pool/receipt"
echo "cycle=${cycle}" >"${IGNITE_LONG_WINDOW_MOCK_STARTED_FILE:-${out}/started.marker}"
sleep "${IGNITE_LONG_WINDOW_MOCK_SLEEP_SECONDS:-0}"
if [[ "${IGNITE_LONG_WINDOW_MOCK_FAIL_CYCLE:-0}" -eq "${cycle}" ]]; then
  echo FAILED >"${out}/FAILED"
  echo "status=FAILED" >"${out}/result.txt"
  exit "${IGNITE_LONG_WINDOW_MOCK_EXIT_CODE:-29}"
fi
growth=$(((cycle - 1) * ${IGNITE_LONG_WINDOW_MOCK_RSS_GROWTH_STEP:-1}))
printf '%s\n' \
  "heap=256mb requests=44 errors=0 rssAfterKiB=$((100+growth)) fdAfter=10 tcpAfter=1 threadAfter=4" \
  "heap=512mb requests=44 errors=0 rssAfterKiB=$((110+growth)) fdAfter=10 tcpAfter=1 threadAfter=4" \
  >"${out}/stages/native-h1-small-heap/receipt/summary.txt"
printf '%s\n' \
  "heap=256mb status=0 settledRssKiB=$((120+growth)) settledFd=10 settledTcp=0 settledThread=4" \
  "heap=512mb status=0 settledRssKiB=$((130+growth)) settledFd=10 settledTcp=0 settledThread=4" \
  >"${out}/stages/native-tls-pool/receipt/summary.txt"
echo COMPLETE >"${out}/COMPLETE"
echo 'status=COMPLETE' >"${out}/result.txt"
(
  cd "${out}"
  find . -type f ! -name portable-checksums.sha256 -print | LC_ALL=C sort | while IFS= read -r file; do shasum -a 256 "${file}"; done >portable-checksums.sha256
)
