package ignite.native_h2

import ignite.{App, ServerNativeTlsH2RuntimeHook, SocketServerEngineShell}

/// Builds the explicit Native TLS H2 runtime hook for SocketServerEngineShell.
public func nativeTlsH2RuntimeHook(): ServerNativeTlsH2RuntimeHook {
    buildNativeTlsH2RuntimeHook(None)
}

func buildNativeTlsH2RuntimeHook(
    control: ?NativeH2ConnectionControl
): ServerNativeTlsH2RuntimeHook {
    { socket, ready, app, remoteAddress =>
        if (ready.selectedAlpn.toAsciiLower() != "h2") {
            throw Exception("native TLS H2 runtime requires negotiated ALPN h2")
        }
        if (let Some(connectionControl) <- control) {
            connectionControl.connectionOpened()
        }
        try {
            containNativeTlsH2ConnectionProtocolFailure({ =>
                serveNativeH2AppTransportConnection(
                    NativeH2JinguiServerTransport(socket, ready),
                    app,
                    remoteAddress: remoteAddress,
                    control: control
                )
            })
        } finally {
            if (let Some(connectionControl) <- control) {
                connectionControl.connectionClosed()
            }
        }
    }
}

/// Ends an accepted H2 connection on a typed peer protocol failure without
/// allowing that connection-owned failure to terminate the shared listener.
func containNativeTlsH2ConnectionProtocolFailure(turn: () -> Unit): Unit {
    try {
        turn()
    } catch (_: NativeH2ProtocolException) {
        // The runtime emits GOAWAY when framing permits it. An invalid client
        // preface has no valid H2 connection on which a GOAWAY can be sent.
    }
}

/// Installs the preview Native TLS H2 path without changing HTTPS defaults.
public func useExperimentalNativeTlsH2SocketServerEngine(app: App): App {
    let connectionControl = NativeH2ConnectionControl()
    app.serverEngine(SocketServerEngineShell(
        selectionLabel: "manual-opt-in-native-tls-h2",
        nativeTlsH2RuntimeHook: Some(
            buildNativeTlsH2RuntimeHook(Some(connectionControl))
        ),
        acceptedConnectionShutdownDrainHook: Some({ =>
            let timeout = Duration.second * 5
            connectionControl.requestDrain(timeout: timeout)
            if (!connectionControl.awaitDrained(timeout: timeout)) {
                connectionControl.requestClose()
                let _ = connectionControl.awaitDrained(
                    timeout: Duration.millisecond * 100
                )
            }
        })
    ))
}
