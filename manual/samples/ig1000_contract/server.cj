import ignite.*
import std.env.getVariable

main() {
    let port = contractSamplePort(
        getVariable("IGNITE_CONTRACT_V1_PORT") ?? "18901"
    )
    let app = App(config: Config(appName: "ignite-contract-v1"))
    installContractV1EchoSampleApp(app)

    println(
        "[ig1000-contract/server] listening on " +
        "http://127.0.0.1:${port}${CONTRACT_V1_ECHO_PATH}"
    )
    app.listen("127.0.0.1", UInt16(port))
}

func contractSamplePort(raw: String): Int64 {
    if (raw.size == 0) {
        throw Exception("IGNITE_CONTRACT_V1_PORT must not be empty")
    }
    var out: Int64 = 0
    for (r in raw.toRuneArray()) {
        if (r < r'0' || r > r'9') {
            throw Exception("IGNITE_CONTRACT_V1_PORT must be decimal")
        }
        out = out * 10 + Int64(UInt32(r) - UInt32(r'0'))
    }
    if (out < 1 || out > 65535) {
        throw Exception("IGNITE_CONTRACT_V1_PORT must be 1..65535")
    }
    out
}
