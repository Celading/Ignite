package ignite.native_h2

import std.collection.{ArrayList, HashMap}
import std.io.InputStream
import std.net.{SocketTimeoutException, TcpSocket}
import std.sync.{AtomicBool, AtomicInt64, Mutex}
import std.time.MonoTime

let NATIVE_H2_PREFACE = "PRI * HTTP/2.0\r\n\r\nSM\r\n\r\n".toArray()
let NATIVE_H2_MAX_FIRST_SLICE_BODY: Int64 = 1024 * 1024
let NATIVE_H2_DEFAULT_MAX_FRAME_PAYLOAD: Int64 = 16384
let NATIVE_H2_MAX_REQUEST_HEADER_BLOCK: Int64 = 64 * 1024
let NATIVE_H2_MAX_CONCURRENT_STREAMS: Int64 = 100
let NATIVE_H2_INITIAL_FLOW_WINDOW: Int64 = 65535
let NATIVE_H2_MAX_FLOW_WINDOW: Int64 = 2147483647
let NATIVE_H2_HANDLER_POLL_INTERVAL = Duration.millisecond * 10
let NATIVE_H2_ERROR_NO_ERROR: Int64 = 0
let NATIVE_H2_ERROR_PROTOCOL: Int64 = 1
let NATIVE_H2_ERROR_FLOW_CONTROL: Int64 = 3
let NATIVE_H2_ERROR_STREAM_CLOSED: Int64 = 5
let NATIVE_H2_ERROR_FRAME_SIZE: Int64 = 6
let NATIVE_H2_ERROR_REFUSED_STREAM: Int64 = 7
let NATIVE_H2_ERROR_CANCEL: Int64 = 8
let NATIVE_H2_ERROR_COMPRESSION: Int64 = 9

public class NativeH2SingleStreamRequest {
    public let streamId: Int64
    public let method: String
    public let scheme: String
    public let authority: String
    public let path: String
    public let body: Array<UInt8>
    public let headers: Array<NativeH2Header>
    public let trailers: Array<NativeH2Header>

    public init(
        streamId: Int64,
        method: String,
        scheme: String,
        authority: String,
        path: String,
        body: Array<UInt8>,
        headers!: Array<NativeH2Header> = Array<NativeH2Header>(),
        trailers!: Array<NativeH2Header> = Array<NativeH2Header>()
    ) {
        this.streamId = streamId
        this.method = method
        this.scheme = scheme
        this.authority = authority
        this.path = path
        this.body = nativeH2Clone(body)
        this.headers = nativeH2CloneHeaders(headers)
        this.trailers = nativeH2CloneHeaders(trailers)
    }
}

public class NativeH2SingleStreamResponse {
    public let status: UInt16
    public let headers: Array<NativeH2Header>
    public let body: Array<UInt8>
    public let bodyStream: ?InputStream

    public init(
        status!: UInt16 = 200,
        headers!: Array<NativeH2Header> = Array<NativeH2Header>(),
        body!: Array<UInt8> = Array<UInt8>(),
        bodyStream!: ?InputStream = None
    ) {
        this.status = status
        this.headers = nativeH2CloneHeaders(headers)
        this.body = nativeH2Clone(body)
        this.bodyStream = bodyStream
    }
}

public class NativeH2Header {
    public let name: String
    public let value: String

    public init(name: String, value: String) {
        nativeH2ValidateHeaderName(name, true, false)
        nativeH2ValidateHeaderValue(value)
        this.name = name.toAsciiLower()
        this.value = value.trimAscii()
    }
}

public type NativeH2SingleStreamHandler =
    (NativeH2SingleStreamRequest) -> NativeH2SingleStreamResponse

type NativeH2LiveSingleStreamHandler =
    (NativeH2SingleStreamRequest, NativeH2ResponseHeadCommit,
        NativeH2ResponseDataCommit) -> NativeH2SingleStreamResponse

public class NativeH2ConnectionControl {
    let closeRequested = AtomicBool(false)
    let drainRequested = AtomicBool(false)
    let activeConnections = AtomicInt64(0)
    let drainStateMutex = Mutex()
    var drainTimeoutValue = Duration.second * 30

    public func requestClose(): Unit {
        closeRequested.store(true)
    }

    public func isCloseRequested(): Bool {
        closeRequested.load()
    }

    public func requestDrain(timeout!: Duration = Duration.second * 30): Unit {
        synchronized(drainStateMutex) {
            drainTimeoutValue = timeout
        }
        drainRequested.store(true)
    }

    public func isDrainRequested(): Bool {
        drainRequested.load()
    }

    public func drainTimeout(): ?Duration {
        if (!drainRequested.load()) {
            return None
        }
        synchronized(drainStateMutex) {
            Some(drainTimeoutValue)
        }
    }

    public func activeConnectionCount(): Int64 {
        activeConnections.load()
    }

    public func awaitDrained(timeout!: Duration = Duration.second * 30): Bool {
        let startedAt = MonoTime.now()
        while (activeConnections.load() > 0) {
            if (MonoTime.now() - startedAt >= timeout) {
                return false
            }
            sleep(Duration.millisecond * 5)
        }
        true
    }

    func reset(): Unit {
        closeRequested.store(false)
        drainRequested.store(false)
    }

    func connectionOpened(): Unit {
        let _ = activeConnections.fetchAdd(1)
    }

    func connectionClosed(): Unit {
        let _ = activeConnections.fetchAdd(-1)
    }
}

public class NativeH2ProtocolException <: Exception {
    public let errorCode: Int64

    init(errorCode: Int64, message: String) {
        super(message)
        this.errorCode = errorCode
    }
}

class NativeH2RequestException <: Exception {
    init(message: String) {
        super(message)
    }
}

class NativeH2Frame {
    let frameType: UInt8
    let flags: UInt8
    let streamId: Int64
    let payload: Array<UInt8>

    init(frameType: UInt8, flags: UInt8, streamId: Int64, payload: Array<UInt8>) {
        this.frameType = frameType
        this.flags = flags
        this.streamId = streamId
        this.payload = nativeH2Clone(payload)
    }
}

class NativeH2FrameReader {
    let header = Array<UInt8>(9, repeat: 0)
    var headerOffset: Int64 = 0
    var payload = Array<UInt8>()
    var payloadOffset: Int64 = 0
    var frameType: UInt8 = 0
    var flags: UInt8 = 0
    var streamId: Int64 = 0
    var bytesRead: Int64 = 0

    func readNext(socket: NativeH2DuplexTransport): ?NativeH2Frame {
        while (headerOffset < header.size) {
            let chunk = Array<UInt8>(header.size - headerOffset, repeat: 0)
            let count = socket.read(chunk)
            if (count <= 0) {
                if (headerOffset == 0) {
                    return None
                }
                throw Exception("native H2 socket closed during a frame header")
            }
            var i: Int64 = 0
            while (i < count) {
                header[headerOffset + i] = chunk[i]
                i += 1
            }
            headerOffset += count
            bytesRead += count
        }
        if (payload.size == 0 && payloadOffset == 0) {
            let payloadLength =
                (Int64(header[0]) << 16) + (Int64(header[1]) << 8) + Int64(header[2])
            if (payloadLength > NATIVE_H2_DEFAULT_MAX_FRAME_PAYLOAD) {
                nativeH2ProtocolFailure(
                    "native H2 frame payload exceeds the default 16 KiB limit",
                    NATIVE_H2_ERROR_FRAME_SIZE
                )
            }
            frameType = header[3]
            flags = header[4]
            streamId =
                ((Int64(header[5]) & 0x7f) << 24) +
                (Int64(header[6]) << 16) +
                (Int64(header[7]) << 8) +
                Int64(header[8])
            payload = Array<UInt8>(payloadLength, repeat: 0)
        }
        while (payloadOffset < payload.size) {
            let chunk = Array<UInt8>(payload.size - payloadOffset, repeat: 0)
            let count = socket.read(chunk)
            if (count <= 0) {
                throw Exception("native H2 socket closed during a frame payload")
            }
            var i: Int64 = 0
            while (i < count) {
                payload[payloadOffset + i] = chunk[i]
                i += 1
            }
            payloadOffset += count
            bytesRead += count
        }
        let frame = NativeH2Frame(frameType, flags, streamId, payload)
        headerOffset = 0
        payload = Array<UInt8>()
        payloadOffset = 0
        frameType = 0
        flags = 0
        streamId = 0
        Some(frame)
    }
}

class NativeH2DecodedRequestHead {
    let method: String
    let scheme: String
    let authority: String
    let path: String
    let headers: Array<NativeH2Header>
    let contentLength: ?Int64

    init(
        method: String,
        scheme: String,
        authority: String,
        path: String,
        headers!: Array<NativeH2Header> = Array<NativeH2Header>(),
        contentLength!: ?Int64 = None
    ) {
        this.method = method
        this.scheme = scheme
        this.authority = authority
        this.path = path
        this.headers = nativeH2CloneHeaders(headers)
        this.contentLength = contentLength
    }
}

class NativeH2InboundStream {
    let streamId: Int64
    let head: NativeH2DecodedRequestHead
    let body = ArrayList<UInt8>()
    let maxRequestBodySize: Int64
    var trailers = Array<NativeH2Header>()
    var sendWindow: Int64

    init(
        streamId: Int64,
        head: NativeH2DecodedRequestHead,
        maxRequestBodySize: Int64,
        sendWindow!: Int64 = NATIVE_H2_INITIAL_FLOW_WINDOW
    ) {
        this.streamId = streamId
        this.head = head
        this.maxRequestBodySize = maxRequestBodySize
        this.sendWindow = sendWindow
    }

    func appendData(payload: Array<UInt8>): Bool {
        if (maxRequestBodySize > 0 &&
            (body.size > maxRequestBodySize ||
                payload.size > maxRequestBodySize - body.size)) {
            return false
        }
        for (value in payload) {
            body.add(value)
        }
        true
    }

    func setTrailers(value: Array<NativeH2Header>): Unit {
        trailers = nativeH2CloneHeaders(value)
    }

    func request(): NativeH2SingleStreamRequest {
        NativeH2SingleStreamRequest(
            streamId,
            head.method,
            head.scheme,
            head.authority,
            head.path,
            body.toArray(),
            headers: head.headers,
            trailers: trailers
        )
    }

    func contentLengthMatches(): Bool {
        match (head.contentLength) {
            case Some(expected) => expected == body.size
            case None => true
        }
    }
}

class NativeH2PendingRequestHead {
    let streamId: Int64
    let endStream: Bool
    let isTrailer: Bool
    let payload = ArrayList<UInt8>()

    init(
        streamId: Int64,
        endStream: Bool,
        firstPayload: Array<UInt8>,
        isTrailer!: Bool = false
    ) {
        this.streamId = streamId
        this.endStream = endStream
        this.isTrailer = isTrailer
        append(firstPayload)
    }

    func append(nextPayload: Array<UInt8>): Unit {
        if (payload.size + nextPayload.size > NATIVE_H2_MAX_REQUEST_HEADER_BLOCK) {
            nativeH2ProtocolFailure(
                "native H2 request header block exceeds 64 KiB",
                NATIVE_H2_ERROR_COMPRESSION
            )
        }
        for (value in nextPayload) {
            payload.add(value)
        }
    }

    func headerBlock(): Array<UInt8> {
        payload.toArray()
    }
}

class NativeH2OutboundStream {
    let streamId: Int64
    let body: Array<UInt8>
    let bodyStream: ?InputStream
    var offset: Int64 = 0
    var sendWindow: Int64
    var streamChunk = Array<UInt8>()
    var streamChunkOffset: Int64 = 0
    var streamEnded = false
    var streamClosed = false

    init(
        streamId: Int64,
        body: Array<UInt8>,
        bodyStream: ?InputStream,
        sendWindow: Int64
    ) {
        this.streamId = streamId
        this.body = nativeH2Clone(body)
        this.bodyStream = bodyStream
        this.sendWindow = sendWindow
    }

    func ensureAvailable(maxRead: Int64): Unit {
        if (bodyStream.isNone() || streamEnded || streamChunkOffset < streamChunk.size) {
            return
        }
        let stream = bodyStream ?? return
        let chunk = Array<Byte>(maxRead, repeat: 0)
        let count = stream.read(chunk)
        streamChunk = Array<UInt8>()
        streamChunkOffset = 0
        if (count <= 0) {
            streamEnded = true
            close()
            return
        }
        streamChunk = Array<UInt8>(count, repeat: 0)
        var i: Int64 = 0
        while (i < count) {
            streamChunk[i] = UInt8(chunk[i])
            i += 1
        }
    }

    func remainingBuffered(): Int64 {
        if (bodyStream.isSome()) {
            return streamChunk.size - streamChunkOffset
        }
        body.size - offset
    }

    func payload(count: Int64): Array<UInt8> {
        if (bodyStream.isSome()) {
            return nativeH2Slice(
                streamChunk,
                streamChunkOffset,
                streamChunkOffset + count
            )
        }
        nativeH2Slice(body, offset, offset + count)
    }

    func advance(count: Int64): Unit {
        if (bodyStream.isSome()) {
            streamChunkOffset += count
            if (streamChunkOffset >= streamChunk.size) {
                streamChunk = Array<UInt8>()
                streamChunkOffset = 0
            }
            return
        }
        offset += count
    }

    func completed(): Bool {
        if (bodyStream.isSome()) {
            return streamEnded && remainingBuffered() == 0
        }
        remainingBuffered() == 0
    }

    func canEndWithPayload(count: Int64): Bool {
        bodyStream.isNone() && count == remainingBuffered()
    }

    func close(): Unit {
        if (streamClosed) {
            return
        }
        streamClosed = true
        if (let Some(stream) <- bodyStream) {
            match (stream) {
                case resource: Resource => resource.close()
                case _ => ()
            }
        }
    }
}

class NativeH2PendingHandler {
    let future: Future<NativeH2SingleStreamResponse>
    let requestMethod: String
    var sendWindow: Int64
    let responseHeadCommit: ?NativeH2ResponseHeadCommit
    let responseDataCommit: ?NativeH2ResponseDataCommit

    init(
        future: Future<NativeH2SingleStreamResponse>,
        requestMethod: String,
        sendWindow: Int64,
        responseHeadCommit!: ?NativeH2ResponseHeadCommit = None,
        responseDataCommit!: ?NativeH2ResponseDataCommit = None
    ) {
        this.future = future
        this.requestMethod = requestMethod
        this.sendWindow = sendWindow
        this.responseHeadCommit = responseHeadCommit
        this.responseDataCommit = responseDataCommit
    }

    func failResponseCommits(message: String): Unit {
        if (let Some(commit) <- responseHeadCommit) {
            commit.markFailed(message)
        }
        if (let Some(commit) <- responseDataCommit) {
            commit.markFailed(message)
        }
    }
}

/// Serves one bounded HTTP/2 stream on an already accepted cleartext socket.
///
/// The connection runtime owns multiplexing and outbound flow control, while
/// TLS remains outside this API. Request HPACK decoding keeps one bounded
/// dynamic-table state for the lifetime of the connection, and split request
/// header blocks are assembled under a 64 KiB connection-local bound.
public func serveNativeH2SingleStream(
    socket: TcpSocket,
    handler: NativeH2SingleStreamHandler,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    serveNativeH2SingleStreamTransport(
        NativeH2TcpTransport(socket), handler,
        maxRequestBodySize: maxRequestBodySize
    )
}

public func serveNativeH2SingleStreamTransport(
    transport: NativeH2DuplexTransport,
    handler: NativeH2SingleStreamHandler,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    serveNativeH2TransportConnection(
        transport, handler,
        maxCompletedStreams: 1,
        maxRequestBodySize: maxRequestBodySize
    )
}

func serveNativeH2LiveSingleStreamTransport(
    transport: NativeH2DuplexTransport,
    handler: NativeH2LiveSingleStreamHandler,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    serveNativeH2LiveTransportConnection(
        transport, handler,
        maxCompletedStreams: 1,
        maxRequestBodySize: maxRequestBodySize
    )
}

/// Serves a bounded or socket-lifetime HTTP/2 connection.
///
/// A positive `maxCompletedStreams` is useful for bounded embedding and wire
/// fixtures. Zero keeps reading until the peer closes, a caller-owned socket
/// timeout fires, or a protocol error is raised.
public func serveNativeH2Connection(
    socket: TcpSocket,
    handler: NativeH2SingleStreamHandler,
    maxCompletedStreams!: Int64 = 0,
    control!: ?NativeH2ConnectionControl = None,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    serveNativeH2TransportConnection(
        NativeH2TcpTransport(socket), handler,
        maxCompletedStreams: maxCompletedStreams,
        control: control,
        maxRequestBodySize: maxRequestBodySize
    )
}

public func serveNativeH2TransportConnection(
    socket: NativeH2DuplexTransport,
    handler: NativeH2SingleStreamHandler,
    maxCompletedStreams!: Int64 = 0,
    control!: ?NativeH2ConnectionControl = None,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    if (let Some(connectionControl) <- control) {
        connectionControl.connectionOpened()
    }
    try {
        nativeH2ServeTransportConnection(
            socket,
            handler,
            maxCompletedStreams: maxCompletedStreams,
            control: control,
            maxRequestBodySize: maxRequestBodySize
        )
    } finally {
        if (let Some(connectionControl) <- control) {
            connectionControl.connectionClosed()
        }
    }
}

func serveNativeH2LiveTransportConnection(
    socket: NativeH2DuplexTransport,
    handler: NativeH2LiveSingleStreamHandler,
    maxCompletedStreams!: Int64 = 0,
    control!: ?NativeH2ConnectionControl = None,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY
): Unit {
    if (let Some(connectionControl) <- control) {
        connectionControl.connectionOpened()
    }
    try {
        nativeH2ServeTransportConnection(
            socket,
            { _ => throw Exception("native H2 live handler fallback is unreachable") },
            maxCompletedStreams: maxCompletedStreams,
            control: control,
            maxRequestBodySize: maxRequestBodySize,
            liveHandler: Some(handler)
        )
    } finally {
        if (let Some(connectionControl) <- control) {
            connectionControl.connectionClosed()
        }
    }
}

func nativeH2ServeTransportConnection(
    socket: NativeH2DuplexTransport,
    handler: NativeH2SingleStreamHandler,
    maxCompletedStreams!: Int64 = 0,
    control!: ?NativeH2ConnectionControl = None,
    maxRequestBodySize!: Int64 = NATIVE_H2_MAX_FIRST_SLICE_BODY,
    liveHandler!: ?NativeH2LiveSingleStreamHandler = None
): Unit {
    if (maxCompletedStreams < 0) {
        throw Exception("native H2 maxCompletedStreams cannot be negative")
    }
    let preface = nativeH2ReadExactly(socket, NATIVE_H2_PREFACE.size)
    if (!nativeH2BytesEqual(preface, NATIVE_H2_PREFACE)) {
        nativeH2ProtocolFailure("native H2 client preface is invalid")
    }

    let clientSettings = nativeH2ReadFrame(socket)
    if (clientSettings.frameType != UInt8(0x4) || clientSettings.streamId != 0 ||
        (clientSettings.flags & UInt8(0x1)) != UInt8(0)) {
        throw Exception("native H2 expected initial non-ACK SETTINGS on stream 0")
    }
    let peerSettings = NativeH2PeerSettings()
    try {
        let _ = peerSettings.apply(clientSettings.payload)
    } catch (e: NativeH2ProtocolException) {
        nativeH2WriteFrame(
            socket,
            NativeH2Frame(
                UInt8(0x7), UInt8(0), 0,
                nativeH2GoAwayPayload(0, e.errorCode)
            )
        )
        throw e
    }
    nativeH2WriteFrame(
        socket,
        NativeH2Frame(UInt8(0x4), UInt8(0), 0, nativeH2ServerSettingsPayload())
    )
    nativeH2WriteFrame(socket, NativeH2Frame(UInt8(0x4), UInt8(0x1), 0, Array<UInt8>()))

    let streams = HashMap<Int64, NativeH2InboundStream>()
    let handlers = HashMap<Int64, NativeH2PendingHandler>()
    let outbound = HashMap<Int64, NativeH2OutboundStream>()
    let discardedRequestStreams = HashMap<Int64, Bool>()
    let frameReader = NativeH2FrameReader()
    let hpackDecoder = NativeH2HpackDecoderState()
    let hpackEncoder = NativeH2HpackEncoderState(
        maxDynamicTableSize: peerSettings.headerTableSize
    )
    var pendingRequestHead: ?NativeH2PendingRequestHead = None
    var discardedRequestHead: ?NativeH2PendingRequestHead = None
    var lastSeenClientStreamId: Int64 = 0
    var lastAcceptedStreamId: Int64 = 0
    var completedStreams: Int64 = 0
    var connectionSendWindow: Int64 = NATIVE_H2_INITIAL_FLOW_WINDOW
    let originalReadTimeout = socket.currentReadTimeout()
    var lastSocketProgressAt = MonoTime.now()
    var drainStartedAt: ?MonoTime = None
    var drainTimeout: ?Duration = None
    var drainGoAwaySent = false
    try {
        while (maxCompletedStreams == 0 || completedStreams < maxCompletedStreams ||
            handlers.size > 0 || outbound.size > 0 || discardedRequestStreams.size > 0) {
            nativeH2HarvestCommittedResponseHeads(
                socket,
                handlers,
                peerSettings,
                hpackEncoder
            )
            connectionSendWindow = nativeH2HarvestCommittedResponseData(
                socket,
                handlers,
                connectionSendWindow,
                peerSettings.maxFramePayload
            )
            nativeH2HarvestCommittedResponseEnds(socket, handlers)
            nativeH2HarvestCompletedHandlers(
                socket,
                handlers,
                outbound,
                peerSettings,
                hpackEncoder
            )
            connectionSendWindow = nativeH2FlushOutbound(
                socket, outbound, connectionSendWindow,
                peerSettings.maxFramePayload
            )
            if (let Some(connectionControl) <- control) {
                if (connectionControl.isCloseRequested()) {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x7),
                            UInt8(0),
                            0,
                            nativeH2GoAwayPayload(lastAcceptedStreamId, NATIVE_H2_ERROR_NO_ERROR)
                        )
                    )
                    return
                }
                if (let Some(timeout) <- connectionControl.drainTimeout()) {
                    if (drainStartedAt.isNone()) {
                        drainStartedAt = Some(MonoTime.now())
                        drainTimeout = Some(timeout)
                    }
                    if (!drainGoAwaySent) {
                        nativeH2WriteFrame(
                            socket,
                            NativeH2Frame(
                                UInt8(0x7),
                                UInt8(0),
                                0,
                                nativeH2GoAwayPayload(
                                    lastAcceptedStreamId,
                                    NATIVE_H2_ERROR_NO_ERROR
                                )
                            )
                        )
                        drainGoAwaySent = true
                    }
                    if (pendingRequestHead.isNone() && streams.size == 0 &&
                        handlers.size == 0 && outbound.size == 0) {
                        return
                    }
                    if (let Some(startedAt) <- drainStartedAt) {
                        if (let Some(limit) <- drainTimeout) {
                            if (MonoTime.now() - startedAt >= limit) {
                                return
                            }
                        }
                    }
                }
            }
            if (maxCompletedStreams > 0 && completedStreams >= maxCompletedStreams &&
                handlers.size == 0 && outbound.size == 0 &&
                discardedRequestStreams.size == 0) {
                return
            }

            let pollingCoordinator = handlers.size > 0 || control.isSome()
            socket.updateReadTimeout(if (pollingCoordinator) {
                Some(nativeH2CoordinatorPollTimeout(originalReadTimeout))
            } else {
                originalReadTimeout
            })
            var nextFrame: ?NativeH2Frame = None
            let progressBeforeRead = frameReader.bytesRead
            try {
                nextFrame = frameReader.readNext(socket)
            } catch (e: SocketTimeoutException) {
                if (pollingCoordinator) {
                    let now = MonoTime.now()
                    if (frameReader.bytesRead != progressBeforeRead) {
                        lastSocketProgressAt = now
                    }
                    if (let Some(timeout) <- originalReadTimeout) {
                        if (now - lastSocketProgressAt >= timeout) {
                            throw e
                        }
                    }
                    continue
                }
                throw e
            }
            lastSocketProgressAt = MonoTime.now()
            let frame = match (nextFrame) {
                case Some(value) => value
                case None => return
            }
            if (let Some(discardedHead) <- discardedRequestHead) {
                if (frame.frameType != UInt8(0x9) ||
                    frame.streamId != discardedHead.streamId) {
                    nativeH2ProtocolFailure(
                        "native H2 refused stream requires contiguous CONTINUATION frames"
                    )
                }
                discardedHead.append(frame.payload)
                if ((frame.flags & UInt8(0x4)) != UInt8(0)) {
                    hpackDecoder.discardRequestHead(discardedHead.headerBlock())
                    discardedRequestHead = None
                }
                continue
            }
            if (let Some(pending) <- pendingRequestHead) {
                if (frame.frameType != UInt8(0x9)) {
                    nativeH2ProtocolFailure(
                        "native H2 requires contiguous CONTINUATION frames"
                    )
                }
                if (frame.streamId != pending.streamId) {
                    nativeH2ProtocolFailure(
                        "native H2 CONTINUATION must remain on the opened stream"
                    )
                }
                pending.append(frame.payload)
                if ((frame.flags & UInt8(0x4)) != UInt8(0)) {
                    if (pending.isTrailer) {
                        let stream = streams.get(pending.streamId) ??
                            nativeH2ProtocolFailure(
                                "native H2 trailing CONTINUATION references an unknown stream"
                            )
                        stream.setTrailers(
                            hpackDecoder.decodeRequestTrailers(pending.headerBlock())
                        )
                        nativeH2CompleteInboundStream(
                            socket, streams, handlers, stream, handler, liveHandler
                        )
                        completedStreams += 1
                    } else {
                        if (let Some(head) <- nativeH2DecodeRequestHeadOrReset(
                            socket, hpackDecoder, pending.streamId, pending.headerBlock()
                        )) {
                            let stream = NativeH2InboundStream(
                                pending.streamId,
                                head,
                                maxRequestBodySize,
                                sendWindow: peerSettings.initialStreamWindow
                            )
                            streams.add(pending.streamId, stream)
                            if (pending.endStream) {
                                nativeH2CompleteInboundStream(
                                    socket, streams, handlers, stream, handler, liveHandler
                                )
                                completedStreams += 1
                            }
                        } else {
                            completedStreams += 1
                        }
                    }
                    pendingRequestHead = None
                }
                continue
            }
            if (frame.frameType == UInt8(0x9)) {
                nativeH2ProtocolFailure("native H2 received orphan CONTINUATION")
            }
            if (frame.frameType == UInt8(0x4)) {
                nativeH2HandleSettingsFrame(
                    socket,
                    frame,
                    peerSettings,
                    streams,
                    handlers,
                    outbound,
                    hpackEncoder
                )
                continue
            }
            if (frame.frameType == UInt8(0x1)) {
                if (frame.streamId <= 0 || frame.streamId % 2 != 1) {
                    nativeH2ProtocolFailure(
                        "native H2 HEADERS requires a client-initiated stream"
                    )
                }
                let headerBlock = nativeH2RequestHeaderBlockFragment(frame)
                if (let Some(stream) <- streams.get(frame.streamId)) {
                    if ((frame.flags & UInt8(0x1)) == UInt8(0)) {
                        nativeH2ProtocolFailure(
                            "native H2 request trailers must terminate the stream"
                        )
                    }
                    if ((frame.flags & UInt8(0x4)) != UInt8(0)) {
                        stream.setTrailers(hpackDecoder.decodeRequestTrailers(headerBlock))
                        nativeH2CompleteInboundStream(
                            socket, streams, handlers, stream, handler, liveHandler
                        )
                        completedStreams += 1
                    } else {
                        pendingRequestHead = Some(
                            NativeH2PendingRequestHead(
                                frame.streamId, true, headerBlock, isTrailer: true
                            )
                        )
                    }
                    continue
                }
                if (frame.streamId <= lastSeenClientStreamId) {
                    nativeH2ProtocolFailure(
                        "native H2 HEADERS references an unknown or closed stream"
                    )
                }
                lastSeenClientStreamId = frame.streamId
                let endStream = (frame.flags & UInt8(0x1)) != UInt8(0)
                if (drainStartedAt.isSome() ||
                    streams.size + handlers.size + outbound.size >=
                    NATIVE_H2_MAX_CONCURRENT_STREAMS) {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x3), UInt8(0), frame.streamId,
                            nativeH2ErrorCodePayload(NATIVE_H2_ERROR_REFUSED_STREAM)
                        )
                    )
                    if (!endStream) {
                        discardedRequestStreams.add(frame.streamId, true)
                    }
                    if ((frame.flags & UInt8(0x4)) == UInt8(0)) {
                        discardedRequestHead = Some(
                            NativeH2PendingRequestHead(frame.streamId, endStream, headerBlock)
                        )
                    } else {
                        hpackDecoder.discardRequestHead(headerBlock)
                    }
                    continue
                }
                lastAcceptedStreamId = frame.streamId
                if ((frame.flags & UInt8(0x4)) != UInt8(0)) {
                    if (let Some(head) <- nativeH2DecodeRequestHeadOrReset(
                        socket, hpackDecoder, frame.streamId, headerBlock
                    )) {
                        let stream = NativeH2InboundStream(
                            frame.streamId,
                            head,
                            maxRequestBodySize,
                            sendWindow: peerSettings.initialStreamWindow
                        )
                        streams.add(frame.streamId, stream)
                        if (endStream) {
                            nativeH2CompleteInboundStream(
                                socket, streams, handlers, stream, handler, liveHandler
                            )
                            completedStreams += 1
                        }
                    } else {
                        completedStreams += 1
                    }
                } else {
                    pendingRequestHead = Some(
                        NativeH2PendingRequestHead(frame.streamId, endStream, headerBlock)
                    )
                }
                continue
            }
            if (frame.frameType == UInt8(0x0)) {
                let dataField = nativeH2RequestDataField(frame)
                let flowControlledSize = frame.payload.size
                let endStream = (frame.flags & UInt8(0x1)) != UInt8(0)
                if (discardedRequestStreams.contains(frame.streamId)) {
                    nativeH2ReplenishDiscardedRequestData(socket, flowControlledSize)
                    if (endStream) {
                        let _ = discardedRequestStreams.remove(frame.streamId)
                    }
                    continue
                }
                let stream = streams.get(frame.streamId) ?? nativeH2ProtocolFailure(
                    "native H2 DATA references an unknown stream"
                )
                if (!stream.appendData(dataField)) {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x1), UInt8(0x5), frame.streamId,
                            nativeH2EncodeResponseHead(
                                UInt16(413), Array<NativeH2Header>(),
                                peerSettings.maxHeaderListSize,
                                hpackEncoder
                            )
                        )
                    )
                    nativeH2ReplenishDiscardedRequestData(socket, flowControlledSize)
                    let _ = streams.remove(frame.streamId)
                    completedStreams += 1
                    if (!endStream) {
                        discardedRequestStreams.add(frame.streamId, true)
                    }
                    continue
                }
                nativeH2ReplenishConsumedRequestData(
                    socket, frame.streamId, flowControlledSize, endStream
                )
                if (endStream) {
                    nativeH2CompleteInboundStream(
                        socket, streams, handlers, stream, handler, liveHandler
                    )
                    completedStreams += 1
                }
                continue
            }
            if (frame.frameType == UInt8(0x8)) {
                let increment = nativeH2DecodeWindowUpdate(frame)
                var streamWindowOverflow = false
                if (frame.streamId == 0) {
                    connectionSendWindow = nativeH2IncreaseFlowWindow(
                        connectionSendWindow, increment, "connection"
                    )
                } else if (let Some(stream) <- outbound.get(frame.streamId)) {
                    if (nativeH2FlowWindowWouldOverflow(stream.sendWindow, increment)) {
                        nativeH2ResetStreamForFlowError(
                            socket, frame.streamId, streams, handlers, outbound
                        )
                        streamWindowOverflow = true
                    } else {
                        stream.sendWindow += increment
                    }
                } else if (let Some(pending) <- handlers.get(frame.streamId)) {
                    if (nativeH2FlowWindowWouldOverflow(pending.sendWindow, increment)) {
                        nativeH2ResetStreamForFlowError(
                            socket, frame.streamId, streams, handlers, outbound
                        )
                        streamWindowOverflow = true
                    } else {
                        pending.sendWindow += increment
                    }
                } else if (let Some(stream) <- streams.get(frame.streamId)) {
                    if (nativeH2FlowWindowWouldOverflow(stream.sendWindow, increment)) {
                        nativeH2ResetStreamForFlowError(
                            socket, frame.streamId, streams, handlers, outbound
                        )
                        streamWindowOverflow = true
                    } else {
                        stream.sendWindow += increment
                    }
                } else if (nativeH2WindowUpdateReferencesClosedClientStream(
                    frame.streamId, lastSeenClientStreamId
                )) {
                    // Flow-control feedback can arrive after our END_STREAM.
                    continue
                } else {
                    nativeH2ProtocolFailure(
                        "native H2 WINDOW_UPDATE references an unknown response stream"
                    )
                }
                if (streamWindowOverflow) {
                    continue
                }
                connectionSendWindow = nativeH2FlushOutbound(
                    socket, outbound, connectionSendWindow,
                    peerSettings.maxFramePayload
                )
                continue
            }
            if (frame.frameType == UInt8(0x3)) {
                if (frame.streamId <= 0) {
                    nativeH2ProtocolFailure("native H2 RST_STREAM requires a stream")
                }
                if (frame.payload.size != 4) {
                    nativeH2ProtocolFailure(
                        "native H2 RST_STREAM requires a four-byte error code",
                        NATIVE_H2_ERROR_FRAME_SIZE
                    )
                }
                if (nativeH2ResetReferencesIdleStream(
                    frame.streamId,
                    lastSeenClientStreamId
                )) {
                    nativeH2ProtocolFailure("native H2 RST_STREAM references an idle stream")
                }
                let _ = streams.remove(frame.streamId)
                let _ = discardedRequestStreams.remove(frame.streamId)
                if (let Some(pending) <- handlers.remove(frame.streamId)) {
                    pending.failResponseCommits("native H2 stream reset during live response commit")
                    pending.future.cancel()
                }
                if (let Some(stream) <- outbound.remove(frame.streamId)) {
                    stream.close()
                }
                continue
            }
            if (frame.frameType == UInt8(0x2)) {
                nativeH2ValidatePriorityFrame(frame)
                continue
            }
            if (frame.frameType == UInt8(0x7)) {
                if (frame.streamId != 0) {
                    nativeH2ProtocolFailure("native H2 GOAWAY requires stream 0")
                }
                if (frame.payload.size < 8) {
                    nativeH2ProtocolFailure(
                        "native H2 GOAWAY requires at least eight payload bytes",
                        NATIVE_H2_ERROR_FRAME_SIZE
                    )
                }
                return
            }
            if (frame.frameType == UInt8(0x6)) {
                if (frame.streamId != 0) {
                    nativeH2ProtocolFailure("native H2 PING requires stream 0")
                }
                if (frame.payload.size != 8) {
                    nativeH2ProtocolFailure(
                        "native H2 PING requires eight payload bytes",
                        NATIVE_H2_ERROR_FRAME_SIZE
                    )
                }
                if ((frame.flags & UInt8(0x1)) == UInt8(0)) {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(UInt8(0x6), UInt8(0x1), 0, frame.payload)
                    )
                }
                continue
            }
            if (frame.frameType == UInt8(0x5)) {
                nativeH2ProtocolFailure("native H2 received an invalid connection frame sequence")
            }
            // RFC 9113 requires unknown extension frame types to be ignored.
            continue
        }
    } catch (e: NativeH2ProtocolException) {
        nativeH2WriteFrame(
            socket,
            NativeH2Frame(
                UInt8(0x7),
                UInt8(0),
                0,
                nativeH2GoAwayPayload(lastAcceptedStreamId, e.errorCode)
            )
        )
        throw e
    } finally {
        for ((_streamId, pending) in handlers) {
            pending.failResponseCommits("native H2 connection closed during live response commit")
            pending.future.cancel()
        }
        for ((_streamId, stream) in outbound) {
            stream.close()
        }
        socket.updateReadTimeout(originalReadTimeout)
        if (let Some(tcp) <- (socket as NativeH2TcpTransport)) {
            tcp.settleTerminalWrite()
        }
    }
}

func nativeH2ProtocolFailure(message: String): Nothing {
    throw NativeH2ProtocolException(NATIVE_H2_ERROR_PROTOCOL, message)
}

func nativeH2ProtocolFailure(message: String, errorCode: Int64): Nothing {
    throw NativeH2ProtocolException(errorCode, message)
}

func nativeH2RequestFailure(message: String): Nothing {
    throw NativeH2RequestException(message)
}

func nativeH2RequestHeaderBlockFragment(frame: NativeH2Frame): Array<UInt8> {
    let padded = (frame.flags & UInt8(0x8)) != UInt8(0)
    let prioritized = (frame.flags & UInt8(0x20)) != UInt8(0)
    if (!padded && !prioritized) {
        return frame.payload
    }

    var cursor: Int64 = 0
    var paddingLength: Int64 = 0
    if (padded) {
        if (frame.payload.size < 1) {
            nativeH2ProtocolFailure("native H2 padded HEADERS is missing pad length")
        }
        paddingLength = Int64(frame.payload[0])
        cursor = 1
    }
    if (prioritized) {
        if (frame.payload.size - cursor < 5) {
            nativeH2ProtocolFailure("native H2 priority HEADERS prefix is truncated")
        }
        let dependency =
            ((Int64(frame.payload[cursor]) & 0x7f) << 24) +
            (Int64(frame.payload[cursor + 1]) << 16) +
            (Int64(frame.payload[cursor + 2]) << 8) +
            Int64(frame.payload[cursor + 3])
        if (dependency == frame.streamId) {
            nativeH2ProtocolFailure("native H2 priority HEADERS cannot depend on itself")
        }
        cursor += 5
    }

    let end = frame.payload.size - paddingLength
    if (end < cursor) {
        nativeH2ProtocolFailure("native H2 HEADERS padding exceeds payload")
    }
    nativeH2Slice(frame.payload, cursor, end)
}

func nativeH2RequestDataField(frame: NativeH2Frame): Array<UInt8> {
    if ((frame.flags & UInt8(0x8)) == UInt8(0)) {
        return frame.payload
    }
    if (frame.payload.size < 1) {
        nativeH2ProtocolFailure("native H2 padded DATA is missing pad length")
    }
    let paddingLength = Int64(frame.payload[0])
    let end = frame.payload.size - paddingLength
    if (end < 1) {
        nativeH2ProtocolFailure("native H2 DATA padding exceeds payload")
    }
    nativeH2Slice(frame.payload, 1, end)
}

func nativeH2ResetReferencesIdleStream(streamId: Int64, lastOpenedStreamId: Int64): Bool {
    streamId > lastOpenedStreamId || (streamId & 1) == 0
}

func nativeH2ValidatePriorityFrame(frame: NativeH2Frame): Unit {
    if (frame.streamId <= 0) {
        nativeH2ProtocolFailure("native H2 PRIORITY requires a stream")
    }
    if (frame.payload.size != 5) {
        nativeH2ProtocolFailure(
            "native H2 PRIORITY requires a five-byte payload",
            NATIVE_H2_ERROR_FRAME_SIZE
        )
    }
    let dependency =
        ((Int64(frame.payload[0]) & 0x7f) << 24) +
        (Int64(frame.payload[1]) << 16) +
        (Int64(frame.payload[2]) << 8) +
        Int64(frame.payload[3])
    if (dependency == frame.streamId) {
        nativeH2ProtocolFailure("native H2 PRIORITY cannot depend on itself")
    }
}

func nativeH2ServerSettingsPayload(): Array<UInt8> {
    [
        UInt8(0), UInt8(0x3),
        UInt8(0), UInt8(0), UInt8(0), UInt8(NATIVE_H2_MAX_CONCURRENT_STREAMS)
    ]
}

func nativeH2CoordinatorPollTimeout(originalReadTimeout: ?Duration): Duration {
    match (originalReadTimeout) {
        case Some(timeout) =>
            if (timeout < NATIVE_H2_HANDLER_POLL_INTERVAL) {
                timeout
            } else {
                NATIVE_H2_HANDLER_POLL_INTERVAL
            }
        case None => NATIVE_H2_HANDLER_POLL_INTERVAL
    }
}

func nativeH2GoAwayPayload(lastStreamId: Int64, errorCode: Int64): Array<UInt8> {
    let payload = Array<UInt8>(8, repeat: 0)
    payload[0] = UInt8((lastStreamId >> 24) & 0x7f)
    payload[1] = UInt8((lastStreamId >> 16) & 0xff)
    payload[2] = UInt8((lastStreamId >> 8) & 0xff)
    payload[3] = UInt8(lastStreamId & 0xff)
    payload[4] = UInt8((errorCode >> 24) & 0xff)
    payload[5] = UInt8((errorCode >> 16) & 0xff)
    payload[6] = UInt8((errorCode >> 8) & 0xff)
    payload[7] = UInt8(errorCode & 0xff)
    payload
}

func nativeH2DecodeRequestHeadOrReset(
    socket: NativeH2DuplexTransport,
    decoder: NativeH2HpackDecoderState,
    streamId: Int64,
    payload: Array<UInt8>
): ?NativeH2DecodedRequestHead {
    try {
        Some(decoder.decodeRequestHead(payload))
    } catch (_: NativeH2RequestException) {
        nativeH2WriteFrame(
            socket,
            NativeH2Frame(
                UInt8(0x3), UInt8(0), streamId,
                nativeH2ErrorCodePayload(NATIVE_H2_ERROR_PROTOCOL)
            )
        )
        None
    }
}

func nativeH2CompleteInboundStream(
    socket: NativeH2DuplexTransport,
    streams: HashMap<Int64, NativeH2InboundStream>,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    stream: NativeH2InboundStream,
    handler: NativeH2SingleStreamHandler,
    liveHandler: ?NativeH2LiveSingleStreamHandler
): Unit {
    if (!stream.contentLengthMatches()) {
        nativeH2WriteFrame(
            socket,
            NativeH2Frame(
                UInt8(0x3), UInt8(0), stream.streamId,
                nativeH2ErrorCodePayload(NATIVE_H2_ERROR_PROTOCOL)
            )
        )
        let _ = streams.remove(stream.streamId)
        return
    }
    let request = stream.request()
    let responseHeadCommit: ?NativeH2ResponseHeadCommit = if (liveHandler.isSome()) {
        Some(NativeH2ResponseHeadCommit())
    } else {
        None
    }
    let responseDataCommit: ?NativeH2ResponseDataCommit = if (liveHandler.isSome()) {
        Some(NativeH2ResponseDataCommit())
    } else {
        None
    }
    let future = spawn {
        if (let Some(live) <- liveHandler) {
            live(
                request,
                responseHeadCommit ??
                    throw Exception("native H2 live response head state is missing"),
                responseDataCommit ??
                    throw Exception("native H2 live response DATA state is missing")
            )
        } else {
            handler(request)
        }
    }
    handlers.add(
        stream.streamId,
        NativeH2PendingHandler(
            future,
            request.method,
            stream.sendWindow,
            responseHeadCommit: responseHeadCommit,
            responseDataCommit: responseDataCommit
        )
    )
    let _ = streams.remove(stream.streamId)
}

func nativeH2HarvestCommittedResponseHeads(
    socket: NativeH2DuplexTransport,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    peerSettings: NativeH2PeerSettings,
    hpackEncoder: NativeH2HpackEncoderState
): Unit {
    for ((streamId, pending) in handlers) {
        if (let Some(commit) <- pending.responseHeadCommit) {
            if (let Some(head) <- commit.pendingHead()) {
                let bodyForbidden = nativeH2ResponseBodyForbidden(
                    pending.requestMethod,
                    head.status
                )
                try {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x1),
                            if (bodyForbidden) { UInt8(0x5) } else { UInt8(0x4) },
                            streamId,
                            nativeH2EncodeResponseHead(
                                head.status,
                                head.headers,
                                peerSettings.maxHeaderListSize,
                                hpackEncoder
                            )
                        )
                    )
                    commit.markWritten()
                    if (bodyForbidden) {
                        pending.failResponseCommits(
                            "native H2 response body is forbidden after committed HEADERS"
                        )
                    }
                } catch (e: Exception) {
                    commit.markFailed(e.message)
                    throw e
                }
            }
        }
    }
}

func nativeH2HarvestCommittedResponseData(
    socket: NativeH2DuplexTransport,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    initialConnectionWindow: Int64,
    maxFramePayload: Int64
): Int64 {
    var connectionWindow = initialConnectionWindow
    var progressed = true
    while (progressed && connectionWindow > 0) {
        progressed = false
        for ((streamId, pending) in handlers) {
            let headWritten = if (let Some(commit) <- pending.responseHeadCommit) {
                commit.written()
            } else {
                false
            }
            if (!headWritten || pending.sendWindow <= 0 || connectionWindow <= 0) {
                continue
            }
            if (let Some(commit) <- pending.responseDataCommit) {
                if (let Some(data) <- commit.pendingData()) {
                    let count = min(
                        min(data.remaining(), maxFramePayload),
                        min(pending.sendWindow, connectionWindow)
                    )
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x0), UInt8(0), streamId, data.payload(count)
                        )
                    )
                    data.advance(count)
                    pending.sendWindow -= count
                    connectionWindow -= count
                    progressed = true
                    if (data.completed()) {
                        data.markWritten()
                    }
                }
            }
        }
    }
    connectionWindow
}

func nativeH2HarvestCommittedResponseEnds(
    socket: NativeH2DuplexTransport,
    handlers: HashMap<Int64, NativeH2PendingHandler>
): Unit {
    for ((streamId, pending) in handlers) {
        let headWritten = if (let Some(commit) <- pending.responseHeadCommit) {
            commit.written()
        } else {
            false
        }
        if (!headWritten) {
            continue
        }
        if (let Some(commit) <- pending.responseDataCommit) {
            if (commit.pendingEnd()) {
                try {
                    nativeH2WriteFrame(
                        socket,
                        NativeH2Frame(
                            UInt8(0x0), UInt8(0x1), streamId, Array<UInt8>()
                        )
                    )
                    commit.markEndWritten()
                } catch (e: Exception) {
                    commit.markFailed(e.message)
                    throw e
                }
            }
        }
    }
}

func nativeH2HarvestCompletedHandlers(
    socket: NativeH2DuplexTransport,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    outbound: HashMap<Int64, NativeH2OutboundStream>,
    peerSettings: NativeH2PeerSettings,
    hpackEncoder: NativeH2HpackEncoderState
): Unit {
    let completed = ArrayList<Int64>()
    for ((streamId, pending) in handlers) {
        if (let Some(response) <- pending.future.tryGet()) {
            let responseEndedAlready = if (let Some(commit) <-
                pending.responseDataCommit) { commit.endWritten() } else { false }
            if (responseEndedAlready) {
                nativeH2CloseResponseStream(response.bodyStream)
                completed.add(streamId)
                continue
            }
            let bodyForbidden = nativeH2ResponseBodyForbidden(
                pending.requestMethod,
                response.status
            )
            let responseHeadAlreadyWritten = if (let Some(commit) <-
                pending.responseHeadCommit) { commit.written() } else { false }
            if (!responseHeadAlreadyWritten) {
                nativeH2WriteFrame(
                    socket,
                    NativeH2Frame(
                        UInt8(0x1),
                        if (bodyForbidden) { UInt8(0x5) } else { UInt8(0x4) },
                        streamId,
                        nativeH2EncodeResponseHead(
                            response.status, response.headers,
                            peerSettings.maxHeaderListSize,
                            hpackEncoder
                        )
                    )
                )
            }
            if (!bodyForbidden) {
                outbound.add(
                    streamId,
                    NativeH2OutboundStream(
                        streamId,
                        response.body,
                        response.bodyStream,
                        pending.sendWindow
                    )
                )
            } else {
                nativeH2CloseResponseStream(response.bodyStream)
            }
            completed.add(streamId)
        }
    }
    for (streamId in completed) {
        let _ = handlers.remove(streamId)
    }
}

func nativeH2ResponseBodyForbidden(method: String, status: UInt16): Bool {
    method.toAsciiUpper() == "HEAD" || status == UInt16(204) || status == UInt16(304)
}

func nativeH2FlushOutbound(
    socket: NativeH2DuplexTransport,
    outbound: HashMap<Int64, NativeH2OutboundStream>,
    initialConnectionWindow: Int64,
    maxFramePayload: Int64
): Int64 {
    var connectionWindow = initialConnectionWindow
    var progressed = true
    while (progressed && outbound.size > 0) {
        progressed = false
        let completed = ArrayList<Int64>()
        for ((_streamId, stream) in outbound) {
            if (stream.completed()) {
                nativeH2WriteFrame(
                    socket,
                    NativeH2Frame(UInt8(0x0), UInt8(0x1), stream.streamId, Array<UInt8>())
                )
                stream.close()
                completed.add(stream.streamId)
                progressed = true
                continue
            }
            if (stream.sendWindow <= 0 || connectionWindow <= 0) {
                continue
            }
            stream.ensureAvailable(maxFramePayload)
            if (stream.completed()) {
                nativeH2WriteFrame(
                    socket,
                    NativeH2Frame(UInt8(0x0), UInt8(0x1), stream.streamId, Array<UInt8>())
                )
                stream.close()
                completed.add(stream.streamId)
                progressed = true
                continue
            }
            let count = min(
                min(stream.remainingBuffered(), maxFramePayload),
                min(stream.sendWindow, connectionWindow)
            )
            let flags = if (stream.canEndWithPayload(count)) {
                UInt8(0x1)
            } else {
                UInt8(0)
            }
            nativeH2WriteFrame(
                socket,
                NativeH2Frame(
                    UInt8(0x0),
                    flags,
                    stream.streamId,
                    stream.payload(count)
                )
            )
            stream.advance(count)
            stream.sendWindow -= count
            connectionWindow -= count
            progressed = true
            if (stream.completed()) {
                stream.close()
                completed.add(stream.streamId)
            }
        }
        for (streamId in completed) {
            let _ = outbound.remove(streamId)
        }
    }
    connectionWindow
}

func nativeH2DecodeWindowUpdate(frame: NativeH2Frame): Int64 {
    if (frame.payload.size != 4) {
        nativeH2ProtocolFailure(
            "native H2 WINDOW_UPDATE payload must be four bytes",
            NATIVE_H2_ERROR_FRAME_SIZE
        )
    }
    let increment =
        ((Int64(frame.payload[0]) & 0x7f) << 24) +
        (Int64(frame.payload[1]) << 16) +
        (Int64(frame.payload[2]) << 8) +
        Int64(frame.payload[3])
    if (increment == 0) {
        nativeH2ProtocolFailure(
            "native H2 WINDOW_UPDATE increment must be non-zero",
            NATIVE_H2_ERROR_FLOW_CONTROL
        )
    }
    increment
}

func nativeH2WindowUpdateReferencesClosedClientStream(
    streamId: Int64,
    lastOpenedStreamId: Int64
): Bool {
    streamId > 0 && streamId <= lastOpenedStreamId && (streamId & 1) == 1
}

func nativeH2ReplenishConsumedRequestData(
    socket: NativeH2DuplexTransport,
    streamId: Int64,
    consumed: Int64,
    endStream: Bool
): Unit {
    if (consumed <= 0) {
        return
    }
    nativeH2WriteFrame(socket, nativeH2WindowUpdateFrame(0, consumed))
    if (!endStream) {
        nativeH2WriteFrame(socket, nativeH2WindowUpdateFrame(streamId, consumed))
    }
}

func nativeH2ReplenishDiscardedRequestData(
    socket: NativeH2DuplexTransport,
    discarded: Int64
): Unit {
    if (discarded > 0) {
        nativeH2WriteFrame(socket, nativeH2WindowUpdateFrame(0, discarded))
    }
}

func nativeH2WindowUpdateFrame(streamId: Int64, increment: Int64): NativeH2Frame {
    let payload = Array<UInt8>(4, repeat: 0)
    payload[0] = UInt8((increment >> 24) & 0x7f)
    payload[1] = UInt8((increment >> 16) & 0xff)
    payload[2] = UInt8((increment >> 8) & 0xff)
    payload[3] = UInt8(increment & 0xff)
    NativeH2Frame(UInt8(0x8), UInt8(0), streamId, payload)
}

func nativeH2IncreaseFlowWindow(current: Int64, increment: Int64, scope: String): Int64 {
    if (current > NATIVE_H2_MAX_FLOW_WINDOW - increment) {
        nativeH2ProtocolFailure(
            "native H2 ${scope} flow window overflow",
            NATIVE_H2_ERROR_FLOW_CONTROL
        )
    }
    current + increment
}

func nativeH2FlowWindowWouldOverflow(current: Int64, increment: Int64): Bool {
    current > NATIVE_H2_MAX_FLOW_WINDOW - increment
}

func nativeH2ResetStreamForFlowError(
    socket: NativeH2DuplexTransport,
    streamId: Int64,
    streams: HashMap<Int64, NativeH2InboundStream>,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    outbound: HashMap<Int64, NativeH2OutboundStream>
): Unit {
    nativeH2WriteFrame(
        socket,
        NativeH2Frame(
            UInt8(0x3), UInt8(0), streamId,
            nativeH2ErrorCodePayload(NATIVE_H2_ERROR_FLOW_CONTROL)
        )
    )
    let _ = streams.remove(streamId)
    if (let Some(pending) <- handlers.remove(streamId)) {
        pending.failResponseCommits(
            "native H2 flow-control reset occurred during live response commit"
        )
        pending.future.cancel()
    }
    if (let Some(stream) <- outbound.remove(streamId)) {
        stream.close()
    }
}

func nativeH2CloseResponseStream(stream: ?InputStream): Unit {
    if (let Some(value) <- stream) {
        match (value) {
            case resource: Resource => resource.close()
            case _ => ()
        }
    }
}

func nativeH2ErrorCodePayload(errorCode: Int64): Array<UInt8> {
    [
        UInt8((errorCode >> 24) & 0xff),
        UInt8((errorCode >> 16) & 0xff),
        UInt8((errorCode >> 8) & 0xff),
        UInt8(errorCode & 0xff)
    ]
}

func nativeH2HandleSettingsFrame(
    socket: NativeH2DuplexTransport,
    frame: NativeH2Frame,
    peerSettings: NativeH2PeerSettings,
    streams: HashMap<Int64, NativeH2InboundStream>,
    handlers: HashMap<Int64, NativeH2PendingHandler>,
    outbound: HashMap<Int64, NativeH2OutboundStream>,
    hpackEncoder: NativeH2HpackEncoderState
): Unit {
    if (frame.streamId != 0) {
        nativeH2ProtocolFailure("native H2 SETTINGS must use stream 0")
    }
    if ((frame.flags & UInt8(0x1)) != UInt8(0)) {
        if (frame.payload.size != 0) {
            nativeH2ProtocolFailure(
                "native H2 SETTINGS ACK must have an empty payload",
                NATIVE_H2_ERROR_FRAME_SIZE
            )
        }
        return
    }
    let previousHeaderTableSize = peerSettings.headerTableSize
    let windowDeltas = peerSettings.apply(frame.payload)
    if (peerSettings.headerTableSize != previousHeaderTableSize) {
        hpackEncoder.updatePeerMaxSize(peerSettings.headerTableSize)
    }
    for (delta in windowDeltas) {
        for ((_streamId, stream) in streams) {
            stream.sendWindow = nativeH2AdjustedSendWindow(stream.sendWindow, delta)
        }
        for ((_streamId, pending) in handlers) {
            pending.sendWindow = nativeH2AdjustedSendWindow(pending.sendWindow, delta)
        }
        for ((_streamId, stream) in outbound) {
            stream.sendWindow = nativeH2AdjustedSendWindow(stream.sendWindow, delta)
        }
    }
    nativeH2WriteFrame(socket, NativeH2Frame(UInt8(0x4), UInt8(0x1), 0, Array<UInt8>()))
}

func nativeH2ReadFrame(socket: NativeH2DuplexTransport): NativeH2Frame {
    match (nativeH2ReadFrameOrEof(socket)) {
        case Some(frame) => frame
        case None => throw Exception("native H2 socket closed before the next frame")
    }
}

func nativeH2ReadFrame(socket: TcpSocket): NativeH2Frame {
    nativeH2ReadFrame(NativeH2TcpTransport(socket))
}

func nativeH2ReadFrameOrEof(socket: NativeH2DuplexTransport): ?NativeH2Frame {
    let header = Array<UInt8>(9, repeat: 0)
    var offset: Int64 = 0
    while (offset < header.size) {
        let chunk = Array<UInt8>(header.size - offset, repeat: 0)
        let count = socket.read(chunk)
        if (count <= 0) {
            if (offset == 0) {
                return None
            }
            throw Exception("native H2 socket closed during a frame header")
        }
        var i: Int64 = 0
        while (i < count) {
            header[offset + i] = chunk[i]
            i += 1
        }
        offset += count
    }
    let payloadLength =
        (Int64(header[0]) << 16) + (Int64(header[1]) << 8) + Int64(header[2])
    if (payloadLength > NATIVE_H2_DEFAULT_MAX_FRAME_PAYLOAD) {
        throw Exception("native H2 frame payload exceeds the default 16 KiB limit")
    }
    let streamId =
        ((Int64(header[5]) & 0x7f) << 24) +
        (Int64(header[6]) << 16) +
        (Int64(header[7]) << 8) +
        Int64(header[8])
    Some(NativeH2Frame(
        header[3],
        header[4],
        streamId,
        nativeH2ReadExactly(socket, payloadLength)
    ))
}

func nativeH2ReadFrameOrEof(socket: TcpSocket): ?NativeH2Frame {
    nativeH2ReadFrameOrEof(NativeH2TcpTransport(socket))
}

func nativeH2WriteFrame(socket: NativeH2DuplexTransport, frame: NativeH2Frame): Unit {
    let length = frame.payload.size
    if (length > NATIVE_H2_DEFAULT_MAX_FRAME_PAYLOAD) {
        throw Exception("native H2 response frame exceeds the default 16 KiB limit")
    }
    let wire = Array<UInt8>(9 + length, repeat: 0)
    wire[0] = UInt8((length >> 16) & 0xff)
    wire[1] = UInt8((length >> 8) & 0xff)
    wire[2] = UInt8(length & 0xff)
    wire[3] = frame.frameType
    wire[4] = frame.flags
    wire[5] = UInt8((frame.streamId >> 24) & 0x7f)
    wire[6] = UInt8((frame.streamId >> 16) & 0xff)
    wire[7] = UInt8((frame.streamId >> 8) & 0xff)
    wire[8] = UInt8(frame.streamId & 0xff)
    var i: Int64 = 0
    while (i < length) {
        wire[9 + i] = frame.payload[i]
        i += 1
    }
    socket.write(wire)
}

func nativeH2WriteFrame(socket: TcpSocket, frame: NativeH2Frame): Unit {
    nativeH2WriteFrame(NativeH2TcpTransport(socket), frame)
}

func nativeH2ReadExactly(
    socket: NativeH2DuplexTransport,
    length: Int64
): Array<UInt8> {
    let out = Array<UInt8>(length, repeat: 0)
    var offset: Int64 = 0
    while (offset < length) {
        let remaining = length - offset
        let chunk = Array<UInt8>(remaining, repeat: 0)
        let n = socket.read(chunk)
        if (n <= 0) {
            throw Exception("native H2 socket closed before bounded read completed")
        }
        var i: Int64 = 0
        while (i < n) {
            out[offset + i] = chunk[i]
            i += 1
        }
        offset += n
    }
    out
}

func nativeH2ReadExactly(socket: TcpSocket, length: Int64): Array<UInt8> {
    nativeH2ReadExactly(NativeH2TcpTransport(socket), length)
}

func nativeH2EncodeStatus(status: UInt16): Array<UInt8> {
    match (status) {
        case 200 => [UInt8(0x88)]
        case 204 => [UInt8(0x89)]
        case 206 => [UInt8(0x8a)]
        case 304 => [UInt8(0x8b)]
        case 400 => [UInt8(0x8c)]
        case 404 => [UInt8(0x8d)]
        case 500 => [UInt8(0x8e)]
        case _ =>
            let numeric = Int64(status)
            if (numeric < 200 || numeric > 999) {
                throw Exception("native H2 first-slice response status must be between 200 and 999")
            }
            let out = ArrayList<UInt8>()
            nativeH2HpackAppendInteger(out, 8, 4, UInt8(0))
            nativeH2HpackAppendString(out, status.toString(), true)
            out.toArray()
    }
}

func nativeH2EncodeResponseHead(
    status: UInt16,
    headers: Array<NativeH2Header>
): Array<UInt8> {
    nativeH2EncodeResponseHead(
        status,
        headers,
        None,
        NativeH2HpackEncoderState()
    )
}

func nativeH2EncodeResponseHead(
    status: UInt16,
    headers: Array<NativeH2Header>,
    maxHeaderListSize: ?Int64
): Array<UInt8> {
    nativeH2EncodeResponseHead(
        status,
        headers,
        maxHeaderListSize,
        NativeH2HpackEncoderState()
    )
}

func nativeH2EncodeResponseHead(
    status: UInt16,
    headers: Array<NativeH2Header>,
    maxHeaderListSize: ?Int64,
    hpackEncoder: NativeH2HpackEncoderState
): Array<UInt8> {
    let out = ArrayList<UInt8>()
    var headerListSize: Int64 = 42
    nativeH2RequirePeerHeaderListCapacity(headerListSize, maxHeaderListSize)
    hpackEncoder.beginHeaderBlock(out)
    nativeH2AppendBytes(out, nativeH2EncodeStatus(status))
    for (header in headers) {
        let name = header.name
        nativeH2ValidateHeaderName(name, false, true)
        nativeH2ValidateHeaderValue(header.value)
        if (name == "connection" || name == "keep-alive" || name == "proxy-connection" ||
            name == "transfer-encoding" || name == "upgrade" || name == "te") {
            continue
        }
        let nameBytes = name.toArray()
        if (nameBytes.size == 0) {
            throw Exception("native H2 application response header name cannot be empty")
        }
        if (nameBytes[0] == UInt8(0x3a)) {
            throw Exception("native H2 application response headers cannot add pseudo-headers")
        }
        headerListSize += nameBytes.size + header.value.toArray().size + 32
        nativeH2RequirePeerHeaderListCapacity(headerListSize, maxHeaderListSize)
        hpackEncoder.appendField(out, name, header.value)
        if (out.size > 65536) {
            throw Exception("native H2 response header block exceeds 64 KiB")
        }
    }
    out.toArray()
}

func nativeH2RequirePeerHeaderListCapacity(
    headerListSize: Int64,
    maxHeaderListSize: ?Int64
): Unit {
    if (let Some(limit) <- maxHeaderListSize) {
        if (headerListSize > limit) {
            throw Exception(
                "native H2 response header list exceeds peer SETTINGS_MAX_HEADER_LIST_SIZE"
            )
        }
    }
}

func nativeH2AppendBytes(out: ArrayList<UInt8>, input: Array<UInt8>): Unit {
    for (value in input) {
        out.add(value)
    }
}

func nativeH2Slice(input: Array<UInt8>, start: Int64, end: Int64): Array<UInt8> {
    let out = Array<UInt8>(end - start, repeat: 0)
    var i: Int64 = 0
    while (start + i < end) {
        out[i] = input[start + i]
        i += 1
    }
    out
}

func nativeH2Clone(input: Array<UInt8>): Array<UInt8> {
    nativeH2Slice(input, 0, input.size)
}

func nativeH2CloneHeaders(input: Array<NativeH2Header>): Array<NativeH2Header> {
    let out = ArrayList<NativeH2Header>()
    for (header in input) {
        out.add(NativeH2Header(header.name, header.value))
    }
    out.toArray()
}

func nativeH2BytesEqual(left: Array<UInt8>, right: Array<UInt8>): Bool {
    if (left.size != right.size) {
        return false
    }
    var i: Int64 = 0
    while (i < left.size) {
        if (left[i] != right[i]) {
            return false
        }
        i += 1
    }
    true
}
