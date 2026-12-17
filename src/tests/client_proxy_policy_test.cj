package ignite.tests

import ignite.client.*
import std.net.{IPSocketAddress, TcpServerSocket}

@Test
public class ClientProxyPolicyTestSuite {
    @TestCase
    public func testExplicitHttpProxyUsesAbsoluteFormOnWire(): Unit {
        let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
        listener.bind()
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("client proxy test could not reserve loopback port")
        let proxyFuture = spawn {
            let accepted = listener.accept()
            try {
                let wire = Array<UInt8>(4096, repeat: 0)
                let read = accepted.read(wire)
                let requestText = String.fromUtf8(clientProxyTestByteSlice(wire, read))
                let body = "proxied"
                accepted.write(
                    ("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\n" +
                    "Connection: close\r\n\r\n" + body).toArray()
                )
                requestText
            } finally {
                try { accepted.close() } catch (_: Exception) {}
            }
        }
        let client = RestClient(
            readTimeout: Duration.second * 2,
            writeTimeout: Duration.second * 2,
            poolSize: 1,
            httpProxy: "http://127.0.0.1:${port}"
        )
        try {
            let response = client.get("http://proxy-origin.invalid:18080/resource?q=1")
            @Assert(response.status, 200)
            @Assert(response.body(), "proxied")
            let requestText = proxyFuture.get(Duration.second * 2)
            @Assert(
                clientProxyTestContains(
                    requestText,
                    "GET http://proxy-origin.invalid:18080/resource?q=1 HTTP/1.1\r\n"
                ),
                true
            )
        } finally {
            client.close()
            try { listener.close() } catch (_: Exception) {}
        }
    }

    @TestCase
    public func testExplicitProxyRejectsNativeBackendBeforeNetwork(): Unit {
        let client = RestClient(
            readTimeout: Duration.millisecond * 100,
            writeTimeout: Duration.millisecond * 100,
            poolSize: 1,
            httpProxy: "http://127.0.0.1:9"
        )
            .allowExperimentalTransport()
            .preferTransportBackend("ignite-native-h1-client")
        try {
            var message = ""
            try {
                let _ = client.get("http://127.0.0.1:8/must-not-connect")
            } catch (e: Exception) {
                message = e.message
            }
            @Assert(
                message,
                "explicit client proxy policy is not supported by Native backends"
            )
        } finally {
            client.close()
        }
    }

    @TestCase
    public func testHttpsProxyDoesNotBlockHttpNativeTarget(): Unit {
        let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
        listener.bind()
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("client proxy scheme test could not reserve loopback port")
        let originFuture = spawn {
            let accepted = listener.accept()
            try {
                let wire = Array<UInt8>(4096, repeat: 0)
                let read = accepted.read(wire)
                let requestText = String.fromUtf8(clientProxyTestByteSlice(wire, read))
                let body = "native-direct"
                accepted.write(
                    ("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\n" +
                    "Connection: close\r\n\r\n" + body).toArray()
                )
                requestText
            } finally {
                try { accepted.close() } catch (_: Exception) {}
            }
        }
        let client = RestClient(
            readTimeout: Duration.second * 2,
            writeTimeout: Duration.second * 2,
            poolSize: 1,
            httpsProxy: "http://127.0.0.1:9"
        )
            .allowExperimentalTransport()
            .preferTransportBackend("ignite-native-h1-client")
        try {
            let response = client.get("http://127.0.0.1:${port}/native-direct")
            @Assert(response.body(), "native-direct")
            let requestText = originFuture.get(Duration.second * 2)
            @Assert(
                clientProxyTestContains(requestText, "GET /native-direct HTTP/1.1\r\n"),
                true
            )
        } finally {
            client.close()
            try { listener.close() } catch (_: Exception) {}
        }
    }

    @TestCase
    public func testNoProxyCannotMixWithExplicitProxy(): Unit {
        var message = ""
        try {
            let client = RestClient(noProxy: true, httpProxy: "http://127.0.0.1:9")
            client.close()
        } catch (e: Exception) {
            message = e.message
        }
        @Assert(message, "noProxy cannot be combined with explicit proxy addresses")
    }

    @TestCase
    public func testNoProxyUsesDirectOriginWire(): Unit {
        let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
        listener.bind()
        let port = (listener.localAddress as IPSocketAddress)?.port ??
            throw Exception("client no-proxy test could not reserve loopback port")
        let originFuture = spawn {
            let accepted = listener.accept()
            try {
                let wire = Array<UInt8>(4096, repeat: 0)
                let read = accepted.read(wire)
                let requestText = String.fromUtf8(clientProxyTestByteSlice(wire, read))
                let body = "direct"
                accepted.write(
                    ("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\n" +
                    "Connection: close\r\n\r\n" + body).toArray()
                )
                requestText
            } finally {
                try { accepted.close() } catch (_: Exception) {}
            }
        }
        let client = RestClient(
            readTimeout: Duration.second * 2,
            writeTimeout: Duration.second * 2,
            poolSize: 1,
            noProxy: true
        )
        try {
            let response = client.get("http://127.0.0.1:${port}/direct")
            @Assert(response.body(), "direct")
            let requestText = originFuture.get(Duration.second * 2)
            @Assert(
                clientProxyTestContains(requestText, "GET /direct HTTP/1.1\r\n"),
                true
            )
        } finally {
            client.close()
            try { listener.close() } catch (_: Exception) {}
        }
    }
}

func clientProxyTestByteSlice(input: Array<UInt8>, length: Int64): Array<UInt8> {
    let out = Array<UInt8>(length, repeat: 0)
    var i: Int64 = 0
    while (i < length) {
        out[i] = input[i]
        i += 1
    }
    out
}

func clientProxyTestContains(text: String, target: String): Bool {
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
