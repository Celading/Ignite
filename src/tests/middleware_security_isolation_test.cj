package ignite.tests

import ignite.*
import ignite.middleware.*
import std.sync.{AtomicBool, AtomicInt64}
import std.time.{DateTime, MonoTime}

@Test
public class MiddlewareSecurityIsolationTestSuite {
    @TestCase
    public func testCacheSeparatesExplicitAuthoritiesAndBypassesApiKeys(): Unit {
        let app = auditRepairApp()
        app.use(cacheMiddleware())
        app.get("/host", { ctx => ctx.sendString(ctx.header("host") ?? "") })
        app.get("/key", { ctx => ctx.sendString(ctx.header("x-api-key") ?? "") })
        @Assert(app.handleForTest("GET", "/host", headers: [("host", "alice.example")]).body, "alice.example")
        @Assert(app.handleForTest("GET", "/host", headers: [("host", "bob.example")]).body, "bob.example")
        let again = app.handleForTest("GET", "/host", headers: [("host", "alice.example")])
        @Assert(again.header("x-cache") ?? "", "HIT")
        @Assert(app.handleForTest("GET", "/key", headers: [("x-api-key", "alice")]).body, "alice")
        @Assert(app.handleForTest("GET", "/key", headers: [("x-api-key", "bob")]).body, "bob")
    }

    @TestCase
    public func testSessionRenewalDoesNotDisableIdempotencyReplay(): Unit {
        let app = auditRepairApp()
        let store = SessionStore()
        let calls = AtomicInt64(0)
        app.use(sessionMiddleware(store: store))
        app.use(idempotencyMiddleware())
        app.get("/session", { ctx => ctx.sendString(ctx.getLocal("session_id") ?? "") })
        app.post("/operation", { ctx =>
            calls.fetchAdd(1)
            ctx.status(201).sendString("once")
        })
        let id = app.handleForTest("GET", "/session").body
        let headers = [("cookie", "ignite_session=${id}"), ("x-idempotency-key", "same")]
        @Assert(app.handleForTest("POST", "/operation", headers: headers).status, UInt16(201))
        let replay = app.handleForTest("POST", "/operation", headers: headers)
        @Assert(replay.status, UInt16(201))
        @Assert(replay.header("x-idempotency-cached") ?? "", "true")
        @Assert(replay.header("set-cookie").isSome(), true)
        @Assert(calls.load(), Int64(1))
    }

    @TestCase
    public func testCsrfRequiresBothTokensAndMismatchDoesNotConsumeValidToken(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(csrfMiddleware())
        app.get("/form", { ctx => ctx.sendString(ctx.getLocal("csrf_token") ?? "") })
        app.post("/submit", { ctx => calls.fetchAdd(1); ctx.sendString("ok") })
        let token = app.handleForTest("GET", "/form").body
        let missing = app.handleForTest("POST", "/submit", headers: [("cookie", "_csrf=${token}")])
        let mismatch = app.handleForTest("POST", "/submit", headers: [
            ("cookie", "_csrf=other"), ("x-csrf-token", token)])
        @Assert(missing.status, UInt16(403))
        @Assert(mismatch.status, UInt16(403))
        @Assert(calls.load(), Int64(0))
        let valid = app.handleForTest("POST", "/submit", headers: [
            ("cookie", "_csrf=${token}"), ("x-csrf-token", token)])
        @Assert(valid.status, UInt16(200))
        let reused = app.handleForTest("POST", "/submit", headers: [
            ("cookie", "_csrf=${token}"), ("x-csrf-token", token)])
        @Assert(reused.status, UInt16(403))
        @Assert(calls.load(), Int64(1))
    }

    @TestCase
    public func testCsrfBindsTokenToAuthenticatedSessionContext(): Unit {
        let app = auditRepairApp()
        // Simulates an authentication middleware publishing its validated session.
        app.use({ ctx => ctx.setLocal("session_id", ctx.header("x-session") ?? ""); ctx.next() })
        app.use(csrfMiddleware())
        app.get("/form", { ctx => ctx.sendString(ctx.getLocal("csrf_token") ?? "") })
        app.post("/submit", { ctx => ctx.sendString("ok") })
        let token = app.handleForTest("GET", "/form", headers: [("x-session", "alice")]).body
        let wrong = app.handleForTest("POST", "/submit", headers: [
            ("x-session", "bob"), ("cookie", "_csrf=${token}"), ("x-csrf-token", token)])
        @Assert(wrong.status, UInt16(403))
        let right = app.handleForTest("POST", "/submit", headers: [
            ("x-session", "alice"), ("cookie", "_csrf=${token}"), ("x-csrf-token", token)])
        @Assert(right.status, UInt16(200))
    }

    @TestCase
    public func testCsrfStoreConsumesOneTokenOnlyOnceUnderConcurrency(): Unit {
        let store = MemoryCsrfTokenStore()
        let ready = AtomicBool(false)
        let accepted = AtomicInt64(0)
        store.issue("one", 1000)
        let first = spawn {
            while (!ready.load()) { sleep(Duration.millisecond) }
            if (store.consume("one", 1001, 5000)) { accepted.fetchAdd(1) }
        }
        let second = spawn {
            while (!ready.load()) { sleep(Duration.millisecond) }
            if (store.consume("one", 1001, 5000)) { accepted.fetchAdd(1) }
        }
        ready.store(true)
        first.get(Duration.second * 2)
        second.get(Duration.second * 2)
        @Assert(accepted.load(), Int64(1))
    }

    @TestCase
    public func testDefaultSweepCannotReviveExpiredOrCallerChosenSession(): Unit {
        let store = SessionStore()
        store.set("expired", "role", "admin")
        store.touch("expired", DateTime.now().toUnixTimeStamp().toMilliseconds() - 10000)
        let app = auditRepairApp()
        app.use(sessionMiddleware(config: SessionConfig(cookieMaxAge: 1), store: store))
        app.get("/read", { ctx =>
            let id = ctx.getLocal("session_id") ?? ""
            ctx.sendString(id + ":" + (store.get(id, "role") ?? "empty"))
        })
        let expired = app.handleForTest("GET", "/read", headers: [("cookie", "ignite_session=expired")])
        @Assert(expired.body.endsWith(":empty"), true)
        @Assert(expired.body.startsWith("expired:"), false)
        @Assert(store.get("expired", "role").isNone(), true)
        let chosen = app.handleForTest("GET", "/read", headers: [("cookie", "ignite_session=caller-chosen")])
        @Assert(chosen.body.startsWith("caller-chosen:"), false)
    }

    @TestCase
    public func testSessionRotationInvalidatesOldIdentityAndStartsEmpty(): Unit {
        let store = SessionStore()
        let app = auditRepairApp()
        app.use(sessionMiddleware(store: store))
        app.get("/seed", { ctx =>
            let id = ctx.getLocal("session_id") ?? ""
            store.set(id, "role", "old")
            ctx.sendString(id)
        })
        app.post("/login", { ctx =>
            let id = regenerateSession(ctx, store)
            ctx.sendString(id + ":" + (store.get(id, "role") ?? "empty"))
        })
        let oldId = app.handleForTest("GET", "/seed").body
        let rotated = app.handleForTest("POST", "/login", headers: [("cookie", "ignite_session=${oldId}")])
        @Assert(rotated.body.startsWith(oldId + ":"), false)
        @Assert(rotated.body.endsWith(":empty"), true)
        @Assert(store.get(oldId, "role").isNone(), true)
    }

    @TestCase
    public func testDefaultSessionStoresAreIsolatedAcrossMiddlewareInstances(): Unit {
        let first = auditRepairApp()
        let second = auditRepairApp()
        first.use(sessionMiddleware())
        second.use(sessionMiddleware())
        first.get("/id", { ctx => ctx.sendString(ctx.getLocal("session_id") ?? "") })
        second.get("/id", { ctx => ctx.sendString(ctx.getLocal("session_id") ?? "") })
        let id = first.handleForTest("GET", "/id").body
        let other = second.handleForTest("GET", "/id", headers: [("cookie", "ignite_session=${id}")]).body
        @Assert(other == id, false)
    }

    @TestCase
    public func testCacheSeparatesQueryAndReplaysJsonHeaders(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(cacheMiddleware())
        app.get("/data", { ctx =>
            calls.fetchAdd(1)
            ctx.setHeader("ETag", "\"v1\"")
            ctx.setHeader("Cache-Control", "public, max-age=60")
            ctx.json("{\"user\":\"" + (ctx.queryFromUrl("user") ?? "") + "\"}")
        })
        let alice = app.handleForTest("GET", "/data?user=alice")
        let bob = app.handleForTest("GET", "/data?user=bob")
        let again = app.handleForTest("GET", "/data?user=alice")
        @Assert(alice.body == bob.body, false)
        @Assert(again.body, alice.body)
        @Assert(again.header("x-cache") ?? "", "HIT")
        @Assert(again.header("content-type") ?? "", "application/json; charset=utf-8")
        @Assert(again.header("etag") ?? "", "\"v1\"")
        @Assert(again.header("cache-control") ?? "", "public, max-age=60")
        @Assert(calls.load(), Int64(2))
    }

    @TestCase
    public func testCacheBypassesCredentialsPrivateResponsesAndErrors(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(cacheMiddleware())
        app.get("/who", { ctx => ctx.sendString(ctx.header("authorization") ?? "anonymous") })
        app.get("/private", { ctx =>
            let call = calls.fetchAdd(1)
            ctx.setHeader("Cache-Control", "private, no-store").sendString("${call}")
        })
        app.get("/denied", { ctx => ctx.status(403).sendString("denied") })
        @Assert(app.handleForTest("GET", "/who", headers: [("authorization", "alice")]).body, "alice")
        @Assert(app.handleForTest("GET", "/who", headers: [("authorization", "bob")]).body, "bob")
        let first = app.handleForTest("GET", "/private")
        let second = app.handleForTest("GET", "/private")
        @Assert(first.body == second.body, false)
        @Assert(app.handleForTest("GET", "/denied").status, UInt16(403))
        @Assert(app.handleForTest("GET", "/denied").status, UInt16(403))
    }

    @TestCase
    public func testCacheBypassesSetCookieUnknownVaryAndConditionalRequests(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(cacheMiddleware())
        app.get("/cookie", { ctx =>
            ctx.setCookie("id", "new")
            ctx.sendString("${calls.fetchAdd(1)}")
        })
        app.get("/vary", { ctx =>
            ctx.setHeader("vary", "x-tenant").sendString(ctx.header("x-tenant") ?? "")
        })
        app.get("/etag", { ctx =>
            if (ctx.header("if-none-match").isSome()) { ctx.status(304).sendString("") }
            else { ctx.sendString("full") }
        })
        let first = app.handleForTest("GET", "/cookie")
        let second = app.handleForTest("GET", "/cookie")
        @Assert(first.body == second.body, false)
        @Assert(app.handleForTest("GET", "/vary", headers: [("x-tenant", "a")]).body, "a")
        @Assert(app.handleForTest("GET", "/vary", headers: [("x-tenant", "b")]).body, "b")
        @Assert(app.handleForTest("GET", "/etag").body, "full")
        @Assert(app.handleForTest("GET", "/etag", headers: [("if-none-match", "v1")]).status, UInt16(304))
    }

    @TestCase
    public func testIdempotencySeparatesRouteIdentityAndRejectsChangedBody(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(idempotencyMiddleware())
        app.post("/orders", { ctx =>
            calls.fetchAdd(1)
            ctx.setHeader("Location", "/orders/1").status(201).sendString(ctx.bodyString())
        })
        app.post("/cancel", { ctx => ctx.status(202).sendString("cancel") })
        let headers = [("x-idempotency-key", "same"), ("authorization", "alice")]
        let first = app.handleForTest("POST", "/orders", headers: headers, body: "one")
        let replay = app.handleForTest("POST", "/orders", headers: headers, body: "one")
        @Assert(first.status, UInt16(201))
        @Assert(replay.status, UInt16(201))
        @Assert(replay.body, "one")
        @Assert(replay.header("location") ?? "", "/orders/1")
        @Assert(replay.header("content-type") ?? "", "text/plain; charset=utf-8")
        @Assert(replay.header("x-idempotency-cached") ?? "", "true")
        @Assert(app.handleForTest("POST", "/orders", headers: headers, body: "two").status, UInt16(409))
        @Assert(app.handleForTest("POST", "/cancel", headers: headers).status, UInt16(202))
        let bob = app.handleForTest("POST", "/orders", body: "two", headers: [
            ("x-idempotency-key", "same"), ("authorization", "bob")])
        @Assert(bob.status, UInt16(201))
        @Assert(bob.body, "two")
        @Assert(calls.load(), Int64(2))
    }

    @TestCase
    public func testIdempotencyReservationsSurviveCleanupAndReleaseCapacity(): Unit {
        let store = MemoryIdempotencyStore(maxEntries: 1)
        let now = MonoTime.now()
        let later = now + Duration.second * 10
        let firstReservation = auditReservation(store.tryBegin("one", "body", now, Duration.second))
        store.cleanupExpired(later, Duration.second)
        @Assert(auditClaimName(store.tryBegin("one", "body", later, Duration.second)), "busy")
        @Assert(auditClaimName(store.tryBegin("one", "different", later, Duration.second)), "conflict")
        @Assert(auditClaimName(store.tryBegin("two", "body", later, Duration.second)), "full")
        store.complete("one", firstReservation, MiddlewareResponseSnapshot(201, "ok", []), now)
        @Assert(auditClaimName(store.tryBegin("one", "body", now, Duration.second)), "replayed")
        let secondReservation = auditReservation(store.tryBegin("two", "body", later, Duration.second))
        store.abandon("two", secondReservation)
        @Assert(auditClaimName(store.tryBegin("three", "body", later, Duration.second)), "started")
    }

    @TestCase
    public func testStaleIdempotencyOwnerCannotRemoveOrCompleteSuccessor(): Unit {
        let store = MemoryIdempotencyStore()
        let now = MonoTime.now()
        let later = now + Duration.second * 2
        let first = auditReservation(store.tryBegin("key", "same", now, Duration.second))
        store.complete("key", first, MiddlewareResponseSnapshot(201, "first", []), now)
        let second = auditReservation(store.tryBegin("key", "same", later, Duration.second))
        @Assert(first == second, false)
        store.abandon("key", first)
        store.complete("key", first, MiddlewareResponseSnapshot(201, "stale", []), later)
        @Assert(auditClaimName(store.tryBegin("key", "same", later, Duration.second)), "busy")
        store.complete("key", second, MiddlewareResponseSnapshot(201, "second", []), later)
        @Assert(store.getFresh("key", later, Duration.second).getOrThrow().body, "second")
    }

    @TestCase
    public func testCacheCannotOptIntoMutationOrBodyDependentRequests(): Unit {
        let app = auditRepairApp()
        app.use(cacheMiddleware(config: CacheConfig(methods: ["GET", "POST"])))
        app.post("/body", { ctx => ctx.sendString(ctx.bodyString()) })
        app.get("/body", { ctx => ctx.sendString(ctx.bodyString()) })
        @Assert(app.handleForTest("POST", "/body", body: "one").body, "one")
        @Assert(app.handleForTest("POST", "/body", body: "two").body, "two")
        @Assert(app.handleForTest("GET", "/body", body: "one").body, "one")
        @Assert(app.handleForTest("GET", "/body", body: "two").body, "two")
    }

    @TestCase
    public func testCsrfRotationKeepsSessionScopedIdempotencyStable(): Unit {
        let app = auditRepairApp()
        let calls = AtomicInt64(0)
        app.use(sessionMiddleware())
        app.use(csrfMiddleware())
        app.use(idempotencyMiddleware())
        app.get("/form", { ctx => ctx.sendString((ctx.getLocal("session_id") ?? "") + "|" +
            (ctx.getLocal("csrf_token") ?? "")) })
        app.post("/operation", { ctx => calls.fetchAdd(1); ctx.status(201).sendString("once") })
        let form = app.handleForTest("GET", "/form").body.split("|")
        let id = form[0]
        let token = form[1]
        let first = app.handleForTest("POST", "/operation", headers: [
            ("cookie", "ignite_session=${id}; _csrf=${token}"),
            ("x-csrf-token", token), ("x-idempotency-key", "same")])
        @Assert(first.status, UInt16(201))
        var nextToken = ""
        for ((name, values) in first.headers) {
            if (name.toAsciiLower() == "set-cookie") {
                for (value in values) {
                    if (value.startsWith("_csrf=")) { nextToken = value.split(";")[0].split("=")[1] }
                }
            }
        }
        @Assert(nextToken.size > 0, true)
        let replay = app.handleForTest("POST", "/operation", headers: [
            ("cookie", "ignite_session=${id}; _csrf=${nextToken}"),
            ("x-csrf-token", nextToken), ("x-idempotency-key", "same")])
        @Assert(replay.status, UInt16(201))
        @Assert(replay.header("x-idempotency-cached") ?? "", "true")
        @Assert(calls.load(), Int64(1))
    }

    @TestCase
    public func testRouterKeepsMethodSpecificParameterNamesAndStrictSlashes(): Unit {
        let app = App(config: Config(strictRouting: true, enableNetworkChangeNotice: false))
        app.get("/user/:id", { ctx => ctx.sendString(ctx.params("id")) })
        app.post("/user/:name", { ctx => ctx.sendString(ctx.params("name") + ":" + ctx.params("id")) })
        app.get("/strict", { ctx => ctx.sendString("plain") })
        app.get("/strict/", { ctx => ctx.sendString("slash") })
        app.get("/only", { ctx => ctx.sendString("only") })
        @Assert(app.handleForTest("GET", "/user/alice").body, "alice")
        @Assert(app.handleForTest("POST", "/user/alice").body, "alice:")
        @Assert(app.handleForTest("GET", "/strict").body, "plain")
        @Assert(app.handleForTest("GET", "/strict/").body, "slash")
        @Assert(app.handleForTest("GET", "/only/").status, UInt16(404))
    }
}

func auditRepairApp(): App { App(config: Config(enableNetworkChangeNotice: false)) }

func auditClaimName(claim: IdempotencyClaim): String {
    match (claim) {
        case IdempotencyStarted(_) => "started"
        case IdempotencyReplayed(_) => "replayed"
        case IdempotencyConflict => "conflict"
        case IdempotencyInFlight => "busy"
        case IdempotencyCapacityExceeded => "full"
    }
}

func auditReservation(claim: IdempotencyClaim): String {
    match (claim) {
        case IdempotencyStarted(token) => token
        case _ => throw Exception("expected a new idempotency reservation")
    }
}
