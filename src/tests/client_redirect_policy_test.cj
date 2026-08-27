package ignite.tests

import ignite.*
import ignite.client.*
import std.collection.ArrayList
import std.sync.AtomicInt64

@Test
public class ClientRedirectPolicyTestSuite {
    @TestCase
    public func testInvalidLimitAndUnsupportedBackendFailBeforeNetwork(): Unit {
        var invalidRejected = false
        try {
            let _ = ClientRedirectPolicy(maxHops: -1)
        } catch (_: IllegalArgumentException) {
            invalidRejected = true
        }
        @Assert(invalidRejected, true)

        let observed = ArrayList<String>()
        let client = RestClient(poolSize: 1).onError({ error =>
            observed.add(error.message)
        })
        try {
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:1/must-not-connect")
                    .redirectPolicy(ClientRedirectPolicy())
                    .send()
                @Fail("stdx must reject an explicit Native H1 redirect policy")
            } catch (e: ClientRedirectPolicyException) {
                @Assert(e.phase, "request_prepare")
                @Assert(e.causeCode, "redirect_backend_unsupported")
                @Assert(e.status, UInt16(0))
            }
        } finally {
            client.close()
        }

        @Assert(observed.size, 1)
        @Assert(redirectPolicyContains(observed[0], "errorClass=PROTOCOL"), true)
        @Assert(redirectPolicyContains(observed[0], "phase=request_prepare"), true)
        @Assert(redirectPolicyContains(observed[0], "causeCode=redirect_backend_unsupported"), true)
        @Assert(redirectPolicyContains(observed[0], "retryable=false"), true)
        @Assert(redirectPolicyContains(observed[0], "connectionConsumed=false"), true)

        let h2Observed = ArrayList<String>()
        let h2Client = RestClient(poolSize: 1)
            .allowExperimentalTransport()
            .preferTransportBackend("ignite-native-h2-client")
            .onError({ error => h2Observed.add(error.message) })
        try {
            try {
                let _ = h2Client.request()
                    .method("GET")
                    .url("http://127.0.0.1:1/must-not-connect")
                    .redirectPolicy(ClientRedirectPolicy())
                    .send()
                @Fail("Native H2 must reject an explicit Native H1 redirect policy")
            } catch (e: ClientRedirectPolicyException) {
                @Assert(e.causeCode, "redirect_backend_unsupported")
            }
        } finally {
            h2Client.close()
        }
        @Assert(h2Observed.size, 1)
        @Assert(redirectPolicyContains(h2Observed[0], "connectionConsumed=false"), true)
    }

    @TestCase
    public func testDisableRedirectsReturnsOriginalResponseWithoutTargetDispatch(): Unit {
        let port = reserveServerEngineAbstractionLoopbackPort()
        let targetRuns = AtomicInt64(0)
        let app = App(config: Config(enableNetworkChangeNotice: false))
        app.get("/start", { ctx => ctx.redirect("/target", code: 302) })
        app.get("/target", { ctx =>
            let _ = targetRuns.fetchAdd(1)
            ctx.sendString("unexpected")
        })
        app.get("/recovery", { ctx => ctx.sendString("recovered") })
        let serverFuture = spawn { app.listen("127.0.0.1", port) }
        let client = redirectPolicyNativeH1Client()
        try {
            waitForShellReady(app, port)
            let response = client.request()
                .method("GET")
                .url("http://127.0.0.1:${port}/start")
                .disableRedirects()
                .send()
            @Assert(response.status, UInt16(302))
            response.discard()
            @Assert(targetRuns.load(), Int64(0))

            let recovered = client.get("http://127.0.0.1:${port}/recovery")
            @Assert(recovered.body(), "recovered")
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(app, serverFuture)
        }
    }

    @TestCase
    public func testMaximumHopPolicyRejectsAndSameClientRecovers(): Unit {
        let port = reserveServerEngineAbstractionLoopbackPort()
        let targetRuns = AtomicInt64(0)
        let app = App(config: Config(enableNetworkChangeNotice: false))
        app.get("/start", { ctx => ctx.redirect("/one", code: 302) })
        app.get("/one", { ctx => ctx.redirect("/target", code: 302) })
        app.get("/target", { ctx =>
            let _ = targetRuns.fetchAdd(1)
            ctx.sendString("unexpected")
        })
        app.get("/recovery", { ctx => ctx.sendString("recovered") })
        let serverFuture = spawn { app.listen("127.0.0.1", port) }
        let observed = ArrayList<String>()
        let client = redirectPolicyNativeH1Client().onError({ error =>
            observed.add(error.message)
        })
        try {
            waitForShellReady(app, port)
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/start")
                    .redirectPolicy(ClientRedirectPolicy(maxHops: 1))
                    .send()
                @Fail("the second redirect must exceed maxHops=1")
            } catch (e: ClientRedirectPolicyException) {
                @Assert(e.phase, "redirect_policy")
                @Assert(e.causeCode, "redirect_limit_exceeded")
                @Assert(e.redirectsFollowed, Int64(1))
                @Assert(e.status, UInt16(302))
            }
            @Assert(targetRuns.load(), Int64(0))
            @Assert(observed.size, 1)
            @Assert(redirectPolicyContains(observed[0], "causeCode=redirect_limit_exceeded"), true)
            @Assert(redirectPolicyContains(observed[0], "connectionConsumed=true"), true)

            let recovered = client.get("http://127.0.0.1:${port}/recovery")
            @Assert(recovered.body(), "recovered")
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(app, serverFuture)
        }
    }

    @TestCase
    public func testCrossOriginPolicyRejectsBeforeDestinationDispatch(): Unit {
        let sourcePort = reserveServerEngineAbstractionLoopbackPort()
        let destinationPort = reserveServerEngineAbstractionLoopbackPort()
        let destinationRuns = AtomicInt64(0)
        let source = App(config: Config(enableNetworkChangeNotice: false))
        source.get("/start", { ctx =>
            ctx.redirect("http://127.0.0.1:${destinationPort}/target", code: 302)
        })
        source.get("/recovery", { ctx => ctx.sendString("recovered") })
        let destination = App(config: Config(enableNetworkChangeNotice: false))
        destination.get("/target", { ctx =>
            let _ = destinationRuns.fetchAdd(1)
            ctx.sendString("unexpected")
        })
        let sourceFuture = spawn { source.listen("127.0.0.1", sourcePort) }
        let destinationFuture = spawn { destination.listen("127.0.0.1", destinationPort) }
        let observed = ArrayList<String>()
        let client = redirectPolicyNativeH1Client().onError({ error =>
            observed.add(error.message)
        })
        try {
            waitForShellReady(source, sourcePort)
            waitForShellReady(destination, destinationPort)
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${sourcePort}/start")
                    .withRedirectPolicy(ClientRedirectPolicy(allowCrossOrigin: false))
                    .send()
                @Fail("cross-origin redirect must be rejected by policy")
            } catch (e: ClientRedirectPolicyException) {
                @Assert(e.causeCode, "redirect_cross_origin_denied")
                @Assert(e.redirectsFollowed, Int64(0))
                @Assert(e.status, UInt16(302))
            }
            @Assert(destinationRuns.load(), Int64(0))
            @Assert(observed.size, 1)
            @Assert(redirectPolicyContains(observed[0], "phase=redirect_policy"), true)
            @Assert(redirectPolicyContains(observed[0], "causeCode=redirect_cross_origin_denied"), true)
            @Assert(redirectPolicyContains(observed[0], "retryable=false"), true)

            let recovered = client.get("http://127.0.0.1:${sourcePort}/recovery")
            @Assert(recovered.body(), "recovered")
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(destination, destinationFuture)
            shutdownServerEngineAbstractionApp(source, sourceFuture)
        }
    }
}

func redirectPolicyNativeH1Client(): RestClient {
    RestClient(
        readTimeout: Duration.second,
        writeTimeout: Duration.second,
        poolSize: 1
    )
        .allowExperimentalTransport()
        .preferTransportBackend("ignite-native-h1-client")
}

func redirectPolicyContains(text: String, target: String): Bool {
    let input = text.toRuneArray()
    let expected = target.toRuneArray()
    if (expected.size == 0) { return true }
    var i: Int64 = 0
    while (i + expected.size <= input.size) {
        var matched = true
        var j: Int64 = 0
        while (j < expected.size) {
            if (input[i + j] != expected[j]) {
                matched = false
                break
            }
            j += 1
        }
        if (matched) { return true }
        i += 1
    }
    false
}
