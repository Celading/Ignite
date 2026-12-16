package ignite.client

import stdx.net.http.{Client, HttpRequestBuilder}
import std.collection.{ArrayList, HashMap}
import std.convert.*
import std.random.Random
import std.time.{DateTime, MonoTime}
import std.io.InputStream
import ignite.api2
import ignite.security as security
import ignite.native_tls.NativeTls13ClientConfig

// ── RequestBuilder ──

public class RequestBuilder {
    let _stdxClientProvider: StdxClientProvider
    let _baseUrl: String
    let _defaultHeaders: HashMap<String, String>
    let _cookieStore: ?CookieStore
    let _cryptoConfig: ?api2.ClientCryptoConfig
    let _x509Verify: ?security.X509VerifyOption
    let _retryConfig: ClientRetryConfig
    let _preferredTransportBackendHint: String
    let _allowExperimentalTransport: Bool
    let _requestHooks: ArrayList<ClientRequestHook>
    let _responseHooks: ArrayList<ClientResponseHook>
    let _errorHooks: ArrayList<ClientErrorHook>
    let _observeHooks: ArrayList<ClientObserveHook>
    let _transportTouchpointHooks: ArrayList<ClientTransportTouchpointHook>
    let _readTimeout: Duration
    let _writeTimeout: Duration
    let _nativeH1Pool: NativeH1ClientConnectionPool
    var _nativeH2Pool = NativeH2ClientConnectionPool(0)
    var _nativeTlsH1Pool = NativeTlsH1ConnectionPool(0)
    var _nativeTlsH2Pool = NativeTlsH2ConnectionPool(0)
    let _defaultNativeTlsConfig: ?NativeTls13ClientConfig
    let _explicitHttpProxyConfigured: Bool
    let _explicitHttpsProxyConfigured: Bool
    let _nativeHostOverrides: HashMap<String, String>
    let _captureObserveHook: ?ClientObserveHook
    let _captureTransportTouchpointHook: ?ClientTransportTouchpointHook
    let _headerFields: ArrayList<(String, String)> = ArrayList<(String, String)>()
    let _headerSnapshot: HashMap<String, String> = HashMap<String, String>()
    var _currentUrl: String = ""
    var _methodName: String = "GET"
    var _queryParams: ArrayList<(String, String)> = ArrayList<(String, String)>()
    var _formParams: ?ArrayList<(String, String)> = None
    var _multipartFields: ?ArrayList<(String, String)> = None
    var _multipartFiles: ?ArrayList<MultipartFile> = None
    var _x509VerifyOverride: ?security.X509VerifyOption = None
    var _retryOverride: ?ClientRetryConfig = None
    var _cancellationToken: ?ClientCancellationToken = None
    var _downloadResumeOffset: ?Int64 = None
    var _redirectPolicy: ?ClientRedirectPolicy = None
    var _requestCryptoConfig: ?api2.ClientCryptoConfig = None
    var _transportBackendHintOverride: ?String = None
    var _allowExperimentalTransportOverride: ?Bool = None
    var _nativeTlsConfigOverride: ?NativeTls13ClientConfig = None
    var _bodySnapshot: Array<UInt8> = Array<UInt8>()
    var _bodyBytesAssigned: Bool = false
    var _bodyStreamSnapshot: ?InputStream = None
    var _bodyStreamLength: Int64 = 0

    public init(
        client: Client,
        baseUrl: String,
        defaultHeaders: HashMap<String, String>,
        cookieStore: ?CookieStore,
        cryptoConfig: ?api2.ClientCryptoConfig,
        x509Verify: ?security.X509VerifyOption,
        retryConfig: ClientRetryConfig,
        preferredTransportBackendHint: String,
        allowExperimentalTransport: Bool,
        requestHooks: ArrayList<ClientRequestHook>,
        responseHooks: ArrayList<ClientResponseHook>,
        errorHooks: ArrayList<ClientErrorHook>,
        observeHooks: ArrayList<ClientObserveHook>,
        transportTouchpointHooks: ArrayList<ClientTransportTouchpointHook>,
        captureObserveHook!: ?ClientObserveHook = None,
        captureTransportTouchpointHook!: ?ClientTransportTouchpointHook = None,
        readTimeout!: Duration = Duration.second * 15,
        writeTimeout!: Duration = Duration.second * 15,
        nativeH1Pool!: ?NativeH1ClientConnectionPool = None,
        nativeTlsConfig!: ?NativeTls13ClientConfig = None,
        explicitHttpProxyConfigured!: Bool = false,
        explicitHttpsProxyConfigured!: Bool = false,
        nativeHostOverrides!: ?HashMap<String, String> = None
    ) {
        _stdxClientProvider = StdxClientProvider(client)
        _baseUrl = baseUrl
        _defaultHeaders = defaultHeaders
        _cookieStore = cookieStore
        _cryptoConfig = cryptoConfig
        _x509Verify = x509Verify
        _retryConfig = retryConfig.copy()
        _preferredTransportBackendHint = preferredTransportBackendHint
        _allowExperimentalTransport = allowExperimentalTransport
        _requestHooks = ArrayList<ClientRequestHook>()
        _responseHooks = ArrayList<ClientResponseHook>()
        _errorHooks = ArrayList<ClientErrorHook>()
        _observeHooks = ArrayList<ClientObserveHook>()
        _transportTouchpointHooks = ArrayList<ClientTransportTouchpointHook>()
        _readTimeout = readTimeout
        _writeTimeout = writeTimeout
        _nativeH1Pool = match (nativeH1Pool) {
            case Some(pool) => pool
            case None => NativeH1ClientConnectionPool(0)
        }
        _defaultNativeTlsConfig = nativeTlsConfig
        _explicitHttpProxyConfigured = explicitHttpProxyConfigured
        _explicitHttpsProxyConfigured = explicitHttpsProxyConfigured
        _nativeHostOverrides = match (nativeHostOverrides) {
            case Some(overrides) => cloneNativeHostOverrides(overrides)
            case None => HashMap<String, String>()
        }
        _captureObserveHook = captureObserveHook
        _captureTransportTouchpointHook = captureTransportTouchpointHook
        for ((k, v) in defaultHeaders) {
            setHeader(k, v)
        }
        for (hook in requestHooks) {
            _requestHooks.add(hook)
        }
        for (hook in responseHooks) {
            _responseHooks.add(hook)
        }
        for (hook in errorHooks) {
            _errorHooks.add(hook)
        }
        for (hook in observeHooks) {
            _observeHooks.add(hook)
        }
        for (hook in transportTouchpointHooks) {
            _transportTouchpointHooks.add(hook)
        }
    }

    init(
        clientProvider: StdxClientProvider,
        baseUrl: String,
        defaultHeaders: HashMap<String, String>,
        cookieStore: ?CookieStore,
        cryptoConfig: ?api2.ClientCryptoConfig,
        x509Verify: ?security.X509VerifyOption,
        retryConfig: ClientRetryConfig,
        preferredTransportBackendHint: String,
        allowExperimentalTransport: Bool,
        requestHooks: ArrayList<ClientRequestHook>,
        responseHooks: ArrayList<ClientResponseHook>,
        errorHooks: ArrayList<ClientErrorHook>,
        observeHooks: ArrayList<ClientObserveHook>,
        transportTouchpointHooks: ArrayList<ClientTransportTouchpointHook>,
        captureObserveHook!: ?ClientObserveHook = None,
        captureTransportTouchpointHook!: ?ClientTransportTouchpointHook = None,
        readTimeout!: Duration = Duration.second * 15,
        writeTimeout!: Duration = Duration.second * 15,
        nativeH1Pool!: ?NativeH1ClientConnectionPool = None,
        nativeTlsConfig!: ?NativeTls13ClientConfig = None,
        explicitHttpProxyConfigured!: Bool = false,
        explicitHttpsProxyConfigured!: Bool = false,
        nativeHostOverrides!: ?HashMap<String, String> = None
    ) {
        _stdxClientProvider = clientProvider
        _baseUrl = baseUrl
        _defaultHeaders = defaultHeaders
        _cookieStore = cookieStore
        _cryptoConfig = cryptoConfig
        _x509Verify = x509Verify
        _retryConfig = retryConfig.copy()
        _preferredTransportBackendHint = preferredTransportBackendHint
        _allowExperimentalTransport = allowExperimentalTransport
        _requestHooks = ArrayList<ClientRequestHook>()
        _responseHooks = ArrayList<ClientResponseHook>()
        _errorHooks = ArrayList<ClientErrorHook>()
        _observeHooks = ArrayList<ClientObserveHook>()
        _transportTouchpointHooks = ArrayList<ClientTransportTouchpointHook>()
        _readTimeout = readTimeout
        _writeTimeout = writeTimeout
        _nativeH1Pool = match (nativeH1Pool) {
            case Some(pool) => pool
            case None => NativeH1ClientConnectionPool(0)
        }
        _defaultNativeTlsConfig = nativeTlsConfig
        _explicitHttpProxyConfigured = explicitHttpProxyConfigured
        _explicitHttpsProxyConfigured = explicitHttpsProxyConfigured
        _nativeHostOverrides = match (nativeHostOverrides) {
            case Some(overrides) => cloneNativeHostOverrides(overrides)
            case None => HashMap<String, String>()
        }
        _captureObserveHook = captureObserveHook
        _captureTransportTouchpointHook = captureTransportTouchpointHook
        for ((k, v) in defaultHeaders) {
            setHeader(k, v)
        }
        for (hook in requestHooks) {
            _requestHooks.add(hook)
        }
        for (hook in responseHooks) {
            _responseHooks.add(hook)
        }
        for (hook in errorHooks) {
            _errorHooks.add(hook)
        }
        for (hook in observeHooks) {
            _observeHooks.add(hook)
        }
        for (hook in transportTouchpointHooks) {
            _transportTouchpointHooks.add(hook)
        }
    }

    func attachNativeH2Pool(pool: NativeH2ClientConnectionPool): RequestBuilder {
        _nativeH2Pool = pool
        this
    }

    func attachNativeTlsPools(
        h1Pool: NativeTlsH1ConnectionPool,
        h2Pool: NativeTlsH2ConnectionPool
    ): RequestBuilder {
        _nativeTlsH1Pool = h1Pool
        _nativeTlsH2Pool = h2Pool
        this
    }

    func resolveCryptoConfig(config: ?api2.ClientCryptoConfig): api2.ClientCryptoConfig {
        if (let Some(overrideCfg) <- config) {
            return overrideCfg
        }
        match (_cryptoConfig) {
            case Some(cfg) => cfg
            case None =>
                throw api2.ClientCryptoException(
                    api2.ClientCryptoErrorCode.CryptoUnavailable,
                    "crypto config is required; call RestClient.useCrypto(...) or pass config"
                )
        }
    }

    func resolveRetryConfig(): ClientRetryConfig {
        if (let Some(overrideCfg) <- _retryOverride) {
            return overrideCfg
        }
        _retryConfig
    }

    func resolvePreferredTransportBackendHint(): String {
        if (let Some(overrideHint) <- _transportBackendHintOverride) {
            return overrideHint
        }
        _preferredTransportBackendHint
    }

    func resolveAllowExperimentalTransport(): Bool {
        if (let Some(overrideFlag) <- _allowExperimentalTransportOverride) {
            return overrideFlag
        }
        _allowExperimentalTransport
    }

    func resolveX509VerifyOption(): ?security.X509VerifyOption {
        if (let Some(overrideCfg) <- _x509VerifyOverride) {
            return Some(overrideCfg.copy())
        }
        if (let Some(defaultCfg) <- _x509Verify) {
            return Some(defaultCfg.copy())
        }
        None
    }

    func resolveNativeTlsConfig(): ?NativeTls13ClientConfig {
        if (let Some(config) <- _nativeTlsConfigOverride) {
            return Some(config)
        }
        _defaultNativeTlsConfig
    }

    public func method(m: String): RequestBuilder {
        _methodName = normalizeMethod(m)
        this
    }

    public func retry(config: ClientRetryConfig): RequestBuilder {
        _retryOverride = config.copy()
        this
    }

    public func x509Verify(option: security.X509VerifyOption): RequestBuilder {
        _x509VerifyOverride = Some(option.copy())
        this
    }

    public func disableX509Verify(): RequestBuilder {
        _x509VerifyOverride = Some(security.X509VerifyOption(enabled: false))
        this
    }

    public func withRetryPolicy(config: ClientRetryConfig): RequestBuilder {
        retry(config)
    }

    /// Adds caller-owned cancellation at pre-dispatch and Ignite-owned retry
    /// wait boundaries. It does not interrupt an already-blocking socket call.
    public func cancellation(token: ClientCancellationToken): RequestBuilder {
        _cancellationToken = Some(token)
        this
    }

    public func withCancellation(token: ClientCancellationToken): RequestBuilder {
        cancellation(token)
    }

    /// Requests a byte continuation and requires the response to begin at the
    /// same offset. This validates the response; it does not append to a file.
    public func resumeDownloadFrom(offset: Int64): RequestBuilder {
        if (offset <= 0) {
            throw IllegalArgumentException("download resume offset must be positive")
        }
        _downloadResumeOffset = Some(offset)
        setHeader("Range", "bytes=${offset}-")
        this
    }

    /// Adds a caller-owned entity validator through If-Range.
    public func resumeDownloadFrom(offset: Int64, validator: String): RequestBuilder {
        let normalizedValidator = validator.trimAscii()
        if (normalizedValidator.size == 0) {
            throw IllegalArgumentException("download resume validator must not be empty")
        }
        resumeDownloadFrom(offset)
        setHeader("If-Range", normalizedValidator)
        this
    }

    public func withDownloadResumeFrom(offset: Int64): RequestBuilder {
        resumeDownloadFrom(offset)
    }

    public func withDownloadResumeFrom(offset: Int64, validator: String): RequestBuilder {
        resumeDownloadFrom(offset, validator)
    }

    /// Applies an explicit redirect policy to this Native H1 request.
    public func redirectPolicy(policy: ClientRedirectPolicy): RequestBuilder {
        _redirectPolicy = Some(policy.copy())
        this
    }

    public func withRedirectPolicy(policy: ClientRedirectPolicy): RequestBuilder {
        redirectPolicy(policy)
    }

    /// Returns the first redirect response without following its Location.
    public func disableRedirects(): RequestBuilder {
        redirectPolicy(ClientRedirectPolicy(follow: false))
    }

    public func disableRetry(): RequestBuilder {
        _retryOverride = ClientRetryConfig(enabled: false)
        this
    }

    public func preferTransportBackend(backendId: String): RequestBuilder {
        _transportBackendHintOverride = Some(backendId.trimAscii())
        this
    }

    public func withTransportBackendHint(backendId: String): RequestBuilder {
        preferTransportBackend(backendId)
    }

    public func allowExperimentalTransport(enable!: Bool = true): RequestBuilder {
        _allowExperimentalTransportOverride = Some(enable)
        this
    }

    /// Overrides the TCP connect host for one logical URL host on this
    /// cleartext Native H1/H2 request while preserving Host/:authority.
    public func nativeHostOverride(
        logicalHost: String,
        connectHost: String
    ): RequestBuilder {
        let logical = normalizeNativeHostOverrideLogicalHost(logicalHost)
        let physical = normalizeNativeHostOverrideConnectHost(connectHost)
        _nativeHostOverrides.add(logical, physical)
        this
    }

    public func withNativeHostOverride(
        logicalHost: String,
        connectHost: String
    ): RequestBuilder {
        nativeHostOverride(logicalHost, connectHost)
    }

    /// Enables the explicit Contract-backed TLS1.3 client for this request.
    public func nativeTls(config: NativeTls13ClientConfig): RequestBuilder {
        _nativeTlsConfigOverride = Some(config)
        this
    }

    public func withNativeTls(config: NativeTls13ClientConfig): RequestBuilder {
        nativeTls(config)
    }

    public func onRequest(hook: ClientRequestHook): RequestBuilder {
        _requestHooks.add(hook)
        this
    }

    public func onRequestHook(hook: ClientRequestHook): RequestBuilder {
        onRequest(hook)
    }

    public func onResponse(hook: ClientResponseHook): RequestBuilder {
        _responseHooks.add(hook)
        this
    }

    public func onResponseHook(hook: ClientResponseHook): RequestBuilder {
        onResponse(hook)
    }

    public func onError(hook: ClientErrorHook): RequestBuilder {
        _errorHooks.add(hook)
        this
    }

    public func onErrorHook(hook: ClientErrorHook): RequestBuilder {
        onError(hook)
    }

    public func onObserve(hook: ClientObserveHook): RequestBuilder {
        _observeHooks.add(hook)
        this
    }

    public func onObserveHook(hook: ClientObserveHook): RequestBuilder {
        onObserve(hook)
    }

    public func onTransportTouchpoint(hook: ClientTransportTouchpointHook): RequestBuilder {
        _transportTouchpointHooks.add(hook)
        this
    }

    public func onTransportTouchpointHook(hook: ClientTransportTouchpointHook): RequestBuilder {
        onTransportTouchpoint(hook)
    }

    public func url(u: String): RequestBuilder {
        var full = u
        if (_baseUrl.size > 0 && u.toRuneArray().size > 0) {
            let runes = u.toRuneArray()
            let isAbs = (u.size >= 7 && u.toRuneArray()[0] == r'h' && u.toRuneArray()[1] == r't')
            if (!isAbs) {
                if (runes[0] == r'/') {
                    full = _baseUrl + u
                } else {
                    let baseRunes = _baseUrl.toRuneArray()
                    if (baseRunes.size > 0 && baseRunes[baseRunes.size - 1] == r'/') {
                        full = _baseUrl + u
                    } else {
                        full = _baseUrl + "/" + u
                    }
                }
            }
        }
        _currentUrl = full
        this
    }

    public func query(key: String, value: String): RequestBuilder {
        _queryParams.add((key, value))
        this
    }

    public func withQuery(key: String, value: String): RequestBuilder {
        query(key, value)
    }

    public func header(name: String, value: String): RequestBuilder {
        setHeader(name, value)
        this
    }

    public func withHeader(name: String, value: String): RequestBuilder {
        header(name, value)
    }

    public func addHeader(name: String, value: String): RequestBuilder {
        setHeader(name, value)
        this
    }

    public func basicAuth(user: String, pass: String): RequestBuilder {
        let raw = user + ":" + pass
        let encoded = base64EncodeBytes(raw.toArray())
        setHeader("Authorization", "Basic " + encoded)
        this
    }

    public func withBasicAuth(user: String, pass: String): RequestBuilder {
        basicAuth(user, pass)
    }

    public func bearerToken(token: String): RequestBuilder {
        setHeader("Authorization", "Bearer " + token)
        this
    }

    public func withBearerToken(token: String): RequestBuilder {
        bearerToken(token)
    }

    func base64EncodeBytes(data: Array<UInt8>): String {
        let table = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
        let chars = table.toRuneArray()
        var result = ""
        var i: Int64 = 0
        while (i < data.size) {
            let b0 = Int64(data[i])
            let b1 = if (i + 1 < data.size) { Int64(data[i + 1]) } else { 0 }
            let b2 = if (i + 2 < data.size) { Int64(data[i + 2]) } else { 0 }
            let triple = (b0 << 16) | (b1 << 8) | b2
            result += chars[(triple >> 18) & 0x3F].toString()
            result += chars[(triple >> 12) & 0x3F].toString()
            result += if (i + 1 < data.size) { chars[(triple >> 6) & 0x3F].toString() } else { "=" }
            result += if (i + 2 < data.size) { chars[triple & 0x3F].toString() } else { "=" }
            i += 3
        }
        result
    }

    public func body(b: String): RequestBuilder {
        _bodySnapshot = b.toArray()
        _bodyBytesAssigned = true
        _bodyStreamSnapshot = None
        _requestCryptoConfig = None
        this
    }

    public func bodyJson(jsonPayload: String): RequestBuilder {
        setHeader("content-type", "application/json")
        _bodySnapshot = jsonPayload.toArray()
        _bodyBytesAssigned = true
        _bodyStreamSnapshot = None
        _formParams = None
        _multipartFields = None
        _multipartFiles = None
        _requestCryptoConfig = None
        this
    }

    public func bodyBytes(b: Array<UInt8>): RequestBuilder {
        _bodySnapshot = cloneNativeH1Bytes(b)
        _bodyBytesAssigned = true
        _bodyStreamSnapshot = None
        _requestCryptoConfig = None
        this
    }

    public func encryptedBodyJson(
        jsonPayload: String,
        aad!: String = "",
        config!: ?api2.ClientCryptoConfig = None
    ): RequestBuilder {
        let cfg = resolveCryptoConfig(config)
        let envelope = api2.encryptJsonToEnvelopeV1(cfg, jsonPayload, aadText: aad)
        setHeader("content-type", "application/json")
        _bodySnapshot = envelope.toArray()
        _bodyBytesAssigned = true
        _bodyStreamSnapshot = None
        _formParams = None
        _multipartFields = None
        _multipartFiles = None
        _requestCryptoConfig = Some(cfg)
        this
    }

    public func bodyEncryptedJson(
        jsonPayload: String,
        aad!: String = "",
        config!: ?api2.ClientCryptoConfig = None
    ): RequestBuilder {
        encryptedBodyJson(jsonPayload, aad: aad, config: config)
    }

    /// Attaches a one-pass request body stream with an exact Content-Length.
    ///
    /// The stream is not replayed for retries. The caller must provide the
    /// exact byte length; early EOF is reported as a transport error.
    public func bodyStream(stream: InputStream, contentLength: Int64): RequestBuilder {
        if (contentLength < 0) {
            throw IllegalArgumentException("contentLength must be >= 0")
        }
        setHeader("content-length", contentLength.toString())
        _bodySnapshot = Array<UInt8>()
        _bodyBytesAssigned = false
        _bodyStreamSnapshot = Some(stream)
        _bodyStreamLength = contentLength
        _formParams = None
        _multipartFields = None
        _multipartFiles = None
        _requestCryptoConfig = None
        this
    }

    public func form(params: ArrayList<(String, String)>): RequestBuilder {
        _formParams = params
        _multipartFields = None
        _multipartFiles = None
        _requestCryptoConfig = None
        this
    }

    public func bodyFormUrlEncoded(params: ArrayList<(String, String)>): RequestBuilder {
        form(params)
    }

    public func multipart(
        fields: ArrayList<(String, String)>,
        files: ArrayList<MultipartFile>
    ): RequestBuilder {
        _multipartFields = fields
        _multipartFiles = files
        _formParams = None
        _requestCryptoConfig = None
        this
    }

    public func bodyMultipartForm(
        fields: ArrayList<(String, String)>,
        files: ArrayList<MultipartFile>
    ): RequestBuilder {
        multipart(fields, files)
    }

    public func send(): ClientResponse {
        var finalUrl = _currentUrl
        if (_queryParams.size > 0) {
            let qs = buildQueryString(_queryParams)
            if (containsStr(_currentUrl, "?")) {
                finalUrl = _currentUrl + "&" + qs
            } else {
                finalUrl = _currentUrl + "?" + qs
            }
        }

        if (let Some(params) <- _formParams) {
            setHeader("content-type", "application/x-www-form-urlencoded")
            _bodySnapshot = buildFormUrlEncoded(params).toArray()
            _bodyBytesAssigned = true
            _bodyStreamSnapshot = None
        }
        if (let Some(fields) <- _multipartFields) {
            if (let Some(files) <- _multipartFiles) {
                let boundary = randomBoundary()
                setHeader("content-type", "multipart/form-data; boundary=${boundary}")
                _bodySnapshot = buildMultipartBody(boundary, fields, files)
                _bodyBytesAssigned = true
                _bodyStreamSnapshot = None
            }
        }

        let urlForHost = if (finalUrl.size > 0) { finalUrl } else { _currentUrl }
        validateDownloadResumeRequest()
        if (let Some(store) <- _cookieStore) {
            let cookieHeader = store.getCookieHeader(urlForHost)
            if (cookieHeader.size > 0) {
                setHeader("Cookie", cookieHeader)
            }
        }

        let resolvedNativeTls = resolveNativeTlsConfig()
        let nativeTlsActive = resolvedNativeTls.isSome() &&
            nativeH1StartsWith(urlForHost.trimAscii().toAsciiLower(), "https://")
        let preferredBackendHint = resolvePreferredTransportBackendHint()
        let selectedNativeTlsBackend = if (nativeTlsActive &&
            preferredBackendHint == NATIVE_H2_CLIENT_BACKEND) {
            NATIVE_H2_CLIENT_BACKEND
        } else if (nativeTlsActive) {
            NATIVE_H1_CLIENT_BACKEND
        } else {
            preferredBackendHint
        }
        let resolvedX509Verify = if (nativeTlsActive) {
            match (resolvedNativeTls) {
                case Some(config) => Some(security.X509VerifyOption(
                    enabled: true,
                    requireHttps: true,
                    expectedServerName: if (config.requireTargetHostnameMatch) {
                        config.hostname
                    } else {
                        ""
                    }
                ))
                case None => resolveX509VerifyOption()
            }
        } else {
            resolveX509VerifyOption()
        }
        let selectionDecision = buildClientTransportSelectionDecision(
            urlForHost,
            resolvedX509Verify,
            requestCryptoConfig: _requestCryptoConfig,
            requiresMultipart: hasMultipartPayload(),
            requiresStreaming: _bodyStreamSnapshot.isSome(),
            preferredBackendHint: selectedNativeTlsBackend,
            allowExperimental: nativeTlsActive || resolveAllowExperimentalTransport()
        )
        let explicitProxyApplies = if (
            nativeH1StartsWith(urlForHost.trimAscii().toAsciiLower(), "https://")
        ) {
            _explicitHttpsProxyConfigured
        } else {
            _explicitHttpProxyConfigured
        }
        if (explicitProxyApplies &&
            (selectionDecision.selectedBackend == NATIVE_H1_CLIENT_BACKEND ||
            selectionDecision.selectedBackend == NATIVE_H2_CLIENT_BACKEND)) {
            throw Exception(
                "explicit client proxy policy is not supported by Native backends"
            )
        }
        let initialNativeConnectHost = resolveNativeHostOverride(
            _nativeHostOverrides,
            urlForHost
        )
        validateNativeHostOverrideSelection(
            urlForHost,
            initialNativeConnectHost,
            selectionDecision.selectedBackend
        )
        notifyTransportTouchpoint(buildClientTransportTouchpoint(selectionDecision))
        let observeStart = MonoTime.now()
        let retryCfg = resolveRetryConfig()
        let canRetryMethod = methodCanRetry(_methodName, retryCfg) && _bodyStreamSnapshot.isNone()
        var attempt: Int64 = 1
        var nativeRequestUrl = urlForHost
        var nativeRequestMethod = _methodName
        var nativeRequestBody = cloneNativeH1Bytes(_bodySnapshot)
        var nativeRequestBodyStream = _bodyStreamSnapshot
        var nativeRequestBodyStreamLength = _bodyStreamLength
        var nativeRequestHeaders = cloneNativeH1Headers(_headerSnapshot)
        var nativeRedirectCount: Int64 = 0
        let redirectPolicy = match (_redirectPolicy) {
            case Some(policy) => policy.copy()
            case None => ClientRedirectPolicy()
        }

        if (let Some(verifyOption) <- resolvedX509Verify) {
            try {
                security.verifyX509Target(verifyOption, urlForHost, source: "ignite/client")
            } catch (e: security.SecurityException) {
                let observed = buildObservedSnapshot(
                    e,
                    elapsedMs(observeStart),
                    0,
                    collectObserveFields(),
                    "verify",
                    false,
                    selectionDecision
                )
                notifyObserveHooks(observed)
                notifyErrorHooks(Exception(observed.toLogLine()))
                throw e
            } catch (e: Exception) {
                let observed = buildObservedSnapshot(
                    e,
                    elapsedMs(observeStart),
                    0,
                    collectObserveFields(),
                    "verify",
                    false,
                    selectionDecision
                )
                notifyObserveHooks(observed)
                notifyErrorHooks(Exception(observed.toLogLine()))
                throw e
            }
        }

        var stdxCompatibilityBuilder: ?HttpRequestBuilder = None
        try {
            if (selectionDecision.selectedBackend == NATIVE_H1_CLIENT_BACKEND) {
                if (_requestHooks.size > 0) {
                    throw Exception("native H1 client first slice does not support HttpRequestBuilder mutation hooks")
                }
            } else if (selectionDecision.selectedBackend == NATIVE_H2_CLIENT_BACKEND) {
                if (_requestHooks.size > 0) {
                    throw Exception("native H2 client does not support HttpRequestBuilder mutation hooks")
                }
            } else {
                let builder = materializeStdxCompatibilityRequest(urlForHost)
                for (hook in _requestHooks) {
                    hook(builder)
                }
                stdxCompatibilityBuilder = Some(builder)
            }
        } catch (e: api2.ClientCryptoException) {
            let observed = buildObservedSnapshot(
                e,
                elapsedMs(observeStart),
                0,
                collectObserveFields(),
                "request_prepare",
                false,
                selectionDecision
            )
            notifyObserveHooks(observed)
            notifyErrorHooks(Exception(observed.toLogLine()))
            throw e
        } catch (e: Exception) {
            let observed = buildObservedSnapshot(
                e,
                elapsedMs(observeStart),
                0,
                collectObserveFields(),
                "request_prepare",
                false,
                selectionDecision
            )
            notifyObserveHooks(observed)
            notifyErrorHooks(Exception(observed.toLogLine()))
            throw e
        }

        while (true) {
            try {
                throwIfCancelled(if (attempt == 1) { "pre_dispatch" } else { "retry_wait" })
                validateClientRedirectPolicySelection(
                    _redirectPolicy.isSome(),
                    selectionDecision.selectedBackend,
                    nativeRequestUrl
                )
                let nativeConnectHost = resolveNativeHostOverride(
                    _nativeHostOverrides,
                    nativeRequestUrl
                )
                validateNativeHostOverrideSelection(
                    nativeRequestUrl,
                    nativeConnectHost,
                    selectionDecision.selectedBackend
                )
                let resp = if (selectionDecision.selectedBackend == NATIVE_H1_CLIENT_BACKEND) {
                    if (nativeH1StartsWith(nativeRequestUrl.toAsciiLower(), "https://")) {
                        let tlsConfig = resolvedNativeTls ?? throw Exception(
                            "native HTTPS requires nativeTls(...) configuration"
                        )
                        sendNativeTlsRequest(
                            nativeRequestMethod,
                            nativeRequestUrl,
                            nativeRequestHeaders,
                            nativeRequestBody,
                            nativeRequestBodyStream,
                            nativeRequestBodyStreamLength,
                            _readTimeout,
                            _writeTimeout,
                            tlsConfig,
                            h1Pool: Some(_nativeTlsH1Pool),
                            h2Pool: Some(_nativeTlsH2Pool)
                        )
                    } else {
                        sendNativeH1Request(
                            nativeRequestMethod,
                            nativeRequestUrl,
                            nativeRequestHeaders,
                            nativeRequestBody,
                            nativeRequestBodyStream,
                            nativeRequestBodyStreamLength,
                            _readTimeout,
                            _writeTimeout,
                            _nativeH1Pool,
                            connectHost: nativeConnectHost
                        )
                    }
                } else if (selectionDecision.selectedBackend == NATIVE_H2_CLIENT_BACKEND) {
                    if (nativeH1StartsWith(nativeRequestUrl.toAsciiLower(), "https://")) {
                        let tlsConfig = resolvedNativeTls ?? throw Exception(
                            "native H2 HTTPS requires nativeTls(...) configuration"
                        )
                        sendNativeTlsRequest(
                            nativeRequestMethod,
                            nativeRequestUrl,
                            nativeRequestHeaders,
                            nativeRequestBody,
                            None,
                            0,
                            _readTimeout,
                            _writeTimeout,
                            tlsConfig,
                            expectedAlpn: "h2",
                            h1Pool: Some(_nativeTlsH1Pool),
                            h2Pool: Some(_nativeTlsH2Pool)
                        )
                    } else {
                        sendNativeH2Request(
                            nativeRequestMethod,
                            nativeRequestUrl,
                            nativeRequestHeaders,
                            nativeRequestBody,
                            _readTimeout,
                            _writeTimeout,
                            _nativeH2Pool,
                            connectHost: nativeConnectHost
                        )
                    }
                } else {
                    let builder = stdxCompatibilityBuilder ?? throw Exception(
                        "stdx request compatibility builder was not materialized"
                    )
                    let req = builder.build()
                    ClientResponse(_stdxClientProvider.client().send(req))
                }

                if (selectionDecision.selectedBackend == NATIVE_H1_CLIENT_BACKEND &&
                    isNativeH1RedirectStatus(resp.status) && redirectPolicy.follow) {
                    if (let Some(location) <- resp.header("location")) {
                        if (nativeRedirectCount >= redirectPolicy.maxHops) {
                            rejectClientRedirectResponse(
                                resp,
                                nativeRequestUrl,
                                location,
                                nativeRedirectCount,
                                "redirect_limit_exceeded",
                                "maximum redirect hops ${redirectPolicy.maxHops} exceeded"
                            )
                        }
                        let redirectedUrl = resolveNativeH1RedirectUrl(nativeRequestUrl, location)
                        let previousTarget = parseNativeH1Target(nativeRequestUrl)
                        let redirectedTarget = parseNativeH1Target(redirectedUrl)
                        if (previousTarget.scheme != redirectedTarget.scheme) {
                            try { resp.discard() } catch (_: Exception) {}
                            throw Exception("native client redirect cannot change transport scheme")
                        }
                        let redirectedMethod = nativeH1RedirectMethod(resp.status, nativeRequestMethod)
                        let preservesBody = redirectedMethod == nativeRequestMethod
                        if (preservesBody && nativeRequestBodyStream.isSome()) {
                            try { resp.discard() } catch (_: Exception) {}
                            throw Exception("native H1 cannot replay a one-pass request stream across redirect")
                        }
                        let previousOrigin = nativeH1PoolOrigin(previousTarget)
                        let redirectedOrigin = nativeH1PoolOrigin(redirectedTarget)
                        if (previousOrigin != redirectedOrigin) {
                            if (!redirectPolicy.allowCrossOrigin) {
                                rejectClientRedirectResponse(
                                    resp,
                                    nativeRequestUrl,
                                    location,
                                    nativeRedirectCount,
                                    "redirect_cross_origin_denied",
                                    "cross-origin redirect is disabled"
                                )
                            }
                            removeNativeH1Header(nativeRequestHeaders, "authorization")
                            removeNativeH1Header(nativeRequestHeaders, "proxy-authorization")
                            removeNativeH1Header(nativeRequestHeaders, "cookie")
                            removeNativeH1Header(nativeRequestHeaders, "host")
                        }
                        if (let Some(store) <- _cookieStore) {
                            store.addFromResponse(nativeRequestUrl, resp)
                            removeNativeH1Header(nativeRequestHeaders, "cookie")
                            let redirectedCookie = store.getCookieHeader(redirectedUrl)
                            if (redirectedCookie.size > 0) {
                                nativeRequestHeaders.add("cookie", redirectedCookie)
                            }
                        }
                        try { resp.discard() } catch (_: Exception) {}
                        nativeRequestUrl = redirectedUrl
                        nativeRequestMethod = redirectedMethod
                        if (!preservesBody) {
                            nativeRequestBody = Array<UInt8>()
                            nativeRequestBodyStream = None
                            nativeRequestBodyStreamLength = 0
                            removeNativeH1Header(nativeRequestHeaders, "content-length")
                            removeNativeH1Header(nativeRequestHeaders, "transfer-encoding")
                        }
                        nativeRedirectCount += 1
                        continue
                    }
                }

                if (shouldRetryStatus(resp.status, retryCfg, canRetryMethod, attempt)) {
                    let retryAfterValue = resp.header("retry-after")
                    try { resp.discard() } catch (_: Exception) {}
                    let retryDelayMs = computeStatusRetryDelayMs(retryAfterValue, retryCfg, attempt)
                    applyRetryDelay(retryDelayMs)
                    attempt += 1
                    continue
                }

                if (let Some(expectedOffset) <- _downloadResumeOffset) {
                    validateClientDownloadResumeResponse(resp, expectedOffset)
                }

                let retryCount = attempt - 1
                let durationMs = elapsedMs(observeStart)
                let observed = buildSuccessfulObserveSnapshot(
                    resp.status,
                    durationMs,
                    retryCount,
                    collectObserveFields(),
                    selectionDecision
                )
                injectObserveHeaders(
                    resp,
                    durationMs,
                    retryCount,
                    classifyStatus(resp.status),
                    collectObserveFields(),
                    selectionDecision
                )
                notifyObserveHooks(observed)
                if (let Some(store) <- _cookieStore) {
                    let responseUrl = if (selectionDecision.selectedBackend == NATIVE_H1_CLIENT_BACKEND ||
                        selectionDecision.selectedBackend == NATIVE_H2_CLIENT_BACKEND) {
                        nativeRequestUrl
                    } else {
                        urlForHost
                    }
                    store.addFromResponse(responseUrl, resp)
                }
                for (hook in _responseHooks) {
                    hook(resp)
                }
                return resp
            } catch (e: ClientCancellationException) {
                let retryCount = attempt - 1
                let durationMs = elapsedMs(observeStart)
                let observed = buildObservedSnapshot(
                    e,
                    durationMs,
                    retryCount,
                    collectObserveFields(),
                    e.phase,
                    false,
                    selectionDecision
                )
                notifyObserveHooks(observed)
                notifyErrorHooks(Exception(observed.toLogLine()))
                throw e
            } catch (e: Exception) {
                if (shouldRetryError(e, retryCfg, canRetryMethod, attempt)) {
                    try {
                        applyBackoffDelay(retryCfg, attempt)
                    } catch (cancelled: ClientCancellationException) {
                        let retryCount = attempt - 1
                        let durationMs = elapsedMs(observeStart)
                        let observed = buildObservedSnapshot(
                            cancelled,
                            durationMs,
                            retryCount,
                            collectObserveFields(),
                            cancelled.phase,
                            false,
                            selectionDecision
                        )
                        notifyObserveHooks(observed)
                        notifyErrorHooks(Exception(observed.toLogLine()))
                        throw cancelled
                    }
                    attempt += 1
                    continue
                }
                let retryCount = attempt - 1
                let durationMs = elapsedMs(observeStart)
                let observed = buildObservedSnapshot(
                    e,
                    durationMs,
                    retryCount,
                    collectObserveFields(),
                    "",
                    canRetryMethod,
                    selectionDecision
                )
                notifyObserveHooks(observed)
                notifyErrorHooks(Exception(observed.toLogLine()))
                throw e
            }
        }
        throw Exception("unreachable")
    }

    func notifyObserveHooks(observed: ClientObserveSnapshot): Unit {
        if (let Some(hook) <- _captureObserveHook) {
            try {
                hook(observed)
            } catch (_: Exception) {}
        }
        for (hook in _observeHooks) {
            try {
                hook(observed)
            } catch (_: Exception) {}
        }
    }

    func validateDownloadResumeRequest(): Unit {
        if (let Some(offset) <- _downloadResumeOffset) {
            if (normalizeMethod(_methodName) != "GET") {
                throw IllegalArgumentException("download resume requires GET")
            }
            let expected = "bytes=${offset}-"
            let actual = _headerSnapshot.get("range") ?? ""
            if (actual != expected) {
                throw IllegalArgumentException(
                    "download resume Range header must remain ${expected}"
                )
            }
        }
    }

    func notifyTransportTouchpoint(touchpoint: ClientTransportTouchpoint): Unit {
        if (let Some(hook) <- _captureTransportTouchpointHook) {
            try {
                hook(touchpoint)
            } catch (_: Exception) {}
        }
        for (hook in _transportTouchpointHooks) {
            try {
                hook(touchpoint)
            } catch (_: Exception) {}
        }
    }

    func notifyErrorHooks(observed: Exception): Unit {
        for (hook in _errorHooks) {
            try {
                hook(observed)
            } catch (_: Exception) {}
        }
    }

    func setHeader(name: String, value: String): Unit {
        let normalizedName = name.trimAscii().toAsciiLower()
        _headerFields.add((normalizedName, value))
        _headerSnapshot.add(normalizedName, value)
    }

    func materializeStdxCompatibilityRequest(url: String): HttpRequestBuilder {
        let builder = HttpRequestBuilder()
            .method(_methodName)
            .url(url)
        for ((name, value) in _headerFields) {
            builder.header(name, value)
        }
        if (let Some(stream) <- _bodyStreamSnapshot) {
            builder.body(stream)
        } else if (_bodyBytesAssigned) {
            builder.body(_bodySnapshot)
        }
        builder
    }

    func elapsedMs(start: MonoTime): Int64 {
        (MonoTime.now() - start).toMilliseconds()
    }

    func classifyStatus(status: UInt16): String {
        let code = Int64(status)
        if (code < 400) {
            return "NONE"
        }
        "HTTP_${code}"
    }

    func collectObserveFields(): String {
        let prefix = "x-ignite-log-"
        var first = true
        var out = ""
        for ((name, value) in _headerSnapshot) {
            if (!startsWith(name, prefix)) {
                continue
            }
            let key = sliceFrom(name, prefix.size)
            if (key.size == 0) {
                continue
            }
            if (!first) {
                out += ","
            }
            first = false
            out = out + key + "=" + value
        }
        if (out.size == 0) {
            return "-"
        }
        out
    }

    func injectObserveHeaders(
        resp: ClientResponse,
        durationMs: Int64,
        retryCount: Int64,
        errorClass: String,
        fields: String,
        selectionDecision: TransportSelectionDecision
    ): Unit {
        try {
            resp.appendHeader("x-ignite-observe-duration-ms", "${durationMs}")
            resp.appendHeader("x-ignite-observe-retry-count", "${retryCount}")
            resp.appendHeader("x-ignite-observe-error-class", if (errorClass.size == 0) { "NONE" } else { errorClass })
            resp.appendHeader("x-ignite-observe-fields", if (fields.size == 0) { "-" } else { fields })
            resp.appendHeader("x-ignite-observe-backend-id", selectionDecision.selectedBackend)
            resp.appendHeader("x-ignite-observe-provider-id", selectionDecision.providerId)
            resp.appendHeader("x-ignite-observe-crypto-provider-id", selectionDecision.cryptoProviderId)
            resp.appendHeader("x-ignite-observe-public-path", selectionDecision.publicPath)
            resp.appendHeader("x-ignite-observe-risk-level", selectionDecision.riskLevel)
            resp.appendHeader("x-ignite-observe-transport-tags", selectionDecision.observabilityTags)
            resp.appendHeader("x-ignite-observe-selected-reason", selectionDecision.selectedReason)
            resp.appendHeader("x-ignite-observe-fallback-chain", selectionDecision.fallbackChain)
            resp.appendHeader("x-ignite-observe-candidate-order", selectionDecision.candidateOrder)
        } catch (_: Exception) {}
    }

    func buildObservedSnapshot(
        origin: api2.ClientCryptoException,
        durationMs: Int64,
        retryCount: Int64,
        fields: String,
        phaseHint: String,
        canRetryMethod: Bool,
        selectionDecision: TransportSelectionDecision
    ): ClientObserveSnapshot {
        let envelope = buildTransportErrorEnvelope(
            origin,
            phaseHint,
            canRetryMethod,
            selectionDecision: selectionDecision
        )
        let fallbackRecord = buildSuggestedFallbackDecisionRecord(selectionDecision, envelope)
        buildClientObserveSnapshot(
            envelope,
            durationMs,
            retryCount,
            fields,
            selectionDecision: selectionDecision,
            fallbackRecord: fallbackRecord
        )
    }

    func buildObservedSnapshot(
        origin: security.SecurityException,
        durationMs: Int64,
        retryCount: Int64,
        fields: String,
        phaseHint: String,
        canRetryMethod: Bool,
        selectionDecision: TransportSelectionDecision
    ): ClientObserveSnapshot {
        let envelope = buildTransportErrorEnvelope(
            origin,
            phaseHint,
            canRetryMethod,
            selectionDecision: selectionDecision
        )
        let fallbackRecord = buildSuggestedFallbackDecisionRecord(selectionDecision, envelope)
        buildClientObserveSnapshot(
            envelope,
            durationMs,
            retryCount,
            fields,
            selectionDecision: selectionDecision,
            fallbackRecord: fallbackRecord
        )
    }

    func buildObservedSnapshot(
        origin: Exception,
        durationMs: Int64,
        retryCount: Int64,
        fields: String,
        phaseHint: String,
        canRetryMethod: Bool,
        selectionDecision: TransportSelectionDecision
    ): ClientObserveSnapshot {
        let envelope = buildTransportErrorEnvelope(
            origin,
            phaseHint,
            canRetryMethod,
            selectionDecision: selectionDecision
        )
        let fallbackRecord = buildSuggestedFallbackDecisionRecord(selectionDecision, envelope)
        buildClientObserveSnapshot(
            envelope,
            durationMs,
            retryCount,
            fields,
            selectionDecision: selectionDecision,
            fallbackRecord: fallbackRecord
        )
    }

    func normalizeMethod(method: String): String {
        method.trimAscii().toAsciiUpper()
    }

    func hasMultipartPayload(): Bool {
        if (let Some(_fields) <- _multipartFields) {
            return true
        }
        false
    }

    func methodCanRetry(method: String, config: ClientRetryConfig): Bool {
        if (!config.enabled || config.maxAttempts <= 1) {
            return false
        }
        if (!config.idempotentOnly) {
            return true
        }
        isIdempotentMethod(method)
    }

    func isIdempotentMethod(method: String): Bool {
        let m = normalizeMethod(method)
        m == "GET" || m == "HEAD" || m == "OPTIONS" || m == "PUT" || m == "DELETE"
    }

    func shouldRetryStatus(
        status: UInt16,
        config: ClientRetryConfig,
        canRetryMethod: Bool,
        attempt: Int64
    ): Bool {
        if (!canRetryMethod || attempt >= config.maxAttempts) {
            return false
        }
        containsInt64(config.retryStatusCodes, Int64(status))
    }

    func shouldRetryError(
        origin: Exception,
        config: ClientRetryConfig,
        canRetryMethod: Bool,
        attempt: Int64
    ): Bool {
        if (attempt >= config.maxAttempts) {
            return false
        }
        let envelope = buildTransportErrorEnvelope(origin, "", canRetryMethod)
        envelope.retryable
    }

    func applyBackoffDelay(config: ClientRetryConfig, attempt: Int64): Unit {
        if (attempt >= config.maxAttempts) {
            return
        }
        applyRetryDelay(computeBackoffDelayMs(config, attempt))
    }

    func applyRetryDelay(delayMs: Int64): Unit {
        if (delayMs <= 0) {
            throwIfCancelled("retry_wait")
            return
        }
        var remaining = delayMs
        while (remaining > 0) {
            throwIfCancelled("retry_wait")
            let slice = if (remaining > 10) { Int64(10) } else { remaining }
            spinWait(slice)
            remaining -= slice
        }
        throwIfCancelled("retry_wait")
    }

    func throwIfCancelled(phase: String): Unit {
        if (let Some(token) <- _cancellationToken) {
            if (token.isCancelled()) {
                throw ClientCancellationException(phase)
            }
        }
    }

    func computeStatusRetryDelayMs(
        retryAfterValue: ?String,
        config: ClientRetryConfig,
        attempt: Int64
    ): Int64 {
        let configuredDelayMs = computeBackoffDelayMs(config, attempt)
        let serverDelayMs = match (retryAfterValue) {
            case Some(value) => parseRetryAfterValueMs(value, config.maxDelayMs)
            case None => 0
        }
        if (serverDelayMs > configuredDelayMs) { serverDelayMs } else { configuredDelayMs }
    }

    func computeBackoffDelayMs(config: ClientRetryConfig, attempt: Int64): Int64 {
        var delay = config.baseDelayMs
        var i: Int64 = 1
        while (i < attempt) {
            if (delay >= config.maxDelayMs) {
                delay = config.maxDelayMs
                break
            }
            let doubled = delay * 2
            delay = if (doubled > config.maxDelayMs) { config.maxDelayMs } else { doubled }
            i += 1
        }
        if (config.jitterMs > 0) {
            let rng = Random()
            let range = UInt64(config.jitterMs + 1)
            let jitter = Int64(rng.nextUInt64() % range)
            let sum = delay + jitter
            delay = if (sum > config.maxDelayMs) { config.maxDelayMs } else { sum }
        }
        delay
    }

    func spinWait(delayMs: Int64): Unit {
        sleep(Duration.millisecond * delayMs)
    }

    func containsInt64(list: ArrayList<Int64>, value: Int64): Bool {
        for (x in list) {
            if (x == value) {
                return true
            }
        }
        false
    }

    func containsStr(hay: String, needle: String): Bool {
        let h = hay.toRuneArray()
        let n = needle.toRuneArray()
        if (n.size == 0) { return true }
        if (h.size < n.size) { return false }
        for (i in 0..=(h.size - n.size)) {
            var ok = true
            for (j in 0..n.size) {
                if (h[i + j] != n[j]) { ok = false; break }
            }
            if (ok) { return true }
        }
        false
    }

    func isNativeH1RedirectStatus(status: UInt16): Bool {
        status == 301 || status == 302 || status == 303 || status == 307 || status == 308
    }

    func nativeH1RedirectMethod(status: UInt16, currentMethod: String): String {
        let method = normalizeMethod(currentMethod)
        if (status == 303 && method != "HEAD") {
            return "GET"
        }
        if ((status == 301 || status == 302) && method == "POST") {
            return "GET"
        }
        method
    }

    func startsWith(s: String, prefix: String): Bool {
        let a = s.toRuneArray()
        let b = prefix.toRuneArray()
        if (a.size < b.size) {
            return false
        }
        for (i in 0..b.size) {
            if (a[i] != b[i]) {
                return false
            }
        }
        true
    }

    func sliceFrom(s: String, start: Int64): String {
        let runes = s.toRuneArray()
        if (start <= 0) {
            return s
        }
        if (start >= runes.size) {
            return ""
        }
        var out = ""
        for (i in start..runes.size) {
            out += runes[i].toString()
        }
        out
    }

}

func normalizeNativeHostOverrideLogicalHost(value: String): String {
    let normalized = value.trimAscii().toAsciiLower()
    if (normalized.size == 0) {
        throw IllegalArgumentException("native host override logicalHost must not be empty")
    }
    normalized
}

func normalizeNativeHostOverrideConnectHost(value: String): String {
    let normalized = value.trimAscii()
    if (normalized.size == 0) {
        throw IllegalArgumentException("native host override connectHost must not be empty")
    }
    normalized
}

func cloneNativeHostOverrides(
    input: HashMap<String, String>
): HashMap<String, String> {
    let out = HashMap<String, String>()
    for ((logical, physical) in input) {
        out.add(logical, physical)
    }
    out
}

func resolveNativeHostOverride(
    overrides: HashMap<String, String>,
    url: String
): String {
    if (overrides.size == 0) {
        return ""
    }
    let target = parseNativeH1Target(url)
    overrides.get(target.host.toAsciiLower()) ?? ""
}

func validateNativeHostOverrideSelection(
    url: String,
    connectHost: String,
    backendId: String
): Unit {
    if (connectHost.size == 0) {
        return
    }
    let target = parseNativeH1Target(url)
    if (target.scheme != "http") {
        throw Exception(
            "native host override currently supports cleartext http targets only"
        )
    }
    if (backendId != NATIVE_H1_CLIENT_BACKEND && backendId != NATIVE_H2_CLIENT_BACKEND) {
        throw Exception("native host override requires a Native backend")
    }
}

func parseRetryAfterValueMs(raw: String, maxDelayMs: Int64): Int64 {
    parseRetryAfterValueMsAt(
        raw,
        maxDelayMs,
        DateTime.nowUTC().toUnixTimeStamp().toMilliseconds()
    )
}

func parseRetryAfterValueMsAt(raw: String, maxDelayMs: Int64, nowEpochMs: Int64): Int64 {
    if (maxDelayMs <= 0) {
        return 0
    }
    let value = raw.trimAscii()
    try {
        let seconds = Int64.parse(value)
        if (seconds < 0) {
            return 0
        }
        if (seconds > maxDelayMs / 1000) {
            return maxDelayMs
        }
        let delayMs = seconds * 1000
        return if (delayMs > maxDelayMs) { maxDelayMs } else { delayMs }
    } catch (_: Exception) {}

    // HTTP IMF-fixdate requires the literal GMT zone. Restricting the accepted
    // form also keeps deprecated RFC850/asctime compatibility out of this seam.
    if (!value.endsWith(" GMT")) {
        return 0
    }
    try {
        // A numeric UTC offset avoids platform-dependent GMT zone lookup.
        let retryAtMs = DateTime.parse(
            value.replace(" GMT", " +00:00"), "www, dd MMM yyyy HH:mm:ss OO"
        )
            .toUnixTimeStamp()
            .toMilliseconds()
        if (retryAtMs <= nowEpochMs) {
            return 0
        }
        let delayMs = retryAtMs - nowEpochMs
        if (delayMs > maxDelayMs) { maxDelayMs } else { delayMs }
    } catch (_: Exception) {
        0
    }
}
