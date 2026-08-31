import ignite.*
import std.convert.*
import std.env.getVariable

main() {
    let host = getVariable("IGNITE_WSS_HOST") ?? "0.0.0.0"
    let port = UInt16(Int64.parse(getVariable("IGNITE_WSS_PORT") ?? "19484"))
    let certFile = getVariable("IGNITE_WSS_CERT") ??
        "testdata/tls/server-cert-a.pem"
    let keyFile = getVariable("IGNITE_WSS_KEY") ??
        "testdata/tls/server-key-a.pem"

    let app = App(config: Config(
        appName: "Ignite Native WSS Conformance Testee",
        enableNetworkChangeNotice: false,
        enablePrintRoutes: false,
        tlsCertFile: certFile,
        tlsKeyFile: keyFile,
        enableTlsPrecheck: true
    ))
    app.get("/health", { ctx =>
        _ = ctx.sendString("ignite-native-wss-ready")
    })
    app.ws("/autobahn", WebSocketOptions(
        maxIncomingMessageBytes: 1024 * 1024
    ), { conn =>
        while (true) {
            let message = conn.readMessage()
            if (message.isClose) {
                break
            }
            if (message.isText) {
                conn.writeText(message.text())
            } else {
                conn.writeBinary(message.data)
            }
        }
    })
    app.serverEngine(SocketServerEngineShell(
        selectionLabel: "native-wss-conformance"
    ))
    println(
        "[native-wss-conformance] starting host=${host} port=${port} " +
        "endpoint=wss://localhost:${port}/autobahn"
    )
    app.listen(host, port)
}
