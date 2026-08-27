package ignite.tests

import ignite.*
import ignite.client.*
import std.collection.ArrayList

@Test
public class ClientDownloadResumePolicyTestSuite {
    @TestCase
    public func testResumePolicyRejectsInvalidOffsetAndNonGetBeforeNetwork(): Unit {
        let client = downloadResumeNativeH1Client()
        try {
            var invalidOffset = false
            try {
                let _ = client.request().resumeDownloadFrom(0)
            } catch (_: IllegalArgumentException) {
                invalidOffset = true
            }
            @Assert(invalidOffset, true)

            var invalidMethod = false
            try {
                let _ = client.request()
                    .method("POST")
                    .url("http://127.0.0.1:1/artifact")
                    .resumeDownloadFrom(5)
                    .send()
            } catch (_: IllegalArgumentException) {
                invalidMethod = true
            }
            @Assert(invalidMethod, true)
        } finally {
            client.close()
        }
    }

    @TestCase
    public func testResumePolicyProjectsRangeAndIfRangeOnRealNativeH1Wire(): Unit {
        let port = reserveServerEngineAbstractionLoopbackPort()
        let app = App(config: Config(enableNetworkChangeNotice: false))
        app.get("/resume-valid", { ctx =>
            let range = ctx.header("range") ?? "missing"
            let validator = ctx.header("if-range") ?? "missing"
            let _ = ctx
                .status(206)
                .setHeader("content-range", "bytes 5-9/10")
                .sendString(range + "|" + validator)
        })
        let serverFuture = spawn { app.listen("127.0.0.1", port) }
        let client = downloadResumeNativeH1Client()
        try {
            waitForShellReady(app, port)
            let response = client.request()
                .method("GET")
                .url("http://127.0.0.1:${port}/resume-valid")
                .resumeDownloadFrom(5, "\"v1\"")
                .send()
            @Assert(response.status, UInt16(206))
            @Assert(response.body(), "bytes=5-|\"v1\"")
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(app, serverFuture)
        }
    }

    @TestCase
    public func testResumePolicySettlesInvalidResponsesAndClientRecovers(): Unit {
        let port = reserveServerEngineAbstractionLoopbackPort()
        let app = App(config: Config(enableNetworkChangeNotice: false))
        app.get("/resume-full", { ctx =>
            let _ = ctx.sendString("full-body")
        })
        app.get("/resume-mismatch", { ctx =>
            let _ = ctx
                .status(206)
                .setHeader("content-range", "bytes 4-9/10")
                .sendString("wrong")
        })
        app.get("/resume-missing", { ctx =>
            let _ = ctx.status(206).sendString("missing")
        })
        app.get("/resume-malformed", { ctx =>
            let _ = ctx
                .status(206)
                .setHeader("content-range", "bytes nope")
                .sendString("malformed")
        })
        app.get("/resume-recovery", { ctx =>
            let _ = ctx.sendString("recovered")
        })
        let serverFuture = spawn { app.listen("127.0.0.1", port) }
        let observed = ArrayList<String>()
        let client = downloadResumeNativeH1Client().onError({ error =>
            observed.add(error.message)
        })
        try {
            waitForShellReady(app, port)
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/resume-full")
                    .resumeDownloadFrom(5)
                    .send()
                @Fail("a full response must not be accepted as a continuation")
            } catch (e: ClientDownloadResumeException) {
                @Assert(e.expectedOffset, Int64(5))
                @Assert(e.status, UInt16(200))
                @Assert(e.phase, "response_validate")
            }

            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/resume-mismatch")
                    .withDownloadResumeFrom(5)
                    .send()
                @Fail("a mismatched Content-Range start must be rejected")
            } catch (e: ClientDownloadResumeException) {
                @Assert(e.contentRange, "bytes 4-9/10")
                @Assert(e.causeCode, "resume_response_invalid")
            }

            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/resume-missing")
                    .resumeDownloadFrom(5)
                    .send()
                @Fail("a missing Content-Range must be rejected")
            } catch (e: ClientDownloadResumeException) {
                @Assert(e.contentRange, "")
            }

            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/resume-malformed")
                    .resumeDownloadFrom(5)
                    .send()
                @Fail("a malformed Content-Range must be rejected")
            } catch (e: ClientDownloadResumeException) {
                @Assert(e.contentRange, "bytes nope")
            }

            let recovered = client.get("http://127.0.0.1:${port}/resume-recovery")
            @Assert(recovered.status, UInt16(200))
            @Assert(recovered.body(), "recovered")
            @Assert(observed.size, 4)
            @Assert(downloadResumeContains(observed[0], "errorClass=PROTOCOL"), true)
            @Assert(downloadResumeContains(observed[0], "phase=response_validate"), true)
            @Assert(downloadResumeContains(observed[0], "causeCode=resume_response_invalid"), true)
            @Assert(downloadResumeContains(observed[0], "retryable=false"), true)
            @Assert(downloadResumeContains(observed[0], "connectionConsumed=true"), true)
        } finally {
            client.close()
            shutdownServerEngineAbstractionApp(app, serverFuture)
        }
    }
}

func downloadResumeNativeH1Client(): RestClient {
    RestClient(
        readTimeout: Duration.second,
        writeTimeout: Duration.second,
        poolSize: 1
    )
        .allowExperimentalTransport()
        .preferTransportBackend("ignite-native-h1-client")
}

func downloadResumeContains(text: String, target: String): Bool {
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
