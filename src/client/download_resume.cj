package ignite.client

import std.convert.*

/// Raised when an opt-in byte-range resume request receives a response that
/// cannot safely continue at the requested byte offset.
public class ClientDownloadResumeException <: Exception {
    public let expectedOffset: Int64
    public let status: UInt16
    public let contentRange: String
    public let phase: String = "response_validate"
    public let causeCode: String = "resume_response_invalid"

    public init(
        expectedOffset: Int64,
        status: UInt16,
        contentRange: String,
        reason: String
    ) {
        super("client download resume response invalid: ${reason}")
        this.expectedOffset = expectedOffset
        this.status = status
        this.contentRange = contentRange
    }
}

func validateClientDownloadResumeResponse(
    response: ClientResponse,
    expectedOffset: Int64
): Unit {
    let contentRangeValues = response.headerValues("content-range")
    let contentRange = if (contentRangeValues.size == 1) {
        contentRangeValues[0]
    } else {
        ""
    }
    if (response.status != UInt16(206)) {
        rejectClientDownloadResumeResponse(
            response,
            expectedOffset,
            contentRange,
            "expected status 206, got ${response.status}"
        )
    }
    if (contentRangeValues.size != 1) {
        rejectClientDownloadResumeResponse(
            response,
            expectedOffset,
            contentRange,
            "expected exactly one Content-Range field"
        )
    }
    let parsedStart = parseClientDownloadResumeContentRangeStart(contentRange)
    match (parsedStart) {
        case Some(actualOffset) =>
            if (actualOffset != expectedOffset) {
                rejectClientDownloadResumeResponse(
                    response,
                    expectedOffset,
                    contentRange,
                    "expected byte offset ${expectedOffset}, got ${actualOffset}"
                )
            }
        case None =>
            rejectClientDownloadResumeResponse(
                response,
                expectedOffset,
                contentRange,
                "Content-Range is malformed or unsupported"
            )
    }
}

func rejectClientDownloadResumeResponse(
    response: ClientResponse,
    expectedOffset: Int64,
    contentRange: String,
    reason: String
): Unit {
    let status = response.status
    try {
        response.discard()
    } catch (_: Exception) {}
    throw ClientDownloadResumeException(
        expectedOffset,
        status,
        contentRange,
        reason
    )
}

func parseClientDownloadResumeContentRangeStart(raw: String): ?Int64 {
    let value = raw.trimAscii()
    let space = clientDownloadResumeIndexOf(value, r' ')
    if (space <= 0) {
        return None
    }
    let unit = clientDownloadResumeSlice(value, 0, space).toAsciiLower()
    if (unit != "bytes") {
        return None
    }
    let rangeAndLength = clientDownloadResumeSlice(value, space + 1, value.toRuneArray().size)
    let dash = clientDownloadResumeIndexOf(rangeAndLength, r'-')
    let slash = clientDownloadResumeIndexOf(rangeAndLength, r'/')
    if (dash <= 0 || slash <= dash + 1 || slash >= rangeAndLength.toRuneArray().size - 1) {
        return None
    }
    let startText = clientDownloadResumeSlice(rangeAndLength, 0, dash)
    let endText = clientDownloadResumeSlice(rangeAndLength, dash + 1, slash)
    let totalText = clientDownloadResumeSlice(
        rangeAndLength,
        slash + 1,
        rangeAndLength.toRuneArray().size
    )
    let start = parseClientDownloadResumeUnsigned(startText) ?? return None
    let end = parseClientDownloadResumeUnsigned(endText) ?? return None
    if (end < start) {
        return None
    }
    if (totalText != "*") {
        let total = parseClientDownloadResumeUnsigned(totalText) ?? return None
        if (total <= end) {
            return None
        }
    }
    Some(start)
}

func parseClientDownloadResumeUnsigned(value: String): ?Int64 {
    let runes = value.toRuneArray()
    if (runes.size == 0) {
        return None
    }
    for (rune in runes) {
        if (rune < r'0' || rune > r'9') {
            return None
        }
    }
    try {
        Some(Int64.parse(value))
    } catch (_: Exception) {
        None
    }
}

func clientDownloadResumeIndexOf(value: String, target: Rune): Int64 {
    let runes = value.toRuneArray()
    var index: Int64 = 0
    while (index < runes.size) {
        if (runes[index] == target) {
            return index
        }
        index += 1
    }
    -1
}

func clientDownloadResumeSlice(value: String, start: Int64, end: Int64): String {
    let runes = value.toRuneArray()
    var out = ""
    var index = start
    while (index < end && index < runes.size) {
        out += runes[index].toString()
        index += 1
    }
    out
}
