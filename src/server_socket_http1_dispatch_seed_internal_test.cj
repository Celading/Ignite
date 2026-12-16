package ignite

@Test
public class SocketHttp11DispatchSeedInternalTestSuite {
    @TestCase
    public func testCarrierHeaderSnapshotsOwnStorageAndPreserveDuplicateOrder(): Unit {
        for (target in ["/health", "http://target.example:9443/health"]) {
            let request = openSocketHttp11DispatchSeedTestRequest(
                "GET " + target + " HTTP/1.1\r\nHost: origin.example\r\nX-Dup: one\r\nX-Dup: two\r\n\r\n"
            )
            let seed = buildSocketHttp11DispatchSeed(request)
            let carrier = SocketServerEngineShellCurrentRequestCarrier(request, seed, "127.0.0.1", [])
            let expectedHost = if (target.startsWith("http")) { "target.example:9443" } else { "origin.example" }
            let first = carrier.requestHeaderFields()
            @Assert(first.size, 3)
            request.head.headers[0] = SocketHttp11Header("host", "changed-source.example")
            first[0] = ("host", "changed-snapshot.example")
            first[1] = ("x-dup", "changed")
            @Assert(carrier.requestHeaderValue("HOST") ?? "", expectedHost)
            @Assert(joinSocketDispatchHeaderValues(carrier.requestHeaderFields(), "X-DUP"), "one,two")
            @Assert(firstSocketDispatchHeaderValue(carrier.requestHeaderFields(), "host") ?? "", expectedHost)
        }
        @Assert(socketServerEngineShellCloneRequestHeaderFields([]).size, 0)
    }

    @TestCase
    public func testBuildDispatchSeedFromOriginFormAndResolvePlan(): Unit {
        let app = App()
        app.get("/users/:id", { ctx =>
            let _ = ctx.sendString(ctx.params("id"))
        })

        let request = openSocketHttp11DispatchSeedTestRequest(
            "GET /users/42?expand=1 HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
        )
        let seed = buildSocketHttp11DispatchSeed(request)

        @Assert(seed.requestMethod, "GET")
        @Assert(seed.targetFormName(), "origin-form")
        @Assert(seed.authority, "api.example.com")
        @Assert(seed.scheme, "")
        @Assert(seed.queryString, "expand=1")
        @Assert(seed.normalizedDispatchTarget(), "/users/42?expand=1")
        @Assert(seed.canResolveDispatchPlan(), true)
        match (seed.dispatchPath) {
            case Some(path) => @Assert(path, "/users/42")
            case None => @Fail("origin-form request should expose a dispatch path")
        }

        match (tryResolveSocketHttp11PlannedDispatch(app, request)) {
            case Some(planned) =>
                @Assert(planned.seed.targetFormName(), "origin-form")
                @Assert(planned.plan.matched(), true)
                @Assert(planned.plan.requestPath, "/users/42")
                @Assert(planned.plan.params.get("id") ?? "", "42")
            case None => @Fail("origin-form request should resolve an app dispatch plan")
        }
    }

    @TestCase
    public func testBuildDispatchSeedFromAbsoluteFormAndResolvePlan(): Unit {
        let app = App()
        app.get("/health/live", { ctx =>
            let _ = ctx.sendString("ok")
        })

        let request = openSocketHttp11DispatchSeedTestRequest(
            "GET http://api%2Dedge.example:8080/health/live?probe=1 HTTP/1.1\r\nHost: ignored.example.com\r\n\r\n"
        )
        let seed = buildSocketHttp11DispatchSeed(request)

        @Assert(seed.targetFormName(), "absolute-form")
        @Assert(seed.authority, "api%2Dedge.example:8080")
        @Assert(seed.scheme, "http")
        @Assert(seed.queryString, "probe=1")
        @Assert(seed.normalizedDispatchTarget(), "/health/live?probe=1")
        @Assert(seed.canResolveDispatchPlan(), true)
        match (seed.dispatchPath) {
            case Some(path) => @Assert(path, "/health/live")
            case None => @Fail("absolute-form request should expose a dispatch path")
        }

        match (tryResolveSocketHttp11PlannedDispatch(app, request)) {
            case Some(planned) =>
                @Assert(planned.plan.matched(), true)
                @Assert(planned.plan.requestPath, "/health/live")
            case None => @Fail("absolute-form request should resolve an app dispatch plan")
        }
    }

    @TestCase
    public func testAbsoluteFormCarrierProjectsRequestTargetAuthorityAsEffectiveHost(): Unit {
        let absoluteRequest = openSocketHttp11DispatchSeedTestRequest(
            "GET http://target.example:9443/health HTTP/1.1\r\nHost: attacker.example\r\nX-Dup: one\r\nX-Dup: two\r\n\r\n"
        )
        let absoluteSeed = buildSocketHttp11DispatchSeed(absoluteRequest)
        let absoluteCarrier = SocketServerEngineShellCurrentRequestCarrier(
            absoluteRequest,
            absoluteSeed,
            "127.0.0.1",
            Array<UInt8>(0, repeat: 0)
        )

        @Assert(absoluteCarrier.requestHeaderValue("HOST") ?? "", "target.example:9443")
        @Assert(firstSocketDispatchHeaderValue(absoluteCarrier.requestHeaderFields(), "host") ?? "", "target.example:9443")
        @Assert(
            joinSocketDispatchHeaderValues(
                absoluteCarrier.requestHeaderFields(),
                "X-DUP"
            ),
            "one,two"
        )

        let originRequest = openSocketHttp11DispatchSeedTestRequest(
            "GET /health HTTP/1.1\r\nHost: origin.example\r\n\r\n"
        )
        let originSeed = buildSocketHttp11DispatchSeed(originRequest)
        let originCarrier = SocketServerEngineShellCurrentRequestCarrier(
            originRequest,
            originSeed,
            "127.0.0.1",
            Array<UInt8>(0, repeat: 0)
        )

        @Assert(originCarrier.requestHeaderValue("host") ?? "", "origin.example")
        @Assert(firstSocketDispatchHeaderValue(originCarrier.requestHeaderFields(), "host") ?? "", "origin.example")
    }

    @TestCase
    public func testAuthorityAndAsteriskTargetsStayNonDispatchable(): Unit {
        let connectRequest = openSocketHttp11DispatchSeedTestRequest(
            "CONNECT example.com:443 HTTP/1.1\r\nHost: example.com:443\r\n\r\n"
        )
        let connectSeed = buildSocketHttp11DispatchSeed(connectRequest)
        @Assert(connectSeed.targetFormName(), "authority-form")
        @Assert(connectSeed.authority, "example.com:443")
        @Assert(connectSeed.canResolveDispatchPlan(), false)
        match (connectSeed.dispatchPath) {
            case Some(_) => @Fail("authority-form target should stay non-dispatchable")
            case None => ()
        }

        let bracketedConnectRequest = openSocketHttp11DispatchSeedTestRequest(
            "CONNECT [2001:db8::1]:8443 HTTP/1.1\r\nHost: [2001:db8::1]:8443\r\n\r\n"
        )
        let bracketedConnectSeed = buildSocketHttp11DispatchSeed(bracketedConnectRequest)
        @Assert(bracketedConnectSeed.targetFormName(), "authority-form")
        @Assert(bracketedConnectSeed.authority, "[2001:db8::1]:8443")
        @Assert(bracketedConnectSeed.canResolveDispatchPlan(), false)

        let optionsRequest = openSocketHttp11DispatchSeedTestRequest(
            "OPTIONS * HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
        )
        let optionsSeed = buildSocketHttp11DispatchSeed(optionsRequest)
        @Assert(optionsSeed.targetFormName(), "asterisk-form")
        @Assert(optionsSeed.authority, "api.example.com")
        @Assert(optionsSeed.canResolveDispatchPlan(), false)
        match (optionsSeed.dispatchPath) {
            case Some(_) => @Fail("asterisk-form target should stay non-dispatchable")
            case None => ()
        }

        let resourceOptions = openSocketHttp11DispatchSeedTestRequest(
            "OPTIONS /resource HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
        )
        let resourceOptionsSeed = buildSocketHttp11DispatchSeed(resourceOptions)
        @Assert(resourceOptionsSeed.targetFormName(), "origin-form")
        @Assert(resourceOptionsSeed.canResolveDispatchPlan(), true)
    }

    @TestCase
    public func testDispatchSeedRejectsInvalidMethodTargetFormCombinations(): Unit {
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT /route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidMethodTargetForm
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT http://api.example.com/route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidMethodTargetForm
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT * HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidMethodTargetForm
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET api.example.com:443 HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidMethodTargetForm
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET * HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidMethodTargetForm
        )
    }

    @TestCase
    public func testDispatchSeedRejectsFragmentAndMissingAuthorityTargets(): Unit {
        let fragmented = openSocketHttp11DispatchSeedTestRequest(
            "GET /bad#frag HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
        )
        assertSocketHttp11DispatchSeedFailure(
            fragmented,
            SocketHttp11DispatchSeedErrorCode.FragmentNotAllowed
        )

        let missingAuthority = openSocketHttp11DispatchSeedTestRequest(
            "GET http:///broken HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
        )
        assertSocketHttp11DispatchSeedFailure(
            missingAuthority,
            SocketHttp11DispatchSeedErrorCode.MissingAbsoluteAuthority
        )
    }

    @TestCase
    public func testDispatchSeedRejectsMalformedRequestTargetAuthorities(): Unit {
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET http://user@api.example.com/route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET http://api.example.com:not-port/route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET http://[2001:db8::1/route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "GET http://bad%2.example/route HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT api.example.com: HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT api.example.com:0 HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
        assertSocketHttp11DispatchSeedFailure(
            openSocketHttp11DispatchSeedTestRequest(
                "CONNECT api.example.com:65536 HTTP/1.1\r\nHost: api.example.com\r\n\r\n"
            ),
            SocketHttp11DispatchSeedErrorCode.InvalidAuthority
        )
    }
}

func firstSocketDispatchHeaderValue(
    fields: Array<(String, String)>,
    key: String
): ?String {
    let normalized = key.trimAscii().toAsciiLower()
    for ((name, value) in fields) {
        if (name.trimAscii().toAsciiLower() == normalized) {
            return Some(value)
        }
    }
    None
}

func joinSocketDispatchHeaderValues(
    fields: Array<(String, String)>,
    key: String
): String {
    let normalized = key.trimAscii().toAsciiLower()
    var joined = ""
    for ((name, value) in fields) {
        if (name.trimAscii().toAsciiLower() == normalized) {
            if (joined.size > 0) { joined += "," }
            joined += value
        }
    }
    joined
}

func openSocketHttp11DispatchSeedTestRequest(wire: String): SocketHttp11SessionRequest {
    let session = SocketHttp11ConnectionSession()
    session.appendHeadBytes(wire.toArray())
    match (session.tryOpenRequest()) {
        case Some(request) => request
        case None => @Fail("complete HTTP/1.1 request should open before dispatch-seed tests")
    }
}

func assertSocketHttp11DispatchSeedFailure(
    request: SocketHttp11SessionRequest,
    expected: SocketHttp11DispatchSeedErrorCode
): Unit {
    try {
        let _ = buildSocketHttp11DispatchSeed(request)
        @Fail("expected dispatch seed helper to reject the request target")
    } catch (e: SocketHttp11DispatchSeedException) {
        @Assert(e.code, expected)
    }
}
