import Foundation
import HTTPTypes
import OpenAPIRuntime

/// The human-readable reason in a Stream API error body, such as "The maximum of 3 concurrent live
/// streams was reached…".
///
/// The API answers in two shapes:
///
/// - its own: `{"data": ["Title cannot be null"], "success": false, "message": "Invalid request"}`.
///   `data` holds the specific reasons; `message` is only the generic summary.
/// - ASP.NET validation problems (`application/problem+json`):
///   `{"title": "One or more validation errors occurred.", "errors": {"$.foo": ["…"]}}`.
///
/// The specific reasons win, joined with "; ". A body that isn't JSON is used as is when it is
/// short plain text (not an HTML error page). Matches the Android SDK.
enum ServerErrorReason {
  static let maxPlainTextLength = 300

  static func parse(_ data: Data) -> String? {
    guard let text = String(data: data, encoding: .utf8) else { return nil }
    return parse(text)
  }

  static func parse(_ body: String) -> String? {
    let text = body.trimmingCharacters(in: .whitespacesAndNewlines)
    guard !text.isEmpty else { return nil }
    guard let json = try? JSONSerialization.jsonObject(with: Data(text.utf8), options: [.fragmentsAllowed]),
          let object = json as? [String: Any]
    else {
      return text.hasPrefix("<") || text.count > maxPlainTextLength ? nil : text
    }

    var reasons: [String] = []
    if let data = object["data"] {
      collectStrings(data, into: &reasons)
    }
    if let errors = object["errors"] as? [String: Any] {
      for key in errors.keys.sorted() {
        collectStrings(errors[key]!, into: &reasons)
      }
    }
    if !reasons.isEmpty {
      return reasons.joined(separator: "; ")
    }
    for key in ["message", "Message", "title"] {
      if let value = object[key] as? String, !value.trimmingCharacters(in: .whitespaces).isEmpty {
        return value
      }
    }
    return nil
  }

  private static func collectStrings(_ value: Any, into reasons: inout [String]) {
    switch value {
    case let array as [Any]:
      array.forEach { collectStrings($0, into: &reasons) }
    case let string as String:
      if !string.trimmingCharacters(in: .whitespaces).isEmpty { reasons.append(string) }
    default:
      break
    }
  }
}

/// Collects the server's reason from a failed response while a ``LiveStreamRepository`` call runs.
///
/// The generated client drops the body of a documented error status (such as a 400 without a
/// schema), so ``ServerErrorReasonMiddleware`` reads it on the way in and leaves the reason here.
/// Bound per call through a task-local, so other users of the generated client are unaffected.
final class ServerErrorReasonRecorder: @unchecked Sendable {
  @TaskLocal static var current: ServerErrorReasonRecorder?

  private let lock = NSLock()
  private var storedReason: String?

  var reason: String? {
    lock.lock()
    defer { lock.unlock() }
    return storedReason
  }

  func record(_ reason: String?) {
    lock.lock()
    defer { lock.unlock() }
    storedReason = reason
  }
}

/// Reads the body of a failed response into the current ``ServerErrorReasonRecorder``, and hands
/// the generated client an identical body, so an undocumented status still carries it.
///
/// Does nothing when no recorder is bound or the response succeeded.
struct ServerErrorReasonMiddleware: ClientMiddleware {
  /// Error bodies are short; anything longer is cut, not read whole.
  static let maxBodyLength = 64 * 1024

  func intercept(
    _ request: HTTPRequest,
    body: HTTPBody?,
    baseURL: URL,
    operationID: String,
    next: (HTTPRequest, HTTPBody?, URL) async throws -> (HTTPResponse, HTTPBody?)
  ) async throws -> (HTTPResponse, HTTPBody?) {
    let (response, responseBody) = try await next(request, body, baseURL)
    guard let recorder = ServerErrorReasonRecorder.current,
          response.status.kind == .clientError || response.status.kind == .serverError,
          let responseBody
    else {
      return (response, responseBody)
    }
    guard let data = try? await Data(collecting: responseBody, upTo: Self.maxBodyLength) else {
      // Too long or unreadable: no reason, and the body was consumed, so pass none on.
      recorder.record(nil)
      return (response, nil)
    }
    recorder.record(ServerErrorReason.parse(data))
    return (response, HTTPBody(data))
  }
}
