package ignite.tests

import ignite.*
import ignite.client.*
import ignite.native_h2.*
import std.net.{IPSocketAddress, TcpServerSocket, TcpSocket}
import std.sync.AtomicBool

@Test
public class ClientNativeEndpointOverrideTestSuite {
    @TestCase
    public func testNativeH1OverrideConnectsWithoutChangingHost(): Unit {
        let listener = nativeEndpointOverrideListener("127.0.0.1:0")
        let port = nativeEndpointOverridePort(listener)
        let serverFuture = spawn {
            nativeEndpointOverrideServeOnce(listener, "h1-override")
        }
        let client = nativeEndpointOverrideH1Client()
            .nativeHostOverride("service.invalid", "127.0.0.1")
        try {
            let response = client.get("http://service.invalid:${port}/h1")
            @Assert(response.body(), "h1-override")
            let wire = serverFuture.get(Duration.second * 2)
            @Assert(
                nativeEndpointOverrideContains(
                    wire,
                    "Host: service.invalid:${port}\r\n"
                ),
                true
            )
        } finally {
            client.close()
            nativeEndpointOverrideClose(listener)
        }
    }

    @TestCase
    public func testRequestOverrideWinsClientDefault(): Unit {
        let listener = nativeEndpointOverrideListener("127.0.0.1:0")
        let port = nativeEndpointOverridePort(listener)
        let serverFuture = spawn {
            nativeEndpointOverrideServeOnce(listener, "request-wins")
        }
        let client = nativeEndpointOverrideH1Client()
            .nativeHostOverride("service.invalid", "192.0.2.1")
        try {
            let response = client.request()
                .method("GET")
                .url("http://service.invalid:${port}/request")
                .nativeHostOverride("service.invalid", "127.0.0.1")
                .send()
            @Assert(response.body(), "request-wins")
            let wire = serverFuture.get(Duration.second * 2)
            @Assert(
                nativeEndpointOverrideContains(wire, "GET /request HTTP/1.1\r\n"),
                true
            )
        } finally {
            client.close()
            nativeEndpointOverrideClose(listener)
        }
    }

    @TestCase
    public func testNativeH2OverridePreservesAuthority(): Unit {
        let port = reserveServerEngineAbstractionLoopbackPort()
        let ready = AtomicBool(false)
        let app = App(config: Config(enableNetworkChangeNotice: false))
        useExperimentalNativeH2ServerEngine(app)
        app.onStartupObserve({ event =>
            if (event.phase == "ready") {
                ready.store(true)
            }
        })
        app.get("/h2", { ctx =>
            let _ = ctx.sendString(ctx.header("host") ?? "missing")
        })
        let serverFuture = spawn { app.listen("127.0.0.1", port) }
        let client = RestClient(
            readTimeout: Duration.second * 2,
            writeTimeout: Duration.second * 2,
            poolSize: 1
        )
            .allowExperimentalTransport()
            .preferTransportBackend("ignite-native-h2-client")
            .nativeHostOverride("service.invalid", "127.0.0.1")
        try {
            nativeEndpointOverrideWaitForReady(ready)
            let response = client.get("http://service.invalid:${port}/h2")
            @Assert(response.body(), "service.invalid:${port}")
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(app, serverFuture)
        }
    }

    @TestCase
    public func testPhysicalEndpointSeparatesNativeH1PoolEntries(): Unit {
        let listener = nativeEndpointOverrideListener("127.0.0.1:0")
        let port = nativeEndpointOverridePort(listener)
        let serverFuture = spawn {
            nativeEndpointOverrideServeTwoConnections(listener)
        }
        let client = nativeEndpointOverrideH1Client()
            .nativeHostOverride("service.invalid", "127.0.0.1")
        try {
            let url = "http://service.invalid:${port}/pool"
            let first = client.get(url)
            @Assert(first.body(), "first-endpoint")
            let second = client.request()
                .method("GET")
                .url(url)
                .nativeHostOverride("service.invalid", "localhost")
                .send()
            @Assert(second.body(), "second-endpoint")
            @Assert(serverFuture.get(Duration.second * 2), Int64(2))
        } finally {
            client.close()
            nativeEndpointOverrideClose(listener)
        }
    }

    @TestCase
    public func testStdxSelectionRejectsOverrideBeforeNetwork(): Unit {
        let client = RestClient(
            readTimeout: Duration.millisecond * 100,
            writeTimeout: Duration.millisecond * 100,
            poolSize: 1
        ).nativeHostOverride("service.invalid", "127.0.0.1")
        try {
            var message = ""
            try {
                let _ = client.get("http://service.invalid:8/stdx")
            } catch (e: Exception) {
                message = e.message
            }
            @Assert(message, "native host override requires a Native backend")
        } finally {
            client.close()
        }
    }

    @TestCase
    public func testHttpsSelectionRejectsCleartextOnlyOverride(): Unit {
        let client = nativeEndpointOverrideH1Client()
            .nativeHostOverride("service.invalid", "127.0.0.1")
        try {
            var message = ""
            try {
                let _ = client.get("https://service.invalid:443/https")
            } catch (e: Exception) {
                message = e.message
            }
            @Assert(
                message,
                "native host override currently supports cleartext http targets only"
            )
        } finally {
            client.close()
        }
    }

    @TestCase
    public func testEmptyOverrideValuesAreRejected(): Unit {
        var logicalMessage = ""
        try {
            let client = RestClient(poolSize: 1).nativeHostOverride("", "127.0.0.1")
            client.close()
        } catch (e: Exception) {
            logicalMessage = e.message
        }
        @Assert(
            logicalMessage,
            "native host override logicalHost must not be empty"
        )

        var connectMessage = ""
        try {
            let client = RestClient(poolSize: 1).nativeHostOverride("service.invalid", "")
            client.close()
        } catch (e: Exception) {
            connectMessage = e.message
        }
        @Assert(
            connectMessage,
            "native host override connectHost must not be empty"
        )
    }
}

func nativeEndpointOverrideH1Client(): RestClient {
    RestClient(
        readTimeout: Duration.second * 2,
        writeTimeout: Duration.second * 2,
        poolSize: 1
    )
        .allowExperimentalTransport()
        .preferTransportBackend("ignite-native-h1-client")
}

func nativeEndpointOverrideListener(address: String): TcpServerSocket {
    let listener = TcpServerSocket(bindAt: IPSocketAddress.parse(address))
    listener.bind()
    listener
}

func nativeEndpointOverridePort(listener: TcpServerSocket): UInt16 {
    (listener.localAddress as IPSocketAddress)?.port ??
        throw Exception("native endpoint override test could not read listener port")
}

func nativeEndpointOverrideServeOnce(
    listener: TcpServerSocket,
    body: String
): String {
    let accepted = listener.accept()
    try {
        let requestText = nativeEndpointOverrideRead(accepted)
        accepted.write(
            ("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\n" +
            "Connection: close\r\n\r\n" + body).toArray()
        )
        requestText
    } finally {
        try { accepted.close() } catch (_: Exception) {}
    }
}

func nativeEndpointOverrideServeTwoConnections(listener: TcpServerSocket): Int64 {
    let first = listener.accept()
    try {
        let _ = nativeEndpointOverrideRead(first)
        let firstBody = "first-endpoint"
        first.write(
            ("HTTP/1.1 200 OK\r\nContent-Length: ${firstBody.size}\r\n" +
            "Connection: keep-alive\r\n\r\n" + firstBody).toArray()
        )
        let second = listener.accept()
        try {
            let _ = nativeEndpointOverrideRead(second)
            let secondBody = "second-endpoint"
            second.write(
                ("HTTP/1.1 200 OK\r\nContent-Length: ${secondBody.size}\r\n" +
                "Connection: close\r\n\r\n" + secondBody).toArray()
            )
            Int64(2)
        } finally {
            try { second.close() } catch (_: Exception) {}
        }
    } finally {
        try { first.close() } catch (_: Exception) {}
    }
}

func nativeEndpointOverrideRead(socket: TcpSocket): String {
    let wire = Array<UInt8>(4096, repeat: 0)
    let read = socket.read(wire)
    String.fromUtf8(nativeEndpointOverrideByteSlice(wire, read))
}

func nativeEndpointOverrideByteSlice(
    input: Array<UInt8>,
    length: Int64
): Array<UInt8> {
    let out = Array<UInt8>(length, repeat: 0)
    var i: Int64 = 0
    while (i < length) {
        out[i] = input[i]
        i += 1
    }
    out
}

func nativeEndpointOverrideContains(text: String, target: String): Bool {
    let input = text.toRuneArray()
    let expected = target.toRuneArray()
    if (expected.size == 0) {
        return true
    }
    var i: Int64 = 0
    while (i + expected.size <= input.size) {
        var matched = true
        var j: Int64 = 0
        while (j < expected.size) {
            if (input[i + j] != expected[j]) {
                matched = false
                break
            }
            j += 1
        }
        if (matched) {
            return true
        }
        i += 1
    }
    false
}

func nativeEndpointOverrideWaitForReady(ready: AtomicBool): Unit {
    var attempts: Int64 = 0
    while (!ready.load() && attempts < 400) {
        sleep(Duration.millisecond * 5)
        attempts += 1
    }
    if (!ready.load()) {
        throw Exception("native endpoint override H2 fixture did not become ready")
    }
}

func nativeEndpointOverrideClose(listener: TcpServerSocket): Unit {
    try {
        if (!listener.isClosed()) {
            listener.close()
        }
    } catch (_: Exception) {}
}
