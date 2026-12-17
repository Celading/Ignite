#!/usr/bin/env bash
set -euo pipefail

CJPM_BIN=""
CJC_BIN=""
SAMPLE_BIN=""
while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --cjpm) CJPM_BIN="$2"; shift 2 ;;
    --cjc) CJC_BIN="$2"; shift 2 ;;
    --sample-bin) SAMPLE_BIN="$2"; shift 2 ;;
    *) exit 2 ;;
  esac
done
[[ -x "${CJPM_BIN}" && -x "${CJC_BIN}" && -n "${SAMPLE_BIN}" ]] || exit 2
"${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color src/tests
mkdir -p "$(dirname "${SAMPLE_BIN}")"
printf '#!/bin/sh\nexit 0\n' >"${SAMPLE_BIN}"
chmod +x "${SAMPLE_BIN}"
echo "MOCK_LOW_PRESSURE_COMPILE_PASS sample=${SAMPLE_BIN}"
