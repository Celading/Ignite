#!/bin/sh
set -eu

SOURCE_CERT="/ignite-fixture/server-cert-a.pem"
TRUST_CERT="/usr/local/share/ca-certificates/ignite-localhost-test.crt"
EXPECTED_SHA256="${IGNITE_AUTOBAHN_EXPECTED_CERT_SHA256:?missing expected test certificate SHA-256}"

if [ ! -r "${SOURCE_CERT}" ]; then
  echo "[autobahn-sni] REFUSED missing mounted test certificate" >&2
  exit 66
fi

ACTUAL_SHA256="$(sha256sum "${SOURCE_CERT}" | awk '{print $1}')"
if [ "${ACTUAL_SHA256}" != "${EXPECTED_SHA256}" ]; then
  echo "[autobahn-sni] REFUSED test certificate checksum mismatch expected=${EXPECTED_SHA256} actual=${ACTUAL_SHA256}" >&2
  exit 65
fi

cp "${SOURCE_CERT}" "${TRUST_CERT}"
update-ca-certificates >/tmp/ignite-autobahn-update-ca.log
echo "[autobahn-sni] fixture-trust=ephemeral checksum=${ACTUAL_SHA256} sni=localhost transport=direct-wss"
exec "$@"
