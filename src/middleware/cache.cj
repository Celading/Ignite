package ignite.middleware

import ignite.{Handler, Ctx}
import std.time.MonoTime

public class CacheConfig {
    public var expiration: Duration = Duration.second * 60
    public var cleanupEvery: Int64 = 64
    public var keyGenerator: ?((Ctx) -> String) = None
    public var cacheControl: String = ""
    public var methods: Array<String> = ["GET"]

    public init(
        expiration!: Duration = Duration.second * 60,
        cleanupEvery!: Int64 = 64,
        keyGenerator!: ?((Ctx) -> String) = None,
        cacheControl!: String = "",
        methods!: Array<String> = ["GET"]
    ) {
        this.expiration = expiration
        this.cleanupEvery = if (cleanupEvery > 0) { cleanupEvery } else { 64 }
        this.keyGenerator = keyGenerator
        this.cacheControl = cacheControl
        this.methods = methods
    }
}

class CacheSweepState {
    var cleanupTicks: Int64 = 0
}

public func cacheMiddleware(
    config!: CacheConfig = CacheConfig(),
    store!: ?ResponseCacheStore = None
): Handler {
    let cacheStore = resolveResponseCacheStore(store)
    let snapshotStore = match (cacheStore as ResponseCacheSnapshotStore) {
        case Some(value) => value
        case None => throw Exception("cacheMiddleware requires ResponseCacheSnapshotStore for response replay")
    }
    let sweepState = MiddlewareSweepCounter()

    { ctx: Ctx =>
        var isCacheable = false
        for (m in config.methods) {
            if (ctx.method == m) {
                isCacheable = true
                break
            }
        }

        // Shared caching is opt-in by route, but identity and conditional/range
        // requests always bypass it. A custom key does not disable these guards.
        if (!isCacheable || (ctx.method != "GET" && ctx.method != "HEAD") || cacheRequestMustBypass(ctx)) {
            ctx.next()
            return
        }

        let key = if (let Some(gen) <- config.keyGenerator) {
            gen(ctx)
        } else {
            middlewareKeyPart(ctx.method) + middlewareKeyPart(ctx.originalUrl) +
            middlewareKeyPart(ctx.header("host") ?? "") +
            middlewareKeyPart(ctx.header("accept") ?? "") +
            middlewareKeyPart(ctx.header("accept-encoding") ?? "") +
            middlewareKeyPart(ctx.header("accept-language") ?? "")
        }
        let scopedKey = "ignite.response.v2:" + middlewareFingerprint(key.toArray())

        let now = MonoTime.now()
        if (sweepState.due(config.cleanupEvery)) {
            cacheStore.cleanupExpired(now, config.expiration)
        }
        if (let Some(entry) <- cacheStore.getFresh(scopedKey, now, config.expiration)) {
            if (let Some(response) <- entry.response) {
                ctx.setHeader("X-Cache", "HIT")
                replayMiddlewareResponse(ctx, response)
                return
            }
        }

        ctx.setHeader("X-Cache", "MISS")
        ctx.next()

        if (ctx.responseCommitted) {
            ctx.setLocal("__ignite_cache_skip_reason", "response-committed")
            return
        }

        if (cacheResponseCanStore(ctx)) {
            if (let Some(body) <- ctx.responseBody) {
                if (config.cacheControl.size > 0 && ctx.responseHeader("cache-control").isNone()) {
                    ctx.setHeader("cache-control", config.cacheControl)
                }
                if (cacheResponseCanStore(ctx)) {
                    snapshotStore.putResponse(scopedKey, snapshotMiddlewareResponse(ctx, body), MonoTime.now())
                }
            }
        }
    }
}

func cacheRequestMustBypass(ctx: Ctx): Bool {
    // HTTP/2 DATA does not require a Content-Length header. Only a known
    // empty transport body is eligible; do not consume unknown streams here.
    match (ctx.requestBodySize()) {
        case Some(size) => if (size != 0) { return true }
        case None => return true
    }
    if ((ctx.header("content-length") ?? "0") != "0" || ctx.header("transfer-encoding").isSome()) {
        return true
    }
    for (name in ["authorization", "proxy-authorization", "x-api-key", "cookie", "range",
                  "if-range", "if-match", "if-none-match", "if-modified-since", "if-unmodified-since"]) {
        if (ctx.header(name).isSome()) { return true }
    }
    if (ctx.getLocal("session_id").isSome() || ctx.getLocal("jwt_sub").isSome() ||
        ctx.getLocal("api_key").isSome()) { return true }
    let policy = (ctx.header("cache-control") ?? "").toAsciiLower()
    policy.contains("no-cache") || policy.contains("no-store") ||
        (ctx.header("pragma") ?? "").toAsciiLower().contains("no-cache")
}

func cacheResponseCanStore(ctx: Ctx): Bool {
    if (ctx.getLocal("session_id").isSome() || ctx.getLocal("jwt_sub").isSome() ||
        ctx.getLocal("api_key").isSome()) { return false }
    if (ctx.responseStatus != 200 || ctx.responseHeader("set-cookie").isSome() ||
        ctx.responseHeader("content-encoding").isSome()) { return false }
    let policy = (ctx.responseHeader("cache-control") ?? "").toAsciiLower()
    if (policy.contains("no-store") || policy.contains("private") || policy.contains("no-cache")) {
        return false
    }
    for (field in (ctx.responseHeader("vary") ?? "").toAsciiLower().split(",")) {
        let name = field.trimAscii()
        if (name.size > 0 && name != "accept" && name != "accept-encoding" && name != "accept-language") {
            return false
        }
    }
    true
}
