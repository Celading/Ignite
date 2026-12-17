package ignite.tests

import ignite.*
import ignite.client.*
import std.sync.AtomicBool

@Test
public class ContractV1TestSuite {
    @TestCase
    public func testTypedRoundTripUsesOneVersionedContract(): Unit {
        let request = ContractV1EchoRequest(
            "roundtrip-1",
            "quote=\" slash=\\ newline=\n",
            3
        )
        let requestJson = encodeContractV1Json(request)
        @Assert(
            requestJson,
            "{\"contract\":\"ignite.contract.echo.v1\",\"requestId\":\"roundtrip-1\",\"message\":\"quote=\\\" slash=\\\\ newline=\\n\",\"count\":3}"
        )
        let decoded = decodeContractV1EchoRequest(requestJson)
        @Assert(decoded.requestId, "roundtrip-1")
        @Assert(decoded.message, request.message)
        @Assert(decoded.count, Int64(3))

        let response = ContractV1EchoResponse(
            decoded.requestId,
            decoded.message,
            decoded.count
        )
        let decodedResponse =
            decodeContractV1EchoResponse(encodeContractV1Json(response))
        @Assert(decodedResponse.requestId, request.requestId)
        @Assert(decodedResponse.message, request.message)
        @Assert(decodedResponse.count, request.count)
    }

    @TestCase
    public func testRouteReturnsTypedEchoOverRealSocket(): Unit {
        withContractV1Server({ baseUrl =>
            let client = ContractV1Client(baseUrl)
            try {
                let response = client.echo(
                    ContractV1EchoRequest("wire-1", "hello wire", 7)
                )
                @Assert(response.requestId, "wire-1")
                @Assert(response.message, "hello wire")
                @Assert(response.count, Int64(7))
            } finally {
                client.close()
            }
        })
    }

    @TestCase
    public func testMalformedJsonReturnsTyped400AndServerRecovers(): Unit {
        withContractV1Server({ baseUrl =>
            let client = ContractV1Client(baseUrl)
            try {
                let bad = client.rawPost("{not-json", "application/json")
                @Assert(bad.status, UInt16(400))
                let error = decodeContractV1Error(bad.body())
                @Assert(error.code, "invalid_request")

                let good = client.echo(
                    ContractV1EchoRequest("wire-after-bad", "still alive", 1)
                )
                @Assert(good.message, "still alive")
            } finally {
                client.close()
            }
        })
    }

    @TestCase
    public func testWrongContentTypeReturnsTyped415AndServerRecovers(): Unit {
        withContractV1Server({ baseUrl =>
            let client = ContractV1Client(baseUrl)
            try {
                let wrong = client.rawPost(
                    "{\"contract\":\"ignite.contract.echo.v1\"}",
                    "text/plain"
                )
                @Assert(wrong.status, UInt16(415))
                let error = decodeContractV1Error(wrong.body())
                @Assert(error.code, "unsupported_media_type")

                let good = client.echo(
                    ContractV1EchoRequest("wire-after-415", "still alive", 2)
                )
                @Assert(good.count, Int64(2))
            } finally {
                client.close()
            }
        })
    }

    @TestCase
    public func testConnectionRefusalIsTypedTransportFailure(): Unit {
        let client = ContractV1Client("http://127.0.0.1:1")
        try {
            let _ = client.echo(
                ContractV1EchoRequest("refused", "no listener", 1)
            )
            @Fail("connection refusal should throw")
        } catch (_: ContractV1TransportException) {
            @Assert(true)
        } finally {
            client.close()
        }
    }
}

func withContractV1Server(body: (String) -> Unit): Unit {
    let port = reserveContractV1Port()
    let app = App(config: Config())
    installContractV1EchoSampleApp(app)
    let ready = AtomicBool(false)
    app.onStartupObserve({ event =>
        if (event.phase == "ready") {
            ready.store(true)
        }
    })
    let serverFuture = spawn {
        app.listen("127.0.0.1", port)
    }
    try {
        waitContractV1Ready(ready)
        body("http://127.0.0.1:${port}")
    } finally {
        shutdownContractV1App(app, serverFuture)
    }
}

func reserveContractV1Port(): UInt16 {
    reserveServerEngineAbstractionLoopbackPort()
}

func waitContractV1Ready(ready: AtomicBool): Unit {
    var attempts: Int64 = 0
    while (!ready.load() && attempts < 400) {
        sleep(Duration.millisecond * 5)
        attempts += 1
    }
    if (!ready.load()) {
        throw Exception("Contract v1 test server did not become ready")
    }
}

func shutdownContractV1App(app: App, future: Future<Unit>): Unit {
    try {
        app.shutdown()
    } catch (_: Exception) {}
    try {
        future.get()
    } catch (_: Exception) {}
}
