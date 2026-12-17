package ignite.middleware

import ignite.{Handler, Ctx}
import std.time.MonoTime

public class IdempotencyConfig {
    public var headerName: String = "X-Idempotency-Key"
    public var lifetime: Duration = Duration.second * 300
    public var methods: Array<String> = ["POST", "PUT", "PATCH"]
    public var cleanupEvery: Int64 = 64
    /// Additional tenant/application identity when credentials alone are insufficient.
    public var scopeGenerator: ?((Ctx) -> String) = None

    public init(
        headerName!: String = "X-Idempotency-Key",
        lifetime!: Duration = Duration.second * 300,
        methods!: Array<String> = ["POST", "PUT", "PATCH"],
        cleanupEvery!: Int64 = 64,
        scopeGenerator!: ?((Ctx) -> String) = None
    ) {
        this.headerName = headerName
        this.lifetime = lifetime
        this.methods = methods
        this.cleanupEvery = if (cleanupEvery > 0) { cleanupEvery } else { 64 }
        this.scopeGenerator = scopeGenerator
    }
}

class IdempotencySweepState {
    var cleanupTicks: Int64 = 0
}

public func idempotencyMiddleware(
    config!: IdempotencyConfig = IdempotencyConfig(),
    store!: ?IdempotencyStore = None
): Handler {
    let idempotencyStore = resolveIdempotencyStore(store)
    let atomicStore = match (idempotencyStore as AtomicIdempotencyStore) {
        case Some(value) => value
        case None => throw Exception("idempotencyMiddleware requires AtomicIdempotencyStore")
    }
    if (config.lifetime <= Duration.millisecond * 0) { throw Exception("idempotency lifetime must be positive") }
    let sweepState = MiddlewareSweepCounter()

    { ctx: Ctx =>
        var isTarget = false
        for (m in config.methods) {
            if (ctx.method == m) {
                isTarget = true
                break
            }
        }

        if (!isTarget) {
            ctx.next()
            return
        }

        let rawKey = ctx.header(config.headerName) ?? ""
        if (rawKey.size == 0) {
            ctx.next()
            return
        }
        if (rawKey.size > 256) {
            ctx.status(400).sendString("Idempotency key is too long")
            return
        }
        let extraScope = if (let Some(generate) <- config.scopeGenerator) { generate(ctx) } else { "" }
        let key = "ignite.idempotency.v2:" + middlewareFingerprint((middlewareRequestScope(ctx) +
            middlewareKeyPart(extraScope) + middlewareKeyPart(rawKey)).toArray())
        // Buffered fingerprinting is bounded by Config.bodyLimit and preserves
        // the body for the downstream handler through Ctx's replay cache.
        let fingerprint = middlewareFingerprint((ctx.header("content-type") ?? "").toArray()) +
            ":" + middlewareFingerprint(ctx.bodyBytes())

        let now = MonoTime.now()
        if (sweepState.due(config.cleanupEvery)) {
            idempotencyStore.cleanupExpired(now, config.lifetime)
        }
        var reservation = ""
        match (atomicStore.tryBegin(key, fingerprint, now, config.lifetime)) {
            case IdempotencyReplayed(entry) =>
                if (let Some(response) <- entry.response) {
                    ctx.setHeader("X-Idempotency-Cached", "true")
                    replayMiddlewareResponse(ctx, response)
                } else { ctx.status(409).sendString("Idempotency response is unavailable") }
                return
            case IdempotencyConflict =>
                ctx.status(409).sendString("Idempotency key was used with a different request")
                return
            case IdempotencyInFlight =>
                ctx.setHeader("Retry-After", "1").status(409).sendString("Idempotency request is in progress")
                return
            case IdempotencyCapacityExceeded =>
                ctx.setHeader("Retry-After", "1").status(503).sendString("Idempotency store is full")
                return
            case IdempotencyStarted(token) => reservation = token
        }
        let initialCookies = middlewareResponseCookieState(ctx)
        try {
            ctx.next()
            if (ctx.responseCommitted) {
                ctx.setLocal("__ignite_idempotency_skip_reason", "response-committed")
                return
            }
            if (middlewareResponseCookieState(ctx) != initialCookies || ctx.responseHeader("content-encoding").isSome()) {
                ctx.setLocal("__ignite_idempotency_skip_reason", "response-not-replayable")
                return
            }
            if (let Some(body) <- ctx.responseBody) {
                atomicStore.complete(key, reservation, snapshotMiddlewareResponse(ctx, body), MonoTime.now())
            }
        } finally {
            // Completed values survive; an uncompleted reservation is released.
            atomicStore.abandon(key, reservation)
        }
    }
}
