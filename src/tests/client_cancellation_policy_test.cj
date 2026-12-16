package ignite.tests

import ignite.client.*
import std.collection.ArrayList
import std.net.{IPSocketAddress, TcpServerSocket, TcpSocket}
import std.sync.AtomicInt64
import std.time.MonoTime

@Test
public class ClientCancellationPolicyTestSuite {
    @TestCase
    public func testAlreadyCancelledTokenWinsBeforeDispatchAndIsObserved(): Unit {
        let token = ClientCancellationToken()
        token.cancel()
        token.cancel()
        let observed = ArrayList<String>()
        let client = cancellationNativeH1Client().onError({ error =>
            observed.add(error.message)
        })
        try {
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:1/pre-dispatch")
                    .cancellation(token)
                    .send()
                @Fail("an already-cancelled request must not dispatch")
            } catch (e: ClientCancellationException) {
                @Assert(e.phase, "pre_dispatch")
                @Assert(token.isCancelled(), true)
            }
        } finally {
            client.close()
        }

        @Assert(observed.size, 1)
        @Assert(cancellationContains(observed[0], "errorClass=CANCELLED"), true)
        @Assert(cancellationContains(observed[0], "phase=pre_dispatch"), true)
        @Assert(cancellationContains(observed[0], "causeCode=client_cancelled"), true)
        @Assert(cancellationContains(observed[0], "retryable=false"), true)
        @Assert(cancellationContains(observed[0], "connectionConsumed=false"), true)
    }

    @TestCase
    public func testTransportBackoffWaitCanBeCancelled(): Unit {
        let port = cancellationReserveClosedPort()
        let token = ClientCancellationToken()
        let config = ClientRetryConfig(
            enabled: true,
            maxAttempts: 3,
            idempotentOnly: true,
            baseDelayMs: 1000,
            maxDelayMs: 1000,
            jitterMs: 0
        )
        let cancelFuture = spawn {
            sleep(Duration.millisecond * 50)
            token.cancel()
        }
        let client = RestClient(
            readTimeout: Duration.millisecond * 20,
            writeTimeout: Duration.second,
            poolSize: 1
        ).allowExperimentalTransport()
            .preferTransportBackend("ignite-native-h1-client")
            .useRetry(config)
        let started = MonoTime.now()
        try {
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/backoff")
                    .withCancellation(token)
                    .send()
                @Fail("transport backoff must stop after cancellation")
            } catch (e: ClientCancellationException) {
                @Assert(e.phase, "retry_wait")
            }
            @Assert((MonoTime.now() - started).toMilliseconds() < 500, true)
            let _ = cancelFuture.get(Duration.second * 1)
        } finally {
            client.close()
        }
    }

    @TestCase
    public func testRetryAfterCancellationPreventsReplayAndClientRecovers(): Unit {
        let listener = cancellationListener()
        let port = cancellationPort(listener)
        let requestCount = AtomicInt64(0)
        let serverFuture = spawn {
            let first = listener.accept()
            let firstWire = try {
                let wire = cancellationRead(first)
                let _ = requestCount.fetchAdd(1)
                first.write(
                    ("HTTP/1.1 503 Service Unavailable\r\n" +
                    "Retry-After: 1\r\nContent-Length: 5\r\n" +
                    "Connection: close\r\n\r\nretry").toArray()
                )
                wire
            } finally {
                try { first.close() } catch (_: Exception) {}
            }

            let second = listener.accept()
            let secondWire = try {
                let wire = cancellationRead(second)
                let _ = requestCount.fetchAdd(1)
                let body = "recovered"
                second.write(
                    ("HTTP/1.1 200 OK\r\nContent-Length: ${body.size}\r\n" +
                    "Connection: close\r\n\r\n" + body).toArray()
                )
                wire
            } finally {
                try { second.close() } catch (_: Exception) {}
            }
            (firstWire, secondWire)
        }

        let retryStatuses = ArrayList<Int64>()
        retryStatuses.add(503)
        let retry = ClientRetryConfig(
            enabled: true,
            maxAttempts: 2,
            idempotentOnly: true,
            baseDelayMs: 0,
            maxDelayMs: 1000,
            jitterMs: 0,
            retryStatusCodes: retryStatuses
        )
        let token = ClientCancellationToken()
        let cancelFuture = spawn {
            var turns: Int64 = 0
            while (requestCount.load() < 1 && turns < 1000) {
                sleep(Duration.millisecond * 1)
                turns += 1
            }
            sleep(Duration.millisecond * 20)
            token.cancel()
        }
        let client = cancellationNativeH1Client().useRetry(retry)
        try {
            try {
                let _ = client.request()
                    .method("GET")
                    .url("http://127.0.0.1:${port}/cancelled")
                    .cancellation(token)
                    .send()
                @Fail("Retry-After replay must stop after cancellation")
            } catch (e: ClientCancellationException) {
                @Assert(e.phase, "retry_wait")
            }
            let _ = cancelFuture.get(Duration.second * 1)
            sleep(Duration.millisecond * 30)
            @Assert(requestCount.load(), Int64(1))

            let recovered = client.get("http://127.0.0.1:${port}/recovery")
            @Assert(recovered.status, UInt16(200))
            @Assert(recovered.body(), "recovered")

            let wires = serverFuture.get(Duration.second * 2)
            @Assert(cancellationContains(wires[0], "GET /cancelled HTTP/1.1"), true)
            @Assert(cancellationContains(wires[1], "GET /recovery HTTP/1.1"), true)
            @Assert(requestCount.load(), Int64(2))
        } finally {
            client.close()
            cancellationClose(listener)
        }
    }
}

func cancellationNativeH1Client(): RestClient {
    RestClient(
        readTimeout: Duration.second * 1,
        writeTimeout: Duration.second * 1,
        poolSize: 1
    )
        .allowExperimentalTransport()
        .preferTransportBackend("ignite-native-h1-client")
}

func cancellationListener(): TcpServerSocket {
    let listener = TcpServerSocket(bindAt: IPSocketAddress.parse("127.0.0.1:0"))
    listener.bind()
    listener
}

func cancellationReserveClosedPort(): UInt16 {
    let listener = cancellationListener()
    let port = cancellationPort(listener)
    cancellationClose(listener)
    port
}

func cancellationPort(listener: TcpServerSocket): UInt16 {
    (listener.localAddress as IPSocketAddress)?.port ??
        throw Exception("client cancellation test could not read listener port")
}

func cancellationRead(socket: TcpSocket): String {
    let input = Array<UInt8>(4096, repeat: 0)
    let read = socket.read(input)
    String.fromUtf8(cancellationSlice(input, read))
}

func cancellationSlice(input: Array<UInt8>, size: Int64): Array<UInt8> {
    let out = Array<UInt8>(size, repeat: 0)
    var index: Int64 = 0
    while (index < size) {
        out[index] = input[index]
        index += 1
    }
    out
}

func cancellationContains(text: String, target: String): Bool {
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

func cancellationClose(listener: TcpServerSocket): Unit {
    try {
        if (!listener.isClosed()) {
            listener.close()
        }
    } catch (_: Exception) {}
}
