import Foundation

enum OnboardingUpdateCheck {
    enum Result: Sendable {
        case upToDate
        case updateAvailable(latest: String)
    }

    static func check(
        feedURL: URL,
        currentVersion: String,
        timeout: TimeInterval = 3,
        completion: @escaping @MainActor @Sendable (Result) -> Void
    ) {
        var request = URLRequest(url: feedURL)
        request.timeoutInterval = timeout
        request.cachePolicy = .reloadIgnoringLocalCacheData

        Task { [request] in
            let result: Result
            if let data = try? await download(request), let latest = parseLatestVersion(from: data),
               versionIsNewer(latest, than: currentVersion) {
                result = .updateAvailable(latest: latest)
            } else {
                result = .upToDate
            }
            await MainActor.run { completion(result) }
        }
    }

    private static let bodyLimit = 256 * 1024

    private final class HTTPSRedirects: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(request.url?.scheme?.lowercased() == "https" ? request : nil)
        }
    }

    private static func download(_ request: URLRequest) async throws -> Data? {
        guard request.url?.scheme?.lowercased() == "https" else { return nil }
        let (bytes, response) = try await URLSession.shared.bytes(for: request, delegate: HTTPSRedirects())
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= bodyLimit else { return nil }
        var data = Data()
        for try await byte in bytes {
            guard data.count < bodyLimit else { return nil }
            data.append(byte)
        }
        return data
    }

    static func parseLatestVersion(from data: Data) -> String? {
        guard data.count <= bodyLimit, !data.contains(0),
              data.range(of: Data("<!DOCTYPE".utf8)) == nil, let xml = String(data: data, encoding: .utf8),
              let doc = try? XMLDocument(xmlString: xml, options: .nodeLoadExternalEntitiesNever),
              let root = doc.rootElement(),
              let channel = root.elements(forName: "channel").first,
              let firstItem = channel.elements(forName: "item").first else {
            return nil
        }
        let versionEl = firstItem.elements(forName: "sparkle:shortVersionString").first
        guard let version = versionEl?.stringValue?.trimmingCharacters(in: .whitespacesAndNewlines),
              version.utf8.count <= 64,
              version.wholeMatch(of: #/[0-9]+(\.[0-9]+){1,3}/#) != nil else { return nil }
        return version
    }

    static func versionIsNewer(_ candidate: String, than current: String) -> Bool {
        let a = candidate.split(separator: ".").map { Int($0) ?? 0 }
        let b = current.split(separator: ".").map { Int($0) ?? 0 }
        let len = max(a.count, b.count)
        for i in 0..<len {
            let lhs = i < a.count ? a[i] : 0
            let rhs = i < b.count ? b[i] : 0
            if lhs != rhs { return lhs > rhs }
        }
        return false
    }
}
