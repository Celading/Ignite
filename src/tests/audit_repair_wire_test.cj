package ignite.tests

import ignite.*
import ignite.middleware.*
import ignite.native_h2.*
import std.collection.ArrayList
import std.net.{TcpSocket, SocketTimeoutException}
import std.sync.{AtomicBool, AtomicInt64}

@Test
public class AuditRepairWireTestSuite {
    @TestCase
    public func testH2CacheBypassesDataWithoutContentLengthAndStillCachesEmptyRequests(): Unit {
        let app = App(config: Config(enableNetworkChangeNotice: false))
        let port = reserveServerEngineAbstractionLoopbackPort()
        let ready = AtomicBool(false)
        let calls = AtomicInt64(0)
        useExperimentalNativeH2ServerEngine(app)
        app.use(cacheMiddleware())
        app.get("/body", { ctx =>
            calls.fetchAdd(1)
            ctx.setHeader("x-request-length-header", ctx.header("content-length") ?? "absent")
            ctx.setHeader("x-known-body-size", (ctx.requestBodySize() ?? -1).toString())
            let body = ctx.bodyString()
            ctx.sendString(if (body.size == 0) { "empty" } else { body })
        })
        app.onStartupObserve({ event => if (event.phase == "ready") { ready.store(true) } })
        let server = spawn { app.listen("127.0.0.1", port) }
        try {
            waitForNativeH2ServerEngineReady(ready)
            let first = runNativeH2ServerEngineBatch(port, [NativeH2ClientRequest(
                "GET", "http", "localhost", "/body", body: "one".toArray())])[0]
            let second = runNativeH2ServerEngineBatch(port, [NativeH2ClientRequest(
                "GET", "http", "localhost", "/body", body: "two".toArray())])[0]
            @Assert(first.header("x-request-length-header") ?? "", "absent")
            @Assert(second.header("x-request-length-header") ?? "", "absent")
            @Assert(second.header("x-known-body-size") ?? "", "3")
            @Assert(String.fromUtf8(first.body), "one")
            @Assert(String.fromUtf8(second.body), "two")
            let empty = NativeH2ClientRequest("GET", "http", "localhost", "/body")
            @Assert(String.fromUtf8(runNativeH2ServerEngineBatch(port, [empty])[0].body), "empty")
            let replay = runNativeH2ServerEngineBatch(port, [empty])[0]
            @Assert(replay.header("x-cache") ?? "", "HIT")
            @Assert(replay.header("x-known-body-size") ?? "", "0")
            @Assert(calls.load(), Int64(3))
        } finally { shutdownServerEngineAbstractionApp(app, server) }
    }

    @TestCase
    public func testConcurrentH2IdempotencyExecutesOnceAndThenReplays(): Unit {
        let app = App(config: Config(enableNetworkChangeNotice: false))
        let port = reserveServerEngineAbstractionLoopbackPort()
        let ready = AtomicBool(false)
        let calls = AtomicInt64(0)
        useExperimentalNativeH2ServerEngine(app)
        app.use(idempotencyMiddleware())
        app.post("/operation", { ctx =>
            let count = calls.fetchAdd(1) + 1
            sleep(Duration.millisecond * 200)
            ctx.status(201).json("{\"executions\":${count}}")
        })
        app.onStartupObserve({ event => if (event.phase == "ready") { ready.store(true) } })
        let server = spawn { app.listen("127.0.0.1", port) }
        try {
            waitForNativeH2ServerEngineReady(ready)
            let request = NativeH2ClientRequest("POST", "http", "localhost", "/operation",
                headers: [NativeH2Header("x-idempotency-key", "same")])
            let responses = runNativeH2ServerEngineBatch(port, [request, request])
            @Assert(responses.size, Int64(2))
            var created: Int64 = 0
            var busy: Int64 = 0
            for (response in responses) {
                if (response.status == 201) { created += 1 }
                if (response.status == 409) { busy += 1 }
            }
            @Assert(created, Int64(1))
            @Assert(busy, Int64(1))
            @Assert(calls.load(), Int64(1))
            let replay = runNativeH2ServerEngineBatch(port, [request])
            @Assert(replay[0].status, UInt16(201))
            @Assert(replay[0].header("x-idempotency-cached") ?? "", "true")
            @Assert(String.fromUtf8(replay[0].body), "{\"executions\":1}")
            @Assert(calls.load(), Int64(1))
        } finally { shutdownServerEngineAbstractionApp(app, server) }
    }

    @TestCase
    public func testNativeH1ConnectionLimitRejectsExcessAndRecoversCapacity(): Unit {
        let app = App(config: Config(concurrency: 1, enableNetworkChangeNotice: false))
        let engine = SocketServerEngineShell(selectionLabel: "default-cleartext")
        app.serverEngine(engine)
        app.get("/", { ctx => ctx.sendString("recovered") })
        let ready = AtomicBool(false)
        app.onStartupObserve({ event => if (event.phase == "ready") { ready.store(true) } })
        let port = reserveServerEngineAbstractionLoopbackPort()
        let server = spawn { app.listen("127.0.0.1", port) }
        let held = TcpSocket("127.0.0.1", port)
        try {
            waitForNativeH2ServerEngineReady(ready)
            held.connect(timeout: Some(Duration.second * 2))
            auditWaitConnectionCount(engine, 1)
            auditExpectExcessConnectionClosed(port)
            @Assert(engine.runtimeCounterSnapshot().activeConnections, Int64(1))
            held.close()
            auditWaitConnectionCount(engine, 0)
            let recovered = TcpSocket("127.0.0.1", port)
            try {
                recovered.connect(timeout: Some(Duration.second * 2))
                recovered.readTimeout = Some(Duration.second * 2)
                recovered.write("GET / HTTP/1.1\r\nHost: localhost\r\nConnection: close\r\n\r\n".toArray())
                let body = ArrayList<UInt8>()
                let buffer = Array<UInt8>(1024, repeat: 0)
                while (true) {
                    let count = recovered.read(buffer)
                    if (count == 0) { break }
                    for (index in 0..count) { body.add(buffer[index]) }
                }
                @Assert(String.fromUtf8(body.toArray()).contains("recovered"), true)
            } finally { recovered.close() }
        } finally {
            try { held.close() } catch (_: Exception) {}
            shutdownServerEngineAbstractionApp(app, server)
        }
    }

    @TestCase
    public func testNativeH2ConnectionLimitKeepsExistingConnectionAndRecovers(): Unit {
        let app = App(config: Config(concurrency: 1, enableNetworkChangeNotice: false))
        let engine = NativeH2ServerEngine()
        app.serverEngine(engine)
        app.get("/", { ctx => ctx.sendString("recovered") })
        let ready = AtomicBool(false)
        app.onStartupObserve({ event => if (event.phase == "ready") { ready.store(true) } })
        let port = reserveServerEngineAbstractionLoopbackPort()
        let server = spawn { app.listen("127.0.0.1", port) }
        let held = TcpSocket("127.0.0.1", port)
        try {
            waitForNativeH2ServerEngineReady(ready)
            held.connect(timeout: Some(Duration.second * 2))
            held.readTimeout = Some(Duration.second * 2)
            let connection = NativeH2ClientConnection(held)
            let request = NativeH2ClientRequest("GET", "http", "localhost", "/")
            @Assert(connection.sendBatch([request])[0].status, UInt16(200))
            auditWaitConnectionCount(engine, 1)
            auditExpectExcessConnectionClosed(port)
            @Assert(connection.sendBatch([request])[0].status, UInt16(200))
            connection.finish()
            held.close()
            auditWaitConnectionCount(engine, 0)
            let recovered = runNativeH2ServerEngineBatch(port, [request])
            @Assert(recovered[0].status, UInt16(200))
        } finally {
            try { held.close() } catch (_: Exception) {}
            shutdownServerEngineAbstractionApp(app, server)
        }
    }
}

func auditWaitConnectionCount(provider: ServerRuntimeObservabilityProvider, expected: Int64): Unit {
    for (_ in 0..400) {
        if (provider.runtimeCounterSnapshot().activeConnections == expected) { return }
        sleep(Duration.millisecond * 5)
    }
    throw Exception("native connection count did not settle to ${expected}")
}

func auditExpectExcessConnectionClosed(port: UInt16): Unit {
    let excess = TcpSocket("127.0.0.1", port)
    try {
        excess.connect(timeout: Some(Duration.second * 2))
        excess.readTimeout = Some(Duration.second * 2)
        let buffer = Array<UInt8>(1, repeat: 0)
        var closed = false
        try {
            closed = excess.read(buffer) == 0
        } catch (e: SocketTimeoutException) {
            throw e
        } catch (_: Exception) { closed = true }
        @Assert(closed, true)
    } finally { excess.close() }
}
