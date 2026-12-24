import Foundation

extension TTSNetworkManager {
    /// The required payload accepted by OpenAI-compatible speech endpoints, which Custom speaks.
    private struct OpenAICompatibleSpeechRequest: Encodable {
        let model: String
        let input: String
        let voice: String
        let responseFormat = "pcm"

        enum CodingKeys: String, CodingKey {
            case model
            case input
            case voice
            case responseFormat = "response_format"
        }
    }

    /// The endpoint one request may use, or the app-owned reason no request was built.
    enum RequestEndpoint: Equatable {
        case allowed(URL)
        /// The configured endpoint is not a usable HTTP or HTTPS URL.
        case malformed
        /// The endpoint would send the saved key and clipboard text over cleartext to a remote host.
        case insecureTransport
    }

    /// The single owner of the refusal shown for an unprotected endpoint or redirect target.
    static let insecureTransportFailure =
        "The TTS endpoint must use HTTPS unless it runs on localhost. Update Settings and try again."

    /// The single owner of the refusal shown when a redirect would hand the key to another origin.
    ///
    /// It names neither the configured endpoint nor the target, which is provider-controlled text,
    /// and says what did not happen: the user can otherwise only guess whether the key travelled.
    static let foreignOriginRedirectFailure =
        "The TTS service redirected to a different address, so your key was not sent. Check the API endpoint in Settings and try again."

    /// The header fields this app carries the saved API key in, and the single owner of that list.
    ///
    /// A request sets exactly one of them, and a redirect the app follows is given exactly these
    /// back from the request that authorized it, so a credential introduced at a request-building
    /// call site has to be named here too or a redirect would silently drop it.
    enum CredentialHeaderField {
        /// The bearer field OpenAI's Realtime handshake and OpenAI-compatible speech authenticate with.
        static let authorization = "Authorization"
        /// The field Gemini's own endpoint authenticates with.
        static let googleAPIKey = "x-goog-api-key"
        /// Every field above, so a followed redirect carries the credentials its request did.
        static let all = [authorization, googleAPIKey]
    }

    /// Builds a valid provider endpoint from a settings snapshot, refusing unprotected transport.
    ///
    /// Every speech request resolves its endpoint here, so the transport rule cannot be skipped by
    /// a provider whose base URL is configurable. OpenAI and Gemini always connect to their own fixed,
    /// secure endpoints, whatever base URL a caller supplied, so nothing a direct caller passes can send
    /// either key elsewhere. Only OpenAI connects over WebSocket, so a WebSocket scheme is malformed for the
    /// providers that speak HTTP.
    func requestEndpoint(for settings: RequestSettings) -> RequestEndpoint {
        let url: URL?
        let schemes: Set<String>
        switch settings.provider {
        case .openAI:
            url = OpenAIRealtimeSpeech.url(model: settings.model)
            schemes = ["wss"]
        case .gemini:
            url = Self.geminiURL(model: settings.model)
            schemes = ["https"]
        case .custom:
            url = URL(string: settings.baseURL)
            schemes = ["http", "https"]
        }
        guard let url,
              let scheme = url.scheme,
              schemes.contains(scheme.lowercased()),
              url.host != nil else {
            return .malformed
        }
        guard EndpointTransportPolicy.permitsCredentials(url) else {
            return .insecureTransport
        }
        return .allowed(url)
    }

    /// Gemini's streaming speech URL for `model`, which stays one path segment whatever it contains.
    ///
    /// A typed `/`, `?` or `#` would otherwise change the path or the query, and `:` starts the method name.
    private static func geminiURL(model: String) -> URL? {
        let segmentCharacters = CharacterSet.urlPathAllowed.subtracting(CharacterSet(charactersIn: "/:"))
        return model.addingPercentEncoding(withAllowedCharacters: segmentCharacters).flatMap {
            URL(string: "\(RequestSettings.geminiAPIRoot)/models/\($0):streamGenerateContent?alt=sse")
        }
    }

    /// Returns whether Custom's two required request values contain meaningful text.
    private func hasNonWhitespaceModelAndVoice(_ settings: RequestSettings) -> Bool {
        !settings.model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !settings.voice.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// The message for a setting the provider cannot do without, or nil when every one has a value.
    ///
    /// OpenAI and Gemini authenticate every request, so one without a key could only fail (D51). A Custom
    /// deployment needs a model and a voice instead: a local server such as Kokoro ignores the key.
    func missingSettingFailure(in settings: RequestSettings) -> String? {
        guard settings.provider != .custom else {
            return hasNonWhitespaceModelAndVoice(settings)
                ? nil : "Custom TTS requires a model and voice. Update Settings and try again."
        }
        let hasKey = !settings.apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        return hasKey ? nil : Self.missingKeyFailure(for: settings.provider)
    }

    /// Encodes the request body for the provider captured when a speech request starts.
    func encodedRequestBody(text: String, settings: RequestSettings) throws -> Data {
        if settings.provider == .gemini {
            let geminiBody: [String: Any] = [
                "contents": [["parts": [["text": text]]]],
                "generationConfig": [
                    "responseModalities": ["AUDIO"],
                    "speechConfig": [
                        "voiceConfig": [
                            "prebuiltVoiceConfig": [
                                "voiceName": settings.voice
                            ]
                        ]
                    ]
                ]
            ]
            return try requestBodyEncoder(JSONSerialization.data(withJSONObject: geminiBody))
        }

        let payload = OpenAICompatibleSpeechRequest(
            model: settings.model,
            input: text,
            voice: settings.voice
        )
        return try requestBodyEncoder(JSONEncoder().encode(payload))
    }
}
