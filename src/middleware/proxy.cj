package ignite.middleware

import ignite.{
    Handler,
    Ctx,
    IGNITE_IO_DRIVER_BENCHMARK_REQUIRED_LOCAL_KEY,
    IGNITE_IO_DRIVER_EVENT_LIST_LOCAL_KEY,
    IGNITE_IO_DRIVER_EVENT_LOG_LOCAL_KEY,
    IGNITE_IO_DRIVER_PUBLIC_PATH_LOCAL_KEY,
    IGNITE_IO_DRIVER_RISK_LEVEL_LOCAL_KEY,
    IGNITE_IO_DRIVER_RUNTIME_LIMITATIONS_LOCAL_KEY,
    IGNITE_IO_DRIVER_SELECTED_LOCAL_KEY,
    IGNITE_IO_DRIVER_TRANSFER_SHAPE_LOCAL_KEY,
    IGNITE_IO_DRIVER_ZERO_COPY_CLAIM_LOCAL_KEY
}
import ignite.api2
import stdx.net.http.{Client, ClientBuilder, HttpHeaders, HttpRequestBuilder, HttpResponse}
import stdx.net.tls.TlsClientConfig
import std.collection.ArrayList
import std.env.getVariable
import std.fs.{Directory, File, OpenMode, Path, exists, removeIfExists}
import std.io.InputStream
import std.sync.Mutex
import ignite.security as security

let _proxyIoDriverProbeCatalog = ProxyIoDriverProbeCatalog()

class ProxyIoDriverProbeCatalog {
    let _requestUpload = buildProxyIoDriverProbeReport("proxy-request-upload", true)
    let _downstream = buildProxyIoDriverProbeReport("proxy-downstream", true)
    let _localError = buildProxyIoDriverProbeReport("proxy-local-error-response", false)

    func reportFor(transferShape: String, requiresKernelCopy: Bool): api2.IoDriverProbeReport {
        if (transferShape == "proxy-request-upload" && requiresKernelCopy) {
            return _requestUpload
        }
        if (transferShape == "proxy-downstream" && requiresKernelCopy) {
            return _downstream
        }
        if (transferShape == "proxy-local-error-response" && !requiresKernelCopy) {
            return _localError
        }
        buildProxyIoDriverProbeReport(transferShape, requiresKernelCopy)
    }
}

func buildProxyIoDriverProbeReport(
    transferShape: String,
    requiresKernelCopy: Bool
): api2.IoDriverProbeReport {
    api2.buildIoDriverProbeReport(
        api2.IoDriverPolicyRequest(
            "http-proxy",
            "sequential",
            transferShape,
            requiresKernelCopy,
            false,
            false,
            false,
            false,
            "",
            false,
            1,
            "ignite-proxy-runtime"
        )
    )
}

public let IGNITE_PROXY_REQUEST_BODY_MODE_LOCAL_KEY: String = "__ignite_proxy_request_body_mode"
public let IGNITE_PROXY_REQUEST_BODY_BYTES_LOCAL_KEY: String = "__ignite_proxy_request_body_bytes"
public let IGNITE_PROXY_REQUEST_BODY_LIMIT_BYTES_LOCAL_KEY: String = "__ignite_proxy_request_body_limit_bytes"
public let IGNITE_PROXY_RESPONSE_BODY_MODE_LOCAL_KEY: String = "__ignite_proxy_response_body_mode"
public let IGNITE_PROXY_RESPONSE_BODY_BYTES_LOCAL_KEY: String = "__ignite_proxy_response_body_bytes"
public let IGNITE_PROXY_DOWNSTREAM_BODY_MODE_LOCAL_KEY: String = "__ignite_proxy_downstream_body_mode"
public let IGNITE_PROXY_DOWNSTREAM_BODY_BYTES_LOCAL_KEY: String = "__ignite_proxy_downstream_body_bytes"
public let IGNITE_PROXY_REQUEST_BODY_MODE_HEADER: String = "x-ignite-proxy-request-body-mode"
public let IGNITE_PROXY_REQUEST_BODY_BYTES_HEADER: String = "x-ignite-proxy-request-body-bytes"
public let IGNITE_PROXY_REQUEST_BODY_LIMIT_BYTES_HEADER: String = "x-ignite-proxy-request-body-limit-bytes"
public let IGNITE_PROXY_RESPONSE_BODY_MODE_HEADER: String = "x-ignite-proxy-response-body-mode"
public let IGNITE_PROXY_RESPONSE_BODY_BYTES_HEADER: String = "x-ignite-proxy-response-body-bytes"
public let IGNITE_PROXY_DOWNSTREAM_BODY_MODE_HEADER: String = "x-ignite-proxy-downstream-body-mode"
public let IGNITE_PROXY_DOWNSTREAM_BODY_BYTES_HEADER: String = "x-ignite-proxy-downstream-body-bytes"

public class ProxyConfig {
    public var target: String
    public var pathRewrite: Array<(String, String)> = []
    public var timeout: Duration = Duration.second * 30
    public var x509Verify: ?security.X509VerifyOption = None
    public var tlsConfig: ?TlsClientConfig = None
    public var bufferUnknownLengthBodyToFile: Bool = false
    public var unknownLengthBodyTempDir: String = ""
    public var maxBufferedBodyBytes: Int64 = 0

    public init(target: String, pathRewrite!: Array<(String, String)> = [],
                timeout!: Duration = Duration.second * 30,
                x509Verify!: ?security.X509VerifyOption = None,
                tlsConfig!: ?TlsClientConfig = None,
                bufferUnknownLengthBodyToFile!: Bool = false,
                unknownLengthBodyTempDir!: String = "",
                maxBufferedBodyBytes!: Int64 = 0) {
        this.target = target
        this.pathRewrite = pathRewrite
        this.timeout = timeout
        if (let Some(option) <- x509Verify) {
            this.x509Verify = Some(option.copy())
        }
        this.tlsConfig = tlsConfig
        this.bufferUnknownLengthBodyToFile = bufferUnknownLengthBodyToFile
        this.unknownLengthBodyTempDir = normalizeProxyTempDir(unknownLengthBodyTempDir)
        this.maxBufferedBodyBytes = if (maxBufferedBodyBytes > 0) { maxBufferedBodyBytes } else { 0 }
    }
}

class ProxyBufferedBodyTooLargeException <: Exception {
    public let limitBytes: Int64
    public let attemptedBytes: Int64

    public init(limitBytes: Int64, attemptedBytes: Int64, message: String) {
        super(message)
        this.limitBytes = limitBytes
        this.attemptedBytes = attemptedBytes
    }
}

class ProxyResponseView {
    let status: UInt16
    let headerFields: Array<(String, String)>
    let body: InputStream
    let bodySize: ?Int64

    init(
        status: UInt16,
        headerFields: Array<(String, String)>,
        body: InputStream,
        bodySize: ?Int64
    ) {
        this.status = status
        this.headerFields = headerFields
        this.body = body
        this.bodySize = bodySize
    }
}

class ProxyRequestView {
    let method: String
    let url: String
    let headerFields: ArrayList<(String, String)>
    var bodyBytes: ?Array<UInt8>
    var bodyStream: ?InputStream

    init(method: String, url: String, headerFields: ArrayList<(String, String)>) {
        this.method = method
        this.url = url
        this.headerFields = headerFields
        bodyBytes = None
        bodyStream = None
    }

    func addHeader(name: String, value: String): Unit {
        headerFields.add((name, value))
    }

    func setBodyBytes(body: Array<UInt8>): Unit {
        bodyBytes = Some(body)
        bodyStream = None
    }

    func setBodyStream(body: InputStream): Unit {
        bodyBytes = None
        bodyStream = Some(body)
    }
}

class StdxProxyClientProviderAdapter {
    let _builder: ClientBuilder
    let _mutex = Mutex()
    var _client: ?Client = None
    var _materializationCount: Int64 = 0

    init(config: ProxyConfig) {
        let builder = ClientBuilder()
            .readTimeout(config.timeout)
            .writeTimeout(config.timeout)
        if (let Some(tc) <- config.tlsConfig) {
            builder.tlsConfig(tc)
        }
        _builder = builder
    }

    func client(): Client {
        var selected: ?Client = None
        synchronized(_mutex) {
            match (_client) {
                case Some(existing) => selected = Some(existing)
                case None =>
                    let created = _builder.build()
                    _client = Some(created)
                    _materializationCount += 1
                    selected = Some(created)
            }
        }
        match (selected) {
            case Some(existing) => existing
            case None => throw Exception("proxy stdx client provider did not materialize a client")
        }
    }

    func materializationCount(): Int64 {
        synchronized(_mutex) {
            _materializationCount
        }
    }

    func send(request: ProxyRequestView): ProxyResponseView {
        let headers = HttpHeaders()
        for ((name, value) in request.headerFields) {
            headers.add(name, value)
        }
        let builder = HttpRequestBuilder()
            .method(request.method)
            .url(request.url)
            .addHeaders(headers)
        match (request.bodyBytes) {
            case Some(body) => builder.body(body)
            case None =>
                if (let Some(body) <- request.bodyStream) {
                    builder.body(body)
                }
        }
        adaptStdxProxyResponse(client().send(builder.build()))
    }
}

func adaptStdxProxyResponse(resp: HttpResponse): ProxyResponseView {
    let fields = ArrayList<(String, String)>()
    for ((name, values) in resp.headers) {
        for (value in values) {
            fields.add((name, value))
        }
    }
    var framed = resp.bodySize.isSome()
    for ((name, value) in fields) {
        if (name.toAsciiLower() == "transfer-encoding") {
            for (token in value.split(",")) {
                if (token.trimAscii().toAsciiLower() == "chunked") {
                    framed = true
                }
            }
        }
    }
    let body = StdxProxyResponseBodyStream(resp.body, resp.bodySize, !framed)
    ProxyResponseView(resp.status, fields.toArray(), body, resp.bodySize)
}

// stdx returns a framed HTTP/1 connection to its pool at body completion.
// Closing that raw body afterwards can close the next borrower's connection.
class StdxProxyResponseBodyStream <: InputStream & Resource {
    let source: InputStream
    let expectedBytes: ?Int64
    let closeAfterEof: Bool
    var consumed: Int64 = 0
    var complete: Bool
    var closed = false

    init(source: InputStream, expectedBytes: ?Int64, closeAfterEof: Bool) {
        this.source = source
        this.expectedBytes = expectedBytes
        this.closeAfterEof = closeAfterEof
        this.complete = expectedBytes == Some(0)
    }

    public override func read(buffer: Array<Byte>): Int64 {
        if (closed || complete || buffer.size == 0) { return 0 }
        try {
            let count = source.read(buffer)
            consumed += count
            match (expectedBytes) {
                case Some(size) => complete = consumed >= size
                case None => complete = count == 0
            }
            count
        } catch (e: Exception) {
            try { close() } catch (_: Exception) {}
            throw e
        }
    }

    public func close(): Unit {
        if (closed) { return }
        closed = true
        if (!complete || closeAfterEof) {
            match (source) {
                case resource: Resource => resource.close()
                case _ => ()
            }
        }
    }

    public func isClosed(): Bool { closed }
}

public func proxyMiddleware(config: ProxyConfig): Handler {
    // A Handler value can be mounted into more than one App. Binding this
    // shared provider to the first request's App.onShutdown would let one App
    // close a Client still used by another. Keep Handler-lifetime ownership
    // until a multi-App-safe public lifecycle contract exists.
    let clientProvider = StdxProxyClientProviderAdapter(config)

    { ctx: Ctx =>
        var targetPath = ctx.path
        for ((from, to) in config.pathRewrite) {
            if (strStartsWith(targetPath, from)) {
                targetPath = to + substringFrom(targetPath, from.size)
            }
        }

        let targetUrl = joinProxyTargetUrl(config.target, targetPath, extractQuerySuffix(ctx.originalUrl))
        try {
            if (let Some(option) <- config.x509Verify) {
                security.verifyX509Target(option, targetUrl, source: "ignite/proxy")
            }
            let outboundRequest = buildProxyRequestView(ctx, targetUrl)
            let bodyAttachment = attachProxyRequestBody(outboundRequest, ctx, config)

            try {
                let resp = clientProvider.send(outboundRequest)
                relayProxyResponse(ctx, resp)
            } finally {
                closeProxyRequestBodyAttachment(bodyAttachment)
            }
        } catch (e: ProxyBufferedBodyTooLargeException) {
            recordProxyRequestBodyMode(ctx, "temp-file-buffered-over-limit")
            recordProxyRequestBodyBytes(ctx, e.attemptedBytes)
            recordProxyRequestBodyLimitBytes(ctx, e.limitBytes)
            sendObservedProxyStringResponse(ctx, 413, "Payload Too Large: ${e.message}")
        } catch (e: security.SecurityException) {
            markSecurityContext(
                ctx,
                "cert_rejected",
                e.code.toString(),
                "proxy",
                "target=${targetUrl}"
            )
            sendObservedProxyStringResponse(ctx, 502, "Bad Gateway: ${e.message}")
        } catch (e: Exception) {
            sendObservedProxyStringResponse(ctx, 502, "Bad Gateway: ${e.message}")
        }
    }
}

public func proxyObserveHeaderMiddleware(): Handler {
    { ctx: Ctx =>
        ctx.next()
        emitProxyObserveHeader(ctx, IGNITE_PROXY_REQUEST_BODY_MODE_LOCAL_KEY, IGNITE_PROXY_REQUEST_BODY_MODE_HEADER)
        emitProxyObserveHeader(ctx, IGNITE_PROXY_REQUEST_BODY_BYTES_LOCAL_KEY, IGNITE_PROXY_REQUEST_BODY_BYTES_HEADER)
        emitProxyObserveHeader(
            ctx,
            IGNITE_PROXY_REQUEST_BODY_LIMIT_BYTES_LOCAL_KEY,
            IGNITE_PROXY_REQUEST_BODY_LIMIT_BYTES_HEADER
        )
        emitProxyObserveHeader(ctx, IGNITE_PROXY_RESPONSE_BODY_MODE_LOCAL_KEY, IGNITE_PROXY_RESPONSE_BODY_MODE_HEADER)
        emitProxyObserveHeader(ctx, IGNITE_PROXY_RESPONSE_BODY_BYTES_LOCAL_KEY, IGNITE_PROXY_RESPONSE_BODY_BYTES_HEADER)
        emitProxyObserveHeader(ctx, IGNITE_PROXY_DOWNSTREAM_BODY_MODE_LOCAL_KEY, IGNITE_PROXY_DOWNSTREAM_BODY_MODE_HEADER)
        emitProxyObserveHeader(ctx, IGNITE_PROXY_DOWNSTREAM_BODY_BYTES_LOCAL_KEY, IGNITE_PROXY_DOWNSTREAM_BODY_BYTES_HEADER)
    }
}

func buildProxyRequestView(ctx: Ctx, targetUrl: String): ProxyRequestView {
    let carrier = ctx.currentRequestCarrier()
    let fields = ArrayList<(String, String)>()
    let requestHeaderFields = carrier.requestHeaderFields()
    let connectionTokens = parseConnectionHeaderFieldTokens(requestHeaderFields)
    for ((name, value) in requestHeaderFields) {
        if (shouldSkipProxyRequestHeader(name, connectionTokens)) {
            continue
        }
        fields.add((name, value))
    }

    fields.add(("x-forwarded-for", appendForwardedFor(ctx.header("x-forwarded-for") ?? "", ctx.ip)))
    let host = ctx.header("host") ?? ""
    if (host.trimAscii().size > 0) {
        fields.add(("x-forwarded-host", host))
    }
    if (let Some(proto) <- ctx.header("x-forwarded-proto")) {
        if (proto.trimAscii().size > 0) {
            fields.add(("x-forwarded-proto", proto))
        }
    }
    ProxyRequestView(ctx.method, targetUrl, fields)
}

func attachProxyRequestBody(
    request: ProxyRequestView,
    ctx: Ctx,
    config: ProxyConfig
): ?ProxyRequestBodyAttachment {
    if (let Some(cached) <- ctx.cachedBodyBytes()) {
        if (cached.size > 0 || shouldForwardRequestBody(ctx)) {
            recordProxyRequestBodyMode(ctx, "cached-body")
            recordProxyRequestBodyBytes(ctx, cached.size)
            recordProxyRequestUploadIoDriverProbe(ctx)
            request.addHeader("content-length", cached.size.toString())
            request.setBodyBytes(cached)
        } else {
            recordProxyRequestBodyMode(ctx, "skipped")
        }
        return None
    }

    let carrier = ctx.currentRequestCarrier()
    match (carrier.requestBodySize()) {
        case Some(size) =>
            if (size > 0 || shouldForwardRequestBody(ctx)) {
                recordProxyRequestBodyMode(ctx, "known-length-stream")
                recordProxyRequestBodyBytes(ctx, size)
                recordProxyRequestUploadIoDriverProbe(ctx)
                request.addHeader("content-length", size.toString())
                request.setBodyStream(carrier.requestBodyStream())
            } else {
                recordProxyRequestBodyMode(ctx, "skipped")
            }
            return None
        case None =>
            if (!shouldForwardRequestBody(ctx)) {
                recordProxyRequestBodyMode(ctx, "skipped")
                return None
            }
            if (shouldProxyBufferUnknownLengthBodyToFile(config)) {
                return attachBufferedProxyRequestBody(request, ctx, config)
            }
            recordProxyRequestBodyMode(ctx, "chunked-stream")
            recordProxyRequestUploadIoDriverProbe(ctx)
            request.addHeader("transfer-encoding", "chunked")
            request.setBodyStream(carrier.requestBodyStream())
            None
    }
}

class ProxyRequestBodyAttachment {
    public let replayFile: ?File
    public let tempPath: String

    public init(replayFile!: ?File = None, tempPath!: String = "") {
        this.replayFile = replayFile
        this.tempPath = tempPath
    }
}

func attachBufferedProxyRequestBody(
    request: ProxyRequestView,
    ctx: Ctx,
    config: ProxyConfig
): ProxyRequestBodyAttachment {
    let tempPath = buildProxyTempBodyPath(config.unknownLengthBodyTempDir)
    let saved = streamProxyBufferedRequestBodyToFile(
        ctx.requestBody(),
        tempPath,
        config.maxBufferedBodyBytes
    )
    recordProxyRequestBodyMode(ctx, "temp-file-buffered")
    recordProxyRequestBodyBytes(ctx, saved)
    recordProxyRequestUploadIoDriverProbe(ctx)
    request.addHeader("content-length", saved.toString())
    let replayFile = File(tempPath, OpenMode.Read)
    request.setBodyStream(replayFile)
    ProxyRequestBodyAttachment(replayFile: replayFile, tempPath: tempPath)
}

func streamProxyBufferedRequestBodyToFile(
    stream: InputStream,
    destPath: String,
    maxBytes: Int64
): Int64 {
    let file = File(destPath, OpenMode.Write)
    let buf = Array<UInt8>(8192, repeat: 0)
    var total: Int64 = 0
    var completed = false
    try {
        while (true) {
            let n = stream.read(buf)
            if (n <= 0) {
                completed = true
                break
            }
            let nextTotal = total + n
            if (maxBytes > 0 && nextTotal > maxBytes) {
                throw ProxyBufferedBodyTooLargeException(
                    maxBytes,
                    nextTotal,
                    "proxy buffered request body exceeds limit=${maxBytes}"
                )
            }
            file.write(buf[..n])
            total = nextTotal
        }
    } finally {
        try {
            file.close()
        } catch (_: Exception) { }
        if (!completed) {
            try {
                removeIfExists(destPath)
            } catch (_: Exception) { }
        }
    }
    total
}

func closeProxyRequestBodyAttachment(attachment: ?ProxyRequestBodyAttachment): Unit {
    if (let Some(state) <- attachment) {
        if (let Some(file) <- state.replayFile) {
            try {
                file.close()
            } catch (_: Exception) { }
        }
        if (state.tempPath.trimAscii().size > 0) {
            try {
                removeIfExists(state.tempPath)
            } catch (_: Exception) { }
        }
    }
}

func recordProxyRequestBodyMode(ctx: Ctx, mode: String): Unit {
    ctx.setLocal(IGNITE_PROXY_REQUEST_BODY_MODE_LOCAL_KEY, mode)
}

func recordProxyRequestBodyBytes(ctx: Ctx, bytes: Int64): Unit {
    ctx.setLocal(IGNITE_PROXY_REQUEST_BODY_BYTES_LOCAL_KEY, bytes.toString())
}

func recordProxyRequestBodyLimitBytes(ctx: Ctx, limitBytes: Int64): Unit {
    ctx.setLocal(IGNITE_PROXY_REQUEST_BODY_LIMIT_BYTES_LOCAL_KEY, limitBytes.toString())
}

func recordProxyResponseBodyMode(ctx: Ctx, mode: String): Unit {
    ctx.setLocal(IGNITE_PROXY_RESPONSE_BODY_MODE_LOCAL_KEY, mode)
}

func recordProxyResponseBodyBytes(ctx: Ctx, bytes: Int64): Unit {
    ctx.setLocal(IGNITE_PROXY_RESPONSE_BODY_BYTES_LOCAL_KEY, bytes.toString())
}

func recordProxyDownstreamBodyMode(ctx: Ctx, mode: String): Unit {
    ctx.setLocal(IGNITE_PROXY_DOWNSTREAM_BODY_MODE_LOCAL_KEY, mode)
}

func recordProxyDownstreamBodyBytes(ctx: Ctx, bytes: Int64): Unit {
    ctx.setLocal(IGNITE_PROXY_DOWNSTREAM_BODY_BYTES_LOCAL_KEY, bytes.toString())
}

func sendObservedProxyStringResponse(ctx: Ctx, status: UInt16, body: String): Unit {
    let size = body.toArray().size
    recordProxyResponseBodyMode(ctx, "known-length-stream")
    recordProxyResponseBodyBytes(ctx, size)
    recordProxyDownstreamBodyMode(ctx, "known-length-stream")
    recordProxyDownstreamBodyBytes(ctx, size)
    recordProxyLocalErrorResponseIoDriverProbe(ctx)
    ctx.status(status).sendString(body)
}

func emitProxyObserveHeader(ctx: Ctx, localKey: String, headerName: String): Unit {
    let value = ctx.getLocal(localKey) ?? ""
    if (value.trimAscii().size == 0) {
        return
    }
    let _ = ctx.setHeader(headerName, value)
}

func shouldProxyBufferUnknownLengthBodyToFile(config: ProxyConfig): Bool {
    config.bufferUnknownLengthBodyToFile
}

func buildProxyTempBodyPath(baseDir: String): String {
    let normalizedDir = normalizeProxyTempDir(baseDir)
    ensureProxyTempDirExists(normalizedDir)
    let suffix = security.randomHex(32)
    Path(normalizedDir).join("ignite-proxy-body-${suffix}.tmp").toString()
}

func ensureProxyTempDirExists(path: String): Unit {
    var attempt: Int64 = 0
    while (attempt < 4) {
        try {
            Directory.create(path, recursive: true)
            return
        } catch (e: Exception) {
            if (exists(path)) {
                return
            }
            if (attempt == 3) {
                throw e
            }
            sleep(Duration.millisecond * 5)
            attempt += 1
        }
    }
}

func normalizeProxyTempDir(path: String): String {
    let trimmed = path.trimAscii()
    if (trimmed.size == 0) {
        return detectDefaultProxyTempDir()
    }
    trimmed
}

func detectDefaultProxyTempDir(): String {
    let keys = ["TMPDIR", "TEMP", "TMP"]
    for (key in keys) {
        if (let Some(value) <- getVariable(key)) {
            let trimmed = value.trimAscii()
            if (trimmed.size > 0) {
                return trimmed
            }
        }
    }
    "/tmp"
}

func relayProxyResponse(ctx: Ctx, resp: ProxyResponseView): Unit {
    let carrier = ctx.currentRequestCarrier()
    observeProxyResponseBody(ctx, resp)
    observeProxyDownstreamBody(ctx, resp)
    _ = ctx.status(resp.status)
    for ((name, value) in buildProxyResponseHeaderFields(ctx, resp)) {
        carrier.addResponseHeader(name, value)
    }
    if (proxyResponseMustBeBodyless(ctx.method, resp.status)) {
        return
    }
    recordProxyIoDriverProbe(ctx, "proxy-downstream")
    carrier.attachResponseBodyStream(resp.body)
}

func recordProxyIoDriverProbe(ctx: Ctx, transferShape: String): Unit {
    let report = _proxyIoDriverProbeCatalog.reportFor(transferShape, true)
    ctx.setLocal(IGNITE_IO_DRIVER_SELECTED_LOCAL_KEY, report.decision.selectedDriver)
    ctx.setLocal(IGNITE_IO_DRIVER_PUBLIC_PATH_LOCAL_KEY, report.decision.publicPath)
    ctx.setLocal(IGNITE_IO_DRIVER_TRANSFER_SHAPE_LOCAL_KEY, transferShape)
    if (!ctx.app().config.enableIoDriverRequestDiagnostics) {
        return
    }
    ctx.setLocal(IGNITE_IO_DRIVER_RISK_LEVEL_LOCAL_KEY, report.decision.riskLevel)
    ctx.setLocal(IGNITE_IO_DRIVER_BENCHMARK_REQUIRED_LOCAL_KEY, report.benchmarkRequired.toString())
    ctx.setLocal(IGNITE_IO_DRIVER_ZERO_COPY_CLAIM_LOCAL_KEY, report.canClaimZeroCopy.toString())
    ctx.setLocal(
        IGNITE_IO_DRIVER_RUNTIME_LIMITATIONS_LOCAL_KEY,
        joinProxyIoDriverLocalValues(report.runtimeLimitations)
    )
    appendProxyIoDriverEvent(ctx, transferShape, report)
}

func recordProxyRequestUploadIoDriverProbe(ctx: Ctx): Unit {
    recordProxyIoDriverProbe(ctx, "proxy-request-upload")
}

func recordProxyLocalErrorResponseIoDriverProbe(ctx: Ctx): Unit {
    let report = _proxyIoDriverProbeCatalog.reportFor(
        "proxy-local-error-response",
        false
    )
    ctx.setLocal(IGNITE_IO_DRIVER_SELECTED_LOCAL_KEY, report.decision.selectedDriver)
    ctx.setLocal(IGNITE_IO_DRIVER_PUBLIC_PATH_LOCAL_KEY, report.decision.publicPath)
    ctx.setLocal(IGNITE_IO_DRIVER_TRANSFER_SHAPE_LOCAL_KEY, "proxy-local-error-response")
    if (!ctx.app().config.enableIoDriverRequestDiagnostics) {
        return
    }
    ctx.setLocal(IGNITE_IO_DRIVER_RISK_LEVEL_LOCAL_KEY, report.decision.riskLevel)
    ctx.setLocal(IGNITE_IO_DRIVER_BENCHMARK_REQUIRED_LOCAL_KEY, report.benchmarkRequired.toString())
    ctx.setLocal(IGNITE_IO_DRIVER_ZERO_COPY_CLAIM_LOCAL_KEY, report.canClaimZeroCopy.toString())
    ctx.setLocal(
        IGNITE_IO_DRIVER_RUNTIME_LIMITATIONS_LOCAL_KEY,
        joinProxyIoDriverLocalValues(report.runtimeLimitations)
    )
    appendProxyIoDriverEvent(ctx, "proxy-local-error-response", report)
}

func appendProxyIoDriverEvent(ctx: Ctx, transferShape: String, report: api2.IoDriverProbeReport): Unit {
    let event = buildProxyIoDriverEvent(transferShape, report)
    appendProxyIoDriverEventLogText(ctx, event)
    appendProxyIoDriverEventListValue(ctx, event)
}

func appendProxyIoDriverEventLogText(ctx: Ctx, event: String): Unit {
    let existing = ctx.getLocal(IGNITE_IO_DRIVER_EVENT_LOG_LOCAL_KEY) ?? ""
    if (existing.trimAscii().size == 0) {
        ctx.setLocal(IGNITE_IO_DRIVER_EVENT_LOG_LOCAL_KEY, event)
        return
    }
    ctx.setLocal(IGNITE_IO_DRIVER_EVENT_LOG_LOCAL_KEY, "${existing}||${event}")
}

func appendProxyIoDriverEventListValue(ctx: Ctx, event: String): Unit {
    match (ctx.getLocalValue<ArrayList<String>>(IGNITE_IO_DRIVER_EVENT_LIST_LOCAL_KEY)) {
        case Some(events) =>
            events.add(event)
            ctx.setLocalValue(IGNITE_IO_DRIVER_EVENT_LIST_LOCAL_KEY, events)
        case None =>
            let events = ArrayList<String>()
            events.add(event)
            ctx.setLocalValue(IGNITE_IO_DRIVER_EVENT_LIST_LOCAL_KEY, events)
    }
}

func buildProxyIoDriverEvent(transferShape: String, report: api2.IoDriverProbeReport): String {
    "shape=${transferShape},driver=${report.decision.selectedDriver},path=${report.decision.publicPath},zeroCopy=${report.canClaimZeroCopy},benchmark=${report.benchmarkRequired}"
}

func joinProxyIoDriverLocalValues(values: Array<String>): String {
    if (values.size == 0) {
        return ""
    }
    var out = ""
    var first = true
    for (value in values) {
        if (!first) {
            out += ","
        }
        first = false
        out += value
    }
    out
}

func observeProxyResponseBody(ctx: Ctx, resp: ProxyResponseView): Unit {
    if (proxyResponseMustBeBodyless(ctx.method, resp.status)) {
        recordProxyResponseBodyMode(ctx, "bodyless")
        recordProxyResponseBodyBytes(ctx, 0)
        return
    }

    match (resp.bodySize) {
        case Some(size) =>
            recordProxyResponseBodyMode(ctx, "known-length-stream")
            recordProxyResponseBodyBytes(ctx, size)
        case None =>
            recordProxyResponseBodyMode(ctx, "unknown-length-stream")
    }
}

func observeProxyDownstreamBody(ctx: Ctx, resp: ProxyResponseView): Unit {
    if (proxyResponseMustBeBodyless(ctx.method, resp.status)) {
        recordProxyDownstreamBodyMode(ctx, "bodyless")
        recordProxyDownstreamBodyBytes(ctx, 0)
        return
    }

    match (resp.bodySize) {
        case Some(size) =>
            recordProxyDownstreamBodyMode(ctx, "known-length-stream")
            recordProxyDownstreamBodyBytes(ctx, size)
        case None =>
            if (isHttp2Protocol(ctx.protocol)) {
                recordProxyDownstreamBodyMode(ctx, "h2-data-stream")
            } else {
                recordProxyDownstreamBodyMode(ctx, "http11-chunked")
            }
    }
}

func buildProxyResponseHeaderFields(
    ctx: Ctx,
    resp: ProxyResponseView
): Array<(String, String)> {
    let fields = ArrayList<(String, String)>()
    let connectionTokens = parseConnectionHeaderFieldTokens(resp.headerFields)
    for ((name, value) in resp.headerFields) {
        if (shouldSkipProxyResponseHeader(name, connectionTokens)) {
            continue
        }
        fields.add((name, value))
    }

    if (proxyResponseMustBeBodyless(ctx.method, resp.status)) {
        if (let Some(contentLength) <- firstProxyHeaderFieldValue(resp.headerFields, "content-length")) {
            if (contentLength.trimAscii().size > 0) {
                fields.add(("content-length", contentLength))
            }
        }
        return fields.toArray()
    }

    match (resp.bodySize) {
        case Some(size) =>
            fields.add(("content-length", size.toString()))
        case None =>
            if (!isHttp2Protocol(ctx.protocol)) {
                fields.add(("transfer-encoding", "chunked"))
            }
    }
    fields.toArray()
}

func shouldForwardRequestBody(ctx: Ctx): Bool {
    if ((ctx.header("content-length") ?? "").trimAscii().size > 0) {
        return true
    }
    if ((ctx.header("transfer-encoding") ?? "").trimAscii().size > 0) {
        return true
    }
    let method = ctx.method.trimAscii().toAsciiUpper()
    method == "POST" || method == "PUT" || method == "PATCH" || method == "DELETE"
}

func shouldSkipProxyRequestHeader(name: String, connectionTokens: ArrayList<String>): Bool {
    let normalized = name.trimAscii().toAsciiLower()
    if (normalized == "host" || normalized == "connection" || normalized == "keep-alive" ||
        normalized == "proxy-authenticate" || normalized == "proxy-authorization" ||
        normalized == "te" || normalized == "trailer" || normalized == "upgrade" ||
        normalized == "proxy-connection" || normalized == "content-length" ||
        normalized == "transfer-encoding" || normalized == "x-forwarded-for" ||
        normalized == "x-forwarded-host" || normalized == "x-forwarded-proto") {
        return true
    }
    containsHeaderName(connectionTokens, normalized)
}

func shouldSkipProxyResponseHeader(name: String, connectionTokens: ArrayList<String>): Bool {
    let normalized = name.trimAscii().toAsciiLower()
    if (normalized == "connection" || normalized == "keep-alive" ||
        normalized == "proxy-authenticate" || normalized == "proxy-authorization" ||
        normalized == "te" || normalized == "trailer" || normalized == "upgrade" ||
        normalized == "proxy-connection" || normalized == "content-length" ||
        normalized == "transfer-encoding") {
        return true
    }
    containsHeaderName(connectionTokens, normalized)
}

func parseConnectionHeaderFieldTokens(
    fields: Array<(String, String)>
): ArrayList<String> {
    let tokens = ArrayList<String>()
    for ((name, value) in fields) {
        if (name.trimAscii().toAsciiLower() != "connection") {
            continue
        }
        for (part in value.split(",")) {
            let token = part.trimAscii().toAsciiLower()
            if (token.size == 0) {
                continue
            }
            if (!containsHeaderName(tokens, token)) {
                tokens.add(token)
            }
        }
    }
    tokens
}

func firstProxyHeaderFieldValue(
    fields: Array<(String, String)>,
    targetName: String
): ?String {
    let normalizedTarget = targetName.trimAscii().toAsciiLower()
    for ((name, value) in fields) {
        if (name.trimAscii().toAsciiLower() == normalizedTarget) {
            return Some(value)
        }
    }
    None
}

func containsHeaderName(values: ArrayList<String>, target: String): Bool {
    for (value in values) {
        if (value == target) {
            return true
        }
    }
    false
}

func appendForwardedFor(existing: String, ip: String): String {
    let normalizedExisting = existing.trimAscii()
    let normalizedIp = ip.trimAscii()
    if (normalizedExisting.size == 0) {
        return normalizedIp
    }
    if (normalizedIp.size == 0) {
        return normalizedExisting
    }
    normalizedExisting + ", " + normalizedIp
}

func joinProxyTargetUrl(baseTarget: String, targetPath: String, querySuffix: String): String {
    let base = trimTrailingSlashProxy(baseTarget.trimAscii())
    let path = ensureLeadingSlashProxy(targetPath)
    base + path + querySuffix
}

func trimTrailingSlashProxy(text: String): String {
    let runes = text.toRuneArray()
    if (runes.size == 0) {
        return text
    }
    var end = runes.size
    while (end > 0 && runes[end - 1] == r'/') {
        end -= 1
    }
    if (end == 0) {
        return ""
    }
    var out = ""
    var i: Int64 = 0
    while (i < end) {
        out += runes[i].toString()
        i += 1
    }
    out
}

func ensureLeadingSlashProxy(text: String): String {
    let trimmed = text.trimAscii()
    if (trimmed.size == 0) {
        return "/"
    }
    let runes = trimmed.toRuneArray()
    if (runes[0] == r'/') {
        return trimmed
    }
    "/" + trimmed
}

func extractQuerySuffix(rawUrl: String): String {
    let runes = rawUrl.toRuneArray()
    var i: Int64 = 0
    while (i < runes.size) {
        if (runes[i] == r'?') {
            var out = ""
            while (i < runes.size) {
                out += runes[i].toString()
                i += 1
            }
            return out
        }
        i += 1
    }
    ""
}

func proxyTargetScheme(targetUrl: String): String {
    let normalized = targetUrl.trimAscii().toAsciiLower()
    if (strStartsWith(normalized, "https://")) {
        return "https"
    }
    if (strStartsWith(normalized, "http://")) {
        return "http"
    }
    "unknown"
}

func proxyResponseMustBeBodyless(method: String, status: UInt16): Bool {
    let normalizedMethod = method.trimAscii().toAsciiUpper()
    if (normalizedMethod == "HEAD") {
        return true
    }
    let code = Int64(status)
    (code >= 100 && code < 200) || status == 204 || status == 304
}

func isHttp2Protocol(protocol: String): Bool {
    let text = protocol.trimAscii().toAsciiLower()
    if (text.size == 0) {
        return false
    }
    if (text == "h2" || text == "h2c") {
        return true
    }
    proxyContainsText(text, "http/2") || proxyContainsText(text, "http2")
}

func proxyContainsText(text: String, pattern: String): Bool {
    let a = text.toRuneArray()
    let b = pattern.toRuneArray()
    if (b.size == 0) {
        return true
    }
    if (a.size < b.size) {
        return false
    }
    var i: Int64 = 0
    while (i <= a.size - b.size) {
        var ok = true
        var j: Int64 = 0
        while (j < b.size) {
            if (a[i + j] != b[j]) {
                ok = false
                break
            }
            j += 1
        }
        if (ok) {
            return true
        }
        i += 1
    }
    false
}
