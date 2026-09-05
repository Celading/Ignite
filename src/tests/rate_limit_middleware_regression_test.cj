package ignite.tests

import ignite.*
import ignite.middleware.*
import std.time.MonoTime
import std.sync.AtomicInt64

@Test
public class RateLimitMiddlewareRegressionTestSuite {
    @TestCase
    public func testRateLimitMiddlewareSetsRetryAfterHeaders(): Unit {
        let clock = RateLimitControlledTimeStore()
        let app = App(config: Config())
        app.use(
            rateLimitMiddleware(
                config: RateLimitConfig(
                    max: 1,
                    windowMs: 200,
                    cleanupEvery: 1,
                    keyGenerator: { ctx => ctx.header("x-key") ?? ctx.ip }
                ),
                store: Some(clock)
            )
        )
        app.get("/limited", { ctx =>
            _ = ctx.sendString("ok")
        })

        let first = app.handleForTest(
            "GET",
            "/limited",
            headers: [("x-key", "alpha")]
        )
        @Assert(first.status, UInt16(200))
        @Assert(first.header("x-ratelimit-limit") ?? "", "1")
        @Assert(first.header("x-ratelimit-remaining") ?? "", "0")

        let second = app.handleForTest(
            "GET",
            "/limited",
            headers: [("x-key", "alpha")]
        )
        @Assert(second.status, UInt16(429))
        @Assert(second.body, "Too Many Requests")
        @Assert(second.header("x-ratelimit-limit") ?? "", "1")
        @Assert(second.header("x-ratelimit-remaining") ?? "", "0")
        @Assert(second.header("x-ratelimit-reset") ?? "", "1")
        @Assert(second.header("retry-after") ?? "", "1")
    }

    @TestCase
    public func testRateLimitMiddlewareAllowsFreshWindowAfterExpiry(): Unit {
        let clock = RateLimitControlledTimeStore()
        let app = App(config: Config())
        app.use(
            rateLimitMiddleware(
                config: RateLimitConfig(
                    max: 1,
                    windowMs: 50,
                    cleanupEvery: 1,
                    keyGenerator: { ctx => ctx.header("x-key") ?? ctx.ip }
                ),
                store: Some(clock)
            )
        )
        app.get("/limited", { ctx =>
            _ = ctx.sendString("ok")
        })

        let first = app.handleForTest(
            "GET",
            "/limited",
            headers: [("x-key", "beta")]
        )
        @Assert(first.status, UInt16(200))

        let blocked = app.handleForTest(
            "GET",
            "/limited",
            headers: [("x-key", "beta")]
        )
        @Assert(blocked.status, UInt16(429))

        clock.advance(51)

        let third = app.handleForTest(
            "GET",
            "/limited",
            headers: [("x-key", "beta")]
        )
        @Assert(third.status, UInt16(200))
        @Assert(third.body, "ok")
        @Assert(third.header("x-ratelimit-remaining") ?? "", "0")
    }
}

// The store contract owns the supplied clock. A future epoch also catches
// accidental reads of wall time inside MemoryRateLimitStore initialization.
class RateLimitControlledTimeStore <: RateLimitStore {
    let inner = MemoryRateLimitStore()
    let epoch = MonoTime.now() + Duration.second * 3600
    let elapsed = AtomicInt64(0)

    func advance(milliseconds: Int64): Unit { elapsed.store(milliseconds) }
    func current(): MonoTime { epoch + Duration.millisecond * elapsed.load() }

    public override func consumeWindowPermit(key: String, now: MonoTime,
                                             max: Int64, windowMs: Int64): RateLimitStoreResult {
        inner.consumeWindowPermit(key, current(), max, windowMs)
    }

    public override func cleanupExpired(now: MonoTime, windowMs: Int64): Unit {
        inner.cleanupExpired(current(), windowMs)
    }
}
