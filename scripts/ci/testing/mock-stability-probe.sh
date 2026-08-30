#!/usr/bin/env bash
set -euo pipefail

stage="${1:-}"
[[ "${stage}" == "native-h1-small-heap" || "${stage}" == "native-tls-pool" ]] || exit 2

if [[ "${IGNITE_STABILITY_MOCK_FAIL_STAGE:-}" == "${stage}" ]]; then
  echo "MOCK_STABILITY_FAILURE stage=${stage}" >&2
  exit "${IGNITE_STABILITY_MOCK_EXIT_CODE:-29}"
fi

if [[ "${stage}" == "native-h1-small-heap" ]]; then
  out="${IGNITE_HQ0856_OUT:?}"
  mkdir -p "${out}"
  printf '%s\n' \
    'heap=256mb requests=44 errors=0 rssBeforeKiB=100 rssPeakKiB=120 rssAfterKiB=105 fdBefore=10 fdAfter=10 tcpBefore=1 tcpAfter=1 threadBefore=4 threadPeak=6 threadAfter=4' \
    'heap=512mb requests=44 errors=0 rssBeforeKiB=100 rssPeakKiB=125 rssAfterKiB=106 fdBefore=10 fdAfter=10 tcpBefore=1 tcpAfter=1 threadBefore=4 threadPeak=6 threadAfter=4' \
    >"${out}/summary.txt"
else
  out="${IGNITE_NATIVE_TLS_POOL_OUT:?}"
  mkdir -p "${out}"
  printf '%s\n' \
    'heap=256mb status=0 turnsPerProtocol=8 metricScope=ignite.client baselineRssKiB=100 peakRssKiB=130 settledRssKiB=110 baselineFd=10 peakFd=14 settledFd=10 baselineTcp=0 peakTcp=2 settledTcp=0 baselineThread=4 peakThread=7 settledThread=4' \
    'heap=512mb status=0 turnsPerProtocol=8 metricScope=ignite.client baselineRssKiB=100 peakRssKiB=132 settledRssKiB=111 baselineFd=10 peakFd=14 settledFd=10 baselineTcp=0 peakTcp=2 settledTcp=0 baselineThread=4 peakThread=7 settledThread=4' \
    >"${out}/summary.txt"
fi

echo "MOCK_STABILITY_PASS stage=${stage}"
