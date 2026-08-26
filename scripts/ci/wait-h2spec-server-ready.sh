#!/usr/bin/env bash
set -euo pipefail

if [[ "$#" -ne 4 ]]; then
  echo "usage: $0 <server-pid> <ready-file> <port> <attempts>" >&2
  exit 2
fi

SERVER_PID="$1"
READY_FILE="$2"
PORT="$3"
ATTEMPTS="$4"
READY_MARKER="bound on 127.0.0.1:${PORT}"

if [[ ! "${SERVER_PID}" =~ ^[1-9][0-9]*$ ]]; then
  echo "[h2spec-readiness] server pid must be a positive integer" >&2
  exit 2
fi
if [[ ! "${PORT}" =~ ^[1-9][0-9]*$ ]]; then
  echo "[h2spec-readiness] port must be a positive integer" >&2
  exit 2
fi
if [[ ! "${ATTEMPTS}" =~ ^[1-9][0-9]*$ ]]; then
  echo "[h2spec-readiness] attempts must be a positive integer" >&2
  exit 2
fi

for _ in $(seq 1 "${ATTEMPTS}"); do
  if ! kill -0 "${SERVER_PID}" >/dev/null 2>&1; then
    echo "[h2spec-readiness] server exited before the bound marker" >&2
    exit 1
  fi
  if [[ -f "${READY_FILE}" ]] && grep -Fq "${READY_MARKER}" "${READY_FILE}"; then
    echo "[h2spec-readiness] ready marker observed: ${READY_MARKER}"
    exit 0
  fi
  sleep 0.1
done

echo "[h2spec-readiness] bound marker not observed after ${ATTEMPTS} attempts: ${READY_MARKER}" >&2
exit 1
