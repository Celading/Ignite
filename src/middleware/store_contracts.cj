package ignite.middleware

import std.collection.ArrayList
import std.collection.concurrent.ConcurrentHashMap
import std.sync.Mutex
import std.time.MonoTime
import std.time.DateTime

public interface SessionStoreBackend {
    func get(sessionId: String, key: String): ?String
    func set(sessionId: String, key: String, value: String): Unit
    func delete(sessionId: String, key: String): Unit
    func touch(sessionId: String, nowMs: Int64): Unit
    func cleanupExpired(ttlMs: Int64, nowMs: Int64): Unit
}

/// Required by sessionMiddleware: validation and renewal are one operation.
public interface AtomicSessionStore <: SessionStoreBackend {
    func refreshIfFresh(sessionId: String, nowMs: Int64, ttlMs: Int64): Bool
    func invalidate(sessionId: String): Unit
}

public class SessionStore <: AtomicSessionStore {
    let data = ConcurrentHashMap<String, String>()
    let touchedAt = ConcurrentHashMap<String, Int64>()
    let sessionMutex = Mutex()

    public init() {}

    public override func get(sessionId: String, key: String): ?String {
        synchronized(sessionMutex) { data.get(sessionDataKey(sessionId, key)) }
    }

    public override func set(sessionId: String, key: String, value: String): Unit {
        synchronized(sessionMutex) {
            data.add(sessionDataKey(sessionId, key), value)
            if (touchedAt.get(sessionId).isNone()) {
                touchedAt.add(sessionId, sessionNowMsForStore())
            }
        }
    }

    public override func delete(sessionId: String, key: String): Unit {
        synchronized(sessionMutex) { data.remove(sessionDataKey(sessionId, key)) }
    }

    public override func touch(sessionId: String, nowMs: Int64): Unit {
        synchronized(sessionMutex) { touchedAt.add(sessionId, nowMs) }
    }

    public override func refreshIfFresh(sessionId: String, nowMs: Int64, ttlMs: Int64): Bool {
        synchronized(sessionMutex) {
            if (let Some(touchedMs) <- touchedAt.get(sessionId)) {
                if (ttlMs > 0 && nowMs - touchedMs < ttlMs) {
                    touchedAt.add(sessionId, nowMs)
                    return true
                }
                touchedAt.remove(sessionId)
                removeSessionData(sessionId)
            }
            false
        }
    }

    public override func invalidate(sessionId: String): Unit {
        synchronized(sessionMutex) {
            touchedAt.remove(sessionId)
            removeSessionData(sessionId)
        }
    }

    public override func cleanupExpired(ttlMs: Int64, nowMs: Int64): Unit {
        if (ttlMs <= 0) {
            return
        }
        synchronized(sessionMutex) {
            let staleSessions = ArrayList<String>()
            for ((sessionId, touchedMs) in touchedAt) {
                if ((nowMs - touchedMs) >= ttlMs) {
                    staleSessions.add(sessionId)
                }
            }
            for (sessionId in staleSessions) {
                touchedAt.remove(sessionId)
                removeSessionData(sessionId)
            }
        }
    }

    func removeSessionData(sessionId: String): Unit {
        let prefix = middlewareKeyPart(sessionId)
        let staleKeys = ArrayList<String>()
        for ((entryKey, _value) in data) {
            if (entryKey.startsWith(prefix)) {
                staleKeys.add(entryKey)
            }
        }
        for (entryKey in staleKeys) {
            data.remove(entryKey)
        }
    }

    func sessionDataKey(sessionId: String, key: String): String {
        middlewareKeyPart(sessionId) + middlewareKeyPart(key)
    }
}

public interface CsrfTokenStore {
    func issue(token: String, issuedAtMs: Int64): Unit
    func consume(token: String, nowMs: Int64, ttlMs: Int64): Bool
    func cleanupExpired(nowMs: Int64, ttlMs: Int64): Unit
}

public class MemoryCsrfTokenStore <: CsrfTokenStore {
    let tokens = ConcurrentHashMap<String, Int64>()
    let tokenMutex = Mutex()

    public init() {}

    public override func issue(token: String, issuedAtMs: Int64): Unit {
        synchronized(tokenMutex) { tokens.add(token, issuedAtMs) }
    }

    public override func consume(token: String, nowMs: Int64, ttlMs: Int64): Bool {
        synchronized(tokenMutex) {
            if (let Some(issuedAtMs) <- tokens.get(token)) {
                tokens.remove(token)
                return !csrfTokenExpiredForStore(issuedAtMs, nowMs, ttlMs)
            }
            false
        }
    }

    public override func cleanupExpired(nowMs: Int64, ttlMs: Int64): Unit {
        if (ttlMs <= 0) {
            return
        }
        synchronized(tokenMutex) {
            let staleTokens = ArrayList<String>()
            for ((token, issuedAtMs) in tokens) {
                if (csrfTokenExpiredForStore(issuedAtMs, nowMs, ttlMs)) {
                    staleTokens.add(token)
                }
            }
            for (token in staleTokens) {
                tokens.remove(token)
            }
        }
    }
}

public class RateLimitStoreResult {
    public let count: Int64
    public let resetInMs: Int64
    public let allowed: Bool

    public init(count: Int64, resetInMs: Int64, allowed: Bool) {
        this.count = count
        this.resetInMs = resetInMs
        this.allowed = allowed
    }
}

public interface RateLimitStore {
    func consumeWindowPermit(key: String, now: MonoTime, max: Int64, windowMs: Int64): RateLimitStoreResult
    func cleanupExpired(now: MonoTime, windowMs: Int64): Unit
}

class MemoryRateLimitEntry {
    var count: Int64 = 0
    var resetAt: MonoTime

    init() {
        this.resetAt = MonoTime.now()
    }
}

public class MemoryRateLimitStore <: RateLimitStore {
    let entries = ConcurrentHashMap<String, MemoryRateLimitEntry>()
    let mtx = Mutex()

    public init() {}

    public override func consumeWindowPermit(
        key: String,
        now: MonoTime,
        max: Int64,
        windowMs: Int64
    ): RateLimitStoreResult {
        var count: Int64 = 0
        var resetInMs = windowMs
        var allowed = true
        synchronized(mtx) {
            let entry = if (let Some(existing) <- entries.get(key)) {
                let elapsed = (now - existing.resetAt).toMilliseconds()
                if (elapsed >= windowMs) {
                    existing.count = 0
                    existing.resetAt = now
                }
                existing
            } else {
                let created = MemoryRateLimitEntry()
                created.resetAt = now
                entries.add(key, created)
                created
            }
            entry.count += 1
            count = entry.count
            allowed = entry.count <= max
            let elapsedSinceReset = (now - entry.resetAt).toMilliseconds()
            resetInMs = windowMs - elapsedSinceReset
            if (resetInMs < 0) {
                resetInMs = 0
            }
        }
        RateLimitStoreResult(count, resetInMs, allowed)
    }

    public override func cleanupExpired(now: MonoTime, windowMs: Int64): Unit {
        synchronized(mtx) {
            let staleKeys = ArrayList<String>()
            for ((entryKey, entry) in entries) {
                let elapsed = (now - entry.resetAt).toMilliseconds()
                if (elapsed >= windowMs) {
                    staleKeys.add(entryKey)
                }
            }
            for (entryKey in staleKeys) {
                entries.remove(entryKey)
            }
        }
    }
}

public class ResponseCacheValue {
    public let body: String
    public let contentType: String
    public let response: ?MiddlewareResponseSnapshot

    public init(body: String, contentType: String, response!: ?MiddlewareResponseSnapshot = None) {
        this.body = body
        this.contentType = contentType
        this.response = response
    }
}

public interface ResponseCacheStore {
    func getFresh(key: String, now: MonoTime, expiration: Duration): ?ResponseCacheValue
    func put(key: String, body: String, contentType: String, now: MonoTime): Unit
    func cleanupExpired(now: MonoTime, expiration: Duration): Unit
}

public interface ResponseCacheSnapshotStore <: ResponseCacheStore {
    func putResponse(key: String, response: MiddlewareResponseSnapshot, now: MonoTime): Unit
}

class MemoryResponseCacheEntry {
    let body: String
    let contentType: String
    let createdAt: MonoTime
    let response: ?MiddlewareResponseSnapshot

    init(body: String, contentType: String, createdAt: MonoTime,
         response!: ?MiddlewareResponseSnapshot = None) {
        this.body = body
        this.contentType = contentType
        this.createdAt = createdAt
        this.response = response
    }
}

public class MemoryResponseCacheStore <: ResponseCacheSnapshotStore {
    let entries = ConcurrentHashMap<String, MemoryResponseCacheEntry>()
    let mtx = Mutex()

    public init() {}

    public override func getFresh(
        key: String,
        now: MonoTime,
        expiration: Duration
    ): ?ResponseCacheValue {
        var output: ?ResponseCacheValue = None
        synchronized(mtx) {
            if (let Some(entry) <- entries.get(key)) {
                if ((now - entry.createdAt) < expiration) {
                    output = Some(ResponseCacheValue(entry.body, entry.contentType, response: entry.response))
                } else {
                    entries.remove(key)
                }
            }
        }
        output
    }

    public override func put(
        key: String,
        body: String,
        contentType: String,
        now: MonoTime
    ): Unit {
        synchronized(mtx) {
            entries.add(key, MemoryResponseCacheEntry(body, contentType, now))
        }
    }

    public override func putResponse(key: String, response: MiddlewareResponseSnapshot, now: MonoTime): Unit {
        synchronized(mtx) {
            entries.add(key, MemoryResponseCacheEntry(response.body,
                response.header("content-type") ?? "text/plain; charset=utf-8", now,
                response: Some(response)))
        }
    }

    public override func cleanupExpired(now: MonoTime, expiration: Duration): Unit {
        synchronized(mtx) {
            let staleKeys = ArrayList<String>()
            for ((entryKey, entry) in entries) {
                if ((now - entry.createdAt) >= expiration) {
                    staleKeys.add(entryKey)
                }
            }
            for (entryKey in staleKeys) {
                entries.remove(entryKey)
            }
        }
    }
}

public class IdempotencyValue {
    public let body: String
    public let response: ?MiddlewareResponseSnapshot

    public init(body: String, response!: ?MiddlewareResponseSnapshot = None) {
        this.body = body
        this.response = response
    }
}

public interface IdempotencyStore {
    func getFresh(key: String, now: MonoTime, lifetime: Duration): ?IdempotencyValue
    func put(key: String, body: String, now: MonoTime): Unit
    func cleanupExpired(now: MonoTime, lifetime: Duration): Unit
}

func resolveCsrfTokenStore(store: ?CsrfTokenStore): CsrfTokenStore {
    if (let Some(value) <- store) {
        return value
    }
    MemoryCsrfTokenStore()
}

func resolveRateLimitStore(store: ?RateLimitStore): RateLimitStore {
    if (let Some(value) <- store) {
        return value
    }
    MemoryRateLimitStore()
}

func resolveResponseCacheStore(store: ?ResponseCacheStore): ResponseCacheStore {
    if (let Some(value) <- store) {
        return value
    }
    MemoryResponseCacheStore()
}

func resolveIdempotencyStore(store: ?IdempotencyStore): IdempotencyStore {
    if (let Some(value) <- store) {
        return value
    }
    MemoryIdempotencyStore()
}

func sessionNowMsForStore(): Int64 {
    DateTime.now().toUnixTimeStamp().toMilliseconds()
}

func csrfTokenExpiredForStore(issuedAtMs: Int64, nowMs: Int64, ttlMs: Int64): Bool {
    if (ttlMs <= 0) {
        return false
    }
    (nowMs - issuedAtMs) >= ttlMs
}
