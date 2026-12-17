package ignite

import ignite.native_tls.{
    NativeTlsApplicationProtocol,
    NativeTlsProtocolSelectionException
}
import std.collection.ArrayList
import std.net.{
    IPSocketAddress,
    SocketException,
    SocketTimeoutException,
    TcpServerSocket,
    TcpSocket
}

@Test
public class SocketServerEngineShellInternalTestSuite {
    @TestCase
    public func testCarrierHeaderStoragePreservesValidationSnapshotsAndFraming(): Unit {
        for (name in ["X-One", "Content-Length", "Transfer-Encoding", "Connection"]) {
            let request = tryOpenSocketHttp11CompleteRead(
                "GET / HTTP/1.1\r\nHost: localhost\r\n\r\n".toArray()
            ) ?? throw Exception("complete test request expected")
            let carrier = SocketServerEngineShellCurrentRequestCarrier(
                request, buildSocketHttp11DispatchSeed(request), "127.0.0.1:1", []
            )
            @Assert(carrier.responseHeadersForSocket().size, Int64(0))
            @Assert(carrier.responseHeader("").isNone(), true)
            carrier.setResponseHeader(name, "  ")
            @Assert(carrier.responseHeader(name).isSome(), true)
            @Assert(carrier.responseHeader(name) ?? "missing", "")
            carrier.setResponseHeader(name, "  one  ")
            @Assert(carrier.responseHeader("  ${name}  ") ?? "", "one")
            let snapshot = carrier.responseHeadersForSocket()
            @Assert(snapshot.size, if (name == "X-One") { Int64(1) } else { Int64(0) })
            var rejectedName = false
            try { carrier.setResponseHeader("bad name", "bad") }
            catch (e: SocketHttp11WriterException) {
                rejectedName = true
                @Assert(e.code, SocketHttp11WriterErrorCode.InvalidHeaderName)
            }
            @Assert(rejectedName, true)
            @Assert(carrier.responseHeader(name) ?? "", "one")
            carrier.setResponseHeader(name.toAsciiLower(), "two")
            @Assert(carrier.responseHeader(name) ?? "", "two")
            carrier.addResponseHeader(name, "  three  ")
            @Assert(carrier.responseHeader(name) ?? "", "three")
            if (name == "X-One") {
                let repeated = carrier.responseHeadersForSocket()
                @Assert(repeated.size, Int64(2))
                @Assert(repeated[0].value, "two")
                @Assert(repeated[1].value, "three")
                @Assert(snapshot[0].value, "one")
            }
            var rejectedValue = false
            try { carrier.addResponseHeader(name, "bad\r\nInjected: yes") }
            catch (e: SocketHttp11WriterException) {
                rejectedValue = true
                @Assert(e.code, SocketHttp11WriterErrorCode.InvalidHeaderValue)
            }
            @Assert(rejectedValue, true)
            @Assert(carrier.responseHeader(name) ?? "", "three")
            carrier.setResponseHeader("X-Other", "other")
            carrier.setResponseHeader(name, "replacement")
            @Assert(carrier.responseHeader(name) ?? "", "replacement")
            @Assert(carrier.responseHeader("x-other") ?? "", "other")
            @Assert(carrier.responseHeader("missing").isNone(), true)
            @Assert(carrier.responseHeadersForSocket().size,
                if (name == "X-One") { Int64(2) } else { Int64(1) })
            let distinct = SocketServerEngineShellCurrentRequestCarrier(
                request, buildSocketHttp11DispatchSeed(request), "127.0.0.1:2", []
            )
            distinct.addResponseHeader(name, " first ")
            distinct.setResponseHeader("x-other", "other")
            @Assert(distinct.responseHeader(name) ?? "", "first")
            @Assert(distinct.responseHeader("X-OTHER") ?? "", "other")
            @Assert(distinct.responseHeadersForSocket().size,
                if (name == "X-One") { Int64(2) } else { Int64(1) })
            distinct.setResponseHeader("X-OTHER", "changed")
            @Assert(distinct.responseHeader("x-other") ?? "", "changed")
            distinct.setResponseHeader("x-third", "third")
            @Assert(distinct.responseHeader(name) ?? "", "first")
            @Assert(distinct.responseHeader("x-other") ?? "", "changed")
            @Assert(distinct.responseHeader("x-third") ?? "", "third")
            @Assert(distinct.responseHeadersForSocket().size,
                if (name == "X-One") { Int64(3) } else { Int64(2) })
        }
    }

    @TestCase
    public func testNativeResponseHeadersStayIsolatedAcrossKeepAliveShapes(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.get("/one", { ctx =>
            _ = ctx.setHeader("Content-Type", "text/old")
                .setHeader("CONTENT-TYPE", "text/custom").sendString("one")
        })
        fixture.app.get("/two", { ctx =>
            _ = ctx.addHeader("Set-Cookie", "one=1").addHeader("SET-COOKIE", "two=2").sendString("two")
        })
        fixture.app.get("/none", { ctx => _ = ctx.send("none".toArray()) })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write("GET /one HTTP/1.1\r\nHost: localhost\r\n\r\n".toArray())
            let first = readSocketServerEngineShellInternalUntil(client, "\r\n\r\none")
            @Assert(first.contains("content-type: text/custom\r\n"), true)
            @Assert(first.contains("text/old"), false)
            client.write("GET /two HTTP/1.1\r\nHost: localhost\r\n\r\n".toArray())
            let second = readSocketServerEngineShellInternalUntil(client, "\r\n\r\ntwo")
            @Assert(second.contains("set-cookie: one=1\r\nset-cookie: two=2\r\n"), true)
            @Assert(second.contains("content-type: text/plain; charset=utf-8\r\n"), true)
            @Assert(second.contains("text/custom"), false)
            client.write("GET /none HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".toArray())
            let third = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nnone")
            @Assert(third.contains("HTTP/1.1 200 OK"), true)
            @Assert(third.contains("content-length: 4\r\n"), true)
            @Assert(third.contains("set-cookie:"), false)
            @Assert(third.contains("content-type:"), false)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 3, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }


    @TestCase
    public func testResponseHeaderLookupAndSnapshotsAcrossSmallAndLargeResponses(): Unit {
        for (extra in [Int64(0), Int64(6), Int64(7), Int64(32)]) {
            let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
            fixture.app.get("/headers", { ctx =>
                @Assert(ctx.responseHeader("missing").isNone(), true)
                _ = ctx.addHeader("Set-Cookie", "first=one")
                _ = ctx.addHeader("SET-COOKIE", "second=two")
                for (i in 0..extra) { _ = ctx.setHeader("X-Extra-${i}", "value-${i}") }
                @Assert(ctx.responseHeader("  SET-cookie  ") ?? "", "second=two")
                for (i in 0..extra) { @Assert(ctx.responseHeader("X-EXTRA-${i}") ?? "", "value-${i}") }
                @Assert(ctx.responseHeader("not-present").isNone(), true)
                let snapshot = ctx.responseHeaderEntries()
                @Assert(snapshot.size, extra + 2)
                @Assert(snapshot[0][1], "first=one")
                @Assert(snapshot[1][1], "second=two")
                _ = ctx.setHeader("sEt-CoOkIe", "replacement=three")
                @Assert(ctx.responseHeader("SET-COOKIE") ?? "", "replacement=three")
                @Assert(ctx.responseHeaderEntries().size, extra + 1)
                _ = ctx.addHeader("set-cookie", "final=four")
                @Assert(ctx.responseHeader("set-cookie") ?? "", "final=four")
                @Assert(snapshot[0][1], "first=one")
                @Assert(snapshot[1][1], "second=two")
                _ = ctx.sendString("headers-ok")
            })
            fixture.start()
            let client = fixture.connect()
            try {
                client.readTimeout = Some(Duration.second)
                client.write("GET /headers HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".toArray())
                let wire = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nheaders-ok")
                @Assert(wire.contains("HTTP/1.1 200 OK"), true)
                @Assert(wire.contains("set-cookie: replacement=three\r\n"), true)
                @Assert(wire.contains("set-cookie: final=four\r\n"), true)
                @Assert(wire.contains("first=one"), false)
                @Assert(wire.contains("second=two"), false)
                for (i in 0..extra) { @Assert(wire.contains("x-extra-${i}: value-${i}\r\n"), true) }
                fixture.awaitConnectionTask()
                assertSocketServerEngineShellInternalSettled(fixture.control, 1, 0)
            } finally {
                fixture.closeClient(client)
                fixture.close()
            }
        }
    }


    @TestCase
    public func testNativeHeaderProjectionAcrossKeepAliveRequests(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.get("/host", { ctx =>
            let _ = ctx.sendString((ctx.header("host") ?? "missing") + "|" + (ctx.header("x-dup") ?? "missing"))
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write("GET /host HTTP/1.1\r\nHost: origin.example\r\nX-Dup: one\r\nX-Dup: two\r\n\r\n".toArray())
            let first = readSocketServerEngineShellInternalUntil(client, "\r\n\r\norigin.example|one")
            @Assert(first.contains("HTTP/1.1 200 OK"), true)
            client.write("GET http://target.example:9443/host HTTP/1.1\r\nHost: attacker.example\r\nX-Dup: next\r\nConnection: close\r\n\r\n".toArray())
            let second = readSocketServerEngineShellInternalUntil(client, "\r\n\r\ntarget.example:9443|next")
            @Assert(second.contains("HTTP/1.1 200 OK"), true)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 2, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }


    @TestCase
    public func testCompleteReadMatchesSessionFramingAndOwnsBufferedBytes(): Unit {
        let wires = [
            "GET /a?q=one HTTP/1.1\r\nHost: example.com\r\n\r\n",
            "POST /body HTTP/1.1\r\nHost: example.com\r\nContent-Length: 3\r\n\r\nabcNEXT",
            "POST /body HTTP/1.1\r\nHost: example.com\r\nContent-Length: 9\r\n\r\nabc",
            "POST /chunk HTTP/1.1\r\nHost: example.com\r\nTransfer-Encoding: chunked\r\n\r\n3\r\nabc\r\n0\r\n\r\n",
            "GET /a HTTP/1.1\r\nHost: example.com\r\n\r\nGET /next HTTP/1.1\r\n\r\n"
        ]
        for (wire in wires) {
            let bytes = wire.toArray()
            let session = SocketHttp11ConnectionSession()
            session.appendHeadBytes(bytes)
            let expected = match (session.tryOpenRequest()) {
                case Some(request) => request
                case None => @Fail("complete request should open")
            }
            let actual = match (tryOpenSocketHttp11CompleteRead(bytes)) {
                case Some(request) => request
                case None => @Fail("complete read should open")
            }
            for (i in 0..bytes.size) { bytes[i] = UInt8(88) }
            @Assert(actual.head.method, expected.head.method)
            @Assert(actual.head.target, expected.head.target)
            @Assert(actual.head.header("host"), expected.head.header("host"))
            @Assert(actual.bodyPlan.framing, expected.bodyPlan.framing)
            @Assert(actual.bodyPlan.declaredBodyBytes, expected.bodyPlan.declaredBodyBytes)
            @Assert(actual.bodyPlan.remainingNetworkBodyBytes, expected.bodyPlan.remainingNetworkBodyBytes)
            @Assert(actual.bodyPlan.prefetchedBodyBytes, expected.bodyPlan.prefetchedBodyBytes)
            @Assert(actual.bodyPlan.trailingBufferedBytes, expected.bodyPlan.trailingBufferedBytes)
            @Assert(actual.closeAfterResponse, expected.closeAfterResponse)
            @Assert(actual.pipelinedBytesDetected, expected.pipelinedBytesDetected)
        }
    }

    @TestCase
    public func testCompleteReadRejectsAmbiguousBodyFraming(): Unit {
        var rejected = false
        try {
            let _ = tryOpenSocketHttp11CompleteRead(
                ("POST / HTTP/1.1\r\nHost: example.com\r\n" +
                 "Content-Length: 3\r\nTransfer-Encoding: chunked\r\n\r\nabc").toArray())
        } catch (e: SocketHttp11SessionException) {
            rejected = true
            @Assert(e.code, SocketHttp11SessionErrorCode.ContentLengthWithTransferEncoding)
        }
        @Assert(rejected, true)
    }

    @TestCase
    public func testNativeH1FragmentedHeadFallsBackThenAcceptsNextCompleteRequest(): Unit {
        let prefix = "POST /echo HTTP/1.1\r\nHost: exam"
        @Assert(tryOpenSocketHttp11CompleteRead(prefix.toArray()).isNone(), true)
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.post("/echo", { ctx => let _ = ctx.sendString(ctx.bodyString()) })
        fixture.app.get("/next", { ctx => let _ = ctx.sendString("next") })
        fixture.start()
        let client = fixture.connect()
        try {
            client.write(prefix.toArray())
            client.readTimeout = Some(Duration.millisecond * 30)
            let scratch = Array<UInt8>(1, repeat: 0)
            var incomplete = false
            try { let _ = client.read(scratch) } catch (_: SocketTimeoutException) { incomplete = true }
            @Assert(incomplete, true)
            client.readTimeout = Some(Duration.second)
            client.write("ple.com\r\nContent-Length: 3\r\n\r\nabc".toArray())
            let first = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nabc")
            @Assert(first.contains("HTTP/1.1 200 OK"), true)
            client.write("GET /next HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".toArray())
            let second = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nnext")
            @Assert(second.contains("HTTP/1.1 200 OK"), true)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 2, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }


    @TestCase
    public func testSmallBufferedResponseCoalescesUtf8AndOwnsItsBytes(): Unit {
        let body = "仓颉-body".toArray()
        let writer = makeSmallBufferedInternalWriter("GET", 200,
            SocketHttp11ResponseBodyMode.KnownLength, body.size)
        let head = writer.takeHeadBytes()
        let expected = String.fromUtf8(head) + String.fromUtf8(body)
        match (tryCoalesceSocketHttp11BufferedResponse(writer, head, body)) {
            case Some(wire) =>
                head[0] = UInt8(88)
                body[0] = UInt8(88)
                @Assert(String.fromUtf8(wire), expected)
                @Assert(writer.bodyBytesWritten(), body.size)
                @Assert(writer.state(), SocketHttp11WriterLifecycleState.Completed)
            case None => @Fail("complete small response should coalesce")
        }
    }

    @TestCase
    public func testSmallBufferedResponseHonorsCombined4096ByteLimit(): Unit {
        let probe = makeSmallBufferedInternalWriter("GET", 200,
            SocketHttp11ResponseBodyMode.KnownLength, 4000)
        let headSize = probe.takeHeadBytes().size
        for (total in 4096..4098) {
            let body = Array<UInt8>(total - headSize, repeat: UInt8(97))
            let writer = makeSmallBufferedInternalWriter("GET", 200,
                SocketHttp11ResponseBodyMode.KnownLength, body.size)
            let head = writer.takeHeadBytes()
            @Assert(head.size, headSize)
            match (tryCoalesceSocketHttp11BufferedResponse(writer, head, body)) {
                case Some(wire) =>
                    @Assert(total, 4096)
                    @Assert(wire.size, total)
                    @Assert(writer.state(), SocketHttp11WriterLifecycleState.Completed)
                case None =>
                    @Assert(total, 4097)
                    @Assert(writer.state(), SocketHttp11WriterLifecycleState.HeadCommitted)
                    @Assert(writer.bodyBytesWritten(), 0)
                    @Assert(writer.writeBodyChunkBorrowedForSocket(body).size, body.size)
                    @Assert(writer.finish().size, 0)
            }
        }
    }

    @TestCase
    public func testSmallBufferedResponseFallbackPreservesWriterValidation(): Unit {
        let short = makeSmallBufferedInternalWriter("GET", 200,
            SocketHttp11ResponseBodyMode.KnownLength, 4)
        @Assert(tryCoalesceSocketHttp11BufferedResponse(short,
            short.takeHeadBytes(), "abc".toArray()).isNone(), true)
        @Assert(short.state(), SocketHttp11WriterLifecycleState.HeadCommitted)
        @Assert(short.bodyBytesWritten(), 0)
        let _ = short.writeBodyChunkBorrowedForSocket("abc".toArray())
        var rejected = false
        try {
            let _ = short.finish()
        } catch (_: SocketHttp11WriterException) {
            rejected = true
        }
        @Assert(rejected, true)

        let chunked = makeSmallBufferedInternalWriter("GET", 200,
            SocketHttp11ResponseBodyMode.UnknownLength, 0)
        @Assert(tryCoalesceSocketHttp11BufferedResponse(chunked,
            chunked.takeHeadBytes(), "abc".toArray()).isNone(), true)
        @Assert(chunked.bodyBytesWritten(), 0)
        @Assert(String.fromUtf8(chunked.writeBodyChunkBorrowedForSocket("abc".toArray())),
            "3\r\nabc\r\n")
        @Assert(String.fromUtf8(chunked.finish()), "0\r\n\r\n")

        let headOnly = makeSmallBufferedInternalWriter("HEAD", 200,
            SocketHttp11ResponseBodyMode.KnownLength, 3)
        @Assert(tryCoalesceSocketHttp11BufferedResponse(headOnly,
            headOnly.takeHeadBytes(), "abc".toArray()).isNone(), true)
        @Assert(headOnly.bodyBytesWritten(), 0)
        @Assert(headOnly.finish().size, 0)

        let bodyless = makeSmallBufferedInternalWriter("GET", 204,
            SocketHttp11ResponseBodyMode.Bodyless, 0)
        @Assert(tryCoalesceSocketHttp11BufferedResponse(bodyless,
            bodyless.takeHeadBytes(), "abc".toArray()).isNone(), true)
        @Assert(bodyless.finish().size, 0)

        let empty = makeSmallBufferedInternalWriter("GET", 200,
            SocketHttp11ResponseBodyMode.KnownLength, 0)
        @Assert(tryCoalesceSocketHttp11BufferedResponse(empty,
            empty.takeHeadBytes(), "".toArray()).isNone(), true)
        @Assert(empty.finish().size, 0)
    }

    @TestCase
    public func testNativeH1SmallThenLargeResponseKeepsExactWireOnOneConnection(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        let large = String.fromUtf8(Array<UInt8>(5000, repeat: UInt8(120))) + "-end"
        fixture.app.get("/small", { ctx => let _ = ctx.sendString("仓颉-small") })
        fixture.app.get("/large", { ctx => let _ = ctx.sendString(large) })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write("GET /small HTTP/1.1\r\nHost: example.com\r\n\r\n".toArray())
            let first = readSocketServerEngineShellInternalUntil(client, "\r\n\r\n仓颉-small")
            @Assert(first.split("\r\n\r\n")[1], "仓颉-small")
            @Assert(first.contains("content-length: 12\r\n"), true)
            client.write("GET /large HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".toArray())
            let second = readSocketServerEngineShellInternalUntil(client, "-end")
            @Assert(second.split("\r\n\r\n")[1], large)
            @Assert(second.contains("content-length: 5004\r\n"), true)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 2, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }

    @TestCase
    public func testTlsServerFallsBackMissingAlpnOnlyWhenHttp11IsConfigured(): Unit {
        let mixedPolicy = buildSocketServerEngineShellTlsNegotiationPolicy(
            ["h2", "http/1.1"]
        )
        @Assert(mixedPolicy.alpnPreference, ["h2", "http/1.1"])
        @Assert(mixedPolicy.allowMissingAlpnHttp11Fallback, true)

        let h2OnlyPolicy = buildSocketServerEngineShellTlsNegotiationPolicy(["h2"])
        @Assert(h2OnlyPolicy.alpnPreference, ["h2"])
        @Assert(h2OnlyPolicy.allowMissingAlpnHttp11Fallback, false)

        @Assert(
            selectSocketServerEngineShellTlsApplicationProtocol(
                "",
                ["h2", " HTTP/1.1 "]
            ),
            NativeTlsApplicationProtocol.Http11
        )
        @Assert(
            selectSocketServerEngineShellTlsApplicationProtocol(
                " H2 ",
                ["http/1.1", "h2"]
            ),
            NativeTlsApplicationProtocol.H2
        )

        var rejected = false
        try {
            let _ = selectSocketServerEngineShellTlsApplicationProtocol("", ["h2"])
        } catch (e: NativeTlsProtocolSelectionException) {
            rejected = true
            @Assert(e.negotiatedAlpn, "")
        }
        @Assert(rejected, true)

        rejected = false
        try {
            let _ = selectSocketServerEngineShellTlsApplicationProtocol(
                "acme/1",
                ["http/1.1"]
            )
        } catch (e: NativeTlsProtocolSelectionException) {
            rejected = true
            @Assert(e.negotiatedAlpn, "acme/1")
        }
        @Assert(rejected, true)
    }

    @TestCase
    public func testNativeQueryValuesMatchStdxPercentDecodingContract(): Unit {
        @Assert(
            socketServerEngineShellReadQueryValue(
                "path=%2FMedia%2F%E4%B8%AD%E6%96%87+Name&literal=%252F&plus=%2B",
                "path"
            ) ?? "",
            "/Media/中文 Name"
        )
        @Assert(
            socketServerEngineShellReadQueryValue("literal=%252F", "literal") ?? "",
            "%2F"
        )
        @Assert(
            socketServerEngineShellReadQueryValue("plus=%2B", "plus") ?? "",
            "+"
        )
        @Assert(
            socketServerEngineShellReadQueryValue("na%6De=value", "name") ?? "",
            "value"
        )
        @Assert(
            socketServerEngineShellReadQueryValue("bad=%ZZ%", "bad") ?? "",
            "%ZZ%"
        )
    }

    @TestCase
    public func testNativeH1DispatchExposesDecodedQueryToCtx(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.get("/query", { ctx =>
            let _ = ctx.sendString(
                (ctx.queryDefault("path", "missing")) + "|" +
                (ctx.queryDefault("plus", "missing"))
            )
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write(
                (
                    "GET /query?path=%2FMedia%2F%E4%B8%AD%E6%96%87+Name&plus=%2B HTTP/1.1\r\n" +
                    "Host: example.com\r\nConnection: close\r\n\r\n"
                ).toArray()
            )
            let response = readSocketServerEngineShellInternalUntil(
                client,
                "/Media/中文 Name|+"
            )
            @Assert(response.contains("HTTP/1.1 200 OK"), true)
            @Assert(response.contains("/Media/中文 Name|+"), true)
            fixture.awaitConnectionTask()
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }

    @TestCase
    public func testNativeH1PreservesRepeatedSetCookieValuesOnWire(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.get("/cookies", { ctx =>
            let _ = ctx
                .setCookie("first", "one", httpOnly: true)
                .setCookie("second", "two", secure: true)
                .sendString("ok")
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write(
                "GET /cookies HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".toArray()
            )
            let response = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nok")
            @Assert(response.contains("set-cookie: first=one; Path=/; HttpOnly"), true)
            @Assert(response.contains("set-cookie: second=two; Path=/; Secure"), true)
            @Assert(response.split("set-cookie: ").size, 3)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 1, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }

    @TestCase
    public func testNativeH1ChunkedBodyKeepsAliveAfterBoundedMetadata(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
        fixture.app.post("/chunk", { ctx =>
            let _ = ctx.sendString(ctx.bodyString())
        })
        fixture.app.get("/next", { ctx =>
            let _ = ctx.sendString("next")
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write(
                (
                    "POST /chunk HTTP/1.1\r\nHost: example.com\r\n" +
                    "Transfer-Encoding: chunked\r\nConnection: keep-alive\r\n\r\n" +
                    "4\r\nWiki\r\n5\r\npedia\r\n0\r\nX-Trace: accepted\r\n\r\n"
                ).toArray()
            )
            let first = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nWikipedia")
            @Assert(first.contains("HTTP/1.1 200 OK"), true)
            client.write(
                "GET /next HTTP/1.1\r\nHost: example.com\r\nConnection: close\r\n\r\n".toArray()
            )
            let second = readSocketServerEngineShellInternalUntil(client, "\r\n\r\nnext")
            @Assert(second.contains("HTTP/1.1 200 OK"), true)
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 2, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }

    @TestCase
    public func testNativeH1RejectsOversizedChunkAndTrailerMetadata(): Unit {
        let oversizedChunkLine = ArrayList<UInt8>()
        appendSocketServerEngineShellInternalRepeatedByte(
            oversizedChunkLine,
            UInt8(0x61),
            SOCKET_SERVER_ENGINE_SHELL_CHUNK_SIZE_LINE_LIMIT + 1
        )
        appendSocketServerEngineShellInternalText(oversizedChunkLine, "\r\n")
        assertSocketServerEngineShellInternalRejectsChunkMetadata(
            oversizedChunkLine.toArray()
        )

        let oversizedTrailerLine = ArrayList<UInt8>()
        appendSocketServerEngineShellInternalText(oversizedTrailerLine, "0\r\nX:")
        appendSocketServerEngineShellInternalRepeatedByte(
            oversizedTrailerLine,
            UInt8(0x61),
            SOCKET_SERVER_ENGINE_SHELL_TRAILER_LINE_LIMIT
        )
        appendSocketServerEngineShellInternalText(oversizedTrailerLine, "\r\n\r\n")
        assertSocketServerEngineShellInternalRejectsChunkMetadata(
            oversizedTrailerLine.toArray()
        )

        let oversizedTrailerTotal = ArrayList<UInt8>()
        appendSocketServerEngineShellInternalText(oversizedTrailerTotal, "0\r\n")
        for (index in 0..3) {
            appendSocketServerEngineShellInternalText(
                oversizedTrailerTotal,
                "X-${index}:"
            )
            appendSocketServerEngineShellInternalRepeatedByte(
                oversizedTrailerTotal,
                UInt8(0x62),
                6000
            )
            appendSocketServerEngineShellInternalText(oversizedTrailerTotal, "\r\n")
        }
        appendSocketServerEngineShellInternalText(oversizedTrailerTotal, "\r\n")
        assertSocketServerEngineShellInternalRejectsChunkMetadata(
            oversizedTrailerTotal.toArray()
        )

        let tooManyTrailers = ArrayList<UInt8>()
        appendSocketServerEngineShellInternalText(tooManyTrailers, "0\r\n")
        var field: Int64 = 0
        while (field <= SOCKET_SERVER_ENGINE_SHELL_TRAILER_FIELD_LIMIT) {
            appendSocketServerEngineShellInternalText(
                tooManyTrailers,
                "X-${field}: value\r\n"
            )
            field += 1
        }
        appendSocketServerEngineShellInternalText(tooManyTrailers, "\r\n")
        assertSocketServerEngineShellInternalRejectsChunkMetadata(
            tooManyTrailers.toArray()
        )
    }

    @TestCase
    public func testExpectedConnectionEndClassifierIsTyped(): Unit {
        @Assert(
            socketServerEngineShellIsExpectedConnectionEnd(
                SocketTimeoutException("read data timeout")
            ),
            true
        )
        @Assert(
            socketServerEngineShellIsExpectedConnectionEnd(
                SocketException("Connection reset by peer")
            ),
            true
        )
        @Assert(
            socketServerEngineShellIsExpectedConnectionEnd(
                Exception("handler failed")
            ),
            false
        )
        var escaped = false
        try {
            containSocketServerEngineShellExpectedConnectionEnd(
                Exception("programming failure")
            )
        } catch (_: Exception) {
            escaped = true
        }
        @Assert(escaped, true)
    }

    @TestCase
    public func testRequestRejectionClassifierPreservesStatusTaxonomyAndInternalState(): Unit {
        @Assert(
            SocketServerEngineShellRequestRejectionKind.RequestTimeout.ordinalValue(),
            Int64(4)
        )
        @Assert(
            SocketServerEngineShellRequestRejectionKind.RequestTimeout.toString(),
            "REQUEST_TIMEOUT"
        )
        @Assert(
            SocketServerEngineShellRequestRejectionKind.ExpectationFailed.ordinalValue(),
            Int64(5)
        )
        @Assert(
            SocketServerEngineShellRequestRejectionKind.ExpectationFailed.toString(),
            "EXPECTATION_FAILED"
        )
        @Assert(
            socketServerEngineShellHeadFailureRejectionKind(
                SocketHttp11HeadException(
                    SocketHttp11HeadErrorCode.MalformedHeader,
                    "malformed header"
                )
            ) ?? SocketServerEngineShellRequestRejectionKind.UriTooLong,
            SocketServerEngineShellRequestRejectionKind.BadRequest
        )
        @Assert(
            socketServerEngineShellHeadFailureRejectionKind(
                SocketHttp11HeadException(
                    SocketHttp11HeadErrorCode.UnsupportedVersion,
                    "unsupported version"
                )
            ) ?? SocketServerEngineShellRequestRejectionKind.BadRequest,
            SocketServerEngineShellRequestRejectionKind.HttpVersionNotSupported
        )
        @Assert(
            socketServerEngineShellHeadFailureRejectionKind(
                SocketHttp11HeadException(
                    SocketHttp11HeadErrorCode.RequestTargetTooLong,
                    "request target limit"
                )
            ) ?? SocketServerEngineShellRequestRejectionKind.BadRequest,
            SocketServerEngineShellRequestRejectionKind.UriTooLong
        )
        @Assert(
            socketServerEngineShellHeadFailureRejectionKind(
                SocketHttp11HeadException(
                    SocketHttp11HeadErrorCode.HeaderFieldsTooLarge,
                    "header field limit"
                )
            ) ?? SocketServerEngineShellRequestRejectionKind.BadRequest,
            SocketServerEngineShellRequestRejectionKind.HeaderFieldsTooLarge
        )
        @Assert(
            socketServerEngineShellHeadFailureRejectionKind(
                SocketHttp11HeadException(
                    SocketHttp11HeadErrorCode.LimitExceeded,
                    "legacy unclassified limit"
                )
            ) == None,
            true
        )
        @Assert(
            socketServerEngineShellSessionFailureRejectionKind(
                SocketHttp11SessionException(
                    SocketHttp11SessionErrorCode.InvalidContentLength,
                    "invalid content length"
                )
            ) ?? SocketServerEngineShellRequestRejectionKind.UriTooLong,
            SocketServerEngineShellRequestRejectionKind.BadRequest
        )
        @Assert(
            socketServerEngineShellSessionFailureRejectionKind(
                SocketHttp11SessionException(
                    SocketHttp11SessionErrorCode.InvalidState,
                    "invalid internal state"
                )
            ) == None,
            true
        )
    }

    @TestCase
    public func testFailedTurnSettlementDistinguishesKeepAliveWaitAndStartedRequest(): Unit {
        let keepAliveControl = SocketServerEngineShellRuntimeControl()
        keepAliveControl.connectionAccepted()
        keepAliveControl.keepAliveWaitStarted()
        settleSocketServerEngineShellFailedTurn(
            keepAliveControl,
            true,
            false
        )
        keepAliveControl.connectionClosed()
        assertSocketServerEngineShellInternalSettled(keepAliveControl, 0, 0)

        let requestControl = SocketServerEngineShellRuntimeControl()
        requestControl.connectionAccepted()
        requestControl.requestStarted()
        settleSocketServerEngineShellFailedTurn(
            requestControl,
            false,
            true
        )
        requestControl.connectionClosed()
        assertSocketServerEngineShellInternalSettled(requestControl, 0, 1)
    }

    @TestCase
    public func testNativeH1RequestDrainWaitIsBoundedAndObservesSettlement(): Unit {
        let control = SocketServerEngineShellRuntimeControl()
        control.requestStarted()
        @Assert(
            control.awaitInFlightRequestsSettled(
                timeout: Duration.millisecond * 20
            ),
            false
        )
        control.requestRejected(true)
        @Assert(
            control.awaitInFlightRequestsSettled(
                timeout: Duration.millisecond * 20
            ),
            true
        )
    }

    @TestCase
    public func testKeepAliveHeaderTimeoutCompletesConnectionTaskAndSettlesCounters(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(
            Duration.millisecond * 100
        )
        fixture.app.get("/ok", { ctx =>
            let _ = ctx.sendString("ok")
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write(
                "GET /ok HTTP/1.1\r\nHost: example.com\r\nConnection: keep-alive\r\n\r\n".toArray()
            )
            let response = readSocketServerEngineShellInternalUntil(
                client,
                "\r\n\r\nok"
            )
            @Assert(response.contains("HTTP/1.1 200 OK"), true)

            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 1, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }

    @TestCase
    public func testKeepAlivePeerAbortCompletesConnectionTaskAndSettlesCounters(): Unit {
        let fixture = SocketServerEngineShellInternalFixture(
            Duration.second * 2
        )
        fixture.app.get("/ok", { ctx =>
            let _ = ctx.sendString("ok")
        })
        fixture.start()
        let client = fixture.connect()
        try {
            client.readTimeout = Some(Duration.second)
            client.write(
                "GET /ok HTTP/1.1\r\nHost: example.com\r\nConnection: keep-alive\r\n\r\n".toArray()
            )
            let response = readSocketServerEngineShellInternalUntil(
                client,
                "\r\n\r\nok"
            )
            @Assert(response.contains("HTTP/1.1 200 OK"), true)

            client.linger = Duration.millisecond * 0
            client.close()
            fixture.awaitConnectionTask()
            assertSocketServerEngineShellInternalSettled(fixture.control, 1, 0)
        } finally {
            fixture.closeClient(client)
            fixture.close()
        }
    }
}

class SocketServerEngineShellInternalFixture {
    let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
    let option: ServerEngineListenOption
    let app = App(config: Config(enableNetworkChangeNotice: false))
    let control = SocketServerEngineShellRuntimeControl()
    var connectionTask: ?Future<Unit> = None

    init(readHeaderTimeout: Duration) {
        option = ServerEngineListenOption(
            "127.0.0.1",
            0,
            Duration.second,
            Duration.second,
            readHeaderTimeout,
            1024 * 1024,
            "",
            "",
            false
        )
    }

    func start(): Unit {
        listener.bind()
        connectionTask = Some(spawn {
            let accepted = listener.accept()
            match (control.registerAcceptedConnection(accepted)) {
                case Some(connectionId) =>
                    serveSocketServerEngineShellAcceptedConnection(
                        accepted,
                        app,
                        option,
                        control,
                        connectionId
                    )
                case None =>
                    if (!accepted.isClosed()) {
                        accepted.close()
                    }
                    throw Exception(
                        "socket server engine shell internal fixture rejected accepted connection"
                    )
            }
        })
    }

    func connect(): TcpSocket {
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("socket server engine shell internal test has no loopback port")
        let client = TcpSocket("127.0.0.1", port)
        client.connect(timeout: Some(Duration.second))
        client
    }

    func awaitConnectionTask(): Unit {
        match (connectionTask) {
            case Some(task) => task.get(Duration.second * 3)
            case None => throw Exception("socket server engine shell internal task was not started")
        }
    }

    func closeClient(client: TcpSocket): Unit {
        if (!client.isClosed()) {
            try { client.close() } catch (_: Exception) {}
        }
    }

    func close(): Unit {
        if (!listener.isClosed()) {
            try { listener.close() } catch (_: Exception) {}
        }
    }
}

func readSocketServerEngineShellInternalUntil(
    socket: TcpSocket,
    target: String
): String {
    let out = ArrayList<UInt8>()
    let buf = Array<UInt8>(1024, repeat: 0)
    while (true) {
        let n = socket.read(buf)
        if (n <= 0) {
            break
        }
        var index: Int64 = 0
        while (index < n) {
            out.add(buf[index])
            index += 1
        }
        let text = String.fromUtf8(out.toArray())
        if (text.contains(target)) {
            return text
        }
    }
    String.fromUtf8(out.toArray())
}

func assertSocketServerEngineShellInternalSettled(
    control: SocketServerEngineShellRuntimeControl,
    completedRequests: Int64,
    rejectedRequests: Int64
): Unit {
    let snapshot = control.runtimeCounterSnapshot()
    @Assert(snapshot.activeConnections, Int64(0))
    @Assert(snapshot.activeKeepAliveConnections, Int64(0))
    @Assert(snapshot.inFlightRequests, Int64(0))
    @Assert(snapshot.completedRequests, completedRequests)
    @Assert(snapshot.rejectedRequests, rejectedRequests)
}

func assertSocketServerEngineShellInternalRejectsChunkMetadata(metadata: Array<UInt8>): Unit {
    let fixture = SocketServerEngineShellInternalFixture(Duration.second * 2)
    fixture.app.post("/chunk-limit", { ctx =>
        let _ = ctx.sendString(ctx.bodyString())
    })
    fixture.start()
    let client = fixture.connect()
    try {
        client.write(
            (
                "POST /chunk-limit HTTP/1.1\r\nHost: example.com\r\n" +
                "Transfer-Encoding: chunked\r\nConnection: close\r\n\r\n"
            ).toArray()
        )
        client.write(metadata)
        fixture.awaitConnectionTask()
        assertSocketServerEngineShellInternalSettled(fixture.control, 0, 1)
    } finally {
        fixture.closeClient(client)
        fixture.close()
    }
}

func appendSocketServerEngineShellInternalText(
    out: ArrayList<UInt8>,
    value: String
): Unit {
    for (byte in value.toArray()) {
        out.add(byte)
    }
}

func appendSocketServerEngineShellInternalRepeatedByte(
    out: ArrayList<UInt8>,
    value: UInt8,
    count: Int64
): Unit {
    var index: Int64 = 0
    while (index < count) {
        out.add(value)
        index += 1
    }
}

func makeSmallBufferedInternalWriter(
    method: String,
    status: Int64,
    mode: SocketHttp11ResponseBodyMode,
    length: Int64
): SocketHttp11ResponseWriterLifecycle {
    let session = SocketHttp11ConnectionSession()
    session.appendHeadBytes("${method} /buffer HTTP/1.1\r\nHost: example.com\r\n\r\n".toArray())
    match (session.tryOpenRequest()) {
        case Some(request) => SocketHttp11ResponseWriterLifecycle(
            buildSocketHttp11ResponseWritePlan(request, status,
                Array<SocketHttp11Header>(0, repeat: SocketHttp11Header("", "")),
                mode, declaredBodyBytes: length))
        case None => @Fail("complete request should open")
    }
}
