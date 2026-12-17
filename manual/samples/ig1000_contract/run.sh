#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../../.." && pwd)"
PORT="${IGNITE_CONTRACT_V1_PORT:-18901}"
SERVER_BIN="/tmp/ignite_contract_v1_server"
CLIENT_BIN="/tmp/ignite_contract_v1_client"
SERVER_LOG="/tmp/ignite_contract_v1_server.log"
CLIENT_LOG="/tmp/ignite_contract_v1_client.log"
TRANSCRIPT="/tmp/ignite_contract_v1_transcript.txt"

if [[ -z "${SDKROOT:-}" ]] && command -v xcrun >/dev/null 2>&1; then
  export SDKROOT
  SDKROOT="$(xcrun --show-sdk-path)"
fi
if [[ -z "${CANGJIE_HOME:-}" ]]; then
  cjc_path="$(command -v cjc 2>/dev/null || true)"
  if [[ -n "${cjc_path}" ]]; then
    export CANGJIE_HOME
    CANGJIE_HOME="$(cd "$(dirname "${cjc_path}")/.." && pwd)"
  fi
fi
if [[ -z "${IGNITE_STDX_STATIC:-}" && -n "${CANGJIE_HOME:-}" ]]; then
  stdx_root="$(cd "${CANGJIE_HOME}/../../../.." && pwd)/cangjie-stdx/1.2.0.1/macos-arm64"
  candidate="${stdx_root}/darwin_aarch64_cjnative/static"
  if [[ -d "${candidate}/stdx" ]]; then
    export IGNITE_STDX_STATIC="${candidate}"
  fi
fi

cleanup() {
  if [[ -n "${SERVER_PID:-}" ]]; then
    kill "${SERVER_PID}" >/dev/null 2>&1 || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
}
trap cleanup EXIT INT TERM

export IGNITE_CONTRACT_V1_PORT="${PORT}"

case "$(uname -s)" in
  Darwin)
    export DYLD_LIBRARY_PATH="${ROOT}/target/release/seajson:${ROOT}/target/release/ignite:${ROOT}/target/release/jinguissl:${ROOT}/target/release/jinguissl_contract:${ROOT}/target/release/jinguissl_core:${ROOT}/target/release/lisi:${IGNITE_STDX_STATIC}/stdx:${CANGJIE_HOME}/runtime/lib/darwin_aarch64_cjnative:${DYLD_LIBRARY_PATH:-}"
    ;;
  Linux)
    export LD_LIBRARY_PATH="${ROOT}/target/release/seajson:${ROOT}/target/release/ignite:${ROOT}/target/release/jinguissl:${ROOT}/target/release/jinguissl_contract:${ROOT}/target/release/jinguissl_core:${ROOT}/target/release/lisi:${IGNITE_STDX_STATIC}/stdx:${CANGJIE_HOME}/runtime/lib/linux_x86_64_cjnative:${LD_LIBRARY_PATH:-}"
    ;;
esac

echo "[ig1000-contract] building Ignite package"
cjpm build

echo "[ig1000-contract] compiling server"
IGNITE_SAMPLE_SKIP_BUILD=1 IGNITE_SAMPLE_COMPILE_ONLY=1 \
  "${ROOT}/manual/samples/_shared/run_server_sample.sh" \
  "manual/samples/ig1000_contract/server.cj" \
  "${SERVER_BIN}"

echo "[ig1000-contract] compiling client"
IGNITE_SAMPLE_SKIP_BUILD=1 IGNITE_SAMPLE_COMPILE_ONLY=1 \
  "${ROOT}/manual/samples/_shared/run_server_sample.sh" \
  "manual/samples/ig1000_contract/client.cj" \
  "${CLIENT_BIN}"

"${SERVER_BIN}" >"${SERVER_LOG}" 2>&1 &
SERVER_PID=$!

for _ in $(seq 1 80); do
  if grep -q "listening on" "${SERVER_LOG}" 2>/dev/null; then
    break
  fi
  if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
    cat "${SERVER_LOG}" >&2
    exit 1
  fi
  sleep 0.05
done

if ! grep -q "listening on" "${SERVER_LOG}" 2>/dev/null; then
  echo "[ig1000-contract] server did not become ready" >&2
  cat "${SERVER_LOG}" >&2
  exit 1
fi

"${CLIENT_BIN}" | tee "${CLIENT_LOG}"
{
  echo "[wire] server stderr/stdout"
  cat "${SERVER_LOG}"
  echo "[wire] client assertions"
  cat "${CLIENT_LOG}"
} > "${TRANSCRIPT}"

grep -q "positive=200" "${CLIENT_LOG}"
grep -q "malformed=400" "${CLIENT_LOG}"
grep -q "wrong_content_type=415" "${CLIENT_LOG}"
grep -q "connection_refusal=typed-transport-error" "${CLIENT_LOG}"
grep -q "result=accepted" "${CLIENT_LOG}"

echo "[ig1000-contract] transcript=${TRANSCRIPT}"
