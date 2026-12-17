package ignite

// A complete socket read already owns its bytes. Parse it directly; only
// fragmented heads need the connection session's accumulating buffer.
func tryOpenSocketHttp11CompleteRead(bytes: Array<UInt8>): ?SocketHttp11SessionRequest {
    match (tryParseSocketHttp11RequestHead(bytes)) {
        case Some(head) =>
            let tail = sliceSocketHttp11SessionBytes(bytes, head.bodyOffset, bytes.size)
            Some(buildSocketHttp11SessionRequest(head, tail))
        case None => None
    }
}
