import Foundation

public enum AIProviderKind: String, Codable, CaseIterable, Sendable {
  case anthropic, openAI
}

/// What one AI call carries. The image is kept out of the coded form so a stored
/// request stays small; the queue keeps it as an attachment.
public struct AIRequestPayload: Codable, Equatable, Sendable {
  public var system: String
  public var userText: String
  public var schemaName: String
  public var schema: JSONSchema
  public var imageJPEG: Data?

  enum CodingKeys: String, CodingKey { case system, userText, schemaName, schema }

  public init(
    system: String, userText: String, schemaName: String, schema: JSONSchema, imageJPEG: Data? = nil
  ) {
    self.system = system
    self.userText = userText
    self.schemaName = schemaName
    self.schema = schema
    self.imageJPEG = imageJPEG
  }
}

/// Output that already passed the payload's schema.
public struct AIResult: Equatable, Sendable {
  public let json: Data

  public init(json: Data) { self.json = json }
}

/// One page a web search answer cites.
public struct WebSource: Codable, Equatable, Hashable, Sendable {
  public let title: String
  public let url: URL

  public init(title: String, url: URL) {
    self.title = title
    self.url = url
  }
}

/// What a provider found on the web: its summary and the pages it cites.
public struct WebResearch: Codable, Equatable, Sendable {
  public let notes: String
  public let sources: [WebSource]

  public init(notes: String, sources: [WebSource]) {
    self.notes = notes
    self.sources = sources
  }
}

public enum AIError: Error, Equatable, LocalizedError, Sendable {
  case disclosureNotAccepted
  case noKey
  case keyRejected
  case offline
  case unavailable(Int?)
  case http(Int)
  case invalidResponse
  case cancelled

  public var errorDescription: String? {
    switch self {
    case .disclosureNotAccepted: "Read and accept the AI disclosure first."
    case .noKey: "Add an API key in Settings first."
    case .keyRejected: "The provider rejected your key."
    case .offline: "No connection. The request will wait."
    case .unavailable: "The provider is busy or unreachable. Try again later."
    case .http(let status): "The provider returned an error (HTTP \(status))."
    case .invalidResponse: "The answer was not in the expected form, so it was discarded."
    case .cancelled: "Cancelled."
    }
  }
}

public struct HTTPResult: Sendable {
  public let status: Int
  public let body: Data
  /// Seconds the provider asked to wait before trying again (`retry-after`), if it said.
  public let retryAfter: Double?

  public init(status: Int, body: Data, retryAfter: Double? = nil) {
    self.status = status
    self.body = body
    self.retryAfter = retryAfter
  }
}

/// The only door to the network, so tests can prove when it is (not) opened.
public protocol Transport: Sendable {
  func send(_ request: URLRequest) async throws -> HTTPResult
}

public struct URLSessionTransport: Transport {
  public init() {}

  /// The request's timeout counts quiet time, not total time, and a streamed answer keeps
  /// sending bytes while the model works, so a long answer no longer runs out the clock.
  public func send(_ request: URLRequest) async throws -> HTTPResult {
    let (data, response) = try await URLSession.shared.data(for: request)
    let http = response as? HTTPURLResponse
    return HTTPResult(
      status: http?.statusCode ?? 0, body: data,
      retryAfter: http?.value(forHTTPHeaderField: "retry-after").flatMap(Double.init))
  }
}

/// Puts a streamed answer (server-sent events) back into the shape of a whole one, so the
/// rest of the client reads both the same way.
enum StreamedAnswer {
  /// `body` as one JSON answer. A body that is not a stream is returned as it is.
  static func whole(_ body: Data, provider: AIProviderKind) throws -> Data {
    guard let text = String(data: body, encoding: .utf8) else { return body }
    let start = text.drop { $0.isWhitespace }
    guard start.hasPrefix("event:") || start.hasPrefix("data:") else { return body }
    // Only the line ends a stream uses: a line separator inside an answer is not one.
    let lines = text.split { $0 == "\n" || $0 == "\r" || $0 == "\r\n" }
    let events: [[String: Any]] = lines.compactMap { line in
      guard line.hasPrefix("data:") else { return nil }
      let json = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
      return (try? JSONSerialization.jsonObject(with: Data(json.utf8))) as? [String: Any]
    }
    let answer: [String: Any]
    switch provider {
    case .anthropic: answer = try anthropic(events)
    case .openAI: answer = try openAI(events)
    }
    return try JSONSerialization.data(withJSONObject: answer)
  }

  /// Rebuilds the message's content blocks: text is joined from its deltas and each
  /// citation is put back on its block. A stream that names an error, or that ends before
  /// `message_stop`, is not an answer.
  private static func anthropic(_ events: [[String: Any]]) throws -> [String: Any] {
    var blocks: [Int: [String: Any]] = [:]
    var stopReason: Any = NSNull()
    var finished = false
    for event in events {
      switch event["type"] as? String {
      case "content_block_start":
        guard let index = event["index"] as? Int else { continue }
        blocks[index] = event["content_block"] as? [String: Any] ?? [:]
      case "content_block_delta":
        guard let index = event["index"] as? Int, let delta = event["delta"] as? [String: Any]
        else { continue }
        switch delta["type"] as? String {
        case "text_delta":
          let text = blocks[index]?["text"] as? String ?? ""
          blocks[index, default: [:]]["text"] = text + (delta["text"] as? String ?? "")
        case "citations_delta":
          guard let citation = delta["citation"] else { continue }
          let cited = blocks[index]?["citations"] as? [Any] ?? []
          blocks[index, default: [:]]["citations"] = cited + [citation]
        default: continue
        }
      case "message_delta":
        if let reason = (event["delta"] as? [String: Any])?["stop_reason"] { stopReason = reason }
      case "message_stop": finished = true
      case "error": throw AIError.unavailable(nil)
      default: continue
      }
    }
    guard finished else { throw AIError.invalidResponse }
    return [
      "content": blocks.keys.sorted().compactMap { blocks[$0] }, "stop_reason": stopReason,
    ]
  }

  /// The finished response rides whole on the last event.
  private static func openAI(_ events: [[String: Any]]) throws -> [String: Any] {
    for event in events.reversed() {
      switch event["type"] as? String {
      case "response.completed", "response.incomplete":
        guard let response = event["response"] as? [String: Any] else { continue }
        return response
      case "response.failed", "error": throw AIError.unavailable(nil)
      default: continue
      }
    }
    throw AIError.invalidResponse
  }
}

/// One AI call: refused before any I/O without disclosure and key, retried with
/// backoff on 429 and 5xx (max 3 attempts, waiting as long as the provider asks, or giving
/// up at once if that is more than `longestWait`), never after a timeout or a dropped
/// connection, and only ever returns schema-valid JSON. Answers are streamed, so a long one does not time out half way.
public struct AIClient: Sendable {
  public static let maxAttempts = 3
  /// The most a `retry-after` is waited out; a provider asking for longer is busy enough
  /// that the person hears about it at once instead.
  public static let longestWait: Duration = .seconds(30)

  let transport: any Transport
  let key: @Sendable (AIProviderKind) -> String?
  let disclosureAccepted: @Sendable (AIProviderKind) -> Bool
  let sleep: @Sendable (Duration) async throws -> Void
  let backoff: Duration

  public init(
    transport: any Transport,
    key: @escaping @Sendable (AIProviderKind) -> String?,
    disclosureAccepted: @escaping @Sendable (AIProviderKind) -> Bool,
    backoff: Duration = .seconds(2),
    sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  ) {
    self.transport = transport
    self.key = key
    self.disclosureAccepted = disclosureAccepted
    self.backoff = backoff
    self.sleep = sleep
  }

  /// `effort` is "low", "medium" or "high"; nil leaves the provider's default.
  public func send(
    _ payload: AIRequestPayload, provider: AIProviderKind, model: String, effort: String? = nil
  ) async throws -> AIResult {
    guard disclosureAccepted(provider) else { throw AIError.disclosureNotAccepted }
    guard let apiKey = key(provider), !apiKey.isEmpty else { throw AIError.noKey }
    let request = try Self.request(
      payload, provider: provider, model: model, key: apiKey, effort: effort)
    let body = try await perform(request, provider: provider)
    return try Self.parse(body, payload: payload, provider: provider)
  }

  /// Searches the web for `question` and returns what the provider found, in its own words,
  /// with the pages its answer cites. Only `question` and `system` are sent. Anthropic uses
  /// its web search tool (billed per search on the user's key); OpenAI its web_search tool.
  /// With `domains`, the search is kept to those sites. A provider that refuses the list
  /// (HTTP 400, before any search runs or is billed) is asked once more on the open web, so
  /// one call never costs more than `maxSearches` searches.
  public func research(
    _ question: String, system: String, provider: AIProviderKind, model: String,
    maxSearches: Int = 3, domains: [String] = []
  ) async throws -> WebResearch {
    guard disclosureAccepted(provider) else { throw AIError.disclosureNotAccepted }
    guard let apiKey = key(provider), !apiKey.isEmpty else { throw AIError.noKey }
    func ask(_ domains: [String]) async throws -> WebResearch {
      let request = try Self.researchRequest(
        question, system: system, provider: provider, model: model, key: apiKey,
        maxSearches: maxSearches, domains: domains)
      let body = try await perform(request, provider: provider)
      return try Self.parseResearch(body, provider: provider)
    }
    guard !domains.isEmpty else { return try await ask([]) }
    do {
      return try await ask(domains)
    } catch AIError.http(400) {
      return try await ask([])
    }
  }

  /// Sends one request with retries and returns the body of a 2xx answer.
  private func perform(_ request: URLRequest, provider: AIProviderKind) async throws -> Data {
    for attempt in 1...Self.maxAttempts {
      let result: HTTPResult
      do {
        result = try await transport.send(request)
      } catch let error as URLError where error.code == .cancelled {
        throw AIError.cancelled
      } catch is CancellationError {
        throw AIError.cancelled
      } catch let error as URLError
        where [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(
          error.code)
      {
        throw AIError.offline
      } catch let error as URLError
        where [.timedOut, .networkConnectionLost].contains(error.code)
      {
        // The provider may have received, and billed, the request: never send it again.
        throw AIError.unavailable(nil)
      } catch {
        if attempt == Self.maxAttempts { throw AIError.unavailable(nil) }
        try await pause(attempt)
        continue
      }
      switch result.status {
      case 200..<300: return try StreamedAnswer.whole(result.body, provider: provider)
      case 401: throw AIError.keyRejected
      case 429, 500...599:
        if attempt == Self.maxAttempts { throw AIError.unavailable(result.status) }
        let asked = result.retryAfter.flatMap { $0.isFinite && $0 > 0 ? $0 : nil }
        if let asked, asked > Self.longestWait / .seconds(1) {
          throw AIError.unavailable(result.status)
        }
        try await pause(attempt, asked: asked.map { .seconds($0) })
      default: throw AIError.http(result.status)
      }
    }
    throw AIError.unavailable(nil)
  }

  /// The models this key can use, newest first as the provider lists them. Also checks the
  /// key: a rejected one throws `keyRejected`. Sends only the key, never user data.
  public func models(_ provider: AIProviderKind) async throws -> [String] {
    guard let apiKey = key(provider), !apiKey.isEmpty else { throw AIError.noKey }
    var request: URLRequest
    switch provider {
    case .anthropic:
      request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/models?limit=1000")!)
      request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    case .openAI:
      request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!)
      request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization")
    }
    request.timeoutInterval = 30
    let result: HTTPResult
    do {
      result = try await transport.send(request)
    } catch let error as URLError
      where [.notConnectedToInternet, .dataNotAllowed, .internationalRoamingOff].contains(
        error.code)
    {
      throw AIError.offline
    } catch {
      throw AIError.unavailable(nil)
    }
    switch result.status {
    case 200..<300: break
    case 401, 403: throw AIError.keyRejected
    default: throw AIError.http(result.status)
    }
    guard let root = try? JSONSerialization.jsonObject(with: result.body) as? [String: Any],
      let data = root["data"] as? [[String: Any]]
    else { throw AIError.invalidResponse }
    let ids = data.compactMap { $0["id"] as? String }
    guard provider == .openAI else { return ids }
    // OpenAI lists every model it has; keep the chat ones that take a JSON schema.
    let skip = ["audio", "realtime", "tts", "transcribe", "image", "search", "embedding"]
    return ids.filter { id in
      (id.hasPrefix("gpt-") || (id.hasPrefix("o") && id.dropFirst().first?.isNumber == true))
        && !skip.contains { id.contains($0) }
    }.sorted(by: >)
  }

  private func pause(_ attempt: Int, asked: Duration? = nil) async throws {
    let wait = max(backoff * (1 << (attempt - 1)), asked ?? .zero)
    do { try await sleep(wait) } catch { throw AIError.cancelled }
  }

  // MARK: Requests

  static func request(
    _ payload: AIRequestPayload, provider: AIProviderKind, model: String, key: String,
    effort: String? = nil
  ) throws -> URLRequest {
    var request: URLRequest
    let body: [String: Any]
    let image = payload.imageJPEG?.base64EncodedString()
    switch provider {
    case .anthropic:
      request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
      request.setValue(key, forHTTPHeaderField: "x-api-key")
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      var content: [[String: Any]] = []
      if let image {
        content.append([
          "type": "image",
          "source": ["type": "base64", "media_type": "image/jpeg", "data": image],
        ])
      }
      content.append(["type": "text", "text": payload.userText])
      // Structured output, not a forced tool: current Claude models refuse forced tool_choice.
      var output: [String: Any] = [
        "format": ["type": "json_schema", "schema": payload.schema.jsonObject]
      ]
      if let effort { output["effort"] = effort }
      body = [
        "model": model, "max_tokens": 16000, "system": payload.system,
        "messages": [["role": "user", "content": content]],
        "output_config": output, "stream": true,
      ]
    case .openAI:
      request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
      request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
      var content: [[String: Any]] = [["type": "input_text", "text": payload.userText]]
      if let image {
        content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(image)"])
      }
      var openAIBody: [String: Any] = [
        "model": model, "instructions": payload.system, "stream": true,
        "input": [["role": "user", "content": content]],
        "text": [
          "format": [
            "type": "json_schema", "name": payload.schemaName, "strict": true,
            "schema": payload.schema.jsonObject,
          ]
        ],
      ]
      if let effort { openAIBody["reasoning"] = ["effort": effort] }
      body = openAIBody
    }
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    return request
  }

  static func researchRequest(
    _ question: String, system: String, provider: AIProviderKind, model: String, key: String,
    maxSearches: Int, domains: [String] = []
  ) throws -> URLRequest {
    var request: URLRequest
    let body: [String: Any]
    switch provider {
    case .anthropic:
      request = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
      request.setValue(key, forHTTPHeaderField: "x-api-key")
      request.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
      // The basic tool works on every model a key may pick; no structured output here,
      // because web search answers always carry citations.
      var tool: [String: Any] = [
        "type": "web_search_20250305", "name": "web_search", "max_uses": maxSearches,
      ]
      if !domains.isEmpty { tool["allowed_domains"] = domains }
      body = [
        "model": model, "max_tokens": 8000, "system": system,
        "messages": [["role": "user", "content": question]],
        "tools": [tool], "stream": true,
      ]
    case .openAI:
      request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!)
      request.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization")
      var tool: [String: Any] = ["type": "web_search"]
      if !domains.isEmpty { tool["filters"] = ["allowed_domains": domains] }
      body = [
        "model": model, "instructions": system, "input": question,
        "tools": [tool], "max_tool_calls": maxSearches, "stream": true,
      ]
    }
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.setValue("application/json", forHTTPHeaderField: "content-type")
    request.httpBody = try JSONSerialization.data(withJSONObject: body, options: .sortedKeys)
    return request
  }

  /// The answer's text and the pages it cites, in order, without repeats. Sources come
  /// only from the provider's citations, never from the model's own text, so every one is
  /// a page the search returned.
  static func parseResearch(_ data: Data, provider: AIProviderKind) throws -> WebResearch {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw AIError.invalidResponse
    }
    let blocks: [[String: Any]]
    let citationKey: String
    switch provider {
    case .anthropic:
      blocks = (root["content"] as? [[String: Any]] ?? []).filter {
        $0["type"] as? String == "text"
      }
      citationKey = "citations"
    case .openAI:
      blocks = (root["output"] as? [[String: Any]] ?? [])
        .filter { $0["type"] as? String == "message" }
        .flatMap { $0["content"] as? [[String: Any]] ?? [] }
        .filter { $0["type"] as? String == "output_text" }
      citationKey = "annotations"
    }
    var sources: [WebSource] = []
    for citation in blocks.flatMap({ $0[citationKey] as? [[String: Any]] ?? [] }) {
      guard let raw = citation["url"] as? String, let url = URL(string: raw),
        url.scheme == "https", !sources.contains(where: { $0.url == url })
      else { continue }
      let title = (citation["title"] as? String ?? "").trimmingCharacters(in: .whitespaces)
      sources.append(WebSource(title: title.isEmpty ? url.host() ?? raw : title, url: url))
    }
    let text = blocks.compactMap { $0["text"] as? String }.joined()
      .trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { throw AIError.invalidResponse }
    return WebResearch(notes: text, sources: sources)
  }

  // MARK: Responses

  static func parse(_ data: Data, payload: AIRequestPayload, provider: AIProviderKind) throws
    -> AIResult
  {
    guard let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
      throw AIError.invalidResponse
    }
    let answer: Any?
    switch provider {
    case .anthropic:
      let text =
        (root["content"] as? [[String: Any]] ?? [])
        .first { $0["type"] as? String == "text" }?["text"] as? String
      answer = text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    case .openAI:
      let text =
        (root["output"] as? [[String: Any]] ?? [])
        .filter { $0["type"] as? String == "message" }
        .flatMap { $0["content"] as? [[String: Any]] ?? [] }
        .first { $0["type"] as? String == "output_text" }?["text"] as? String
      answer = text.flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) }
    }
    guard let answer, payload.schema.validates(answer),
      let json = try? JSONSerialization.data(withJSONObject: answer, options: .sortedKeys)
    else { throw AIError.invalidResponse }
    return AIResult(json: json)
  }
}
