package ignite.native_h2

import jinguissl.live.{
    ContractTls13ApplicationKeyMaterial,
    ContractTlsAlertDescription,
    ContractTlsAlertLevel,
    ContractTlsRecordChannel,
    ContractTlsRecordContentType,
    contractTls13CreateClientRecordChannel,
    contractTls13CreateServerRecordChannel,
    contractTlsEncodeAlertPayload
}

@Test
public class NativeH2TlsServerTransportInternalTestSuite {
    @TestCase
    public func testConnectionProtocolFailureIsContained(): Unit {
        var returned = false
        containNativeTlsH2ConnectionProtocolFailure({ =>
            throw NativeH2ProtocolException(
                NATIVE_H2_ERROR_PROTOCOL,
                "invalid peer preface"
            )
        })
        returned = true

        @Assert(returned, true)
    }

    @TestCase
    public func testNonProtocolFailureRemainsLoud(): Unit {
        var message = ""
        try {
            containNativeTlsH2ConnectionProtocolFailure({ =>
                throw Exception("programming failure")
            })
        } catch (e: Exception) {
            message = e.message
        }

        @Assert(message, "programming failure")
    }

    @TestCase
    public func testApplicationDataRecordRemainsReadable(): Unit {
        let channels = nativeH2TlsServerTransportTestChannels()
        let encoded = channels.client.sealApplicationData("preface".toArray())
        let opened = openNativeH2JinguiServerRecord(
            channels.server,
            nativeH2TlsToUInt8Array(encoded)
        )

        match (opened) {
            case Some(value) => @Assert(String.fromUtf8(value), "preface")
            case None => @Fail("application data must not become connection EOF")
        }
    }

    @TestCase
    public func testCloseNotifyBecomesPerConnectionEof(): Unit {
        let channels = nativeH2TlsServerTransportTestChannels()
        let opened = openNativeH2JinguiServerRecord(
            channels.server,
            nativeH2TlsToUInt8Array(channels.client.sendCloseNotify())
        )

        match (opened) {
            case Some(_) => @Fail("close_notify must become connection EOF")
            case None => @Assert(true, true)
        }
    }

    @TestCase
    public func testNonCloseAlertRemainsLoud(): Unit {
        let channels = nativeH2TlsServerTransportTestChannels()
        let encoded = channels.client.seal(
            ContractTlsRecordContentType.Alert,
            contractTlsEncodeAlertPayload(
                ContractTlsAlertLevel.AlertFatal,
                ContractTlsAlertDescription.AlertHandshakeFailure
            )
        )
        var message = ""
        try {
            let _ = openNativeH2JinguiServerRecord(
                channels.server,
                nativeH2TlsToUInt8Array(encoded)
            )
        } catch (e: Exception) {
            message = e.message
        }

        @Assert(message, "native H2 TLS peer alert: HANDSHAKE_FAILURE")
    }
}

class NativeH2TlsServerTransportTestChannels {
    let client: ContractTlsRecordChannel
    let server: ContractTlsRecordChannel

    init(
        client: ContractTlsRecordChannel,
        server: ContractTlsRecordChannel
    ) {
        this.client = client
        this.server = server
    }
}

func nativeH2TlsServerTransportTestChannels(): NativeH2TlsServerTransportTestChannels {
    let keyMaterial = ContractTls13ApplicationKeyMaterial(
        Array<Byte>(32, repeat: UInt8(0x11)),
        Array<Byte>(12, repeat: UInt8(0x22)),
        Array<Byte>(32, repeat: UInt8(0x33)),
        Array<Byte>(12, repeat: UInt8(0x44))
    )
    NativeH2TlsServerTransportTestChannels(
        contractTls13CreateClientRecordChannel(keyMaterial),
        contractTls13CreateServerRecordChannel(keyMaterial)
    )
}
