package ignite.client

/// Request-scoped redirect policy for the ordinary Native H1 client path.
/// Defaults preserve the existing behavior when explicitly supplied.
public class ClientRedirectPolicy {
    public let follow: Bool
    public let maxHops: Int64
    public let allowCrossOrigin: Bool

    public init(
        follow!: Bool = true,
        maxHops!: Int64 = 10,
        allowCrossOrigin!: Bool = true
    ) {
        if (maxHops < 0) {
            throw IllegalArgumentException("client redirect maxHops must not be negative")
        }
        this.follow = follow
        this.maxHops = maxHops
        this.allowCrossOrigin = allowCrossOrigin
    }

    public func copy(): ClientRedirectPolicy {
        ClientRedirectPolicy(
            follow: follow,
            maxHops: maxHops,
            allowCrossOrigin: allowCrossOrigin
        )
    }
}

/// Raised after an explicit redirect policy refuses to dispatch or follow.
public class ClientRedirectPolicyException <: Exception {
    public let currentUrl: String
    public let location: String
    public let redirectsFollowed: Int64
    public let status: UInt16
    public let phase: String
    public let causeCode: String

    public init(
        currentUrl: String,
        location: String,
        redirectsFollowed: Int64,
        status: UInt16,
        phase: String,
        causeCode: String,
        reason: String
    ) {
        super("client redirect policy rejected [${causeCode}]: ${reason}")
        this.currentUrl = currentUrl
        this.location = location
        this.redirectsFollowed = redirectsFollowed
        this.status = status
        this.phase = phase
        this.causeCode = causeCode
    }
}

func rejectClientRedirectResponse(
    response: ClientResponse,
    currentUrl: String,
    location: String,
    redirectsFollowed: Int64,
    causeCode: String,
    reason: String
): Unit {
    let status = response.status
    try {
        response.discard()
    } catch (_: Exception) {}
    throw ClientRedirectPolicyException(
        currentUrl,
        location,
        redirectsFollowed,
        status,
        "redirect_policy",
        causeCode,
        reason
    )
}

func validateClientRedirectPolicySelection(
    configured: Bool,
    selectedBackend: String,
    currentUrl: String
): Unit {
    if (configured && selectedBackend != NATIVE_H1_CLIENT_BACKEND) {
        throw ClientRedirectPolicyException(
            currentUrl,
            "",
            0,
            UInt16(0),
            "request_prepare",
            "redirect_backend_unsupported",
            "explicit redirect policy currently requires the Native H1 backend"
        )
    }
}
