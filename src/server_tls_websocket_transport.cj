package ignite

import ignite.transport.NativeByteTransport
import jinguissl.live.{
    ContractTlsAlertDescription,
    ContractTlsRecordChannel,
    ContractTlsRecordContentType,
    contractTlsDecodeAlertPayload
}
import std.net.TcpSocket

let SERVER_TLS_WEBSOCKET_APPLICATION_FRAGMENT: Int64 = 16383

/// Presents one accepted Native TLS H1 session as plaintext WebSocket bytes.
///
/// The server shell owns the accepted socket. This adapter preserves TLS
/// record sequencing, buffers plaintext across WebSocket-sized reads and
/// settles close-notify when the WebSocket lifecycle closes the connection.
class SocketServerEngineShellTlsWebSocketTransport <: NativeByteTransport {
    let socket: TcpSocket
    let channel: ContractTlsRecordChannel
    var pendingPlaintext: Array<Byte> = []
    var pendingOffset: Int64 = 0
    var closed: Bool = false

    init(socket: TcpSocket, channel: ContractTlsRecordChannel) {
        this.socket = socket
        this.channel = channel
    }

    public override func read(outBuf: Array<Byte>): Int64 {
        if (closed || outBuf.size == 0) {
            return 0
        }
        while (pendingOffset >= pendingPlaintext.size) {
            let opened = channel.open(readSocketServerEngineShellTlsRecord(socket))
            if (opened.contentType == ContractTlsRecordContentType.Alert) {
                let alert = contractTlsDecodeAlertPayload(opened.fragment)
                if (alert.description == ContractTlsAlertDescription.AlertCloseNotify) {
                    settlePeerCloseNotify()
                    return 0
                }
                throw Exception(
                    "native TLS WebSocket peer alert: " + alert.description.toString()
                )
            }
            if (opened.contentType != ContractTlsRecordContentType.ApplicationData) {
                throw Exception(
                    "native TLS WebSocket expected application data, got " +
                        opened.contentType.toString()
                )
            }
            pendingPlaintext = opened.fragment
            pendingOffset = 0
            if (pendingPlaintext.size == 0) {
                continue
            }
        }
        let remaining = pendingPlaintext.size - pendingOffset
        let count = if (remaining < outBuf.size) { remaining } else { outBuf.size }
        var i: Int64 = 0
        while (i < count) {
            outBuf[i] = pendingPlaintext[pendingOffset + i]
            i += 1
        }
        pendingOffset += count
        if (pendingOffset >= pendingPlaintext.size) {
            pendingPlaintext = []
            pendingOffset = 0
        }
        count
    }

    public override func write(data: Array<Byte>): Unit {
        if (closed) {
            throw Exception("native TLS WebSocket transport is closed")
        }
        if (data.size == 0) {
            return
        }
        let records = channel.sealFragments(
            ContractTlsRecordContentType.ApplicationData,
            data,
            maxFragmentLen: SERVER_TLS_WEBSOCKET_APPLICATION_FRAGMENT
        )
        for (record in records) {
            socket.write(serverEngineByteToUInt8Array(record))
        }
    }

    public override func close(): Unit {
        if (closed) {
            return
        }
        closed = true
        try {
            socket.write(serverEngineByteToUInt8Array(channel.sendCloseNotify()))
        } catch (_: Exception) {}
        if (!socket.isClosed()) {
            socket.close()
        }
    }

    public override func isClosed(): Bool {
        closed || socket.isClosed()
    }

    func settlePeerCloseNotify(): Unit {
        if (closed) {
            return
        }
        closed = true
        try {
            socket.write(serverEngineByteToUInt8Array(channel.sendCloseNotify()))
        } catch (_: Exception) {}
        try {
            if (!socket.isClosed()) {
                socket.close()
            }
        } catch (_: Exception) {}
    }
}
