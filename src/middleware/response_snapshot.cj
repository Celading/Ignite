package ignite.middleware

import ignite.Ctx
import ignite.binary.base64UrlEncode
import jinguissl.contract.{HashAlgorithm, contractHmac}
import std.collection.ArrayList
import std.sync.Mutex

/// Buffered application response. Transport framing is regenerated on replay.
public class MiddlewareResponseSnapshot {
    public let status: UInt16
    public let body: String
    public let headers: Array<(String, String)>

    public init(status: UInt16, body: String, headers: Array<(String, String)>) {
        this.status = status
        this.body = body
        this.headers = headers.clone()
    }

    public func header(name: String): ?String {
        for ((key, value) in headers) {
            if (key == name.toAsciiLower()) { return Some(value) }
        }
        None
    }
}

class MiddlewareSweepCounter {
    let mtx = Mutex()
    var ticks: Int64 = 0

    func due(every: Int64): Bool {
        synchronized(mtx) {
            ticks += 1
            if (ticks >= every) {
                ticks = 0
                true
            } else { false }
        }
    }
}

func middlewareKeyPart(value: String): String {
    "${value.size}:${value}"
}

// A deterministic digest keeps credentials and payload bytes out of store keys.
// This is a fingerprint, not an authentication signature.
func middlewareFingerprint(bytes: Array<UInt8>): String {
    base64UrlEncode(contractHmac(HashAlgorithm.SHA256,
        "ignite.middleware.fingerprint.v1".toArray(), bytes))
}

func middlewareRequestScope(ctx: Ctx): String {
    let session = ctx.getLocal("session_id") ?? ""
    let jwt = ctx.getLocal("jwt_sub") ?? ""
    let apiKey = ctx.getLocal("api_key") ?? ""
    // Validated identities remain stable across CSRF/credential rotation.
    // Without authentication context, credentials still partition requests.
    let authorization = if (jwt.size > 0) { "" } else { ctx.header("authorization") ?? "" }
    let rawApiKey = if (apiKey.size > 0) { "" } else { ctx.header("x-api-key") ?? "" }
    let cookies = if (session.size > 0 || jwt.size > 0 || apiKey.size > 0) { "" }
                  else { ctx.header("cookie") ?? "" }
    middlewareKeyPart(ctx.method) + middlewareKeyPart(ctx.originalUrl) +
    middlewareKeyPart(ctx.header("host") ?? "") + middlewareKeyPart(session) +
    middlewareKeyPart(jwt) + middlewareKeyPart(apiKey) +
    middlewareKeyPart(authorization) + middlewareKeyPart(rawApiKey) + middlewareKeyPart(cookies)
}

func middlewareResponseCookieState(ctx: Ctx): String {
    var state = ""
    for ((name, value) in ctx.responseHeaderEntries()) {
        if (name == "set-cookie") { state += middlewareKeyPart(value) }
    }
    state
}

func snapshotMiddlewareResponse(ctx: Ctx, body: String): MiddlewareResponseSnapshot {
    let headers = ArrayList<(String, String)>()
    let connectionOptions = (ctx.responseHeader("connection") ?? "").toAsciiLower().split(",")
    for ((name, value) in ctx.responseHeaderEntries()) {
        var excluded = name == "connection" || name == "keep-alive" ||
            name == "transfer-encoding" || name == "content-length" ||
            name == "trailer" || name == "upgrade" || name == "proxy-authenticate" ||
            name == "proxy-authorization" || name == "te" || name == "set-cookie" ||
            name == "date" || name == "x-cache" || name == "x-idempotency-cached"
        for (option in connectionOptions) {
            if (option.trimAscii() == name) { excluded = true }
        }
        if (!excluded) { headers.add((name, value)) }
    }
    MiddlewareResponseSnapshot(ctx.responseStatus, body, headers.toArray())
}

func replayMiddlewareResponse(ctx: Ctx, response: MiddlewareResponseSnapshot): Unit {
    let seen = ArrayList<String>()
    for ((name, value) in response.headers) {
        var first = true
        for (previous in seen) {
            if (previous == name) { first = false }
        }
        if (first) {
            ctx.setHeader(name, value)
            seen.add(name)
        } else { ctx.addHeader(name, value) }
    }
    ctx.status(response.status).sendString(response.body)
}
