package ignite.tests

import ignite.*

@Test
public class SocketHttp11ResponseWriterTestSuite {
    @TestCase
    public func testWriterHeaderArraysKeepDuplicateUtf8AndIndependentSnapshots(): Unit {
        let request = openSocketHttp11WriterTestRequest("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        let input = [SocketHttp11Header("Set-Cookie", "  one=仓颉  "),
            SocketHttp11Header("X-Empty", "  "), SocketHttp11Header("SET-COOKIE", "two=2")]
        let plan = buildSocketHttp11ResponseWritePlan(request, 200, input,
            SocketHttp11ResponseBodyMode.KnownLength, declaredBodyBytes: 0,
            option: SocketHttp11ResponseWriteOption(closeAfterWrite: true))
        let expected = "HTTP/1.1 200 OK\r\nset-cookie: one=仓颉\r\nx-empty: \r\n" +
            "set-cookie: two=2\r\ncontent-length: 0\r\nconnection: close\r\n\r\n"
        @Assert(plan.headers.size, Int64(5))
        @Assert(String.fromUtf8(plan.headBytes), expected)
        input[0] = SocketHttp11Header("x-mutated", "changed")
        @Assert(plan.headers[0].name, "set-cookie")
        @Assert(plan.headers[0].value, "one=仓颉")
        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        plan.headers[0] = SocketHttp11Header("x-plan-mutated", "changed")
        plan.headBytes[0] = UInt8(88)
        @Assert(writer.plan.headers[0].name, "set-cookie")
        @Assert(writer.plan.headers[2].value, "two=2")
        let emitted = writer.takeHeadBytes()
        @Assert(String.fromUtf8(emitted), expected)
        emitted[0] = UInt8(88)
        @Assert(writer.plan.headBytes[0], UInt8(72))
        @Assert(writer.finish().size, Int64(0))
    }

    @TestCase
    public func testWriterHeaderPlanningKeepsAllFramingShapesAndLateValidation(): Unit {
        let request = openSocketHttp11WriterTestRequest("GET / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        let headRequest = openSocketHttp11WriterTestRequest("HEAD / HTTP/1.1\r\nHost: localhost\r\n\r\n")
        for (count in [Int64(0), Int64(2), Int64(34)]) {
            let input = Array<SocketHttp11Header>(count, { i => SocketHttp11Header("X-${i}", "  v-${i}  ") })
            for (close in [false, true]) {
                for (mode in [SocketHttp11ResponseBodyMode.Bodyless,
                    SocketHttp11ResponseBodyMode.KnownLength, SocketHttp11ResponseBodyMode.UnknownLength]) {
                    let plan = buildSocketHttp11ResponseWritePlan(request, 200, input, mode,
                        declaredBodyBytes: 0, option: SocketHttp11ResponseWriteOption(closeAfterWrite: close))
                    let framingFields: Int64 = if (mode == SocketHttp11ResponseBodyMode.Bodyless) { 0 } else { 1 }
                    @Assert(plan.headers.size, count + framingFields + if (close) { Int64(1) } else { Int64(0) })
                    for (i in 0..count) {
                        @Assert(plan.headers[i].name, "x-${i}")
                        @Assert(plan.headers[i].value, "v-${i}")
                        @Assert(input[i].name, "X-${i}")
                    }
                    if (mode == SocketHttp11ResponseBodyMode.KnownLength) {
                        @Assert(plan.headers[count].name, "content-length")
                        @Assert(plan.headers[count].value, "0")
                    } else if (mode == SocketHttp11ResponseBodyMode.UnknownLength) {
                        @Assert(plan.headers[count].name, "transfer-encoding")
                        @Assert(plan.headers[count].value, "chunked")
                    }
                    if (close) { @Assert(plan.headers[plan.headers.size - 1].name, "connection") }
                }
                let head = buildSocketHttp11ResponseWritePlan(headRequest, 200, input,
                    SocketHttp11ResponseBodyMode.UnknownLength,
                    option: SocketHttp11ResponseWriteOption(closeAfterWrite: close))
                @Assert(head.headers.size, count + if (close) { Int64(1) } else { Int64(0) })
                @Assert(head.writesPayloadBody(), false)
                @Assert(head.header("transfer-encoding").isNone(), true)
            }
            if (count > 0) {
                input[count - 1] = SocketHttp11Header("CONTENT-LENGTH", "0")
                assertSocketHttp11WriterBuildFailure(request, 200, input, SocketHttp11ResponseBodyMode.Bodyless,
                    -1, SocketHttp11WriterErrorCode.ReservedProtocolHeader)
                input[count - 1] = SocketHttp11Header("x-last", "bad\r\nInjected: yes")
                assertSocketHttp11WriterBuildFailure(request, 200, input, SocketHttp11ResponseBodyMode.Bodyless,
                    -1, SocketHttp11WriterErrorCode.InvalidHeaderValue)
                input[count - 1] = SocketHttp11Header("bad name", "safe")
                assertSocketHttp11WriterBuildFailure(request, 200, input, SocketHttp11ResponseBodyMode.Bodyless,
                    -1, SocketHttp11WriterErrorCode.InvalidHeaderName)
            }
        }
    }


    @TestCase
    public func testWriterPlanBuildsKnownLengthHeadAndLifecycle(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /hello HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            socketHttp11WriterSingleHeader("content-type", "text/plain"),
            SocketHttp11ResponseBodyMode.KnownLength,
            declaredBodyBytes: 5
        )

        @Assert(plan.headerFraming, SocketHttp11ResponseHeaderFraming.ContentLength)
        @Assert(plan.declaredBodyBytes, 5)
        @Assert(plan.suppressesBodyForHead, false)
        @Assert(plan.suppressesBodyForStatus, false)
        @Assert(plan.keepAliveAllowed, true)
        @Assert(plan.closeAfterWrite, false)
        @Assert(plan.writesPayloadBody(), true)
        @Assert(plan.header("content-type") ?? "", "text/plain")
        @Assert(plan.header("content-length") ?? "", "5")
        @Assert(plan.header("connection") ?? "", "")

        let expectedHead =
            "HTTP/1.1 200 OK\r\n" +
            "content-type: text/plain\r\n" +
            "content-length: 5\r\n\r\n"
        @Assert(String.fromUtf8(plan.headBytes), expectedHead)

        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        @Assert(writer.state(), SocketHttp11WriterLifecycleState.Ready)
        @Assert(String.fromUtf8(writer.takeHeadBytes()), expectedHead)
        @Assert(writer.state(), SocketHttp11WriterLifecycleState.HeadCommitted)
        @Assert(String.fromUtf8(writer.writeBodyChunk("he".toArray())), "he")
        @Assert(String.fromUtf8(writer.writeBodyChunk("llo".toArray())), "llo")
        @Assert(writer.bodyBytesWritten(), 5)
        @Assert(String.fromUtf8(writer.finish()), "")
        @Assert(writer.state(), SocketHttp11WriterLifecycleState.Completed)
        @Assert(writer.shouldCloseConnection(), false)
    }

    @TestCase
    public func testWriterPlanSerializesHeaderComponentsWithoutChangingUtf8Wire(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /headers HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let headers = Array<SocketHttp11Header>(2, repeat: SocketHttp11Header("", ""))
        headers[0] = SocketHttp11Header("content-type", "text/plain; charset=utf-8")
        headers[1] = SocketHttp11Header("x-ignite-label", "Cangjie-仓颉")
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            201,
            headers,
            SocketHttp11ResponseBodyMode.KnownLength,
            declaredBodyBytes: 0
        )

        @Assert(
            String.fromUtf8(plan.headBytes),
            "HTTP/1.1 201 Created\r\n" +
            "content-type: text/plain; charset=utf-8\r\n" +
            "x-ignite-label: Cangjie-仓颉\r\n" +
            "content-length: 0\r\n\r\n"
        )
    }

    @TestCase
    public func testPublicKnownLengthWriterKeepsCopyIsolation(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /copy HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.KnownLength,
            declaredBodyBytes: 4
        )
        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        let _ = writer.takeHeadBytes()
        let input = "safe".toArray()
        let output = writer.writeBodyChunk(input)
        input[0] = UInt8(88)

        @Assert(String.fromUtf8(output), "safe")
        let _ = writer.finish()
    }

    @TestCase
    public func testWriterPlanBuildsChunkedUnknownLengthLifecycle(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /stream HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            socketHttp11WriterSingleHeader("content-type", "text/plain"),
            SocketHttp11ResponseBodyMode.UnknownLength
        )

        @Assert(plan.headerFraming, SocketHttp11ResponseHeaderFraming.Chunked)
        @Assert(plan.declaredBodyBytes, -1)
        @Assert(plan.writesPayloadBody(), true)
        @Assert(plan.usesChunkedTransfer(), true)
        @Assert(plan.header("transfer-encoding") ?? "", "chunked")
        @Assert(plan.closeAfterWrite, false)

        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        let _ = writer.takeHeadBytes()
        @Assert(String.fromUtf8(writer.writeBodyChunk("abc".toArray())), "3\r\nabc\r\n")
        @Assert(String.fromUtf8(writer.writeBodyChunk("de".toArray())), "2\r\nde\r\n")
        @Assert(writer.bodyBytesWritten(), 5)
        @Assert(String.fromUtf8(writer.finish()), "0\r\n\r\n")
        @Assert(writer.state(), SocketHttp11WriterLifecycleState.Completed)
    }

    @TestCase
    public func testWriterPlanSuppressesHeadBodyButKeepsKnownLengthHeader(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "HEAD /hello HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            socketHttp11WriterSingleHeader("content-type", "text/plain"),
            SocketHttp11ResponseBodyMode.KnownLength,
            declaredBodyBytes: 7
        )

        @Assert(plan.headerFraming, SocketHttp11ResponseHeaderFraming.ContentLength)
        @Assert(plan.suppressesBodyForHead, true)
        @Assert(plan.suppressesBodyForStatus, false)
        @Assert(plan.declaredBodyBytes, 7)
        @Assert(plan.writesPayloadBody(), false)
        @Assert(plan.header("content-length") ?? "", "7")
        @Assert(plan.header("transfer-encoding") ?? "", "")

        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        let _ = writer.takeHeadBytes()
        assertSocketHttp11WriterChunkFailure(
            writer,
            "ignored".toArray(),
            SocketHttp11WriterErrorCode.BodyNotAllowed
        )

        let cleanWriter = SocketHttp11ResponseWriterLifecycle(plan)
        let _ = cleanWriter.takeHeadBytes()
        @Assert(String.fromUtf8(cleanWriter.finish()), "")
        @Assert(cleanWriter.state(), SocketHttp11WriterLifecycleState.Completed)
    }

    @TestCase
    public func testWriterPlanCarriesConnectionCloseIntoResponseHead(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /bye HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.Bodyless
        )

        @Assert(plan.headerFraming, SocketHttp11ResponseHeaderFraming.Bodyless)
        @Assert(plan.keepAliveAllowed, false)
        @Assert(plan.closeAfterWrite, true)
        @Assert(plan.header("connection") ?? "", "close")
        @Assert(
            String.fromUtf8(plan.headBytes),
            "HTTP/1.1 200 OK\r\nconnection: close\r\n\r\n"
        )

        let writer = SocketHttp11ResponseWriterLifecycle(plan)
        let _ = writer.takeHeadBytes()
        @Assert(String.fromUtf8(writer.finish()), "")
        @Assert(writer.shouldCloseConnection(), true)
    }

    @TestCase
    public func testWriterPlanRejectsInvalidInputsAndReservedHeaders(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /fail HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            99,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.Bodyless,
            -1,
            SocketHttp11WriterErrorCode.InvalidStatusCode
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            200,
            socketHttp11WriterSingleHeader("x-bad\r\nname", "value"),
            SocketHttp11ResponseBodyMode.Bodyless,
            -1,
            SocketHttp11WriterErrorCode.InvalidHeaderName
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            200,
            socketHttp11WriterSingleHeader("x-test", "safe\r\nx-injected: yes"),
            SocketHttp11ResponseBodyMode.Bodyless,
            -1,
            SocketHttp11WriterErrorCode.InvalidHeaderValue
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            200,
            socketHttp11WriterSingleHeader("content-length", "5"),
            SocketHttp11ResponseBodyMode.Bodyless,
            -1,
            SocketHttp11WriterErrorCode.ReservedProtocolHeader
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            200,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.KnownLength,
            -1,
            SocketHttp11WriterErrorCode.InvalidKnownLength
        )

        assertSocketHttp11WriterBuildFailure(
            request,
            204,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.UnknownLength,
            -1,
            SocketHttp11WriterErrorCode.BodyForbiddenByStatus
        )

        try {
            let _ = buildSocketHttp11ResponseWritePlan(
                request,
                200,
                Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
                SocketHttp11ResponseBodyMode.Bodyless,
                option: SocketHttp11ResponseWriteOption(
                    reasonPhrase: "OK\r\nX-Injected: yes"
                )
            )
            @Fail("socket HTTP/1.1 response writer should reject an unsafe reason phrase")
        } catch (e: SocketHttp11WriterException) {
            @Assert(e.code, SocketHttp11WriterErrorCode.InvalidReasonPhrase)
        }
    }

    @TestCase
    public func testWriterLifecycleRejectsIncompleteKnownLengthFinish(): Unit {
        let request = openSocketHttp11WriterTestRequest(
            "GET /partial HTTP/1.1\r\nHost: example.com\r\n\r\n"
        )
        let plan = buildSocketHttp11ResponseWritePlan(
            request,
            200,
            Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
            SocketHttp11ResponseBodyMode.KnownLength,
            declaredBodyBytes: 4
        )
        let writer = SocketHttp11ResponseWriterLifecycle(plan)

        let _ = writer.takeHeadBytes()
        let _ = writer.writeBodyChunk("ab".toArray())
        try {
            let _ = writer.finish()
            @Fail("known-length response should fail when body bytes are incomplete")
        } catch (e: SocketHttp11WriterException) {
            @Assert(e.code, SocketHttp11WriterErrorCode.KnownLengthIncomplete)
            @Assert(writer.state(), SocketHttp11WriterLifecycleState.Failed)
        }
    }
}

func openSocketHttp11WriterTestRequest(wire: String): SocketHttp11SessionRequest {
    let session = SocketHttp11ConnectionSession()
    session.appendHeadBytes(wire.toArray())
    match (session.tryOpenRequest()) {
        case Some(request) => request
        case None => @Fail("complete HTTP/1.1 request should open before writer tests")
    }
}

func socketHttp11WriterSingleHeader(name: String, value: String): Array<SocketHttp11Header> {
    let out = Array<SocketHttp11Header>(1, repeat: SocketHttp11Header("", ""))
    out[0] = SocketHttp11Header(name, value)
    out
}

func assertSocketHttp11WriterBuildFailure(
    request: SocketHttp11SessionRequest,
    statusCode: Int64,
    headers: Array<SocketHttp11Header>,
    bodyMode: SocketHttp11ResponseBodyMode,
    declaredBodyBytes: Int64,
    expectedCode: SocketHttp11WriterErrorCode
): Unit {
    try {
        let _ = buildSocketHttp11ResponseWritePlan(
            request,
            statusCode,
            headers,
            bodyMode,
            declaredBodyBytes: declaredBodyBytes
        )
        @Fail("socket HTTP/1.1 response writer plan should have failed")
    } catch (e: SocketHttp11WriterException) {
        @Assert(e.code, expectedCode)
    }
}

func assertSocketHttp11WriterChunkFailure(
    writer: SocketHttp11ResponseWriterLifecycle,
    bytes: Array<UInt8>,
    expectedCode: SocketHttp11WriterErrorCode
): Unit {
    try {
        let _ = writer.writeBodyChunk(bytes)
        @Fail("socket HTTP/1.1 response writer chunk write should have failed")
    } catch (e: SocketHttp11WriterException) {
        @Assert(e.code, expectedCode)
    }
}
