# Shared Contract v1

Ignite exposes a small versioned JSON contract for applications that want the
Server and Client to share one request, response and error definition.

## Contract

The first contract is `ignite.contract.echo.v1`.

- Route: `POST /contracts/echo/v1`
- Request type: `ContractV1EchoRequest`
- Response type: `ContractV1EchoResponse`
- Error type: `ContractV1Error`
- Client type: `ContractV1Client`
- Media type: `application/json`

The request and response body contains the contract identifier, request ID,
message and an integer count. Errors contain the same contract identifier, a
stable error code and a human-readable message.

## Server

```cangjie
import ignite.*

main() {
    let app = App()
    installContractV1EchoSampleApp(app)
    app.listen("127.0.0.1", 8080)
}
```

## Client

```cangjie
import ignite.*
import ignite.client.*

main() {
    let client = ContractV1Client("http://127.0.0.1:8080")
    try {
        let response = client.echo(
            ContractV1EchoRequest("request-1", "hello", 1)
        )
        println(response.message)
    } finally {
        client.close()
    }
}
```

## Errors

Malformed JSON and invalid field types return HTTP 400 with code
`invalid_request`. A content type other than `application/json` returns HTTP
415 with code `unsupported_media_type`. Connection failures are raised as
`ContractV1TransportException`; typed non-2xx responses are raised as
`ContractV1HttpException`.

## Compatibility

This is an additive API. Existing routes and client calls are unchanged. The
contract identifier is required so a future version can reject incompatible
payloads instead of guessing their meaning.

The sample at `manual/samples/ig1000_contract` is the runnable reference.
