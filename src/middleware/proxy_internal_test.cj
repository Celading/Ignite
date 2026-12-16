package ignite.middleware

import std.collection.ArrayList
import std.io.InputStream
import std.net.{IPSocketAddress, TcpServerSocket}

@Test
public class ProxyClientProviderInternalTestSuite {
    @TestCase
    public func testCompletedFramedBodyDoesNotCloseReturnedConnection(): Unit {
        let source = ProxyBodyLifecycleTestStream()
        let body = StdxProxyResponseBodyStream(source, Some(1), false)
        @Assert(body.read(Array<Byte>(1, repeat: 0)), 1)
        body.close()
        body.close()
        @Assert(source.closes, 0)
        @Assert(body.isClosed(), true)
        @Assert(body.read(Array<Byte>(1, repeat: 0)), 0)
    }

    @TestCase
    public func testChunkedCompletionAndCloseDelimitedCleanupDiffer(): Unit {
        for (closeAfterEof in [false, true]) {
            let source = ProxyBodyLifecycleTestStream()
            let body = StdxProxyResponseBodyStream(source, None, closeAfterEof)
            @Assert(body.read(Array<Byte>(1, repeat: 0)), 1)
            @Assert(body.read(Array<Byte>(1, repeat: 0)), 0)
            body.close()
            body.close()
            @Assert(source.closes, if (closeAfterEof) { 1 } else { 0 })
        }
    }

    @TestCase
    public func testIncompleteOrFailedBodyStillClosesOnce(): Unit {
        let emptyReadSource = ProxyBodyLifecycleTestStream()
        let emptyRead = StdxProxyResponseBodyStream(emptyReadSource, None, false)
        @Assert(emptyRead.read([]), 0)
        emptyRead.close()
        @Assert(emptyReadSource.closes, 1)
        let shortSource = ProxyBodyLifecycleTestStream()
        let shortBody = StdxProxyResponseBodyStream(shortSource, Some(2), false)
        @Assert(shortBody.read(Array<Byte>(1, repeat: 0)), 1)
        @Assert(shortBody.read(Array<Byte>(1, repeat: 0)), 0)
        shortBody.close()
        @Assert(shortSource.closes, 1)
        let failedSource = ProxyBodyLifecycleTestStream(failRead: true)
        let failedBody = StdxProxyResponseBodyStream(failedSource, Some(1), false)
        var failed = false
        try { let _ = failedBody.read(Array<Byte>(1, repeat: 0)) }
        catch (e: Exception) { failed = e.message == "body-read-failure" }
        @Assert(failed, true)
        failedBody.close()
        @Assert(failedSource.closes, 1)
    }

    @TestCase
    public func testCompletedProxyBodyClosePreservesSameUpstreamConnection(): Unit {
        let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
        listener.bind()
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("proxy reuse test could not reserve loopback port")
        let serverFuture = spawn {
            let socket = listener.accept()
            socket.readTimeout = Some(Duration.second * 2)
            socket.writeTimeout = Some(Duration.second * 2)
            try {
                for (_ in 0..2) {
                    var head = ""
                    let one = Array<Byte>(1, repeat: 0)
                    while (!head.endsWith("\r\n\r\n")) {
                        if (socket.read(one) != 1) { throw Exception("upstream connection closed before next request") }
                        head += String.fromUtf8(one)
                    }
                    socket.write("HTTP/1.1 200 OK\r\nContent-Length: 1\r\n\r\nx".toArray())
                }
            } finally { socket.close() }
        }
        let provider = StdxProxyClientProviderAdapter(ProxyConfig("http://127.0.0.1:${port}", timeout: Duration.second * 2))
        try {
            for (_ in 0..2) {
                let response = provider.send(ProxyRequestView("GET", "http://127.0.0.1:${port}/reuse", ArrayList<(String, String)>()))
                @Assert(response.status, UInt16(200))
                @Assert(readProxyProviderTestBody(response.body), "x")
                match (response.body) {
                    case resource: Resource => resource.close()
                    case _ => throw Exception("proxy body lacks cleanup surface")
                }
            }
            let _ = serverFuture.get(Duration.second * 2)
        } finally {
            provider.client().close()
            listener.close()
        }
    }

    @TestCase
    public func testProxyProviderMaterializesOnceAtFirstRealWireDispatch(): Unit {
        let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
        listener.bind()
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("proxy provider test could not reserve loopback port")
        let serverFuture = spawn {
            for (turn in 1..3) {
                let socket = listener.accept()
                socket.readTimeout = Some(Duration.second * 2)
                socket.writeTimeout = Some(Duration.second * 2)
                try {
                    let request = Array<UInt8>(2048, repeat: 0)
                    let _ = socket.read(request)
                    let body = "proxy-provider-${turn}"
                    socket.write(
                        ("HTTP/1.1 200 OK\r\nContent-Length: ${body.toArray().size}\r\n" +
                        "Connection: close\r\n\r\n${body}").toArray()
                    )
                } finally {
                    try { socket.close() } catch (_: Exception) {}
                }
            }
        }
        let provider = StdxProxyClientProviderAdapter(
            ProxyConfig(
                "http://127.0.0.1:${port}",
                timeout: Duration.second * 2
            )
        )
        try {
            @Assert(provider.materializationCount(), Int64(0))
            let first = provider.send(
                ProxyRequestView(
                    "GET",
                    "http://127.0.0.1:${port}/first",
                    ArrayList<(String, String)>()
                )
            )
            @Assert(first.status, UInt16(200))
            @Assert(readProxyProviderTestBody(first.body), "proxy-provider-1")
            @Assert(provider.materializationCount(), Int64(1))
            let second = provider.send(
                ProxyRequestView(
                    "GET",
                    "http://127.0.0.1:${port}/second",
                    ArrayList<(String, String)>()
                )
            )
            @Assert(second.status, UInt16(200))
            @Assert(readProxyProviderTestBody(second.body), "proxy-provider-2")
            @Assert(provider.materializationCount(), Int64(1))
            let _ = serverFuture.get(Duration.second * 2)
        } finally {
            try { listener.close() } catch (_: Exception) {}
        }
    }
}

func readProxyProviderTestBody(stream: InputStream): String {
    let output = ArrayList<UInt8>()
    let buffer = Array<UInt8>(256, repeat: 0)
    while (true) {
        let readLen = stream.read(buffer)
        if (readLen <= 0) {
            break
        }
        for (i in 0..readLen) {
            output.add(buffer[i])
        }
    }
    String.fromUtf8(output.toArray())
}

class ProxyBodyLifecycleTestStream <: InputStream & Resource {
    let failRead: Bool
    var emitted = false
    var closes: Int64 = 0
    init(failRead!: Bool = false) { this.failRead = failRead }
    public override func read(buffer: Array<Byte>): Int64 {
        if (failRead) { throw Exception("body-read-failure") }
        if (emitted || buffer.size == 0) { return 0 }
        buffer[0] = 120
        emitted = true
        1
    }
    public func close(): Unit { closes += 1 }
    public func isClosed(): Bool { closes > 0 }
}
