package ignite

// Bound the extra copy to small, complete responses. Streaming and partial
// known-length bodies continue through the ordinary writer lifecycle.
func tryCoalesceSocketHttp11BufferedResponse(
    writer: SocketHttp11ResponseWriterLifecycle,
    head: Array<UInt8>,
    body: Array<UInt8>
): ?Array<UInt8> {
    let plan = writer.plan
    if (plan.headerFraming != SocketHttp11ResponseHeaderFraming.ContentLength ||
        !plan.writesPayloadBody() || body.size != plan.declaredBodyBytes ||
        body.size == 0 || head.size > 4096 || body.size > 4096 - head.size) {
        return None
    }
    let bodyWire = writer.writeBodyChunkBorrowedForSocket(body)
    let _ = writer.finish()
    let wire = Array<UInt8>(head.size + bodyWire.size, repeat: 0)
    head.copyTo(wire, 0, 0, head.size)
    bodyWire.copyTo(wire, 0, head.size, bodyWire.size)
    Some(wire)
}
