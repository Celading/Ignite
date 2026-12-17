#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
SAMPLE_DIR="${ROOT}/manual/samples/native_wss_conformance"
MODE="${1:-smoke}"
PORT="${IGNITE_WSS_PORT:-19484}"
HTTP_PORT="${IGNITE_WSS_BROWSER_HTTP_PORT:-19485}"
BIN="${IGNITE_WSS_BIN:-/tmp/ignite-native-wss-conformance}"
CERT="${IGNITE_WSS_CERT:-${ROOT}/testdata/tls/server-cert-a.pem}"
KEY="${IGNITE_WSS_KEY:-${ROOT}/testdata/tls/server-key-a.pem}"
RECEIPT_DIR="${IGNITE_WSS_RECEIPT_DIR:-/tmp/ignite-native-wss-conformance-receipt}"
IMAGE="${IGNITE_AUTOBAHN_IMAGE:-crossbario/autobahn-testsuite:25.10.1}"
AUTOBAHN_CASES_JSON="${IGNITE_AUTOBAHN_CASES_JSON:-[\"1.*\", \"2.*\", \"3.*\", \"4.*\", \"5.*\", \"6.*\", \"7.*\"]}"
AUTOBAHN_TLS_HOSTNAME="localhost"
AUTOBAHN_TEST_CERT_SHA256="fc4f2f98cb9776064952dbca2a28deb08d389ff29d95996c7388354fd0914dff"
AUTOBAHN_ENTRYPOINT="${SAMPLE_DIR}/autobahn-sni-entrypoint.sh"
SERVER_LOG="${RECEIPT_DIR}/server.log"

SERVER_PID=""
HTTP_PID=""

stage() {
  printf '[native-wss-conformance] %s stage=%s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$1" "${2:-}"
}

cleanup() {
  if [[ -n "${HTTP_PID}" ]]; then
    kill "${HTTP_PID}" 2>/dev/null || true
    wait "${HTTP_PID}" 2>/dev/null || true
  fi
  if [[ -n "${SERVER_PID}" ]]; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

build_server() {
  stage build "source=manual/samples/native_wss_conformance/main.cj"
  IGNITE_SAMPLE_COMPILE_ONLY=1 \
    "${ROOT}/manual/samples/_shared/run_server_sample.sh" \
    "manual/samples/native_wss_conformance/main.cj" "${BIN}"
}

start_server() {
  mkdir -p "${RECEIPT_DIR}"
  : >"${SERVER_LOG}"
  stage server-start "port=${PORT} log=${SERVER_LOG}"
  IGNITE_SAMPLE_RUN_PREBUILT=1 \
  IGNITE_WSS_HOST=0.0.0.0 \
  IGNITE_WSS_PORT="${PORT}" \
  IGNITE_WSS_CERT="${CERT}" \
  IGNITE_WSS_KEY="${KEY}" \
    "${ROOT}/manual/samples/_shared/run_server_sample.sh" \
    "manual/samples/native_wss_conformance/main.cj" "${BIN}" \
    >"${SERVER_LOG}" 2>&1 &
  SERVER_PID=$!
  for _ in $(seq 1 100); do
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      stage server-failed "pid=${SERVER_PID}"
      sed -n '1,240p' "${SERVER_LOG}" >&2
      return 1
    fi
    if nc -z 127.0.0.1 "${PORT}" 2>/dev/null; then
      stage server-ready "pid=${SERVER_PID} port=${PORT}"
      return 0
    fi
    sleep 0.05
  done
  stage server-timeout "pid=${SERVER_PID}"
  sed -n '1,240p' "${SERVER_LOG}" >&2
  return 1
}

run_smoke() {
  stage smoke "client=python-stdlib-tls13 alpn=http/1.1"
  IGNITE_WSS_PORT="${PORT}" IGNITE_WSS_CERT="${CERT}" IGNITE_WSS_PROBE_ALPN=http/1.1 \
    python3 "${SAMPLE_DIR}/probe.py" | tee "${RECEIPT_DIR}/smoke.txt"
}

run_no_alpn_smoke() {
  stage no-alpn-smoke "client=python-stdlib-tls13 alpn=none expected=http/1.1-fallback"
  IGNITE_WSS_PORT="${PORT}" IGNITE_WSS_CERT="${CERT}" IGNITE_WSS_PROBE_ALPN=none \
    python3 "${SAMPLE_DIR}/probe.py" | tee "${RECEIPT_DIR}/no-alpn-smoke.txt"
}

run_browser() {
  stage browser-http-start "port=${HTTP_PORT}"
  python3 -m http.server "${HTTP_PORT}" --bind 127.0.0.1 \
    --directory "${SAMPLE_DIR}" >"${RECEIPT_DIR}/browser-http.log" 2>&1 &
  HTTP_PID=$!
  stage browser-ready "trust=https://localhost:${PORT}/health page=http://127.0.0.1:${HTTP_PORT}/browser.html?port=${PORT}"
  wait "${HTTP_PID}"
}

run_autobahn() {
  command -v docker >/dev/null 2>&1 || {
    stage refused "reason=docker-not-found"
    return 2
  }
  local reports="${RECEIPT_DIR}/autobahn-reports"
  local config="${RECEIPT_DIR}/fuzzingclient.json"
  mkdir -p "${reports}"
  cat >"${config}" <<JSON
{
  "options": {"failByDrop": false},
  "outdir": "/reports",
  "servers": [
    {
      "agent": "Ignite-ig0900-native-wss",
      "url": "wss://host.docker.internal:${PORT}/autobahn",
      "hostname": "${AUTOBAHN_TLS_HOSTNAME}"
    }
  ],
  "cases": ${AUTOBAHN_CASES_JSON},
  "exclude-cases": [],
  "exclude-agent-cases": {}
}
JSON
  stage autobahn-start "image=${IMAGE} cases=${AUTOBAHN_CASES_JSON} sni=${AUTOBAHN_TLS_HOSTNAME} fixture-trust=ephemeral transport=direct-wss cpu=1 memory=512m pids=256"
  if [[ "$(uname -s)" == "Linux" ]]; then
    docker run --rm \
      --platform linux/amd64 \
      --cpus 1 --memory 512m --pids-limit 256 \
      --add-host=host.docker.internal:host-gateway \
      --env "IGNITE_AUTOBAHN_EXPECTED_CERT_SHA256=${AUTOBAHN_TEST_CERT_SHA256}" \
      --entrypoint /harness/autobahn-sni-entrypoint.sh \
      -v "${config}:/config/fuzzingclient.json:ro" \
      -v "${reports}:/reports" \
      -v "${CERT}:/ignite-fixture/server-cert-a.pem:ro" \
      -v "${AUTOBAHN_ENTRYPOINT}:/harness/autobahn-sni-entrypoint.sh:ro" \
      "${IMAGE}" \
      wstest -m fuzzingclient -s /config/fuzzingclient.json \
      2>&1 | tee "${RECEIPT_DIR}/autobahn.log"
  else
    docker run --rm \
      --platform linux/amd64 \
      --cpus 1 --memory 512m --pids-limit 256 \
      --env "IGNITE_AUTOBAHN_EXPECTED_CERT_SHA256=${AUTOBAHN_TEST_CERT_SHA256}" \
      --entrypoint /harness/autobahn-sni-entrypoint.sh \
      -v "${config}:/config/fuzzingclient.json:ro" \
      -v "${reports}:/reports" \
      -v "${CERT}:/ignite-fixture/server-cert-a.pem:ro" \
      -v "${AUTOBAHN_ENTRYPOINT}:/harness/autobahn-sni-entrypoint.sh:ro" \
      "${IMAGE}" \
      wstest -m fuzzingclient -s /config/fuzzingclient.json \
      2>&1 | tee "${RECEIPT_DIR}/autobahn.log"
  fi
  if ! python3 "${SAMPLE_DIR}/summarize_autobahn.py" "${reports}" \
    | tee "${RECEIPT_DIR}/autobahn-summary.txt"; then
    stage autobahn-review-required "summary=${RECEIPT_DIR}/autobahn-summary.txt server-log=${SERVER_LOG}"
    return 1
  fi
}

case "${MODE}" in
  build)
    build_server
    ;;
  serve)
    build_server
    start_server
    stage serve "press=Ctrl-C-to-stop"
    wait "${SERVER_PID}"
    ;;
  smoke)
    build_server
    start_server
    run_smoke
    ;;
  no-alpn)
    build_server
    start_server
    run_no_alpn_smoke
    ;;
  browser)
    build_server
    start_server
    run_smoke
    run_browser
    ;;
  autobahn)
    build_server
    start_server
    run_smoke
    run_no_alpn_smoke
    run_autobahn
    ;;
  *)
    echo "usage: $0 {build|serve|smoke|no-alpn|browser|autobahn}" >&2
    exit 64
    ;;
esac

stage complete "mode=${MODE} receipt=${RECEIPT_DIR}"
