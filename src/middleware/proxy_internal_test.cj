package ignite.middleware

import std.collection.ArrayList
import std.io.InputStream
import std.net.{IPSocketAddress, TcpServerSocket}

@Test
public class ProxyClientProviderInternalTestSuite {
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
