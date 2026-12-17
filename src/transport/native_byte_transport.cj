package ignite.transport

import std.net.TcpSocket
import std.time.MonoTime

/// Minimal byte transport shared by native HTTP clients.
///
/// Protocol code owns framing while the caller retains connect, timeout, and
/// close policy through the concrete transport.
public interface NativeByteTransport {
    func read(outBuf: Array<Byte>): Int64
    func write(data: Array<Byte>): Unit
    func close(): Unit
    func isClosed(): Bool
}

/// Optional timeout control used by multiplex protocols with stream deadlines.
public interface NativeReadTimeoutControl {
    func currentReadTimeout(): ?Duration
    func updateReadTimeout(value: ?Duration): Unit
}

public class TcpSocketByteTransport <: NativeByteTransport & NativeReadTimeoutControl {
    public let socket: TcpSocket

    public init(socket: TcpSocket) {
        this.socket = socket
    }

    public override func read(outBuf: Array<Byte>): Int64 {
        socket.read(outBuf)
    }

    public override func write(data: Array<Byte>): Unit {
        socket.write(data)
    }

    public override func close(): Unit {
        socket.close()
    }

    public override func isClosed(): Bool {
        socket.isClosed()
    }

    public override func currentReadTimeout(): ?Duration {
        socket.readTimeout
    }

    public override func updateReadTimeout(value: ?Duration): Unit {
        socket.readTimeout = value
    }
}

/// Bounded terminal read drain after the protocol has written its final frame.
/// Does not close the caller-owned socket or change its lasting timeout policy.
/// Windows can reset a connection with unread input and discard the final frame.
@When[os == "Windows"]
public func settleNativeTcpTerminalWrite(socket: TcpSocket): Unit {
    if (socket.isClosed()) { return }
    let original = socket.readTimeout
    let deadline = MonoTime.now() + Duration.millisecond * 100
    let buffer = Array<UInt8>(4096, repeat: 0)
    var remaining: Int64 = 65536
    try {
        while (remaining > 0 && MonoTime.now() < deadline) {
            socket.readTimeout = Some(deadline - MonoTime.now())
            let count = socket.read(buffer)
            if (count <= 0) { break }
            remaining -= count
        }
    } catch (_: Exception) {
        // Timeout, peer close, and reset all terminate this best-effort drain.
    } finally {
        try {
            if (!socket.isClosed()) { socket.readTimeout = original }
        } catch (_: Exception) {}
    }
}

@When[os != "Windows"]
public func settleNativeTcpTerminalWrite(socket: TcpSocket): Unit {}
