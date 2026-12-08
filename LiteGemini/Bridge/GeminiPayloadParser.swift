import Foundation
import os

// MARK: - JSONValue

/// Strict-concurrency-safe (`Sendable`) JSON AST with bounds-checked optional accessors.
nonisolated enum JSONValue: Equatable, Sendable {
    case null
    case bool(Bool)
    case int(Int)
    case double(Double)
    case string(String)
    case array([JSONValue])
    case object([String: JSONValue])

    private static let boolNumberType: AnyClass = type(of: NSNumber(value: true))
    private static let maxParseDepth = 64

    /// Parses a UTF-8 JSON string into a `JSONValue`, returning `nil` on malformed input.
    static func parse(_ string: String) -> JSONValue? {
        guard let data = string.data(using: .utf8) else {
            return nil
        }
        return parse(data)
    }

    /// Parses raw UTF-8 JSON bytes into a `JSONValue`, returning `nil` on malformed input.
    static func parse(_ data: Data) -> JSONValue? {
        guard !data.isEmpty,
              let raw = try? JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) else {
            return nil
        }
        return from(raw, depth: 0)
    }

    /// Converts a Foundation JSON object (`NSArray`/`NSDictionary`/`NSString`/`NSNumber`/`NSNull`) into `JSONValue`.
    static func from(_ raw: Any, depth: Int = 0) -> JSONValue? {
        guard depth <= maxParseDepth else {
            return nil
        }
        if raw is NSNull {
            return .null
        }
        if let string = raw as? String {
            return .string(string)
        }
        if let number = raw as? NSNumber {
            if type(of: number) == boolNumberType {
                return .bool(number.boolValue)
            }
            let typeChar = UInt8(bitPattern: number.objCType.pointee)
            if typeChar == UInt8(ascii: "f") || typeChar == UInt8(ascii: "d") {
                let value = number.doubleValue
                if value.isFinite, value.rounded(.towardZero) == value, let exactInt = Int(exactly: value) {
                    return .int(exactInt)
                }
                return .double(value)
            }
            if let exactInt = Int(exactly: number.int64Value) {
                return .int(exactInt)
            }
            return .double(number.doubleValue)
        }
        if let array = raw as? [Any] {
            var result: [JSONValue] = []
            result.reserveCapacity(array.count)
            for item in array {
                guard let converted = from(item, depth: depth + 1) else {
                    return nil
                }
                result.append(converted)
            }
            return .array(result)
        }
        if let dict = raw as? [String: Any] {
            var result: [String: JSONValue] = [:]
            result.reserveCapacity(dict.count)
            for (key, value) in dict {
                guard let converted = from(value, depth: depth + 1) else {
                    return nil
                }
                result[key] = converted
            }
            return .object(result)
        }
        return nil
    }

    /// Bounds-checked array subscript.
    subscript(index: Int) -> JSONValue? {
        guard case .array(let items) = self, index >= 0, index < items.count else {
            return nil
        }
        return items[index]
    }

    /// Keyed object subscript.
    subscript(key: String) -> JSONValue? {
        guard case .object(let map) = self else {
            return nil
        }
        return map[key]
    }

    var stringValue: String? {
        if case .string(let value) = self {
            return value
        }
        return nil
    }

    var nonEmptyStringValue: String? {
        guard let value = stringValue?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty else {
            return nil
        }
        return value
    }

    var intValue: Int? {
        switch self {
        case .int(let value):
            return value
        case .double(let value):
            return Int(exactly: value)
        case .string(let value):
            return Int(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    var doubleValue: Double? {
        switch self {
        case .double(let value):
            return value
        case .int(let value):
            return Double(value)
        case .string(let value):
            return Double(value.trimmingCharacters(in: .whitespacesAndNewlines))
        default:
            return nil
        }
    }

    var boolValue: Bool? {
        switch self {
        case .bool(let value):
            return value
        case .int(let value):
            return value != 0
        default:
            return nil
        }
    }

    var arrayValue: [JSONValue]? {
        if case .array(let items) = self {
            return items
        }
        return nil
    }

    var objectValue: [String: JSONValue]? {
        if case .object(let map) = self {
            return map
        }
        return nil
    }

    var isNull: Bool {
        if case .null = self {
            return true
        }
        return false
    }
}

// MARK: - ProtoWireMessage

/// Lightweight, zero-dependency binary Protobuf wire decoder supporting varints (wire type 0),
/// 64-bit/32-bit fixed fields (wire types 1 and 5), and length-delimited bytes/strings/submessages (wire type 2).
nonisolated struct ProtoWireMessage: Equatable, Sendable {

    nonisolated enum WireValue: Equatable, Sendable {
        case varint(UInt64)
        case fixed64(UInt64)
        case lengthDelimited(Data)
        case fixed32(UInt32)
    }

    nonisolated struct Field: Equatable, Sendable {
        let number: Int
        let value: WireValue
    }

    let fields: [Field]

    private static let maxDecodeDepth = 20

    /// Decodes a binary protobuf message, returning `nil` if the wire bytes are truncated or malformed.
    static func decode(_ data: Data) -> ProtoWireMessage? {
        let bytes = [UInt8](data)
        var offset = 0
        var fields: [Field] = []

        while offset < bytes.count {
            guard let tag = readVarint(bytes: bytes, offset: &offset) else {
                return nil
            }
            let fieldNumber = Int(tag >> 3)
            let wireType = Int(tag & 0x07)
            guard fieldNumber > 0 else {
                return nil
            }

            switch wireType {
            case 0:
                guard let value = readVarint(bytes: bytes, offset: &offset) else {
                    return nil
                }
                fields.append(Field(number: fieldNumber, value: .varint(value)))
            case 1:
                guard bytes.count - offset >= 8 else {
                    return nil
                }
                var value: UInt64 = 0
                for shift in 0..<8 {
                    value |= UInt64(bytes[offset + shift]) << UInt64(shift * 8)
                }
                offset += 8
                fields.append(Field(number: fieldNumber, value: .fixed64(value)))
            case 2:
                guard let length = readVarint(bytes: bytes, offset: &offset),
                      length <= UInt64(bytes.count - offset) else {
                    return nil
                }
                let byteCount = Int(length)
                let slice = Data(bytes[offset..<(offset + byteCount)])
                offset += byteCount
                fields.append(Field(number: fieldNumber, value: .lengthDelimited(slice)))
            case 5:
                guard bytes.count - offset >= 4 else {
                    return nil
                }
                var value: UInt32 = 0
                for shift in 0..<4 {
                    value |= UInt32(bytes[offset + shift]) << UInt32(shift * 8)
                }
                offset += 4
                fields.append(Field(number: fieldNumber, value: .fixed32(value)))
            default:
                return nil
            }
        }

        return ProtoWireMessage(fields: fields)
    }

    private static func readVarint(bytes: [UInt8], offset: inout Int) -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0

        while offset < bytes.count {
            let byte = bytes[offset]
            offset += 1

            if shift == 63 && (byte & 0xFE) != 0 {
                return nil
            }
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 {
                return nil
            }
        }
        return nil
    }

    func firstVarint(_ fieldNumber: Int) -> UInt64? {
        for field in fields where field.number == fieldNumber {
            if case .varint(let value) = field.value {
                return value
            }
        }
        return nil
    }

    func firstInt(_ fieldNumber: Int) -> Int? {
        guard let raw = firstVarint(fieldNumber) else {
            return nil
        }
        return Int(exactly: Int64(bitPattern: raw))
    }

    func firstBool(_ fieldNumber: Int) -> Bool? {
        firstVarint(fieldNumber).map { $0 != 0 }
    }

    func firstString(_ fieldNumber: Int) -> String? {
        for field in fields where field.number == fieldNumber {
            if case .lengthDelimited(let data) = field.value,
               let string = String(data: data, encoding: .utf8) {
                return string
            }
        }
        return nil
    }

    func allStrings(_ fieldNumber: Int) -> [String] {
        var strings: [String] = []
        for field in fields where field.number == fieldNumber {
            if case .lengthDelimited(let data) = field.value,
               let string = String(data: data, encoding: .utf8) {
                strings.append(string)
            }
        }
        return strings
    }

    func firstSubmessage(_ fieldNumber: Int) -> ProtoWireMessage? {
        for field in fields where field.number == fieldNumber {
            if case .lengthDelimited(let data) = field.value,
               let submessage = ProtoWireMessage.decode(data) {
                return submessage
            }
        }
        return nil
    }

    func allSubmessages(_ fieldNumber: Int) -> [ProtoWireMessage] {
        var results: [ProtoWireMessage] = []
        for field in fields where field.number == fieldNumber {
            if case .lengthDelimited(let data) = field.value,
               let submessage = ProtoWireMessage.decode(data) {
                results.append(submessage)
            }
        }
        return results
    }

    /// Traverses a nested protobuf field path, collecting all matching submessages at the terminal depth.
    func submessages(along path: [Int]) -> [ProtoWireMessage] {
        guard !path.isEmpty, path.count <= Self.maxDecodeDepth else {
            return path.isEmpty ? [self] : []
        }
        var current = [self]
        for fieldNumber in path {
            var next: [ProtoWireMessage] = []
            for message in current {
                next.append(contentsOf: message.allSubmessages(fieldNumber))
            }
            if next.isEmpty {
                return []
            }
            current = next
        }
        return current
    }
}

// MARK: - Parser Result Models

/// Decoded `StreamGenerateResponse` (`_.uv`) payload combining the UI `StreamingDelta` with auxiliary metadata.
nonisolated struct ParsedStreamFrame: Equatable, Sendable {
    let delta: StreamingDelta
    let generatedTitle: String?
    let modeId: String?
    let modelAttributionName: String?

    init(
        delta: StreamingDelta,
        generatedTitle: String? = nil,
        modeId: String? = nil,
        modelAttributionName: String? = nil
    ) {
        self.delta = delta
        self.generatedTitle = generatedTitle
        self.modeId = modeId
        self.modelAttributionName = modelAttributionName
    }
}

/// Categorized gRPC / Boq `wrb.fr` error codes returned by `batchexecute` and legacy `StreamGenerate`.
nonisolated enum BatchExecuteErrorKind: Equatable, Sendable {
    case conversationNotFound
    case permissionDenied
    case unauthenticated
    case other(code: Int)

    init(code: Int) {
        switch code {
        case GeminiBridgeSelectors.WireFormat.StatusCode.grpcNotFound.rawValue:
            self = .conversationNotFound
        case GeminiBridgeSelectors.WireFormat.StatusCode.grpcPermissionDenied.rawValue:
            self = .permissionDenied
        case GeminiBridgeSelectors.WireFormat.StatusCode.grpcUnauthenticated.rawValue:
            self = .unauthenticated
        default:
            self = .other(code: code)
        }
    }
}

/// Single unwrapped `wrb.fr` envelope frame extracted from a `batchexecute` or legacy Boq response.
nonisolated struct BatchExecuteEnvelopeFrame: Equatable, Sendable {
    let rpcId: String?
    let innerJSON: JSONValue?
    let errorCode: Int?
    let errorKind: BatchExecuteErrorKind?
    let requestIndex: String?
}

/// Item emitted by incremental streaming parsers (either a decoded frame or an inline RPC error).
nonisolated enum StreamParseOutput: Equatable, Sendable {
    case frame(ParsedStreamFrame)
    case rpcError(BatchExecuteErrorKind)
}

/// Parsed `otAQ7b` (`GetUserStatus`) payload including eligibility status, models, and challenge mapping.
nonisolated struct UserStatusResult: Equatable, Sendable {
    let statusCode: Int
    let models: [ModelOption]
    let challenge: ChallengeBannerState?

    var isUnauthenticated: Bool {
        statusCode == GeminiBridgeSelectors.WireFormat.StatusCode.accountUnauthenticated.rawValue
    }
}

/// Parsed `o30O0e` (`GetPeople`) profile details for the signed-in Google account.
nonisolated struct PeopleProfile: Equatable, Sendable {
    let email: String?
    let displayName: String?
    let shortName: String?
    let avatarURL: URL?
}

/// Snapshot of `WIZ_global_data` auth indicators and DOM markers observed on a Gemini page.
nonisolated struct BootAuthSnapshot: Equatable, Sendable {
    let xsrfTokenPresent: Bool
    let gaiaUserId: String?
    let email: String?
    let authUserIndex: Int?
    let isAnonymousSession: Bool
    let hasSignedOutDOMMarker: Bool
    let hasSignedInDOMMarker: Bool
    let domAccountLabel: String?
    let domAvatarURL: URL?
    let pageURL: URL?
    let buildLabel: String?
    let isTemporaryChat: Bool?

    init(
        xsrfTokenPresent: Bool = false,
        gaiaUserId: String? = nil,
        email: String? = nil,
        authUserIndex: Int? = nil,
        isAnonymousSession: Bool = false,
        hasSignedOutDOMMarker: Bool = false,
        hasSignedInDOMMarker: Bool = false,
        domAccountLabel: String? = nil,
        domAvatarURL: URL? = nil,
        pageURL: URL? = nil,
        buildLabel: String? = nil,
        isTemporaryChat: Bool? = nil
    ) {
        self.xsrfTokenPresent = xsrfTokenPresent
        self.gaiaUserId = gaiaUserId
        self.email = email
        self.authUserIndex = authUserIndex
        self.isAnonymousSession = isAnonymousSession
        self.hasSignedOutDOMMarker = hasSignedOutDOMMarker
        self.hasSignedInDOMMarker = hasSignedInDOMMarker
        self.domAccountLabel = domAccountLabel
        self.domAvatarURL = domAvatarURL
        self.pageURL = pageURL
        self.buildLabel = buildLabel
        self.isTemporaryChat = isTemporaryChat
    }
}

// MARK: - StreamingDeltaAccumulator

/// Merges incremental `StreamingDelta` chunks belonging to a single assistant turn so metadata-only
/// or terminal frames never erase previously accumulated markdown, thinking, images, or citations.
nonisolated struct StreamingDeltaAccumulator: Sendable {

    private var conversationId: String?
    private var responseId: String?
    private var choiceId: String?
    private var thinkingText: String?
    private var isThinkingComplete: Bool = false
    private var markdownSnapshot: String = ""
    private var inlineImages: [ImageAttachment] = []
    private var citations: [CitationLink] = []
    private var artifacts: [ArtifactCardInfo] = []
    private var followUps: FollowUpGroup?
    private var isFinal: Bool = false

    mutating func reset() {
        conversationId = nil
        responseId = nil
        choiceId = nil
        thinkingText = nil
        isThinkingComplete = false
        markdownSnapshot = ""
        inlineImages = []
        citations = []
        artifacts = []
        followUps = nil
        isFinal = false
    }

    /// Merges the incoming delta with prior state for this turn and returns the cumulative `StreamingDelta`.
    mutating func merge(_ incoming: StreamingDelta) -> StreamingDelta {
        if let id = incoming.conversationId, !id.isEmpty {
            conversationId = id
        }
        if let id = incoming.responseId, !id.isEmpty {
            responseId = id
        }
        if let id = incoming.choiceId, !id.isEmpty {
            choiceId = id
        }
        if let thoughts = incoming.thinkingText, !thoughts.isEmpty {
            thinkingText = thoughts
        }
        if !incoming.markdownSnapshot.isEmpty {
            markdownSnapshot = incoming.markdownSnapshot
        }
        if !incoming.inlineImages.isEmpty {
            inlineImages = GeminiPayloadParser.mergeImages(existing: inlineImages, incoming: incoming.inlineImages)
        }
        if !incoming.citations.isEmpty {
            citations = Self.mergeUnique(existing: citations, incoming: incoming.citations, key: { $0.url.absoluteString })
        }
        if !incoming.artifacts.isEmpty {
            artifacts = GeminiPayloadParser.mergeArtifacts(existing: artifacts, incoming: incoming.artifacts)
        }
        if let incomingFollowUps = incoming.followUps, !incomingFollowUps.isEmpty {
            followUps = incomingFollowUps
        }

        if incoming.isFinal {
            isFinal = true
            isThinkingComplete = true
        } else if incoming.isThinkingComplete {
            isThinkingComplete = true
        } else if !markdownSnapshot.isEmpty && incoming.thinkingText == nil {
            isThinkingComplete = true
        }

        return StreamingDelta(
            conversationId: conversationId,
            responseId: responseId,
            choiceId: choiceId,
            thinkingText: thinkingText,
            isThinkingComplete: isThinkingComplete,
            markdownSnapshot: markdownSnapshot,
            inlineImages: inlineImages,
            citations: citations,
            artifacts: artifacts,
            followUps: followUps,
            isFinal: isFinal
        )
    }

    private static func mergeUnique<T>(existing: [T], incoming: [T], key: (T) -> String) -> [T] {
        var result = existing
        var indexByKey: [String: Int] = [:]
        for (idx, item) in result.enumerated() {
            indexByKey[key(item)] = idx
        }
        for item in incoming {
            let itemKey = key(item)
            if let existingIndex = indexByKey[itemKey] {
                result[existingIndex] = item
            } else {
                indexByKey[itemKey] = result.count
                result.append(item)
            }
        }
        return result
    }
}

// MARK: - GeminiWireFraming

/// Shared wire-framing utilities reused across `GeminiPayloadParser`, `LegacyBoqStreamBuffer`,
/// and `GeminiGraphQLClient`.
nonisolated enum GeminiWireFraming {

    /// Trims leading whitespace and strips Google's `)]}'` XSSI guard prefix, an optional `,`,
    /// and at most one leading `\r?\n` line break.
    static func stripXSSIPrefix(_ raw: String) -> String {
        let scalars = raw.unicodeScalars
        var start = scalars.startIndex
        while start < scalars.endIndex, CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }

        let marker = ")]}'"
        let afterLeading = raw[start...]
        guard afterLeading.hasPrefix(marker) else {
            return String(afterLeading)
        }

        var cursor = scalars.index(start, offsetBy: marker.unicodeScalars.count)
        if cursor < scalars.endIndex, scalars[cursor] == "," {
            cursor = scalars.index(after: cursor)
        }
        if cursor < scalars.endIndex, scalars[cursor] == "\r" {
            let next = scalars.index(after: cursor)
            if next < scalars.endIndex, scalars[next] == "\n" {
                cursor = scalars.index(after: next)
            }
        } else if cursor < scalars.endIndex, scalars[cursor] == "\n" {
            cursor = scalars.index(after: cursor)
        }
        return String(raw[cursor...])
    }

    /// Strictly decodes standard or URL-safe base64 after stripping internal ASCII whitespace,
    /// converting `-`/`_` to `+`/`/`, rejecting `remainder == 1`, adding `=` padding, and rejecting empty bytes.
    static func decodeBase64Flexible(_ raw: String) -> Data? {
        var normalized = String()
        normalized.reserveCapacity(raw.utf8.count)
        for scalar in raw.unicodeScalars {
            switch scalar {
            case " ", "\t", "\n", "\r":
                continue
            case "-":
                normalized.unicodeScalars.append("+")
            case "_":
                normalized.unicodeScalars.append("/")
            default:
                normalized.unicodeScalars.append(scalar)
            }
        }
        guard !normalized.isEmpty else {
            return nil
        }

        let remainder = normalized.unicodeScalars.count % 4
        if remainder == 1 {
            return nil
        }
        if remainder > 0 {
            normalized.append(String(repeating: "=", count: 4 - remainder))
        }

        guard let data = Data(base64Encoded: normalized), !data.isEmpty else {
            return nil
        }
        return data
    }

    /// Parses timestamps encoded as `[seconds, nanos]`, `{"seconds", "nanos"}`,
    /// numeric epoch seconds/milliseconds, or ISO-8601 strings.
    static func parseFlexibleTimestamp(_ json: JSONValue?) -> Date? {
        guard let json, !json.isNull else {
            return nil
        }

        if let seconds = json[0]?.doubleValue {
            let normalizedSeconds = seconds > 1_000_000_000_000 ? (seconds / 1000.0) : seconds
            let nanos = json[1]?.doubleValue ?? 0
            return Date(timeIntervalSince1970: normalizedSeconds + nanos / 1_000_000_000.0)
        }

        if let seconds = json["seconds"]?.doubleValue, seconds > 0 {
            let normalizedSeconds = seconds > 1_000_000_000_000 ? (seconds / 1000.0) : seconds
            let nanos = json["nanos"]?.doubleValue ?? 0
            return Date(timeIntervalSince1970: normalizedSeconds + nanos / 1_000_000_000.0)
        }

        if let numeric = json.doubleValue, numeric > 0 {
            let seconds = numeric > 1_000_000_000_000 ? (numeric / 1000.0) : numeric
            return Date(timeIntervalSince1970: seconds)
        }

        if let iso = json.nonEmptyStringValue {
            if let fractional = try? Date(iso, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: true)) {
                return fractional
            }
            if let standard = try? Date(iso, strategy: .iso8601) {
                return standard
            }
        }

        return nil
    }

    /// Normalizes a non-empty Gemini conversation identifier to canonical `"c_..."` format.
    static func canonicalConversationId(_ raw: String?) -> String? {
        guard let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        let prefix = GeminiBridgeSelectors.WireFormat.conversationIdPrefix
        if trimmed.hasPrefix(prefix) || trimmed.contains("_") {
            return trimmed
        }
        return prefix + trimmed
    }
}

// MARK: - Incremental Stream Buffers

/// Common incremental streaming parser interface implemented by all three Gemini stream transports.
nonisolated protocol IncrementalStreamBuffer {
    mutating func append(_ chunk: String) -> [StreamParseOutput]
    mutating func finish() -> [StreamParseOutput]
}

/// Stateful incremental parser for Transport A: WebChannel `/v1/processSession` length-prefixed
/// base64 protobuf frames (`<len>\n[[<seq>,["<base64-protobuf>"]]]`).
nonisolated struct WebChannelStreamBuffer: IncrementalStreamBuffer, Sendable {

    private var buffer: String = ""
    private var consumedSnapshotUTF16Count: Int = 0

    /// Appends a pre-sliced delta chunk and returns all newly completed stream frames.
    mutating func appendDelta(_ chunk: String) -> [ParsedStreamFrame] {
        guard !chunk.isEmpty else {
            return []
        }
        buffer.append(chunk)
        return drainCompleteFrames()
    }

    /// `IncrementalStreamBuffer` entrypoint wrapping decoded frames in `StreamParseOutput`.
    mutating func append(_ chunk: String) -> [StreamParseOutput] {
        appendDelta(chunk).map(StreamParseOutput.frame)
    }

    /// Ingests a cumulative `XHR.responseText` snapshot, slicing only the unread suffix.
    mutating func ingestCumulativeSnapshot(_ fullResponseText: String) -> [ParsedStreamFrame] {
        let utf16 = fullResponseText.utf16
        guard utf16.count > consumedSnapshotUTF16Count else {
            return []
        }
        guard let startIndex = utf16.index(utf16.startIndex, offsetBy: consumedSnapshotUTF16Count, limitedBy: utf16.endIndex) else {
            return []
        }
        let delta = String(fullResponseText[startIndex...])
        consumedSnapshotUTF16Count = utf16.count
        return appendDelta(delta)
    }

    /// Flushes any trailing unframed line when the stream ends.
    mutating func finish() -> [ParsedStreamFrame] {
        flushFrames()
    }

    /// `IncrementalStreamBuffer` flush entrypoint returning `StreamParseOutput` entries.
    @_disfavoredOverload
    mutating func finish() -> [StreamParseOutput] {
        flushFrames().map(StreamParseOutput.frame)
    }

    private mutating func flushFrames() -> [ParsedStreamFrame] {
        var frames = drainCompleteFrames()
        let remaining = GeminiPayloadParser.stripLeadingLengthLine(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        if !remaining.isEmpty, remaining.hasPrefix("[") {
            frames.append(contentsOf: GeminiPayloadParser.decodeWebChannelFrameJSON(remaining))
        }
        return frames
    }

    private mutating func drainCompleteFrames() -> [ParsedStreamFrame] {
        var frames: [ParsedStreamFrame] = []
        let chunks = GeminiPayloadParser.extractLengthPrefixedChunks(from: &buffer)
        for chunk in chunks {
            frames.append(contentsOf: GeminiPayloadParser.decodeWebChannelFrameJSON(chunk))
        }
        return frames
    }
}

/// Stateful incremental parser for Transport B: SSE `/v1/conversations:streamGenerate?alt=sse`
/// (`data: <JSPB JSON array>`).
nonisolated struct SSEStreamBuffer: IncrementalStreamBuffer, Sendable {

    private var remainder: String = ""

    /// Appends a raw SSE text chunk and emits parsed frames or inline RPC errors.
    mutating func append(_ chunk: String) -> [StreamParseOutput] {
        guard !chunk.isEmpty else {
            return []
        }
        remainder.append(chunk)

        var outputs: [StreamParseOutput] = []
        while let newlineIndex = remainder.firstIndex(of: "\n") {
            let rawLine = String(remainder[..<newlineIndex])
            remainder.removeSubrange(remainder.startIndex...newlineIndex)
            if let output = parseSSELine(rawLine) {
                outputs.append(output)
            }
        }
        return outputs
    }

    /// Flushes any final line lacking a trailing newline when the SSE stream closes.
    mutating func finish() -> [StreamParseOutput] {
        let trailing = remainder
        remainder = ""
        guard !trailing.isEmpty, let output = parseSSELine(trailing) else {
            return []
        }
        return [output]
    }

    private func parseSSELine(_ rawLine: String) -> StreamParseOutput? {
        let line = rawLine.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !line.isEmpty, !line.hasPrefix(":") else {
            return nil
        }
        let prefix = GeminiBridgeSelectors.WireFormat.sseDataPrefix
        guard line.hasPrefix(prefix) else {
            return nil
        }

        let payload = String(line.dropFirst(prefix.count)).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !payload.isEmpty, payload != "[DONE]" else {
            return nil
        }

        guard let json = JSONValue.parse(payload) else {
            GeminiPayloadParser.logParseError("SSE data line failed JSON decoding (len=\(payload.count))")
            return nil
        }

        if let errorKind = GeminiPayloadParser.extractInlineJSONError(from: json) {
            return .rpcError(errorKind)
        }

        guard let frame = GeminiPayloadParser.parseStreamGenerateResponse(json: json) else {
            GeminiPayloadParser.logParseError("SSE StreamGenerateResponse JSON shape unrecognized (len=\(payload.count))")
            return nil
        }
        return .frame(frame)
    }
}

/// Stateful incremental parser for Transport C: Legacy Boq
/// `/_/BardChatUi/data/assistant.lamda.BardFrontendService/StreamGenerate` (`)]}'\n` + length-prefixed `wrb.fr`).
nonisolated struct LegacyBoqStreamBuffer: IncrementalStreamBuffer, Sendable {

    private var buffer: String = ""
    private var strippedXSSI: Bool = false

    /// Appends a raw text chunk from a legacy Boq stream and returns parsed frames or RPC errors.
    mutating func append(_ chunk: String) -> [StreamParseOutput] {
        guard !chunk.isEmpty else {
            return []
        }
        buffer.append(chunk)
        stripXSSIIfNeeded(isEOF: false)
        return drainCompleteFrames()
    }

    /// Flushes any trailing unframed line when the stream ends.
    mutating func finish() -> [StreamParseOutput] {
        stripXSSIIfNeeded(isEOF: true)
        var outputs = drainCompleteFrames()
        let remaining = GeminiPayloadParser.stripLeadingLengthLine(buffer).trimmingCharacters(in: .whitespacesAndNewlines)
        buffer = ""
        if !remaining.isEmpty, remaining.hasPrefix("[") {
            outputs.append(contentsOf: GeminiPayloadParser.decodeLegacyBoqChunk(remaining))
        }
        return outputs
    }

    private mutating func stripXSSIIfNeeded(isEOF: Bool) {
        guard !strippedXSSI else {
            return
        }
        let scalars = buffer.unicodeScalars
        var start = scalars.startIndex
        while start < scalars.endIndex, CharacterSet.whitespacesAndNewlines.contains(scalars[start]) {
            start = scalars.index(after: start)
        }
        guard start < scalars.endIndex else {
            return
        }

        let tail = String(buffer[start...])
        let marker = ")]}'"
        if !isEOF {
            if tail.unicodeScalars.count < marker.unicodeScalars.count, marker.hasPrefix(tail) {
                return
            }
            if tail == marker || tail == "\(marker)," || tail == "\(marker)\r" || tail == "\(marker),\r" {
                return
            }
        }

        buffer = GeminiWireFraming.stripXSSIPrefix(buffer)
        strippedXSSI = true
    }

    private mutating func drainCompleteFrames() -> [StreamParseOutput] {
        var outputs: [StreamParseOutput] = []
        let chunks = GeminiPayloadParser.extractLengthPrefixedChunks(from: &buffer)
        for chunk in chunks {
            outputs.append(contentsOf: GeminiPayloadParser.decodeLegacyBoqChunk(chunk))
        }
        return outputs
    }
}

// MARK: - WireNode

/// Unified 1-based protobuf / JSPB field accessor bridging binary `ProtoWireMessage`
/// and JSPB `JSONValue` payloads through a single decoding track.
private nonisolated enum WireNode {
    case proto(ProtoWireMessage)
    case jspb(JSONValue)

    var isContainer: Bool {
        switch self {
        case .proto: true
        case .jspb(let json): json.arrayValue != nil || json.objectValue != nil
        }
    }

    var isNonEmpty: Bool {
        switch self {
        case .proto(let msg): !msg.fields.isEmpty
        case .jspb(.string(let value)): !value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .jspb(.array(let items)): !items.isEmpty
        case .jspb(.object(let dict)): !dict.isEmpty
        case .jspb: false
        }
    }

    var directString: String? {
        if case .jspb(let json) = self { return json.stringValue }
        return nil
    }

    func string(_ field: Int) -> String? {
        switch self {
        case .proto(let msg):
            for entry in msg.fields where entry.number == field {
                if case .lengthDelimited(let data) = entry.value,
                   let value = Self.protoString(from: data) {
                    return value
                }
            }
            return nil
        case .jspb(let json):
            return json[field - 1]?.stringValue
        }
    }

    func trimmedString(_ field: Int) -> String? {
        GeminiPayloadParser.nonEmptyTrimmed(string(field))
    }

    func strings(_ field: Int) -> [String] {
        switch self {
        case .proto(let msg):
            return msg.fields.compactMap { entry in
                guard entry.number == field,
                      case .lengthDelimited(let data) = entry.value else { return nil }
                return Self.protoString(from: data)
            }
        case .jspb(let json):
            guard let value = json[field - 1] else { return [] }
            if let items = value.arrayValue { return items.compactMap(\.stringValue) }
            return value.stringValue.map { [$0] } ?? []
        }
    }

    func int(_ field: Int) -> Int? {
        switch self {
        case .proto(let msg): msg.firstInt(field)
        case .jspb(let json): json[field - 1]?.intValue
        }
    }

    func bool(_ field: Int) -> Bool? {
        switch self {
        case .proto(let msg): msg.firstBool(field)
        case .jspb(let json): json[field - 1]?.boolValue
        }
    }

    func submessage(_ field: Int) -> WireNode? {
        switch self {
        case .proto(let msg):
            return msg.firstSubmessage(field).map(WireNode.proto)
        case .jspb(let json):
            guard let child = json[field - 1],
                  !child.isNull,
                  child.arrayValue != nil || child.objectValue != nil else { return nil }
            return .jspb(child)
        }
    }

    func repeatedSubmessages(_ field: Int) -> [WireNode] {
        switch self {
        case .proto(let msg):
            return msg.allSubmessages(field).map(WireNode.proto)
        case .jspb(let json):
            return (json[field - 1]?.arrayValue ?? []).compactMap { $0.isNull ? nil : .jspb($0) }
        }
    }

    func containerNodes(_ field: Int) -> [WireNode] {
        switch self {
        case .proto(let msg): msg.allSubmessages(field).map(WireNode.proto)
        case .jspb: submessage(field).map { [$0] } ?? []
        }
    }

    /// Reads text segments from a field encoded as either a `_.VYd` submessage (`field 1` repeated strings),
    /// a JSPB string array, or a direct string.
    func textField(_ field: Int) -> String {
        switch self {
        case .proto:
            let nested = submessage(field)?.strings(1) ?? []
            return nested.isEmpty ? strings(field).joined() : nested.joined()
        case .jspb:
            let direct = strings(field)
            return direct.isEmpty ? (submessage(field)?.strings(1).joined() ?? "") : direct.joined()
        }
    }

    func collectLeafStrings(maxDepth: Int = 6, limit: Int = 24) -> [String] {
        guard maxDepth > 0, limit > 0 else { return [] }
        var results: [String] = []
        visitLeafStrings(maxDepth: maxDepth) { value in
            results.append(value)
            return results.count < limit
        }
        return results
    }

    func findFirstHTTPURL(maxDepth: Int = 6) -> String? {
        guard maxDepth > 0 else { return nil }
        var found: String?
        visitLeafStrings(maxDepth: maxDepth) { value in
            if GeminiPayloadParser.isHTTPURL(value) {
                found = value
                return false
            }
            return true
        }
        return found
    }

    func firstReadableTitle() -> String? {
        collectLeafStrings(maxDepth: 6, limit: 8).first {
            !GeminiPayloadParser.isHTTPURL($0)
                && !GeminiPayloadParser.isLikelyOpaqueToken($0)
                && $0.count <= 120
        }
    }

    private func visitLeafStrings(maxDepth: Int, _ visit: (String) -> Bool) {
        var keepGoing = true

        func walkProto(_ message: ProtoWireMessage, depth: Int) {
            guard keepGoing, depth < maxDepth else { return }
            for field in message.fields where keepGoing {
                guard case .lengthDelimited(let data) = field.value, !data.isEmpty else { continue }
                if let nested = Self.decodeProtoSubmessageIfLikely(data) {
                    walkProto(nested, depth: depth + 1)
                } else if let str = String(data: data, encoding: .utf8) {
                    let trimmed = str.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !trimmed.isEmpty {
                        keepGoing = visit(trimmed)
                    }
                }
            }
        }

        func walkJSON(_ current: JSONValue, depth: Int) {
            guard keepGoing, depth < maxDepth else { return }
            switch current {
            case .string(let value):
                let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
                if !trimmed.isEmpty {
                    keepGoing = visit(trimmed)
                }
            case .array(let items):
                for item in items where keepGoing {
                    walkJSON(item, depth: depth + 1)
                }
            case .object(let dict):
                for key in dict.keys.sorted() where keepGoing {
                    if let val = dict[key] {
                        walkJSON(val, depth: depth + 1)
                    }
                }
            default:
                break
            }
        }

        switch self {
        case .proto(let message): walkProto(message, depth: 0)
        case .jspb(let json): walkJSON(json, depth: 0)
        }
    }

    private static func protoString(from data: Data) -> String? {
        guard decodeProtoSubmessageIfLikely(data) == nil else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Distinguishes embedded protobuf submessages from raw UTF-8 strings: binary submessages
    /// containing ASCII URLs often decode as valid UTF-8 with C0 control bytes (tags/lengths < 0x20).
    static func decodeProtoSubmessageIfLikely(_ data: Data) -> ProtoWireMessage? {
        guard !data.isEmpty else { return nil }
        let hasControlByte = data.contains { $0 < 0x20 && $0 != 0x09 && $0 != 0x0A && $0 != 0x0D }
        if hasControlByte || String(data: data, encoding: .utf8) == nil {
            if let nested = ProtoWireMessage.decode(data), !nested.fields.isEmpty {
                return nested
            }
            return nil
        }
        if data.first == 0x0A,
           let nested = ProtoWireMessage.decode(data),
           nested.fields.count == 1,
           case .lengthDelimited(let inner) = nested.fields[0].value {
            if let innerString = String(data: inner, encoding: .utf8),
               GeminiPayloadParser.isHTTPURL(innerString) {
                return nested
            }
            if decodeProtoSubmessageIfLikely(inner) != nil {
                return nested
            }
        }
        return nil
    }
}

// MARK: - GeminiPayloadParser

/// Pure Swift (`nonisolated`, zero-WebKit) parser for all §5 verified Gemini web protocol payloads:
/// WebChannel `/v1/processSession` binary protobuf streams, SSE `streamGenerate`, legacy Boq
/// `StreamGenerate`, `batchexecute` RPCs (`MaZiqc`, `hNvQHb`, `otAQ7b`, `o30O0e`), and `WIZ_global_data` auth.
nonisolated enum GeminiPayloadParser {

    // MARK: - Logging

    private static let logger = Logger(subsystem: "io.github.tdhsc.LiteGemini", category: "GeminiBridge")

    fileprivate static func logParseError(_ message: String) {
        logger.error("GeminiPayloadParser: \(message, privacy: .public)")
    }

    // MARK: - Multi-Transport Stream Convenience APIs

    /// Parses a complete WebChannel `/v1/processSession` buffer into cumulative `StreamingDelta` values.
    static func parseWebChannelDeltas(_ rawText: String) -> [StreamingDelta] {
        var streamBuffer = WebChannelStreamBuffer()
        return parseStreamDeltas(rawText, using: &streamBuffer)
    }

    /// Parses a complete SSE `/v1/conversations:streamGenerate?alt=sse` buffer into `StreamingDelta` values.
    static func parseSSEDeltas(_ rawText: String) -> [StreamingDelta] {
        var streamBuffer = SSEStreamBuffer()
        return parseStreamDeltas(rawText, using: &streamBuffer)
    }

    /// Parses a complete legacy Boq `StreamGenerate` buffer into `StreamingDelta` values.
    static func parseLegacyBoqDeltas(_ rawText: String) -> [StreamingDelta] {
        var streamBuffer = LegacyBoqStreamBuffer()
        return parseStreamDeltas(rawText, using: &streamBuffer)
    }

    private static func parseStreamDeltas<B: IncrementalStreamBuffer>(
        _ rawText: String,
        using buffer: inout B
    ) -> [StreamingDelta] {
        var outputs = buffer.append(rawText)
        outputs.append(contentsOf: buffer.finish())
        return outputs.compactMap { output in
            if case .frame(let frame) = output {
                return frame.delta
            }
            return nil
        }
    }

    // MARK: - StreamGenerateResponse (Protobuf & JSPB)

    /// Decodes a single base64-encoded WebChannel `ProcessSessionResponse` protobuf payload along
    /// `2 -> 7 -> 1 -> 4 -> 4` into `ParsedStreamFrame` entries.
    static func parseProcessSessionBase64(_ base64: String) -> [ParsedStreamFrame] {
        guard let rawBytes = GeminiWireFraming.decodeBase64Flexible(base64) else {
            logParseError("WebChannel base64 decode failed (len=\(base64.count))")
            return []
        }
        guard let rootMessage = ProtoWireMessage.decode(rawBytes) else {
            logParseError("WebChannel protobuf wire decode failed (bytes=\(rawBytes.count))")
            return []
        }
        return parseProcessSessionMessage(rootMessage)
    }

    /// Extracts embedded `StreamGenerateResponse` (`_.uv`) messages from a decoded `ProcessSessionResponse`.
    static func parseProcessSessionMessage(_ root: ProtoWireMessage) -> [ParsedStreamFrame] {
        let fullPath = GeminiBridgeSelectors.WireFormat.processSessionStreamResponsePath
        guard fullPath.count == 5 else {
            return []
        }
        let turnPayloadPath = Array(fullPath.prefix(3))
        let responseTailPath = Array(fullPath.suffix(2))

        let turnPayloads = root.submessages(along: turnPayloadPath)
        var frames: [ParsedStreamFrame] = []

        for turnPayload in turnPayloads {
            let turnComplete = (turnPayload.firstVarint(1) == 1)
            let responseMessages = turnPayload.submessages(along: responseTailPath)
            if responseMessages.isEmpty, turnComplete {
                let turnResponseId = nonEmptyTrimmed(turnPayload.firstSubmessage(2)?.firstString(1))
                frames.append(
                    ParsedStreamFrame(
                        delta: StreamingDelta(
                            responseId: turnResponseId,
                            isThinkingComplete: true,
                            isFinal: true
                        )
                    )
                )
                continue
            }
            for responseMessage in responseMessages {
                if let frame = parseStreamGenerateResponse(proto: responseMessage, forceFinal: turnComplete) {
                    frames.append(frame)
                }
            }
        }
        return frames
    }

    /// Decodes a `StreamGenerateResponse` (`_.uv`) directly from a binary `ProtoWireMessage`.
    static func parseStreamGenerateResponse(
        proto message: ProtoWireMessage,
        forceFinal: Bool = false
    ) -> ParsedStreamFrame? {
        parseStreamGenerateResponse(node: .proto(message), forceFinal: forceFinal)
    }

    /// Decodes a `StreamGenerateResponse` (`_.uv`) from a JSPB JSON array (SSE & legacy Boq).
    static func parseStreamGenerateResponse(
        json: JSONValue,
        forceFinal: Bool = false
    ) -> ParsedStreamFrame? {
        guard json.arrayValue != nil else {
            return nil
        }
        return parseStreamGenerateResponse(node: .jspb(json), forceFinal: forceFinal)
    }

    private static func parseStreamGenerateResponse(
        node: WireNode,
        forceFinal: Bool
    ) -> ParsedStreamFrame? {
        typealias Field = GeminiBridgeSelectors.WireFormat.StreamResponseField

        #if LG_HEADLESS_CLI
        // `wire_dump` (headless CLI diagnostics): a redacted field-layout dump of every frame.
        if HeadlessWireDump.shared.isEnabled {
            switch node {
            case .proto(let message): HeadlessWireDump.shared.record(proto: message)
            case .jspb(let json): HeadlessWireDump.shared.record(jspb: json)
            }
        }
        #endif

        let idsNode = node.submessage(Field.conversationIds.rawValue)
        let conversationId = idsNode?.trimmedString(1)
        let responseId = idsNode?.trimmedString(2)

        let primaryCandidate = node.repeatedSubmessages(Field.candidates.rawValue).first.flatMap { parseCandidate(from: $0) }

        let progressNode = node.submessage(Field.progressStatus.rawValue)
        let liveThinkingHeader = progressNode?.submessage(6)?.trimmedString(1)
        let liveThinkingActive = progressNode?.bool(4)

        let generatedTitle = node.submessage(Field.titleGeneration.rawValue)?.trimmedString(1)
        let responseIsFinal = node.bool(Field.isFinal.rawValue) ?? false

        let structuredResult = extractStructuredContent(from: node.repeatedSubmessages(Field.structuredContent.rawValue))

        let modeId = node.trimmedString(Field.modeId.rawValue)
        let modelAttributionName = node.trimmedString(Field.modelAttributionName.rawValue)
        let markdown = firstNonEmpty(primaryCandidate?.markdown, structuredResult.fallbackMarkdown) ?? ""
        let thinkingText = firstNonEmpty(primaryCandidate?.thinkingText, liveThinkingHeader)
        let isFinal = forceFinal || responseIsFinal || (primaryCandidate?.isComplete == true)
        let isThinkingComplete = resolveThinkingComplete(
            thinkingText: thinkingText,
            markdown: markdown,
            liveThinkingActive: liveThinkingActive,
            isFinal: isFinal
        )

        let images = mergeImages(existing: structuredResult.images, incoming: primaryCandidate?.images ?? [])
        let citations = primaryCandidate?.citations ?? []
        let artifacts = mergeArtifacts(existing: structuredResult.artifacts, incoming: primaryCandidate?.artifacts ?? [])
        let followUps = structuredResult.followUps

        // Require at least one recognizable `StreamGenerateResponse` signal before emitting a frame.
        let hasSignal = conversationId != nil
            || responseId != nil
            || primaryCandidate != nil
            || thinkingText != nil
            || !markdown.isEmpty
            || !images.isEmpty
            || !citations.isEmpty
            || !artifacts.isEmpty
            || followUps != nil
            || generatedTitle != nil
            || isFinal
            || modeId != nil
            // Field 47 no longer carries temporary state, but its presence still marks a real response
            // frame; keep counting it so frame emission (and stream completion) is unchanged.
            || node.int(Field.temporaryChatState.rawValue) != nil

        guard hasSignal else {
            return nil
        }

        let delta = StreamingDelta(
            conversationId: conversationId,
            responseId: responseId,
            choiceId: primaryCandidate?.choiceId,
            thinkingText: thinkingText,
            isThinkingComplete: isThinkingComplete,
            markdownSnapshot: markdown,
            inlineImages: images,
            citations: citations,
            artifacts: artifacts,
            followUps: followUps,
            isFinal: isFinal
        )

        return ParsedStreamFrame(
            delta: delta,
            generatedTitle: generatedTitle,
            modeId: modeId,
            modelAttributionName: modelAttributionName
        )
    }

    // MARK: - BatchExecute Envelope & RPC Parsers

    /// Unwraps XSSI prefix `)]}'\n` and extracts all `wrb.fr` frames from a `batchexecute` response body.
    static func parseBatchExecuteEnvelope(_ rawText: String) -> [BatchExecuteEnvelopeFrame] {
        var remaining = GeminiWireFraming.stripXSSIPrefix(rawText)
        let chunks = extractLengthPrefixedChunks(from: &remaining)
        var frames: [BatchExecuteEnvelopeFrame] = []

        for chunk in chunks {
            frames.append(contentsOf: decodeWrbFrames(from: chunk))
        }

        let trailing = stripLeadingLengthLine(remaining).trimmingCharacters(in: .whitespacesAndNewlines)
        if !trailing.isEmpty, trailing.hasPrefix("[") {
            frames.append(contentsOf: decodeWrbFrames(from: trailing))
        }
        return frames
    }

    /// Strips a leading `<digits>\n` length-prefix line if present on an incomplete EOF buffer.
    static func stripLeadingLengthLine(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let newlineIdx = trimmed.firstIndex(of: "\n") else {
            return trimmed
        }
        let header = trimmed[..<newlineIdx].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !header.isEmpty, header.allSatisfy(\.isNumber) else {
            return trimmed
        }
        return String(trimmed[trimmed.index(after: newlineIdx)...])
    }

    /// Maps a `batchexecute` gRPC error kind to a structured `ChatTransportError`.
    static func transportError(
        for errorKind: BatchExecuteErrorKind,
        conversationId: String? = nil
    ) -> ChatTransportError {
        switch errorKind {
        case .conversationNotFound:
            return .conversationNotFound(id: conversationId ?? "")
        case .unauthenticated, .permissionDenied:
            let banner = ChallengeBannerState(
                kind: .reauthRequired,
                message: "Your Google session requires re-authentication.",
                challengeURL: URL(string: GeminiBridgeSelectors.Endpoints.signInURLString)
            )
            return .challengeRequired(banner)
        case .other(let code):
            return .networkError(message: "Gemini RPC failed with error code \(code).")
        }
    }

    /// Parses `MaZiqc` (`ListConversations`) inner JSON into `[ConversationSummary]`,
    /// omitting hidden and temporary conversations.
    static func parseListConversations(_ innerJSON: JSONValue) -> [ConversationSummary] {
        typealias ListIdx = GeminiBridgeSelectors.WireFormat.ListConversationsIndex
        typealias ItemIdx = GeminiBridgeSelectors.WireFormat.ConversationItemIndex

        guard let items = innerJSON[ListIdx.conversations.rawValue]?.arrayValue else {
            logParseError("MaZiqc payload missing conversations array at index \(ListIdx.conversations.rawValue)")
            return []
        }

        var summaries: [ConversationSummary] = []
        summaries.reserveCapacity(items.count)

        for item in items {
            guard let id = item[ItemIdx.id.rawValue]?.nonEmptyStringValue else {
                continue
            }
            if item[ItemIdx.isHidden.rawValue]?.boolValue == true {
                continue
            }
            if item[ItemIdx.isTemporary.rawValue]?.boolValue == true {
                continue
            }

            let title = item[ItemIdx.title.rawValue]?.nonEmptyStringValue ?? "Untitled"
            let isPinned = item[ItemIdx.isPinned.rawValue]?.boolValue ?? false
            let updatedAt = GeminiWireFraming.parseFlexibleTimestamp(item[ItemIdx.updatedTimestamp.rawValue]) ?? Date(timeIntervalSince1970: 0)

            summaries.append(ConversationSummary(
                id: id,
                title: title,
                updatedAt: updatedAt,
                isPinned: isPinned
            ))
        }

        return summaries
    }

    /// Parses `hNvQHb` (`ListConversationTurns`) inner JSON into chronological `[ChatTurn]` entries.
    static func parseListConversationTurns(_ innerJSON: JSONValue) -> [ChatTurn] {
        typealias ListIdx = GeminiBridgeSelectors.WireFormat.ListTurnsIndex
        typealias TurnIdx = GeminiBridgeSelectors.WireFormat.TurnItemIndex

        guard let rawTurns = innerJSON[ListIdx.turns.rawValue]?.arrayValue else {
            logParseError("hNvQHb payload missing turns array at index \(ListIdx.turns.rawValue)")
            return []
        }

        struct IndexedTurn {
            let originalIndex: Int
            let hasExplicitTimestamp: Bool
            let turn: ChatTurn
        }

        var parsed: [IndexedTurn] = []
        parsed.reserveCapacity(rawTurns.count)

        for (index, rawTurn) in rawTurns.enumerated() {
            guard rawTurn.arrayValue != nil else {
                continue
            }

            let idsNode = rawTurn[TurnIdx.ids.rawValue]
            let conversationId = idsNode?[0]?.nonEmptyStringValue
            let responseId = idsNode?[1]?.nonEmptyStringValue

            let userRequestNode = rawTurn[TurnIdx.userRequest.rawValue]
            let userPrompt = extractUserPromptText(from: userRequestNode)
            let userAttachments = extractUserAttachments(from: userRequestNode)
            let modeId = userRequestNode?[4]?.nonEmptyStringValue

            let modelResponseNode = rawTurn[TurnIdx.modelResponse.rawValue]
            let candidateNodes = modelResponseNode?[0]?.arrayValue ?? []
            let selectedChoiceId = modelResponseNode?[3]?.nonEmptyStringValue
            let isFinal = modelResponseNode?[9]?.boolValue ?? true
            let structuredNode = modelResponseNode?[12]

            let parsedCandidates = candidateNodes.compactMap { parseCandidate(from: .jspb($0)) }
            let selectedCandidate: ParsedCandidate?
            if let selectedChoiceId {
                selectedCandidate = parsedCandidates.first(where: { $0.choiceId == selectedChoiceId }) ?? parsedCandidates.first
            } else {
                selectedCandidate = parsedCandidates.first
            }

            let structuredNodes = (structuredNode?.arrayValue ?? []).compactMap { $0.isNull ? nil : WireNode.jspb($0) }
            let structuredResult = extractStructuredContent(from: structuredNodes)
            let markdown = firstNonEmpty(selectedCandidate?.markdown, structuredResult.fallbackMarkdown) ?? ""
            let images = mergeImages(existing: structuredResult.images, incoming: selectedCandidate?.images ?? [])
            let artifacts = mergeArtifacts(existing: structuredResult.artifacts, incoming: selectedCandidate?.artifacts ?? [])
            let citations = selectedCandidate?.citations ?? []
            let followUps = structuredResult.followUps

            var parts: [MessagePart] = []
            if !markdown.isEmpty {
                parts.append(.markdown(markdown))
            }
            for image in images {
                parts.append(.inlineImage(image))
            }
            for artifact in artifacts {
                parts.append(.unsupportedArtifact(artifact))
            }

            let explicitDate = GeminiWireFraming.parseFlexibleTimestamp(rawTurn[TurnIdx.timestamp.rawValue])
            let createdAt = explicitDate ?? Date(timeIntervalSince1970: 0)
            let turnId = responseId ?? "\(conversationId ?? "turn")-\(index)"

            let turn = ChatTurn(
                id: turnId,
                userPrompt: userPrompt,
                userAttachments: userAttachments,
                assistantParts: parts,
                thinkingText: selectedCandidate?.thinkingText,
                isThinkingComplete: isFinal,
                citations: citations,
                followUps: followUps,
                metadata: TurnResponseMetadata(
                    responseId: responseId,
                    choiceId: selectedCandidate?.choiceId ?? selectedChoiceId,
                    modelId: modeId,
                    thinkingDurationSeconds: nil
                ),
                createdAt: createdAt
            )
            parsed.append(IndexedTurn(
                originalIndex: index,
                hasExplicitTimestamp: explicitDate != nil,
                turn: turn
            ))
        }

        // Gemini frequently returns turns newest-first; sort ascending when explicit timestamps exist.
        if parsed.count > 1, parsed.allSatisfy(\.hasExplicitTimestamp) {
            let sorted = parsed.sorted { lhs, rhs in
                if lhs.turn.createdAt != rhs.turn.createdAt {
                    return lhs.turn.createdAt < rhs.turn.createdAt
                }
                return lhs.originalIndex < rhs.originalIndex
            }
            return sorted.map(\.turn)
        }

        return parsed.map(\.turn)
    }

    /// Parses `otAQ7b` (`GetUserStatus`) inner JSON into account status, available models, and optional challenge state.
    static func parseUserStatus(_ innerJSON: JSONValue) -> UserStatusResult? {
        typealias Idx = GeminiBridgeSelectors.WireFormat.GetUserStatusIndex
        guard innerJSON.arrayValue != nil else {
            logParseError("otAQ7b payload is not a JSON array")
            return nil
        }

        let statusCode: Int
        if let explicitStatus = innerJSON[Idx.statusCode.rawValue]?.intValue {
            statusCode = explicitStatus
        } else if innerJSON[Idx.availableModels.rawValue]?.arrayValue != nil {
            // Closure `Oqd(a)` (`if (!_.Pg(a, 15)) return "AVAILABLE"`) treats omitted proto field 15 as `1000`.
            statusCode = GeminiBridgeSelectors.WireFormat.StatusCode.accountAvailable.rawValue
        } else {
            return nil
        }

        var models: [ModelOption] = []
        if let rawModels = innerJSON[Idx.availableModels.rawValue]?.arrayValue {
            var seenIds: Set<String> = []
            for rawModel in rawModels {
                guard let id = rawModel[0]?.nonEmptyStringValue,
                      seenIds.insert(id).inserted else {
                    continue
                }
                let displayName = firstNonEmpty(
                    rawModel[11]?.nonEmptyStringValue,
                    rawModel[1]?.nonEmptyStringValue
                ) ?? id
                let subtitle = firstNonEmpty(
                    rawModel[12]?.nonEmptyStringValue,
                    rawModel[2]?.nonEmptyStringValue
                )
                let isThinking = inferThinkingCapable(name: displayName, subtitle: subtitle)
                models.append(ModelOption(
                    id: id,
                    displayName: displayName,
                    subtitle: subtitle,
                    isThinkingCapable: isThinking
                ))
            }
        }

        let challenge = challengeBanner(forUserStatusCode: statusCode)
        return UserStatusResult(statusCode: statusCode, models: models, challenge: challenge)
    }

    /// Maps `otAQ7b` (`GetUserStatus`) status codes `1016`/`1033`/`1040`/`1054`/`1057`/`1060` to `ChallengeBannerState`.
    static func challengeBanner(forUserStatusCode statusCode: Int) -> ChallengeBannerState? {
        typealias Code = GeminiBridgeSelectors.WireFormat.StatusCode
        let appURL = URL(string: GeminiBridgeSelectors.Endpoints.appURLString)
        let signInURL = URL(string: GeminiBridgeSelectors.Endpoints.signInURLString)

        switch statusCode {
        case Code.accountAvailable.rawValue:
            return nil
        case Code.accountUnauthenticated.rawValue:
            return ChallengeBannerState(
                kind: .reauthRequired,
                message: "Your Google session expired. Sign in to continue.",
                challengeURL: signInURL
            )
        case Code.accountUntrusted.rawValue:
            return ChallengeBannerState(
                kind: .captchaOrPolicy,
                message: "Google requires additional verification for this account.",
                challengeURL: appURL
            )
        case Code.tosPending.rawValue:
            return ChallengeBannerState(
                kind: .captchaOrPolicy,
                message: "Please review and accept Gemini Terms of Service to continue.",
                challengeURL: appURL
            )
        case Code.accountRejectedByGuardian.rawValue:
            return ChallengeBannerState(
                kind: .captchaOrPolicy,
                message: "Gemini access is restricted by account supervision settings.",
                challengeURL: appURL
            )
        case Code.guardianApprovalRequired.rawValue:
            return ChallengeBannerState(
                kind: .captchaOrPolicy,
                message: "Guardian approval is required to use Gemini with this account.",
                challengeURL: appURL
            )
        case Code.locationRejected.rawValue:
            return ChallengeBannerState(
                kind: .captchaOrPolicy,
                message: "Gemini is not currently available in this region.",
                challengeURL: appURL
            )
        default:
            return nil
        }
    }

    /// Parses `o30O0e` (`InternalPeopleService.GetPeople`) inner JSON into `PeopleProfile`.
    static func parsePeopleProfile(_ innerJSON: JSONValue) -> PeopleProfile? {
        // Closure `VTf(a)[0]` -> `_.l(d, _.vR, 3)` wraps `Person` inside repeated `XSf` at `[0][0][2]`
        // (while legacy/simplified fixtures may place `Person` directly at `[0][2]`).
        guard let person = innerJSON[0]?[0]?[2] ?? innerJSON[0]?[2], person.arrayValue != nil else {
            return nil
        }

        let displayName = person[2]?[0]?[0]?.nonEmptyStringValue
        let shortName = person[2]?[0]?[3]?.nonEmptyStringValue
        let photoString = person[3]?[0]?[0]?.nonEmptyStringValue
        let avatarURL = photoString.flatMap { URL(string: $0) }
        let email = person[9]?[0]?[0]?.nonEmptyStringValue

        guard email != nil || displayName != nil || shortName != nil || avatarURL != nil else {
            return nil
        }

        return PeopleProfile(
            email: email,
            displayName: displayName,
            shortName: shortName,
            avatarURL: avatarURL
        )
    }

    /// Parses a raw `WIZ_global_data` JSON object (and optional DOM snapshot dictionary) into `BootAuthSnapshot`.
    static func parseBootAuthSnapshot(
        wizJSON: JSONValue,
        domJSON: JSONValue? = nil,
        pageURL: URL? = nil
    ) -> BootAuthSnapshot {
        typealias Keys = GeminiBridgeSelectors.WizGlobalDataKeys

        let xsrfPresent: Bool
        if let explicitFlag = wizJSON["xsrfTokenPresent"]?.boolValue {
            xsrfPresent = explicitFlag
        } else {
            xsrfPresent = wizJSON[Keys.xsrfToken]?.nonEmptyStringValue != nil
        }

        let gaiaUserId = wizJSON[Keys.gaiaUserId]?.nonEmptyStringValue
            ?? wizJSON[Keys.actualUserObfuscatedId]?.nonEmptyStringValue
        let email = wizJSON[Keys.userEmail]?.nonEmptyStringValue
        let rawAuthUser = wizJSON[Keys.authUserIndex]?.intValue
        let authUserIndex = rawAuthUser.flatMap { $0 >= 0 ? $0 : nil }
        let buildLabel = wizJSON[Keys.buildLabel]?.nonEmptyStringValue

        // `Lz8rbb` is `isViewerLoggedIn` (`true` when signed in, `false` when signed out).
        let isAnonymous: Bool
        if let explicitAnonymous = wizJSON["isAnonymousSession"]?.boolValue {
            isAnonymous = explicitAnonymous
        } else if let viewerLoggedIn = wizJSON[Keys.isViewerLoggedIn]?.boolValue {
            isAnonymous = !viewerLoggedIn && !xsrfPresent && gaiaUserId == nil
        } else {
            isAnonymous = false
        }

        let hasSignedOutDOM = domJSON?["hasSignedOutMarker"]?.boolValue ?? false
        let hasSignedInDOM = domJSON?["hasSignedInMarker"]?.boolValue ?? false
        let domLabel = domJSON?["accountLabel"]?.nonEmptyStringValue
        let domAvatarURL = domJSON?["avatarURL"]?.nonEmptyStringValue.flatMap { URL(string: $0) }
        let isTemporaryChat = domJSON?["isTemporaryChat"]?.boolValue

        return BootAuthSnapshot(
            xsrfTokenPresent: xsrfPresent,
            gaiaUserId: gaiaUserId,
            email: email,
            authUserIndex: authUserIndex,
            isAnonymousSession: isAnonymous,
            hasSignedOutDOMMarker: hasSignedOutDOM,
            hasSignedInDOMMarker: hasSignedInDOM,
            domAccountLabel: domLabel,
            domAvatarURL: domAvatarURL,
            pageURL: pageURL,
            buildLabel: buildLabel,
            isTemporaryChat: isTemporaryChat
        )
    }

    /// Resolves `AuthState` strictly from `WIZ_global_data` boot globals, `o30O0e` profile, and RPC auth signals.
    ///
    /// Never fabricates an `AccountScope` when signed out or when neither Gaia ID (`S06Grb`) nor email is verified.
    static func resolveAuthState(
        boot: BootAuthSnapshot?,
        peopleProfile: PeopleProfile?,
        rpcPermissionDenied: Bool = false,
        userStatusCode: Int? = nil,
        existingAvailableAccounts: [AccountScope] = []
    ) -> AuthState {
        let isUnauthenticatedStatus = userStatusCode == GeminiBridgeSelectors.WireFormat.StatusCode.accountUnauthenticated.rawValue
        let gaiaId = nonEmptyTrimmed(boot?.gaiaUserId)
        let domParsed = parseAccountFromDOMLabel(boot?.domAccountLabel)
        let resolvedEmail = firstNonEmpty(
            peopleProfile?.email,
            boot?.email,
            domParsed.email
        )

        let hasVerifiedIdentity = gaiaId != nil || resolvedEmail != nil
        let hasAuthSession = (boot?.xsrfTokenPresent == true) || (gaiaId != nil) || (peopleProfile?.email != nil)

        if boot?.isAnonymousSession == true {
            return .signedOut
        }
        if isUnauthenticatedStatus && !hasAuthSession {
            return .signedOut
        }
        if rpcPermissionDenied && !hasAuthSession {
            return .signedOut
        }
        if let boot, !boot.xsrfTokenPresent, !hasVerifiedIdentity {
            return .signedOut
        }
        if let boot, boot.hasSignedOutDOMMarker, !boot.xsrfTokenPresent, gaiaId == nil {
            return .signedOut
        }

        // Strict §4 #2 rule: never fabricate a scope without a verified Gaia ID or email.
        guard hasVerifiedIdentity, hasAuthSession else {
            if isUnauthenticatedStatus || rpcPermissionDenied {
                return .signedOut
            }
            return .unknown
        }

        let urlAuthUser = boot?.pageURL.flatMap { extractAuthUserIndex(from: $0) }
        let resolvedAuthUser = boot?.authUserIndex ?? urlAuthUser ?? 0
        let resolvedDisplayName = firstNonEmpty(
            peopleProfile?.displayName,
            peopleProfile?.shortName,
            domParsed.displayName
        )
        let resolvedAvatar = peopleProfile?.avatarURL ?? boot?.domAvatarURL

        let activeScope = AccountScope(
            email: resolvedEmail ?? "",
            gaiaId: gaiaId,
            displayName: resolvedDisplayName,
            avatarURL: resolvedAvatar,
            authUserIndex: resolvedAuthUser
        )

        let merged = AccountScope.mergeList(existing: existingAvailableAccounts, incoming: [activeScope])
        let enrichedActive = merged.first(where: {
            $0.authUserIndex == activeScope.authUserIndex || $0.scopeId == activeScope.scopeId
        }) ?? activeScope

        return .signedIn(active: enrichedActive, available: merged)
    }

    // MARK: - Internal Framing Helpers

    fileprivate static func extractLengthPrefixedChunks(from buffer: inout String) -> [String] {
        var chunks: [String] = []

        while true {
            trimLeadingNewlinesAndSpaces(&buffer)
            guard !buffer.isEmpty else {
                break
            }

            guard let newlineIdx = buffer.firstIndex(of: "\n") else {
                break
            }

            let firstLine = String(buffer[..<newlineIdx]).trimmingCharacters(in: .whitespacesAndNewlines)
            let afterNewline = buffer.index(after: newlineIdx)

            if let expectedLength = Int(firstLine), expectedLength > 0 {
                let remaining = buffer[afterNewline...]
                let utf16 = remaining.utf16
                guard utf16.count >= expectedLength else {
                    break
                }

                if let endUTF16 = utf16.index(utf16.startIndex, offsetBy: expectedLength, limitedBy: utf16.endIndex) {
                    let candidate = String(remaining[..<endUTF16]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isCompleteJSONFragment(candidate) {
                        chunks.append(candidate)
                        buffer = String(remaining[endUTF16...])
                        continue
                    }
                }

                // Fallback when a producer's length header excludes or includes trailing line endings differently.
                if let payloadLineEnd = remaining.firstIndex(of: "\n") {
                    let lineCandidate = String(remaining[..<payloadLineEnd]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isCompleteJSONFragment(lineCandidate) {
                        chunks.append(lineCandidate)
                        buffer = String(remaining[remaining.index(after: payloadLineEnd)...])
                        continue
                    }
                } else {
                    let restCandidate = String(remaining).trimmingCharacters(in: .whitespacesAndNewlines)
                    if isCompleteJSONFragment(restCandidate) {
                        chunks.append(restCandidate)
                        buffer = ""
                        continue
                    }
                }

                // Consume the declared span to avoid stalling forever on malformed data.
                if let endUTF16 = utf16.index(utf16.startIndex, offsetBy: expectedLength, limitedBy: utf16.endIndex) {
                    let malformed = String(remaining[..<endUTF16]).trimmingCharacters(in: .whitespacesAndNewlines)
                    if !malformed.isEmpty {
                        chunks.append(malformed)
                    }
                    buffer = String(remaining[endUTF16...])
                    continue
                }
                break
            } else {
                // Non-length-prefixed line (e.g., direct JSON array line).
                if isCompleteJSONFragment(firstLine) {
                    chunks.append(firstLine)
                    buffer = String(buffer[afterNewline...])
                    continue
                }
                // Discard unrecognized non-JSON header lines (e.g. stray XSSI or blank digits) safely.
                if !firstLine.hasPrefix("[") && !firstLine.hasPrefix("{") {
                    buffer = String(buffer[afterNewline...])
                    continue
                }
                break
            }
        }

        return chunks
    }

    fileprivate static func decodeWebChannelFrameJSON(_ text: String) -> [ParsedStreamFrame] {
        guard let root = JSONValue.parse(text) else {
            logParseError("WebChannel frame JSON malformed (len=\(text.count))")
            return []
        }
        guard let entries = root.arrayValue else {
            logParseError("WebChannel frame JSON is not an array")
            return []
        }

        var frames: [ParsedStreamFrame] = []
        for entry in entries {
            guard let pair = entry.arrayValue, pair.count >= 2 else {
                continue
            }
            guard let payloadValues = pair[1].arrayValue else {
                continue
            }
            for item in payloadValues {
                guard let rawString = item.nonEmptyStringValue else {
                    continue
                }
                // Ignore standard WebChannel control frames ("noop", "c", "stop").
                if rawString == "noop" || rawString == "c" || rawString == "stop" {
                    break
                }
                frames.append(contentsOf: parseProcessSessionBase64(rawString))
            }
        }
        return frames
    }

    fileprivate static func decodeLegacyBoqChunk(_ chunk: String) -> [StreamParseOutput] {
        let envelopeFrames = decodeWrbFrames(from: chunk)
        var outputs: [StreamParseOutput] = []

        for envelope in envelopeFrames {
            if let errorKind = envelope.errorKind {
                outputs.append(.rpcError(errorKind))
                continue
            }
            guard let innerJSON = envelope.innerJSON else {
                continue
            }
            if let parsed = parseStreamGenerateResponse(json: innerJSON) {
                outputs.append(.frame(parsed))
            } else {
                logParseError("Legacy Boq StreamGenerate inner payload shape unrecognized")
            }
        }
        return outputs
    }

    fileprivate static func extractInlineJSONError(from json: JSONValue) -> BatchExecuteErrorKind? {
        guard let errorObj = json["error"]?.objectValue else {
            return nil
        }
        if let status = errorObj["status"]?.stringValue?.uppercased() {
            switch status {
            case "UNAUTHENTICATED":
                return .unauthenticated
            case "PERMISSION_DENIED":
                return .permissionDenied
            case "NOT_FOUND":
                return .conversationNotFound
            default:
                break
            }
        }
        if let code = errorObj["code"]?.intValue {
            switch code {
            case 401:
                return .unauthenticated
            case 403:
                return .permissionDenied
            case 404:
                return .conversationNotFound
            default:
                return BatchExecuteErrorKind(code: code)
            }
        }
        return nil
    }

    // MARK: - Private Candidate, Thinking, Citations, Images & Artifacts Decoding

    private struct ParsedCandidate {
        let choiceId: String?
        let markdown: String
        let thinkingText: String?
        let isComplete: Bool?
        let citations: [CitationLink]
        let images: [ImageAttachment]
        let artifacts: [ArtifactCardInfo]
    }

    private struct StructuredContentResult {
        let fallbackMarkdown: String?
        let images: [ImageAttachment]
        let artifacts: [ArtifactCardInfo]
        let followUps: FollowUpGroup?
    }

    private static func parseCandidate(from candidate: WireNode) -> ParsedCandidate? {
        if case .jspb(let json) = candidate, json.arrayValue == nil {
            return nil
        }
        typealias Field = GeminiBridgeSelectors.WireFormat.CandidateField

        let choiceId = candidate.trimmedString(Field.choiceId.rawValue)

        let primaryMarkdown = candidate.textField(Field.content.rawValue)
        let alternateMarkdown = candidate.submessage(Field.alternateText.rawValue)?.string(1) ?? ""
        let markdown = primaryMarkdown.isEmpty ? alternateMarkdown : primaryMarkdown

        var isComplete: Bool?
        if let stateCode = candidate.submessage(Field.completionState.rawValue)?.int(1) {
            isComplete = (stateCode == 0 || stateCode == 2)
        }

        let thinkingText = extractThoughts(
            from: candidate.submessage(Field.thoughts.rawValue),
            directFallback: candidate.trimmedString(Field.thoughts.rawValue)
        )

        var citations: [CitationLink] = []
        if let inlineCitations = candidate.submessage(Field.inlineCitations.rawValue) {
            citations.append(contentsOf: extractCitations(from: inlineCitations.repeatedSubmessages(1)))
        }

        var artifacts: [ArtifactCardInfo] = []
        if let attachments = candidate.submessage(Field.attachments.rawValue) {
            for sourceField in [13, 41, 45] {
                citations.append(contentsOf: extractCitations(from: attachments.repeatedSubmessages(sourceField)))
            }
            if let planCard = extractDeepResearchPlanArtifact(from: attachments, choiceId: choiceId) {
                artifacts.append(planCard)
            }
            artifacts.append(contentsOf: extractDynamicViewArtifacts(from: attachments, choiceId: choiceId))
        }

        if let globalSources = candidate.submessage(Field.globalSources.rawValue) {
            switch globalSources {
            case .proto:
                citations.append(contentsOf: extractCitations(from: globalSources.repeatedSubmessages(1)))
            case .jspb:
                let unwrapped = extractCitations(from: candidate.repeatedSubmessages(Field.globalSources.rawValue))
                if !unwrapped.isEmpty {
                    citations.append(contentsOf: unwrapped)
                } else if let direct = citation(from: globalSources, index: citations.count) {
                    citations.append(direct)
                }
            }
        }

        let rawArtifacts = candidate.repeatedSubmessages(Field.artifacts.rawValue)
            + candidate.repeatedSubmessages(Field.secondaryArtifacts.rawValue)
        for (idx, artifactNode) in rawArtifacts.enumerated() {
            if let artifact = extractArtifact(from: artifactNode, index: idx) {
                artifacts.append(artifact)
            }
        }

        return ParsedCandidate(
            choiceId: choiceId,
            markdown: markdown,
            thinkingText: thinkingText,
            isComplete: isComplete,
            citations: deduplicateCitations(citations),
            images: [],
            artifacts: deduplicateArtifacts(artifacts)
        )
    }

    private static func dynamicViewEntries(from attachments: WireNode) -> [WireNode] {
        switch attachments {
        case .proto(let attachmentsMsg):
            let submessages = attachmentsMsg.allSubmessages(77)
            if !submessages.isEmpty {
                return submessages.map(WireNode.proto)
            }
            if let single = attachmentsMsg.firstSubmessage(77) {
                return [.proto(single)]
            }
            if let rawText = attachments.trimmedString(77) {
                return [.jspb(.string(rawText))]
            }
            return []
        case .jspb(let attachmentsNode):
            guard let dynamicView = attachmentsNode[76], !dynamicView.isNull else {
                return []
            }
            if let items = dynamicView.arrayValue, !items.isEmpty, items.first?.arrayValue != nil {
                return items.map(WireNode.jspb)
            }
            return [.jspb(dynamicView)]
        }
    }

    private static func extractDynamicViewArtifacts(
        from attachments: WireNode,
        choiceId: String?
    ) -> [ArtifactCardInfo] {
        var artifacts: [ArtifactCardInfo] = []
        for (dynIdx, entry) in dynamicViewEntries(from: attachments).enumerated() {
            guard entry.isNonEmpty else { continue }
            let rawId = entry.trimmedString(1)
            let heightPx = positiveImageDimension(entry.int(3) ?? parsePixelHeight(entry.string(2)))
            let htmlData = usableMiniAppHTML(entry.string(4))
            let isInlineViz = (rawId?.hasPrefix("im_") == true) || htmlData != nil
            let resolvedId = rawId ?? "dynamic-view-\(choiceId ?? "0")-\(dynIdx)"
            let title = isInlineViz
                ? (entry.trimmedString(10) ?? String(localized: "Interactive Visualization"))
                : (firstNonURLString([entry.string(2), entry.firstReadableTitle()]) ?? "Interactive View")
            artifacts.append(ArtifactCardInfo(
                id: resolvedId,
                kind: isInlineViz ? .canvas : .extensionWidget,
                title: title,
                subtitle: htmlData != nil ? "HTML" : "Interactive Gemini content",
                content: htmlData,
                language: htmlData != nil ? "html" : nil,
                htmlPreviewContent: htmlData,
                preferredHeightPx: heightPx,
                isInlineVisualization: isInlineViz ? true : nil
            ))
        }
        return artifacts
    }

    private static func extractThoughts(
        from thoughtsNode: WireNode?,
        directFallback: String? = nil
    ) -> String? {
        if let thoughtsNode {
            if let direct = nonEmptyTrimmed(thoughtsNode.directString) {
                return direct
            }
            let summary = thoughtsNode.trimmedString(1)
            let stepNodes = thoughtsNode.repeatedSubmessages(2)

            var stepBlocks: [String] = []
            for step in stepNodes {
                let body = firstNonEmpty(
                    step.submessage(1)?.strings(1).joined(),
                    step.strings(1).joined()
                )
                let header = step.trimmedString(6)
                if let header, let body {
                    stepBlocks.append("**\(header)**\n\(body)")
                } else if let body {
                    stepBlocks.append(body)
                } else if let header {
                    stepBlocks.append(header)
                }
            }

            if !stepBlocks.isEmpty {
                return stepBlocks.joined(separator: "\n\n")
            }
            if let summary {
                return summary
            }
        }
        return nonEmptyTrimmed(directFallback)
    }

    private static func extractStructuredContent(from nodes: [WireNode]) -> StructuredContentResult {
        guard !nodes.isEmpty else {
            return StructuredContentResult(fallbackMarkdown: nil, images: [], artifacts: [], followUps: nil)
        }
        typealias NodeField = GeminiBridgeSelectors.WireFormat.StructuredNodeField

        var markdownSegments: [String] = []
        var images: [ImageAttachment] = []
        var artifacts: [ArtifactCardInfo] = []
        var followUpMessage: String?
        var followUpSuggestions: [FollowUpSuggestion] = []

        func appendGenUIHTML(_ rawHTML: String?) {
            guard let html = usableMiniAppHTML(rawHTML) else {
                return
            }
            artifacts.append(ArtifactCardInfo(
                id: "gen-ui-html-\(artifacts.count)",
                kind: .canvas,
                title: String(localized: "Interactive Visualization"),
                subtitle: "HTML",
                content: html,
                language: "html",
                htmlPreviewContent: html,
                isInlineVisualization: true
            ))
        }

        func inspectNode(_ node: WireNode, depth: Int) {
            guard depth < 6 else {
                return
            }
            if case .jspb(let json) = node, json.arrayValue == nil {
                return
            }

            if let mdText = node.submessage(NodeField.markdownText.rawValue)?.trimmedString(1)
                ?? node.trimmedString(NodeField.markdownText.rawValue) {
                markdownSegments.append(mdText)
            }

            // Field 3 (`RH` -> repeated `field 2` `_.DH`): retrieved / spontaneous inline web images
            for retrievedContainer in node.containerNodes(NodeField.retrievedImages.rawValue) {
                let primaryItems = retrievedContainer.repeatedSubmessages(2)
                let dhItems = primaryItems.isEmpty ? retrievedContainer.repeatedSubmessages(1) : primaryItems
                for dhNode in dhItems {
                    if let attachment = extractRetrievedImage(from: dhNode, index: images.count) {
                        images.append(attachment)
                    }
                }
            }

            // Field 10 (`XEd` -> repeated `field 1` `_.TH`): generated images
            for generatedContainer in node.containerNodes(NodeField.generatedImages.rawValue) {
                for item in imageListItems(in: generatedContainer) {
                    if let attachment = extractImage(from: item, index: images.count, prefix: "gemini-generated") {
                        images.append(attachment)
                    }
                }
            }

            // Field 21 (`_.pUd` -> repeated `field 1` `_.JVd`): web / media images
            for webContainer in node.containerNodes(NodeField.webImages.rawValue) {
                for item in imageListItems(in: webContainer) {
                    if let attachment = extractImage(from: item, index: images.count, prefix: "gemini-image") {
                        images.append(attachment)
                    }
                }
            }

            // Field 38 (`B2d` -> `A2d` -> `_.su`): single inline media/file attachment
            for mediaContainer in node.containerNodes(NodeField.inlineMediaFile.rawValue) {
                let target = mediaContainer.submessage(1) ?? mediaContainer
                if let attachment = extractImage(from: target, index: images.count, prefix: "gemini-image") {
                    images.append(attachment)
                }
            }

            // Field 55 (`_.fVd` -> repeated `field 3` `_.LWd`): captioned masonry grid tiles
            for masonryNode in node.containerNodes(NodeField.masonryGrid.rawValue) {
                for tileNode in masonryNode.repeatedSubmessages(3) {
                    let tileCaption = tileNode.submessage(2)?.trimmedString(1) ?? tileNode.trimmedString(2)
                    if let itemNode = tileNode.submessage(1) {
                        let countBefore = images.count
                        inspectNode(itemNode, depth: depth + 1)
                        if let tileCaption, images.count > countBefore, images[countBefore].caption == nil {
                            images[countBefore].caption = tileCaption
                        }
                    }
                }
            }

            // Field 49 (`_.oUd`): direct MiniApp / inline visualization
            for miniAppNode in node.containerNodes(NodeField.miniApp.rawValue) {
                if let card = extractMiniAppArtifact(from: miniAppNode, headerTitle: nil, index: artifacts.count) {
                    artifacts.append(card)
                }
            }

            // Field 92 (`_.n3d` -> `field 1` headerTitle, `field 2` `_.oUd`): StatefulContent wrapping MiniApp
            for statefulNode in node.containerNodes(NodeField.statefulContent.rawValue) {
                let headerTitle = statefulNode.trimmedString(1)
                if let miniAppNode = statefulNode.submessage(2),
                   let card = extractMiniAppArtifact(from: miniAppNode, headerTitle: headerTitle, index: artifacts.count) {
                    artifacts.append(card)
                }
            }

            // Field 81 (`P2d`) & Field 87 (`p2d`): direct Generative UI HTML blocks
            for htmlField in [NodeField.nichePrototypeHTML.rawValue, NodeField.genUIHTML.rawValue] {
                let htmlContainers = node.containerNodes(htmlField)
                if !htmlContainers.isEmpty {
                    for htmlNode in htmlContainers {
                        appendGenUIHTML(htmlNode.string(1) ?? htmlNode.directString)
                    }
                } else {
                    appendGenUIHTML(node.string(htmlField))
                }
            }

            // Field 69 (`QUd`): follow-up elicitations (`<ElicitationsGroup>`)
            for elicNode in node.containerNodes(NodeField.elicitations.rawValue) {
                let header = elicNode.submessage(3)?.trimmedString(1) ?? elicNode.trimmedString(3)
                if let header, followUpMessage == nil {
                    followUpMessage = header
                }
                for itemNode in elicNode.repeatedSubmessages(1) {
                    let label = itemNode.submessage(1)?.trimmedString(1) ?? itemNode.trimmedString(1)
                    let query = itemNode.trimmedString(2) ?? itemNode.submessage(2)?.trimmedString(1)
                    if let label, let query {
                        followUpSuggestions.append(FollowUpSuggestion(label: label, query: query))
                    }
                }
            }

            // Traverse common layout container child lists (`15`, `16`, `60`)
            for containerField in [15, 16, 60] {
                for container in node.containerNodes(containerField) {
                    for child in container.repeatedSubmessages(1) {
                        inspectNode(child, depth: depth + 1)
                    }
                }
            }
        }

        for entry in nodes {
            inspectNode(entry, depth: 0)
            for child in entry.repeatedSubmessages(1) {
                inspectNode(child, depth: 1)
            }
        }

        let fallback = markdownSegments.isEmpty ? nil : markdownSegments.joined(separator: "\n\n")
        let followUps = buildDeduplicatedFollowUpGroup(message: followUpMessage, suggestions: followUpSuggestions)
        return StructuredContentResult(
            fallbackMarkdown: fallback,
            images: deduplicateImages(images),
            artifacts: deduplicateArtifacts(artifacts),
            followUps: followUps
        )
    }

    private static func imageListItems(in container: WireNode) -> [WireNode] {
        switch container {
        case .proto(let msg):
            return msg.allSubmessages(1).map(WireNode.proto)
        case .jspb(let json):
            if let field1 = json[0]?.arrayValue,
               !field1.isEmpty,
               field1.allSatisfy({ $0.isNull || $0.arrayValue != nil || $0.objectValue != nil }) {
                return field1.compactMap { $0.isNull ? nil : .jspb($0) }
            }
            if let items = json.arrayValue {
                return items.compactMap { $0.isNull ? nil : .jspb($0) }
            }
            return []
        }
    }

    private static func extractRetrievedImage(from dhNode: WireNode, index: Int) -> ImageAttachment? {
        let fullNode = dhNode.submessage(1)
        let attributionNode = dhNode.submessage(2)
        let thumbNode = dhNode.submessage(4)
        let tagMetaNode = dhNode.submessage(8)

        let urlString = firstHTTPURLString([
            fullNode?.submessage(1)?.string(1),
            fullNode?.string(1),
            thumbNode?.submessage(1)?.string(1),
            thumbNode?.string(1),
            dhNode.findFirstHTTPURL(maxDepth: 6)
        ])
        guard let urlString, let url = URL(string: urlString) else {
            return nil
        }

        let width = positiveImageDimension(
            fullNode?.int(2) ?? fullNode?.int(3) ?? thumbNode?.int(2)
        )
        let height = positiveImageDimension(
            fullNode?.int(3) ?? fullNode?.int(4) ?? thumbNode?.int(3)
        )
        let altText = firstNonURLString([
            fullNode?.string(10),
            dhNode.string(3),
            attributionNode?.string(2),
            attributionNode?.string(3)
        ])
        let sourceTitle = attributionNode?.trimmedString(2)
        let sourceURL = firstHTTPURLString([
            attributionNode?.submessage(1)?.string(1),
            attributionNode?.string(1)
        ]).flatMap { URL(string: $0) }
        let tagId = tagMetaNode?.trimmedString(1)
        let filename = suggestedImageFilename(for: url, fallbackPrefix: "gemini-retrieved", index: index)

        return ImageAttachment(
            id: "gemini-retrieved-\(index)-\(url.absoluteString)",
            url: url,
            altText: altText,
            width: width,
            height: height,
            suggestedFilename: filename,
            caption: nil,
            tagId: tagId,
            sourceURL: sourceURL,
            sourceTitle: sourceTitle
        )
    }

    private static func extractMiniAppArtifact(
        from miniAppNode: WireNode,
        headerTitle: String?,
        index: Int
    ) -> ArtifactCardInfo? {
        let rawId = miniAppNode.trimmedString(1)
            ?? miniAppNode.submessage(11)?.trimmedString(1)
        let heightPx = parsePixelHeight(miniAppNode.string(2))
            ?? positiveImageDimension(miniAppNode.int(2))
        let htmlData = usableMiniAppHTML(miniAppNode.string(4))
        let subType = miniAppNode.int(9)
        guard rawId != nil || htmlData != nil else {
            return nil
        }
        let id = rawId ?? "mini-app-\(index)"
        let title = firstNonEmpty(
            headerTitle,
            miniAppNode.string(10),
            miniAppNode.submessage(11)?.string(3),
            String(localized: "Interactive Visualization")
        ) ?? String(localized: "Interactive Visualization")
        let isInlineViz = subType == 1 || id.hasPrefix("im_") || htmlData != nil

        return ArtifactCardInfo(
            id: id,
            kind: .canvas,
            title: title,
            subtitle: htmlData != nil ? "HTML" : String(localized: "Interactive Visualization"),
            content: htmlData,
            language: htmlData != nil ? "html" : nil,
            htmlPreviewContent: htmlData,
            preferredHeightPx: heightPx,
            isInlineVisualization: isInlineViz ? true : nil
        )
    }

    private static func usableMiniAppHTML(_ raw: String?) -> String? {
        guard let trimmed = nonEmptyTrimmed(raw) else {
            return nil
        }
        if trimmed.lowercased().hasPrefix("error:") || trimmed == "Failed to generate visual" || trimmed.hasPrefix("rrc-url:") {
            return nil
        }
        if let unwrapped = ArtifactCardInfo.unwrapSingleCodeFence(trimmed) {
            return unwrapped.code
        }
        return trimmed
    }

    private static func parsePixelHeight(_ raw: String?) -> Int? {
        guard let trimmed = nonEmptyTrimmed(raw)?.lowercased() else {
            return nil
        }
        let digits = trimmed.replacingOccurrences(of: "px", with: "").trimmingCharacters(in: .whitespaces)
        if let val = Int(digits), val > 0, val <= 4096 {
            return val
        }
        return nil
    }

    private static func buildDeduplicatedFollowUpGroup(
        message: String?,
        suggestions: [FollowUpSuggestion]
    ) -> FollowUpGroup? {
        var seen: Set<String> = []
        let unique = suggestions.filter { seen.insert($0.query).inserted }
        guard !unique.isEmpty else {
            return nil
        }
        return FollowUpGroup(message: message, suggestions: unique)
    }

    private static func extractImage(
        from imageNode: WireNode,
        index: Int,
        prefix: String
    ) -> ImageAttachment? {
        let innerMedia = imageNode.submessage(1)
        let urlString = firstHTTPURLString([
            innerMedia?.string(1),
            imageNode.string(1),
            innerMedia?.string(2),
            imageNode.string(2),
            imageNode.findFirstHTTPURL(maxDepth: 6)
        ])
        guard let urlString, let url = URL(string: urlString) else {
            return nil
        }

        let altText = firstNonURLString([
            imageNode.string(2),
            imageNode.string(4),
            innerMedia?.string(4),
            imageNode.string(3)
        ])
        let width = positiveImageDimension(innerMedia?.int(2) ?? imageNode.int(5))
        let height = positiveImageDimension(innerMedia?.int(3) ?? imageNode.int(6))
        let filename = suggestedImageFilename(for: url, fallbackPrefix: prefix, index: index)

        return ImageAttachment(
            id: "\(prefix)-\(index)-\(url.absoluteString)",
            url: url,
            altText: altText,
            width: width,
            height: height,
            suggestedFilename: filename
        )
    }

    private static func extractCitations(from nodes: [WireNode]) -> [CitationLink] {
        var links: [CitationLink] = []
        appendCitations(from: nodes, into: &links, depth: 0)
        return links
    }

    private static func appendCitations(
        from nodes: [WireNode],
        into links: inout [CitationLink],
        depth: Int
    ) {
        guard depth < 3 else { return }

        func appendReindexed(_ incoming: [CitationLink]) {
            for link in incoming {
                links.append(CitationLink(
                    id: "citation-\(links.count)-\(link.url.absoluteString)",
                    title: link.title,
                    url: link.url,
                    domain: link.domain
                ))
            }
        }

        for item in nodes {
            switch item {
            case .proto:
                let nested = item.repeatedSubmessages(1)
                if !nested.isEmpty {
                    var nestedLinks: [CitationLink] = []
                    appendCitations(from: nested, into: &nestedLinks, depth: depth + 1)
                    if nestedLinks.count >= 2 {
                        appendReindexed(nestedLinks)
                        continue
                    }
                    if let direct = citation(from: item, index: links.count) {
                        links.append(direct)
                        continue
                    }
                    if !nestedLinks.isEmpty {
                        appendReindexed(nestedLinks)
                        continue
                    }
                }
                if let direct = citation(from: item, index: links.count) {
                    links.append(direct)
                }
            case .jspb(let json):
                if let children = json.arrayValue,
                   !children.isEmpty,
                   children.allSatisfy({ $0.isNull || $0.arrayValue != nil || $0.objectValue != nil }) {
                    let childNodes = children.compactMap { $0.isNull ? nil : WireNode.jspb($0) }
                    if childNodes.count == 1 {
                        let beforeCount = links.count
                        appendCitations(from: childNodes, into: &links, depth: depth + 1)
                        if links.count > beforeCount { continue }
                    } else if childNodes.count >= 2 {
                        var unwrapped: [CitationLink] = []
                        appendCitations(from: childNodes, into: &unwrapped, depth: depth + 1)
                        if unwrapped.count >= 2 {
                            appendReindexed(unwrapped)
                            continue
                        }
                    }
                }
                if let direct = citation(from: item, index: links.count) {
                    links.append(direct)
                } else if let children = json.arrayValue {
                    appendCitations(from: children.compactMap { $0.isNull ? nil : .jspb($0) }, into: &links, depth: depth + 1)
                }
            }
        }
    }

    private static func citation(from item: WireNode, index: Int) -> CitationLink? {
        guard item.isContainer else {
            return nil
        }
        let strings = item.collectLeafStrings(maxDepth: 6, limit: 12)
        guard let urlStr = firstHTTPURLString(strings.map(Optional.some)),
              let url = URL(string: urlStr) else {
            return nil
        }
        let nonURLs = strings.filter { !isHTTPURL($0) && !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        let title = nonURLs.first ?? url.host ?? urlStr
        let explicitDomain = nonURLs.dropFirst().first(where: { $0.contains(".") && !$0.contains(" ") })
        return CitationLink(
            id: "citation-\(index)-\(url.absoluteString)",
            title: title,
            url: url,
            domain: explicitDomain ?? url.host
        )
    }

    private static func extractArtifact(proto artifactMsg: ProtoWireMessage, index: Int) -> ArtifactCardInfo? {
        guard !artifactMsg.fields.isEmpty else {
            return nil
        }
        let strings = WireNode.proto(artifactMsg).collectLeafStrings(maxDepth: 6, limit: 24)
        let rawId = artifactMsg.firstString(1)
        let rawTitle = artifactMsg.firstString(3)
        let fallbackTitle = artifactMsg.firstString(2)
        let topLevelText = nonEmptyTrimmed(artifactMsg.firstString(5))
        let docSub = artifactMsg.firstSubmessage(14).map(WireNode.proto)
        let codeSub = artifactMsg.firstSubmessage(15).map(WireNode.proto)
        let researchSub = artifactMsg.firstSubmessage(16).map(WireNode.proto)
        let editorSub = artifactMsg.firstSubmessage(18).map(WireNode.proto)

        return materializeArtifact(
            index: index,
            rawId: rawId,
            rawTitle: rawTitle,
            fallbackTitle: fallbackTitle,
            topLevelText: topLevelText,
            docNode: docSub,
            codeNode: codeSub,
            researchNode: researchSub,
            editorNode: editorSub,
            leafStrings: strings
        )
    }

    private static func extractArtifact(json artifactNode: JSONValue, index: Int) -> ArtifactCardInfo? {
        guard !artifactNode.isNull else {
            return nil
        }
        let node = WireNode.jspb(artifactNode)
        let strings = node.collectLeafStrings(maxDepth: 6, limit: 24)
        guard !strings.isEmpty || (artifactNode.arrayValue?.isEmpty == false) else {
            return nil
        }

        return materializeArtifact(
            index: index,
            rawId: node.string(1),
            rawTitle: node.string(3),
            fallbackTitle: node.string(2),
            topLevelText: node.trimmedString(5),
            docNode: node.submessage(14),
            codeNode: node.submessage(15),
            researchNode: node.submessage(16),
            editorNode: node.submessage(18),
            leafStrings: strings
        )
    }

    private static func extractArtifact(from node: WireNode, index: Int) -> ArtifactCardInfo? {
        switch node {
        case .proto(let msg):
            return extractArtifact(proto: msg, index: index)
        case .jspb(let json):
            return extractArtifact(json: json, index: index)
        }
    }

    private static func materializeArtifact(
        index: Int,
        rawId: String?,
        rawTitle: String?,
        fallbackTitle: String?,
        topLevelText: String?,
        docNode: WireNode?,
        codeNode: WireNode?,
        researchNode: WireNode?,
        editorNode: WireNode?,
        leafStrings: [String]
    ) -> ArtifactCardInfo {
        let id = firstNonEmpty(rawId, "artifact-\(index)") ?? "artifact-\(index)"
        var resolvedContent = topLevelText
        var resolvedLanguage: String?
        var resolvedHTMLPreview: String?
        var explicitKind: ArtifactKind?

        if let researchNode {
            explicitKind = .deepResearch
            resolvedContent = firstNonEmpty(
                researchNode.submessage(1)?.string(1),
                researchNode.submessage(1)?.string(2),
                researchNode.string(1),
                resolvedContent
            )
            resolvedHTMLPreview = firstNonEmpty(
                researchNode.submessage(2)?.string(1),
                researchNode.submessage(2)?.string(2),
                researchNode.string(2)
            )
        } else if let codeNode {
            explicitKind = .canvas
            resolvedContent = firstNonEmpty(codeNode.string(1), resolvedContent)
            resolvedLanguage = codeNode.trimmedString(2)
        } else if let editorNode {
            explicitKind = .canvas
            resolvedContent = firstNonEmpty(editorNode.string(1), resolvedContent)
            resolvedLanguage = editorNode.trimmedString(3)
        } else if let docNode {
            explicitKind = .canvas
            resolvedContent = firstNonEmpty(docNode.string(1), resolvedContent)
            resolvedLanguage = docNode.trimmedString(5) ?? "markdown"
        }

        let kind = explicitKind ?? inferArtifactKind(from: leafStrings, defaultKind: .canvas)
        let title = firstNonEmpty(
            rawTitle,
            fallbackTitle,
            leafStrings.first(where: { $0 != id && $0 != resolvedContent && !isHTTPURL($0) && !isLikelyOpaqueToken($0) && $0.count <= 120 }),
            defaultArtifactTitle(for: kind)
        ) ?? defaultArtifactTitle(for: kind)

        let subtitle: String?
        if let lang = resolvedLanguage, !lang.isEmpty, lang.lowercased() != "markdown" {
            subtitle = lang.uppercased()
        } else if kind == .deepResearch && resolvedContent != nil {
            subtitle = String(localized: "Research Report")
        } else if resolvedContent != nil {
            subtitle = String(localized: "Document")
        } else {
            subtitle = firstNonEmpty(
                leafStrings.first(where: { $0 != id && $0 != title && $0 != resolvedContent && !isHTTPURL($0) && $0.count <= 80 })
            )
        }

        let isInlineViz = id.hasPrefix("im_")
        if let rawContent = resolvedContent,
           let unwrapped = ArtifactCardInfo.unwrapSingleCodeFence(rawContent),
           (isInlineViz || unwrapped.language == "html" || unwrapped.language == "svg") {
            resolvedContent = unwrapped.code
            if resolvedLanguage == nil {
                resolvedLanguage = unwrapped.language
            }
        }
        if isInlineViz && resolvedHTMLPreview == nil,
           let content = resolvedContent,
           (resolvedLanguage?.lowercased() == "html" || content.lowercased().contains("<html") || content.lowercased().contains("<!doctype")) {
            resolvedHTMLPreview = content
        }

        return ArtifactCardInfo(
            id: id,
            kind: kind,
            title: title,
            subtitle: subtitle,
            content: resolvedContent,
            language: resolvedLanguage,
            htmlPreviewContent: resolvedHTMLPreview,
            isInlineVisualization: isInlineViz ? true : nil
        )
    }

    /// Parses `vCj0tc` (`GetArtifactVersion`, returning `_.Cu`) or `TqnaG` (`BatchGetLatestArtifactVersions`,
    /// returning `[repeated _.Cu]`) `batchexecute` responses into `[ArtifactCardInfo]`.
    static func parseArtifactRPCResponse(_ innerJSON: JSONValue, rpcId: String) -> [ArtifactCardInfo] {
        typealias RPC = GeminiBridgeSelectors.BatchExecuteRPC
        guard !innerJSON.isNull else {
            return []
        }

        var cards: [ArtifactCardInfo] = []
        if rpcId == RPC.batchGetLatestArtifactVersions {
            let entries = innerJSON[0]?.arrayValue ?? innerJSON.arrayValue ?? []
            for (idx, item) in entries.enumerated() {
                if let card = extractArtifact(json: item, index: idx), card.hasNativeContent {
                    cards.append(card)
                }
            }
        } else {
            if let direct = extractArtifact(json: innerJSON, index: 0), direct.hasNativeContent {
                cards.append(direct)
            } else if let wrapped = innerJSON[0], let unwrapped = extractArtifact(json: wrapped, index: 0), unwrapped.hasNativeContent {
                cards.append(unwrapped)
            }
        }
        return deduplicateArtifacts(cards)
    }

    private static func extractDeepResearchPlanArtifact(
        proto attachmentsMsg: ProtoWireMessage,
        choiceId: String?
    ) -> ArtifactCardInfo? {
        guard let planMsg = attachmentsMsg.firstSubmessage(19) else {
            return nil
        }
        return buildDeepResearchPlanArtifact(planNode: .proto(planMsg), choiceId: choiceId)
    }

    private static func extractDeepResearchPlanArtifact(
        from attachments: WireNode,
        choiceId: String?
    ) -> ArtifactCardInfo? {
        switch attachments {
        case .proto(let attachmentsMsg):
            return extractDeepResearchPlanArtifact(proto: attachmentsMsg, choiceId: choiceId)
        case .jspb:
            guard let planNode = attachments.submessage(19) else {
                return nil
            }
            return buildDeepResearchPlanArtifact(planNode: planNode, choiceId: choiceId)
        }
    }

    private static func buildDeepResearchPlanArtifact(
        planNode: WireNode,
        choiceId: String?
    ) -> ArtifactCardInfo? {
        let title = firstNonEmpty(planNode.string(1), planNode.string(2), "Research Plan") ?? "Research Plan"
        let stepNodes: [WireNode]
        switch planNode {
        case .proto:
            stepNodes = planNode.repeatedSubmessages(2) + planNode.repeatedSubmessages(3)
        case .jspb:
            let primary = planNode.repeatedSubmessages(2)
            stepNodes = primary.isEmpty ? planNode.repeatedSubmessages(3) : primary
        }

        var steps: [DeepResearchPlanStep] = []
        for (idx, stepNode) in stepNodes.enumerated() {
            if let stepTitle = firstNonEmpty(stepNode.string(1), stepNode.string(2), stepNode.directString) {
                let detail = stepNode.trimmedString(3)
                steps.append(DeepResearchPlanStep(id: "step-\(idx)", title: stepTitle, detail: detail))
            }
        }
        guard !steps.isEmpty else {
            return nil
        }
        let estimate = firstNonEmpty(planNode.string(4), planNode.string(5))
        return ArtifactCardInfo(
            id: "deep-research-plan-\(choiceId ?? "0")",
            kind: .deepResearch,
            title: title,
            subtitle: estimate,
            plan: DeepResearchPlan(steps: steps, estimatedTimeText: estimate, isConfirmed: false)
        )
    }

    private static func inferArtifactKind(from strings: [String], defaultKind: ArtifactKind) -> ArtifactKind {
        let joined = strings.joined(separator: " ").lowercased()
        if joined.contains("deep_research") || joined.contains("deep research") || joined.contains("research_plan") {
            return .deepResearch
        }
        if joined.contains("gem_editor") || joined.contains("custom_gem") || joined.contains("/gem/") {
            return .gem
        }
        if joined.contains("extension") || joined.contains("widget") || joined.contains("dynamic_view") {
            return .extensionWidget
        }
        if joined.contains("canvas") || joined.contains("immersive") || joined.contains("code") || joined.contains("document") {
            return .canvas
        }
        return defaultKind
    }

    private static func defaultArtifactTitle(for kind: ArtifactKind) -> String {
        switch kind {
        case .canvas: return "Canvas"
        case .deepResearch: return "Deep Research"
        case .gem: return "Gem"
        case .extensionWidget: return "Interactive Widget"
        case .unknown: return "Rich Content"
        }
    }

    private static func inferThinkingCapable(name: String, subtitle: String?) -> Bool {
        let combined = "\(name) \(subtitle ?? "")".lowercased()
        let markers = ["thinking", "pro", "reason", "deep", "ultra", "hydrogen", "neon"]
        return markers.contains { combined.contains($0) }
    }

    private static func resolveThinkingComplete(
        thinkingText: String?,
        markdown: String,
        liveThinkingActive: Bool?,
        isFinal: Bool
    ) -> Bool {
        if isFinal {
            return true
        }
        if liveThinkingActive == true {
            return false
        }
        if !markdown.isEmpty {
            return true
        }
        if let thinkingText, !thinkingText.isEmpty {
            return false
        }
        return false
    }

    private static func extractUserPromptText(from userRequestNode: JSONValue?) -> String {
        guard let userRequestNode else {
            return ""
        }
        if let lines = userRequestNode[0]?.arrayValue {
            let texts = lines.compactMap(\.stringValue)
            if !texts.isEmpty {
                return texts.joined(separator: "\n")
            }
        }
        if let direct = userRequestNode[0]?.stringValue {
            return direct
        }
        return ""
    }

    private static func extractUserAttachments(from userRequestNode: JSONValue?) -> [StagedAttachmentSummary] {
        guard let rawFiles = userRequestNode?[0]?[4]?.arrayValue else {
            return []
        }
        var attachments: [StagedAttachmentSummary] = []
        for fileNode in rawFiles {
            let strings = WireNode.jspb(fileNode).collectLeafStrings(maxDepth: 6, limit: 8)
            guard let filename = strings.first(where: { !isHTTPURL($0) && !$0.isEmpty }) else {
                continue
            }
            let mimeType = strings.first(where: { $0.contains("/") && !isHTTPURL($0) }) ?? "application/octet-stream"
            let isImage = mimeType.lowercased().hasPrefix("image/")
                || filename.lowercased().hasSuffix(".png")
                || filename.lowercased().hasSuffix(".jpg")
                || filename.lowercased().hasSuffix(".jpeg")
                || filename.lowercased().hasSuffix(".webp")
            attachments.append(StagedAttachmentSummary(
                filename: filename,
                mimeType: mimeType,
                byteCount: 0,
                isImage: isImage
            ))
        }
        return attachments
    }

    private static func decodeWrbFrames(from chunk: String) -> [BatchExecuteEnvelopeFrame] {
        guard let parsed = JSONValue.parse(chunk) else {
            logParseError("batchexecute envelope chunk failed JSON parse (len=\(chunk.count))")
            return []
        }
        guard let outerArray = parsed.arrayValue else {
            return []
        }

        let wrbMarker = GeminiBridgeSelectors.WireFormat.wrbFrameMarker
        var results: [BatchExecuteEnvelopeFrame] = []

        for element in outerArray {
            guard element[0]?.stringValue == wrbMarker else {
                continue
            }
            let rpcId = element[1]?.nonEmptyStringValue
            let innerJSON: JSONValue?
            if let innerString = element[2]?.stringValue, !innerString.isEmpty {
                if let decoded = JSONValue.parse(innerString) {
                    innerJSON = decoded
                } else {
                    logParseError("wrb.fr inner JSON failed decode for rpcId=\(rpcId ?? "nil") (len=\(innerString.count))")
                    innerJSON = nil
                }
            } else {
                innerJSON = nil
            }

            let errorCode = element[5]?[0]?.intValue ?? element[5]?.intValue
            let errorKind = errorCode.map { BatchExecuteErrorKind(code: $0) }
            let requestIndex = element[6]?.nonEmptyStringValue

            results.append(BatchExecuteEnvelopeFrame(
                rpcId: rpcId,
                innerJSON: innerJSON,
                errorCode: errorCode,
                errorKind: errorKind,
                requestIndex: requestIndex
            ))
        }
        return results
    }

    private static func extractAuthUserIndex(from url: URL) -> Int? {
        if let route = GeminiURLRoute.parse(url), let authUser = route.authUser {
            return authUser
        }
        guard let components = URLComponents(url: url, resolvingAgainstBaseURL: false) else {
            return nil
        }
        let queryKey = GeminiBridgeSelectors.Endpoints.authUserQueryParam.lowercased()
        if let queryVal = components.queryItems?.first(where: { $0.name.lowercased() == queryKey })?.value,
           let parsed = Int(queryVal),
           parsed >= 0 {
            return parsed
        }
        let segments = components.path.split(separator: "/", omittingEmptySubsequences: true)
        if segments.count >= 2,
           segments[0].lowercased() == "u",
           let parsed = Int(segments[1]),
           parsed >= 0 {
            return parsed
        }
        return nil
    }

    private static func parseAccountFromDOMLabel(_ label: String?) -> (displayName: String?, email: String?) {
        guard let label = nonEmptyTrimmed(label) else {
            return (nil, nil)
        }
        // Typical format: "Google Account: Jane Doe (jane@example.com)" or "Jane Doe\njane@example.com"
        let cleaned = label
            .replacingOccurrences(of: "Google Account:", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)

        if let openParen = cleaned.lastIndex(of: "("),
           let closeParen = cleaned.lastIndex(of: ")"),
           openParen < closeParen {
            let candidateEmail = String(cleaned[cleaned.index(after: openParen)..<closeParen])
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if candidateEmail.contains("@") && candidateEmail.contains(".") {
                let name = String(cleaned[..<openParen]).trimmingCharacters(in: .whitespacesAndNewlines)
                return (name.isEmpty ? nil : name, candidateEmail)
            }
        }

        let tokens = cleaned.components(separatedBy: CharacterSet.whitespacesAndNewlines)
        if let foundEmail = tokens.first(where: { $0.contains("@") && $0.contains(".") }) {
            let trimmedEmail = foundEmail.trimmingCharacters(in: CharacterSet(charactersIn: "()<>.,;"))
            return (nil, trimmedEmail)
        }

        return (nil, nil)
    }

    private static func trimLeadingNewlinesAndSpaces(_ text: inout String) {
        while let first = text.first, first == "\n" || first == "\r" || first == " " || first == "\t" {
            text.removeFirst()
        }
    }

    private static func isCompleteJSONFragment(_ text: String) -> Bool {
        guard let first = text.first, first == "[" || first == "{" else {
            return false
        }
        return JSONValue.parse(text) != nil
    }

    fileprivate static func nonEmptyTrimmed(_ value: String?) -> String? {
        guard let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines), !trimmed.isEmpty else {
            return nil
        }
        return trimmed
    }

    private static func firstNonEmpty(_ values: String?...) -> String? {
        for value in values {
            if let value = nonEmptyTrimmed(value) {
                return value
            }
        }
        return nil
    }

    fileprivate static func isHTTPURL(_ value: String) -> Bool {
        let lower = value.lowercased()
        return lower.hasPrefix("https://") || lower.hasPrefix("http://")
    }

    private static func firstHTTPURLString(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let value = nonEmptyTrimmed(candidate), isHTTPURL(value) {
                return value
            }
        }
        return nil
    }

    private static func firstNonURLString(_ candidates: [String?]) -> String? {
        for candidate in candidates {
            if let value = nonEmptyTrimmed(candidate), !isHTTPURL(value) {
                return value
            }
        }
        return nil
    }

    fileprivate static func isLikelyOpaqueToken(_ value: String) -> Bool {
        guard value.count >= 24, !value.contains(" ") else {
            return false
        }
        return value.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    private static func positiveImageDimension(_ value: Int?) -> Int? {
        guard let value, value > 0, value <= 32_768 else {
            return nil
        }
        return value
    }

    private static func suggestedImageFilename(for url: URL, fallbackPrefix: String, index: Int) -> String {
        let candidate = url.lastPathComponent.trimmingCharacters(in: .whitespacesAndNewlines)
        if !candidate.isEmpty, candidate != "/", candidate.contains("."), candidate.count <= 80 {
            return candidate
        }
        return "\(fallbackPrefix)-\(index + 1).png"
    }

    static func mergeImages(existing: [ImageAttachment], incoming: [ImageAttachment]) -> [ImageAttachment] {
        deduplicateImages(existing + incoming)
    }

    static func mergeArtifacts(existing: [ArtifactCardInfo], incoming: [ArtifactCardInfo]) -> [ArtifactCardInfo] {
        deduplicateArtifacts(existing + incoming)
    }

    private static func deduplicateImages(_ images: [ImageAttachment]) -> [ImageAttachment] {
        var result: [ImageAttachment] = []
        var indexByURL: [String: Int] = [:]
        for image in images {
            let key = image.url.absoluteString
            if let idx = indexByURL[key] {
                let prev = result[idx]
                result[idx] = ImageAttachment(
                    id: prev.id,
                    url: image.url,
                    altText: image.altText ?? prev.altText,
                    width: image.width ?? prev.width,
                    height: image.height ?? prev.height,
                    suggestedFilename: prev.suggestedFilename,
                    caption: image.caption ?? prev.caption,
                    tagId: image.tagId ?? prev.tagId,
                    sourceURL: image.sourceURL ?? prev.sourceURL,
                    sourceTitle: image.sourceTitle ?? prev.sourceTitle
                )
            } else {
                indexByURL[key] = result.count
                result.append(image)
            }
        }
        return result
    }

    private static func deduplicateCitations(_ citations: [CitationLink]) -> [CitationLink] {
        var seen: Set<String> = []
        return citations.filter { seen.insert($0.url.absoluteString).inserted }
    }

    private static func deduplicateArtifacts(_ artifacts: [ArtifactCardInfo]) -> [ArtifactCardInfo] {
        var result: [ArtifactCardInfo] = []
        var indexById: [String: Int] = [:]
        let genericTitles: Set<String> = [
            "Canvas", "Deep Research", "Gem", "Extension", "Interactive View",
            String(localized: "Interactive Visualization")
        ]

        for artifact in artifacts {
            let key = artifact.id
            if let idx = indexById[key] {
                let prev = result[idx]
                let resolvedKind: ArtifactKind = (artifact.hasNativeContent || prev.kind == .extensionWidget || prev.kind == .unknown)
                    ? (artifact.kind != .unknown && artifact.kind != .extensionWidget ? artifact.kind : prev.kind)
                    : prev.kind
                let resolvedTitle: String
                if !artifact.title.isEmpty && !genericTitles.contains(artifact.title) {
                    resolvedTitle = artifact.title
                } else if !prev.title.isEmpty && !genericTitles.contains(prev.title) {
                    resolvedTitle = prev.title
                } else {
                    resolvedTitle = artifact.title.isEmpty ? prev.title : artifact.title
                }

                result[idx] = ArtifactCardInfo(
                    id: prev.id,
                    kind: resolvedKind,
                    title: resolvedTitle,
                    subtitle: artifact.hasNativeContent ? (artifact.subtitle ?? prev.subtitle) : (prev.subtitle ?? artifact.subtitle),
                    content: firstNonEmpty(artifact.content, prev.content),
                    language: firstNonEmpty(artifact.language, prev.language),
                    htmlPreviewContent: firstNonEmpty(artifact.htmlPreviewContent, prev.htmlPreviewContent),
                    preferredHeightPx: artifact.preferredHeightPx ?? prev.preferredHeightPx,
                    isInlineVisualization: (artifact.isInlineVisualization == true || prev.isInlineVisualization == true) ? true : nil,
                    plan: artifact.plan ?? prev.plan,
                    progress: artifact.progress ?? prev.progress
                )
            } else {
                indexById[key] = result.count
                result.append(artifact)
            }
        }
        return result
    }
}
