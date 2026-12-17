import ignite.*
import ignite.client.*
import std.env.getVariable

main() {
    let port = getVariable("IGNITE_CONTRACT_V1_PORT") ?? "18901"
    let baseUrl = "http://127.0.0.1:${port}"
    let client = ContractV1Client(baseUrl)

    try {
        let response = client.echo(
            ContractV1EchoRequest(
                "sample-1",
                "hello from the shared contract",
                2
            )
        )
        requireSampleEqual(
            "sample-1",
            response.requestId,
            "requestId"
        )
        requireSampleEqual(
            "hello from the shared contract",
            response.message,
            "message"
        )
        requireSampleEqual("2", response.count.toString(), "count")

        let malformed = client.rawPost("{not-json", "application/json")
        requireSampleEqual("400", malformed.status.toString(), "malformed status")
        let malformedError = decodeContractV1Error(malformed.body())
        requireSampleEqual(
            "invalid_request",
            malformedError.code,
            "malformed error code"
        )

        let wrongType = client.rawPost(
            "{\"contract\":\"ignite.contract.echo.v1\"}",
            "text/plain"
        )
        requireSampleEqual("415", wrongType.status.toString(), "media status")
        let mediaError = decodeContractV1Error(wrongType.body())
        requireSampleEqual(
            "unsupported_media_type",
            mediaError.code,
            "media error code"
        )

        let recovered = client.echo(
            ContractV1EchoRequest("sample-recovered", "server remains usable", 1)
        )
        requireSampleEqual(
            "server remains usable",
            recovered.message,
            "recovery"
        )
        println(
            "positive=200 typed=ok malformed=400 application/json " +
            "wrong_content_type=415 recovery=pass result=accepted"
        )
    } finally {
        client.close()
    }

    let refused = ContractV1Client("http://127.0.0.1:1")
    try {
        try {
            let _ = refused.echo(
                ContractV1EchoRequest("sample-refused", "no listener", 1)
            )
            throw Exception("connection refusal did not fail")
        } catch (_: ContractV1TransportException) {
            println("connection_refusal=typed-transport-error result=accepted")
        }
    } finally {
        refused.close()
    }
}

func requireSampleEqual(expected: String, actual: String, label: String): Unit {
    if (expected != actual) {
        throw Exception(
            "${label}: expected=${expected}, actual=${actual}"
        )
    }
}
