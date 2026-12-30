import Foundation

enum SuggestionQuery: Hashable {
    case pinyin(String)
    case prediction(String)
}

/// Only this client may send queries off device. No host text, cookies or redirects.
struct BaiduSuggestionClient {
    private final class NoRedirect: NSObject, URLSessionTaskDelegate {
        func urlSession(_ session: URLSession, task: URLSessionTask,
                        willPerformHTTPRedirection response: HTTPURLResponse,
                        newRequest request: URLRequest,
                        completionHandler: @escaping (URLRequest?) -> Void) {
            completionHandler(nil)
        }
    }

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.timeoutIntervalForRequest = 2
        config.timeoutIntervalForResource = 3
        config.httpMaximumConnectionsPerHost = 2
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: NoRedirect(), delegateQueue: nil)
    }()

    static func warmUp(pinyin: Bool, prediction: Bool) {
        var hosts: [String] = []
        if pinyin { hosts.append("https://olimenew.baidu.com/py") }
        if prediction { hosts.append("https://suggestion.baidu.com/su") }
        for raw in hosts {
            guard let url = URL(string: raw) else { continue }
            var req = URLRequest(url: url)
            req.httpMethod = "HEAD"
            req.timeoutInterval = 1.5
            let task = session.dataTask(with: req) { _, _, _ in }
            task.resume()
        }
    }

    static func request(for query: SuggestionQuery) -> URLRequest? {
        var url = URLComponents()
        url.scheme = "https"
        switch query {
        case let .pinyin(pinyin):
            guard (4...64).contains(pinyin.utf8.count),
                  pinyin.utf8.allSatisfy({ (97...122).contains($0) }) else { return nil }
            url.host = "olimenew.baidu.com"
            url.path = "/py"
            url.queryItems = [
                URLQueryItem(name: "input", value: pinyin),
                URLQueryItem(name: "inputtype", value: "py"),
                URLQueryItem(name: "resultcoding", value: "utf-8")
            ]
        case let .prediction(word):
            guard (1...8).contains(word.unicodeScalars.count),
                  word.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return nil }
            url.host = "suggestion.baidu.com"
            url.path = "/su"
            url.queryItems = [
                URLQueryItem(name: "wd", value: word),
                URLQueryItem(name: "action", value: "opensearch"),
                URLQueryItem(name: "ie", value: "utf-8"),
                URLQueryItem(name: "oe", value: "utf-8")
            ]
        }
        return url.url.map { URLRequest(url: $0) }
    }

    static func fetch(_ query: SuggestionQuery) async throws -> [String] {
        guard let request = request(for: query) else { return [] }
        try Task.checkCancellation()
        let (bytes, response) = try await session.bytes(for: request)
        let limit = 32 * 1024
        defer { bytes.task.cancel() }
        guard (response as? HTTPURLResponse)?.statusCode == 200,
              response.expectedContentLength <= limit else { return [] }

        var data = Data()
        for try await byte in bytes {
            guard data.count < limit else { return [] }
            data.append(byte)
        }
        switch query {
        case let .pinyin(pinyin): return parse(data, pinyin: pinyin)
        case let .prediction(word): return continuations(data, after: word)
        }
    }

    static func continuations(_ data: Data, after word: String) -> [String] {
        guard let root = try? JSONSerialization.jsonObject(with: data) as? [Any],
              root.count >= 2, root[0] as? String == word, let rows = root[1] as? [String] else { return [] }
        let suffixes: [String] = rows.compactMap { phrase in
            guard phrase.hasPrefix(word) else { return nil }
            let suffix = phrase.dropFirst(word.count)
            guard (1...4).contains(suffix.unicodeScalars.count),
                  suffix.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return nil }
            return String(suffix)
        }
        // Prefer short completions to longer search phrases.
        return suffixes.sorted { $0.count < $1.count }
    }

    static func parse(_ data: Data, pinyin: String) -> [String] {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              json["status"] as? String == "T", json["errno"] as? String == "0",
              let rows = (json["result"] as? [[[Any]]])?.first else { return [] }

        return rows.compactMap { row in
            // A tap replaces the entire composition. Ignore prefix-only and unrelated matches.
            guard row.count >= 3, let text = row[0] as? String,
                  let metadata = row[2] as? [String: Any],
                  let reading = metadata["pinyin"] as? String,
                  reading.filter({ $0 != "'" }) == pinyin,
                  (1...32).contains(text.unicodeScalars.count),
                  text.unicodeScalars.allSatisfy({ $0.properties.isIdeographic }) else { return nil }
            return text
        }
    }
}
