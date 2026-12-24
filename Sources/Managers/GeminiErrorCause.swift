import Foundation

/// Why Gemini rejected a request with HTTP 400, as far as the app reports it.
///
/// Google documents one JSON shape for a failed request, whose `error.status` is a gRPC status and whose
/// `error.details` may hold an `ErrorInfo` with a `reason`
/// (https://ai.google.dev/gemini-api/docs/generate-content/api-errors, read 2026-12-24). Only those
/// identifiers are read. The message beside them is provider-controlled text and is never shown.
enum GeminiErrorCause: Equatable {
    /// The API key is not valid.
    case invalidKey
    /// The free tier does not serve this account, so it needs billing.
    case billingRequired
    /// The request itself was rejected, for example its voice or the length of its text.
    case invalidRequest

    /// The most of an error body one request keeps: 16 KiB, where the documented error takes under 1 KiB.
    static let maximumBodyByteCount = 16 * 1024

    /// Reads the cause from a response body, or returns nil when the body names none of them.
    ///
    /// An error cut at the maximum is no longer valid JSON, so it names none. An error that is complete
    /// before the maximum still names its cause, even if blank padding after it was cut.
    init?(errorBody: Data) {
        guard let json = try? JSONSerialization.jsonObject(with: errorBody) as? [String: Any],
              let error = json["error"] as? [String: Any] else { return nil }
        let details = error["details"] as? [[String: Any]] ?? []
        // The status of an invalid key is INVALID_ARGUMENT too, so its reason is read first.
        if details.contains(where: { $0["reason"] as? String == "API_KEY_INVALID" }) {
            self = .invalidKey
            return
        }
        switch error["status"] as? String {
        case "FAILED_PRECONDITION":
            self = .billingRequired
        case "INVALID_ARGUMENT":
            self = .invalidRequest
        default:
            return nil
        }
    }
}

extension TTSNetworkManager.ActiveRequestContext {
    /// Keeps the part of a rejected Gemini request's body that can name its cause (D53).
    ///
    /// Every other error body is dropped unread: only status 400 needs one, and only Gemini documents it.
    mutating func retainErrorBody(_ data: Data) {
        guard provider == .gemini, responseStatusCode == 400 else { return }
        geminiErrorBody.append(data.prefix(GeminiErrorCause.maximumBodyByteCount - geminiErrorBody.count))
    }
}
