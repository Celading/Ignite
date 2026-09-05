package ignite.middleware

import ignite.{Handler, Ctx}
import std.time.DateTime

public class CsrfSweepState {
    public var cleanupTicks: Int64 = 0
}

public class CsrfConfig {
    public var cookieName: String = "_csrf"
    public var headerName: String = "X-CSRF-Token"
    public var cookiePath: String = "/"
    public var cookieMaxAge: Int64 = 3600
    public var cookieSecure: Bool = false
    public var cookieHttpOnly: Bool = true
    public var tokenLength: Int64 = 32
    public var cleanupEvery: Int64 = 64
    /// Override when authentication uses a custom session identity.
    public var sessionKeyGenerator: ?((Ctx) -> String) = None

    public init(
        cookieName!: String = "_csrf",
        headerName!: String = "X-CSRF-Token",
        cookiePath!: String = "/",
        cookieMaxAge!: Int64 = 3600,
        cookieSecure!: Bool = false,
        cookieHttpOnly!: Bool = true,
        tokenLength!: Int64 = 32,
        cleanupEvery!: Int64 = 64,
        sessionKeyGenerator!: ?((Ctx) -> String) = None
    ) {
        this.cookieName = cookieName
        this.headerName = headerName
        this.cookiePath = cookiePath
        this.cookieMaxAge = cookieMaxAge
        this.cookieSecure = cookieSecure
        this.cookieHttpOnly = cookieHttpOnly
        this.tokenLength = tokenLength
        this.cleanupEvery = if (cleanupEvery > 0) { cleanupEvery } else { 64 }
        this.sessionKeyGenerator = sessionKeyGenerator
    }
}

public func csrfMiddleware(
    config!: CsrfConfig = CsrfConfig(),
    store!: ?CsrfTokenStore = None
): Handler {
    let tokenStore = resolveCsrfTokenStore(store)
    let sweepState = MiddlewareSweepCounter()
    { ctx: Ctx =>
        let nowMs = csrfNowMs()
        if (sweepState.due(config.cleanupEvery)) {
            tokenStore.cleanupExpired(nowMs, csrfTokenTtlMs(config))
        }
        let sessionKey = if (let Some(generate) <- config.sessionKeyGenerator) {
            generate(ctx)
        } else {
            ctx.getLocal("session_id") ?? (ctx.cookies("ignite_session") ?? "")
        }

        let method = ctx.method
        if (method == "GET" || method == "HEAD" || method == "OPTIONS" || method == "TRACE") {
            let token = generateRandomHex(config.tokenLength)
            tokenStore.issue(middlewareKeyPart(sessionKey) + token, nowMs)
            ctx.setCookie(config.cookieName, token, maxAge: config.cookieMaxAge,
                         path: config.cookiePath, httpOnly: config.cookieHttpOnly,
                         secure: config.cookieSecure)
            ctx.setLocal("csrf_token", token)
            ctx.next()
            return
        }

        let token = ctx.header(config.headerName) ?? ""
        let cookieToken = ctx.cookies(config.cookieName) ?? ""

        if (token.size == 0 || cookieToken.size == 0) {
            ctx.status(403).sendString("Forbidden - CSRF token missing")
            return
        }

        if (token != cookieToken) {
            ctx.status(403).sendString("Forbidden - CSRF token invalid")
            return
        }
        if (tokenStore.consume(middlewareKeyPart(sessionKey) + token, nowMs, csrfTokenTtlMs(config))) {
            let newToken = generateRandomHex(config.tokenLength)
            tokenStore.issue(middlewareKeyPart(sessionKey) + newToken, nowMs)
            ctx.setCookie(config.cookieName, newToken, maxAge: config.cookieMaxAge,
                         path: config.cookiePath, httpOnly: config.cookieHttpOnly,
                         secure: config.cookieSecure)
            ctx.setLocal("csrf_token", newToken)
            ctx.next()
        } else {
            ctx.status(403).sendString("Forbidden - CSRF token invalid")
        }
    }
}

func csrfNowMs(): Int64 {
    DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func csrfTokenTtlMs(config: CsrfConfig): Int64 {
    if (config.cookieMaxAge > 0) {
        return config.cookieMaxAge * 1000
    }
    3600 * 1000
}

func csrfTokenExpired(issuedAtMs: Int64, nowMs: Int64, ttlMs: Int64): Bool {
    if (ttlMs <= 0) {
        return false
    }
    (nowMs - issuedAtMs) >= ttlMs
}
