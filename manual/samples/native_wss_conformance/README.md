# Native H1 WSS Conformance Harness

This sample runs Ignite's explicit Native TLS H1 WebSocket server as a
long-lived text/binary echo testee. It separates four evidence levels:

1. `./run.sh smoke` builds the sample and runs a dependency-free Python TLS
   1.3/RFC 6455 probe;
2. `./run.sh no-alpn` repeats the same real WSS exchange with an RFC 8446
   ClientHello that omits ALPN, proving the explicit HTTP/1.1-only fallback;
3. `./run.sh browser` also serves `browser.html` and prints the local
   certificate-trust URL plus the browser test URL;
4. `./run.sh autobahn` runs both smoke variants, then uses the pinned official
   Autobahn Docker image with one CPU, 512 MiB memory, 256 PIDs and cases
   `1.*` through `7.*` only. The generated client config sets the image's
   native `hostname: localhost` option so Twisted sends SNI. A checksum-bound
   copy of the repository's public test certificate is trusted only inside
   that ephemeral container.

The default is `smoke`. Every mode prints UTC stages, writes receipts under
`/tmp/ignite-native-wss-conformance-receipt`, and cleans up its child
processes. Override ports or receipt location with:

```bash
IGNITE_WSS_PORT=19484 \
IGNITE_WSS_BROWSER_HTTP_PORT=19485 \
IGNITE_WSS_RECEIPT_DIR=/tmp/ignite-wss-receipt \
./manual/samples/native_wss_conformance/run.sh smoke
```

For the browser mode, first visit the printed HTTPS health URL and explicitly
trust the repository's self-signed, test-only localhost certificate. Then open
the printed HTTP page. A valid receipt ends with `result=accepted` in the page
and changes its title to `PASS Ignite Native WSS`.

The Autobahn mode deliberately excludes mass/performance and
permessage-deflate families. A generated report is bounded evidence for the
selected cases, not a full Autobahn certification, browser matrix, production
certificate assessment, RFC 8441 result or release claim. The certificate and
private key under `testdata/tls/` are public test fixtures and must never be
used in production.

The runner exits non-zero when any selected case is `FAILED`, `NON-STRICT` or
`UNIMPLEMENTED`. `IGNITE_AUTOBAHN_CASES_JSON` may narrow a diagnostic replay,
but the default bounded receipt remains `1.*` through `7.*`. The official
image's frozen TLS client still does not advertise ALPN; Ignite accepts that
omission only because this Native TLS testee offers HTTP/1.1. The client does
send `localhost` SNI through the suite's built-in hostname option, while its
fixture trust is checksum-gated and discarded with the container. H2-only
profiles remain strict. The suite connects directly to Ignite over WSS: no
TLS terminator, proxy or cleartext relabeling is used.
