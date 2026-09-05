package ignite.middleware

import ignite.{Handler, Ctx}
import std.time.DateTime

public class SessionConfig {
    public var cookieName: String = "ignite_session"
    public var cookiePath: String = "/"
    public var cookieMaxAge: Int64 = 86400
    public var cookieSecure: Bool = false
    public var cookieHttpOnly: Bool = true
    public var idLength: Int64 = 32
    public var cleanupEvery: Int64 = 64

    public init(
        cookieName!: String = "ignite_session",
        cookiePath!: String = "/",
        cookieMaxAge!: Int64 = 86400,
        cookieSecure!: Bool = false,
        cookieHttpOnly!: Bool = true,
        idLength!: Int64 = 32,
        cleanupEvery!: Int64 = 64
    ) {
        this.cookieName = cookieName
        this.cookiePath = cookiePath
        this.cookieMaxAge = cookieMaxAge
        this.cookieSecure = cookieSecure
        this.cookieHttpOnly = cookieHttpOnly
        this.idLength = idLength
        this.cleanupEvery = if (cleanupEvery > 0) { cleanupEvery } else { 64 }
    }
}

public let DEFAULT_SESSION_STORE: SessionStoreBackend = SessionStore()

class SessionSweepState {
    var cleanupTicks: Int64 = 0
}

public func sessionMiddleware(config!: SessionConfig = SessionConfig(),
                              store!: SessionStoreBackend = SessionStore()): Handler {
    let atomicStore = match (store as AtomicSessionStore) {
        case Some(value) => value
        case None => throw Exception("sessionMiddleware requires AtomicSessionStore for expiry validation")
    }
    let sweepState = MiddlewareSweepCounter()
    { ctx: Ctx =>
        let nowMs = sessionNowMs()
        if (sweepState.due(config.cleanupEvery)) {
            store.cleanupExpired(sessionTtlMs(config), nowMs)
        }

        var sessionId = ctx.cookies(config.cookieName) ?? ""

        if (sessionId.size == 0 || !atomicStore.refreshIfFresh(sessionId, nowMs, sessionTtlMs(config))) {
            sessionId = generateRandomHex(config.idLength)
            store.touch(sessionId, nowMs)
        }
        // Sliding server expiry and browser cookie expiry advance together.
        ctx.setCookie(config.cookieName, sessionId, maxAge: config.cookieMaxAge,
                     path: config.cookiePath, httpOnly: config.cookieHttpOnly,
                     secure: config.cookieSecure)
        ctx.setLocal("session_id", sessionId)
        let _ = store.get(sessionId, "")
        ctx.next()
    }
}

/// Invalidates the previous session and starts an empty, server-issued session.
/// Call before storing newly authenticated privileges; old data is not copied.
public func regenerateSession(ctx: Ctx, store: AtomicSessionStore,
                              config!: SessionConfig = SessionConfig()): String {
    let previous = ctx.getLocal("session_id") ?? (ctx.cookies(config.cookieName) ?? "")
    if (previous.size > 0) { store.invalidate(previous) }
    let sessionId = generateRandomHex(config.idLength)
    store.touch(sessionId, sessionNowMs())
    ctx.setLocal("session_id", sessionId)
    ctx.setCookie(config.cookieName, sessionId, maxAge: config.cookieMaxAge,
                 path: config.cookiePath, httpOnly: config.cookieHttpOnly,
                 secure: config.cookieSecure)
    sessionId
}

func sessionNowMs(): Int64 {
    DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func sessionTtlMs(config: SessionConfig): Int64 {
    if (config.cookieMaxAge > 0) {
        return config.cookieMaxAge * 1000
    }
    86400 * 1000
}
