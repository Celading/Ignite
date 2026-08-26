#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
OUTPUT_BIN="${IGNITE_SAMPLE_OUTPUT_BIN:-/tmp/ignite_sample_h2wire}"
"${ROOT}/manual/samples/_shared/run_server_sample.sh" "manual/samples/h2wire/main.cj" "${OUTPUT_BIN}"
