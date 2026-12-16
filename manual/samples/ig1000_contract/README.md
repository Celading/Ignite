# Shared Contract-to-Wire Sample

This sample runs one typed contract through an Ignite Server route and the
Ignite Client over a real loopback socket.

The shared contract is `ignite.contract.echo.v1` on
`POST /contracts/echo/v1`. The server and client import the same request,
response and error types from the Ignite package.

The public server helper uses Ignite's owned Native H1 engine, so the sample
does not depend on a private sample shim or an stdx public server type.

## Run

From the repository root:

```bash
./manual/samples/ig1000_contract/run.sh
```

The runner compiles both programs, starts the server on
`127.0.0.1:18901`, performs the typed exchange, checks malformed JSON and wrong
content type responses, confirms the server remains usable, and verifies that a
connection refusal becomes a typed client transport failure.

Set `IGNITE_CONTRACT_V1_PORT` to use another loopback port. If automatic
toolchain discovery fails, set the same environment variables documented in
the Ignite first-run guide.

## Expected output

```text
positive=200 typed=ok malformed=400 application/json wrong_content_type=415 recovery=pass result=accepted
connection_refusal=typed-transport-error result=accepted
```

## Diagnose failures

| Result | Meaning |
| --- | --- |
| Cannot locate stdx or runtime | Set the first-run environment variables. |
| `negative status` | A request reached the route but did not receive 400. |
| `media status` | The route did not reject a non-JSON content type with 415. |
| `recovery` | The server did not remain usable after request-level errors. |
| `connection refusal did not fail` | A listener unexpectedly answered port 1. |
