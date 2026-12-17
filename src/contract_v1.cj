package ignite

public let CONTRACT_V1_ID = "ignite.contract.echo.v1"
public let CONTRACT_V1_ECHO_PATH = "/contracts/echo/v1"
public let CONTRACT_V1_JSON_CONTENT_TYPE = "application/json"

public class ContractV1EchoRequest <: JsonEncodable {
    public let requestId: String
    public let message: String
    public let count: Int64

    public init(requestId: String, message: String, count: Int64) {
        this.requestId = requestId
        this.message = message
        this.count = count
    }

    public func toJsonString(): String {
        "{\"contract\":\"${escapeJsonText(CONTRACT_V1_ID)}\"," +
            "\"requestId\":\"${escapeJsonText(requestId)}\"," +
            "\"message\":\"${escapeJsonText(message)}\"," +
            "\"count\":${count}}"
    }

    public func withMessage(message: String): ContractV1EchoRequest {
        ContractV1EchoRequest(requestId, message, count)
    }
}

public class ContractV1EchoResponse <: JsonEncodable {
    public let requestId: String
    public let message: String
    public let count: Int64

    public init(requestId: String, message: String, count: Int64) {
        this.requestId = requestId
        this.message = message
        this.count = count
    }

    public func toJsonString(): String {
        "{\"contract\":\"${escapeJsonText(CONTRACT_V1_ID)}\"," +
            "\"requestId\":\"${escapeJsonText(requestId)}\"," +
            "\"message\":\"${escapeJsonText(message)}\"," +
            "\"count\":${count}}"
    }
}

public class ContractV1Error <: JsonEncodable {
    public let code: String
    public let message: String

    public init(code: String, message: String) {
        this.code = code
        this.message = message
    }

    public func toJsonString(): String {
        "{\"contract\":\"${escapeJsonText(CONTRACT_V1_ID)}\"," +
            "\"code\":\"${escapeJsonText(code)}\"," +
            "\"message\":\"${escapeJsonText(message)}\"}"
    }
}

public class ContractV1DecodeException <: Exception {
    public init(message: String) {
        super(message)
    }
}

public class ContractV1HttpException <: Exception {
    public let status: UInt16
    public let error: ContractV1Error

    public init(status: UInt16, error: ContractV1Error) {
        super("${error.code}: ${error.message} (HTTP ${status})")
        this.status = status
        this.error = error
    }
}

public class ContractV1TransportException <: Exception {
    public init(message: String) {
        super(message)
    }
}

public func encodeContractV1Json(value: JsonEncodable): String {
    defaultJsonEncoder(value)
}

public func decodeContractV1EchoRequest(json: String): ContractV1EchoRequest {
    let value = parseJsonValue(json)
    requireContractV1Object(value)
    requireContractV1Id(value)
    ContractV1EchoRequest(
        requireContractV1String(value, "requestId"),
        requireContractV1String(value, "message"),
        requireContractV1Count(value)
    )
}

public func decodeContractV1EchoResponse(json: String): ContractV1EchoResponse {
    let value = parseJsonValue(json)
    requireContractV1Object(value)
    requireContractV1Id(value)
    ContractV1EchoResponse(
        requireContractV1String(value, "requestId"),
        requireContractV1String(value, "message"),
        requireContractV1Count(value)
    )
}

public func decodeContractV1Error(json: String): ContractV1Error {
    let value = parseJsonValue(json)
    requireContractV1Object(value)
    requireContractV1Id(value)
    ContractV1Error(
        requireContractV1String(value, "code"),
        requireContractV1String(value, "message")
    )
}

public func installContractV1EchoRoute(app: App): App {
    app.post(CONTRACT_V1_ECHO_PATH, { ctx =>
        let contentType =
            (ctx.header("content-type") ?? "").trimAscii().toAsciiLower()
        if (!contractV1StartsWith(contentType, CONTRACT_V1_JSON_CONTENT_TYPE)) {
            sendContractV1Error(
                ctx,
                415,
                ContractV1Error(
                    "unsupported_media_type",
                    "content-type must be application/json"
                )
            )
            return
        }

        let body = ctx.bodyString()
        var request: ?ContractV1EchoRequest = None
        try {
            request = Some(decodeContractV1EchoRequest(body))
        } catch (e: Exception) {
            sendContractV1Error(
                ctx,
                400,
                ContractV1Error("invalid_request", e.message)
            )
        }
        if (let Some(decodedRequest) <- request) {
            let response = ContractV1EchoResponse(
                decodedRequest.requestId,
                decodedRequest.message,
                decodedRequest.count
            )
            _ = ctx.json(encodeContractV1Json(response))
        }
    })
    app
}

public func installContractV1EchoSampleApp(app: App): App {
    app.useExperimentalNativeH1ServerEngine()
    installContractV1EchoRoute(app)
}

func sendContractV1Error(ctx: Ctx, status: UInt16, error: ContractV1Error): Unit {
    _ = ctx.status(status).json(encodeContractV1Json(error))
}

func requireContractV1Object(value: JsonValue): Unit {
    if (!jsonValueIsObject(value)) {
        throw ContractV1DecodeException("contract payload must be a JSON object")
    }
}

func requireContractV1Id(value: JsonValue): Unit {
    let actual = requireContractV1String(value, "contract")
    if (actual != CONTRACT_V1_ID) {
        throw ContractV1DecodeException("unsupported contract: ${actual}")
    }
}

func requireContractV1String(value: JsonValue, field: String): String {
    match (jsonStringField(value, field)) {
        case Some(text) =>
            if (field == "requestId" && text.trimAscii().size == 0) {
                throw ContractV1DecodeException("requestId must not be empty")
            }
            text
        case None =>
            throw ContractV1DecodeException("${field} must be a string")
    }
}

func requireContractV1Count(value: JsonValue): Int64 {
    match (jsonIntField(value, "count")) {
        case Some(count) =>
            if (count < 0) {
                throw ContractV1DecodeException("count must be non-negative")
            }
            count
        case None =>
            throw ContractV1DecodeException("count must be an integer")
    }
}

func contractV1StartsWith(value: String, prefix: String): Bool {
    value.startsWith(prefix)
}
