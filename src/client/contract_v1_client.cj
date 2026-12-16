package ignite.client

import ignite.{
    CONTRACT_V1_ECHO_PATH,
    ContractV1Error,
    ContractV1DecodeException,
    ContractV1EchoRequest,
    ContractV1EchoResponse,
    ContractV1HttpException,
    ContractV1TransportException,
    decodeContractV1EchoResponse,
    decodeContractV1Error,
    encodeContractV1Json
}

public class ContractV1Client {
    let _client: RestClient
    let _baseUrl: String
    let _ownsClient: Bool

    public init(baseUrl: String) {
        _client = RestClient(
            readTimeout: Duration.second * 15,
            writeTimeout: Duration.second * 15,
            poolSize: 10
        )
        _baseUrl = normalizedContractV1BaseUrl(baseUrl)
        _ownsClient = true
    }

    public init(baseUrl: String, client: RestClient) {
        _client = client
        _baseUrl = normalizedContractV1BaseUrl(baseUrl)
        _ownsClient = false
    }

    public func echo(request: ContractV1EchoRequest): ContractV1EchoResponse {
        let response = try {
            _client.postJson(
                _baseUrl + CONTRACT_V1_ECHO_PATH,
                encodeContractV1Json(request)
            )
        } catch (e: Exception) {
            throw ContractV1TransportException(e.message)
        }
        let body = response.body()
        if (!response.isSuccess()) {
            let decoded = try {
                decodeContractV1Error(body)
            } catch (e: Exception) {
                throw ContractV1HttpException(
                    response.status,
                    ContractV1Error(
                        "invalid_error_response",
                        "server error body did not match the contract"
                    )
                )
            }
            throw ContractV1HttpException(response.status, decoded)
        }
        try {
            decodeContractV1EchoResponse(body)
        } catch (e: Exception) {
            throw ContractV1DecodeException(
                "server response did not match the contract: ${e.message}"
            )
        }
    }

    public func rawPost(
        json: String,
        contentType: String
    ): ClientResponse {
        try {
            _client.request()
                .method("POST")
                .url(_baseUrl + CONTRACT_V1_ECHO_PATH)
                .header("content-type", contentType)
                .body(json)
                .send()
        } catch (e: Exception) {
            throw ContractV1TransportException(e.message)
        }
    }

    public func close(): Unit {
        if (_ownsClient) {
            _client.close()
        }
    }
}

func normalizedContractV1BaseUrl(baseUrl: String): String {
    let trimmed = baseUrl.trimAscii()
    if (trimmed.size == 0) {
        throw Exception("ContractV1Client baseUrl must not be empty")
    }
    if (trimmed.endsWith("/")) {
        substringFromContractV1Url(trimmed, 0, trimmed.size - 1)
    } else {
        trimmed
    }
}

func substringFromContractV1Url(
    text: String,
    start: Int64,
    endExclusive: Int64
): String {
    let chars = text.toRuneArray()
    var out = ""
    for (i in start..endExclusive) {
        out += chars[i].toString()
    }
    out
}
