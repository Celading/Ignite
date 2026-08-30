#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
CJPM_BIN=""
CJC_BIN=""
SAMPLE_BIN=""

while [[ "$#" -gt 0 ]]; do
  case "$1" in
    --cjpm) [[ "$#" -ge 2 ]] || exit 2; CJPM_BIN="$2"; shift 2 ;;
    --cjc) [[ "$#" -ge 2 ]] || exit 2; CJC_BIN="$2"; shift 2 ;;
    --sample-bin) [[ "$#" -ge 2 ]] || exit 2; SAMPLE_BIN="$2"; shift 2 ;;
    *) echo "[linux-low-pressure-compile] unknown option: $1" >&2; exit 2 ;;
  esac
done

[[ -x "${CJPM_BIN}" && -x "${CJC_BIN}" && -n "${SAMPLE_BIN}" && ! -e "${SAMPLE_BIN}" ]] || exit 2
mkdir -p "$(dirname "${SAMPLE_BIN}")"

cd "${ROOT}"
"${CJPM_BIN}" test --no-run --parallel 1 --no-progress --no-color src/tests
env \
  IGNITE_SAMPLE_CJPM_BIN="${CJPM_BIN}" \
  IGNITE_SAMPLE_CJC_BIN="${CJC_BIN}" \
  IGNITE_SAMPLE_SKIP_BUILD=1 \
  IGNITE_SAMPLE_RUN_PREBUILT=0 \
  IGNITE_SAMPLE_COMPILE_ONLY=1 \
  IGNITE_HQ0856_SERVER_BIN="${SAMPLE_BIN}" \
  bash "${ROOT}/manual/samples/native_h1_small_heap_hardening/run.sh"
[[ -x "${SAMPLE_BIN}" ]]
echo "[linux-low-pressure-compile] PASS sample=${SAMPLE_BIN}"
