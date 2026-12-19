import Foundation

/// THE network layer (7.0). One client for app + widget:
/// same base, session, coalescing, TTL cache, GET retry and
/// human errors everywhere. Screens never touch URLSession
/// directly — YangAPI (app) and WidgetKey (widget) are thin
/// auth wrappers over this. Foundation-only so the widget
/// extension can share the file.
enum YangNet {
    static let base = URL(string: "https://113.44.75.227")!

    struct Error: LocalizedError {
        var message: String
        var status: Int = 0
        var errorDescription: String? { message }
    }

    /// JSON session: no cookies, no local cache (server state
    /// must never come from a stale copy), 20s request cap.
    static let session: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 20
        config.httpMaximumConnectionsPerHost = 6
        return URLSession(configuration: config)
    }()

    /// Big-file session (originals, IPA): same rules, long
    /// resource window so a slow LAN trickle is not killed.
    static let downloadSession: URLSession = {
        let config = URLSessionConfiguration.default
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        config.timeoutIntervalForRequest = 30
        config.timeoutIntervalForResource = 600
        return URLSession(configuration: config)
    }()

    static func url(_ path: String) -> URL {
        if path.hasPrefix("http://") || path.hasPrefix("https://"),
           let absolute = URL(string: path) {
            return absolute
        }
        if let url = URL(string: path, relativeTo: base) {
            return url.absoluteURL
        }
        var allowed = CharacterSet.urlPathAllowed
        allowed.insert(charactersIn: "?&=+%")
        let encoded = path.addingPercentEncoding(
            withAllowedCharacters: allowed) ?? path
        return URL(string: encoded, relativeTo: base)?.absoluteURL
            ?? base
    }

    static func request(_ path: String, method: String = "GET",
                        body: [String: Any]? = nil,
                        token: String? = nil,
                        timeout: TimeInterval? = nil) -> URLRequest {
        var request = URLRequest(url: url(path))
        request.httpMethod = method
        request.cachePolicy = .reloadIgnoringLocalCacheData
        if let timeout { request.timeoutInterval = timeout }
        let version = Bundle.main
            .infoDictionary?["CFBundleShortVersionString"]
            as? String ?? ""
        request.setValue("YANG/" + version,
                         forHTTPHeaderField: "User-Agent")
        if let token, !token.isEmpty {
            request.setValue("Bearer " + token,
                             forHTTPHeaderField: "Authorization")
        }
        if let body {
            request.setValue("application/json",
                             forHTTPHeaderField: "Content-Type")
            request.httpBody = try? JSONSerialization.data(
                withJSONObject: body)
        }
        return request
    }

    /// Human message for any transport/status failure; every
    /// screen shows this instead of raw codes.
    static func friendly(_ error: Swift.Error) -> String {
        if let api = error as? Error { return api.message }
        if error is DecodingError {
            return "服务器数据格式异常，请稍后重试"
        }
        if let url = error as? URLError {
            switch url.code {
            case .timedOut: return "网络超时，请稍后重试"
            case .notConnectedToInternet, .networkConnectionLost:
                return "网络已断开，恢复后重试"
            case .cannotConnectToHost, .cannotFindHost:
                return "连不上服务器，请稍后重试"
            case .cancelled: return "已取消"
            case .secureConnectionFailed,
                 .serverCertificateUntrusted,
                 .serverCertificateHasBadDate,
                 .serverCertificateNotYetValid,
                 .serverCertificateHasUnknownRoot:
                return "安全连接失败，请检查网络后重试"
            case .dataNotAllowed, .internationalRoamingOff:
                return "当前网络不允许联网，请检查设置"
            default: return "网络异常，请稍后重试"
            }
        }
        return "操作失败，请稍后重试"
    }

    // In-flight GETs by URL: pollers, page appearances and
    // widgets routinely ask for the same endpoint in the
    // same second; they share one request instead of racing.
    private static let lock = NSLock()
    private static var inflight: [String: Task<Data, Swift.Error>] = [:]
    // Opt-in TTL cache for slow-changing GETs (update channel,
    // capsule for widgets). A write to the same path drops it.
    private static var cache: [String: (at: Date, data: Data)] = [:]

    static func invalidateCache(pathPrefix: String? = nil) {
        lock.lock()
        if let pathPrefix {
            cache = cache.filter { !$0.key.contains(pathPrefix) }
        } else {
            cache = [:]
        }
        lock.unlock()
    }

    @discardableResult
    static func data(_ request: URLRequest,
                     cacheTTL: TimeInterval = 0,
                     retry: Bool = true) async throws -> Data {
        let isGET = (request.httpMethod ?? "GET") == "GET"
        guard isGET, let url = request.url?.absoluteString else {
            let result = try await perform(request, retry: false)
            if let path = request.url?.path {
                invalidateCache(pathPrefix: path)
            }
            return result
        }
        if cacheTTL > 0 {
            lock.lock()
            if let hit = cache[url],
               Date().timeIntervalSince(hit.at) < cacheTTL {
                lock.unlock()
                return hit.data
            }
            lock.unlock()
        }
        lock.lock()
        if let existing = inflight[url] {
            lock.unlock()
            return try await existing.value
        }
        let task = Task.detached(priority: .userInitiated) {
            try await perform(request, retry: retry)
        }
        inflight[url] = task
        lock.unlock()
        defer {
            lock.lock()
            if inflight[url] == task { inflight[url] = nil }
            lock.unlock()
        }
        let result = try await task.value
        if cacheTTL > 0 {
            lock.lock()
            if cache.count > 64 { cache = [:] }
            cache[url] = (Date(), result)
            lock.unlock()
        }
        return result
    }

    private static func perform(
        _ request: URLRequest, retry: Bool) async throws -> Data {
        // Idempotent GETs retry once on transport/5xx so a
        // transient blip never surfaces as a scary error;
        // writes never auto-retry (callers own that).
        let isGET = (request.httpMethod ?? "GET") == "GET"
        var last: Swift.Error = Error(message: "请求失败")
        for attempt in 0..<((isGET && retry) ? 2 : 1) {
            if attempt > 0 {
                try? await Task.sleep(nanoseconds: 800_000_000)
            }
            do {
                let (data, response) =
                    try await session.data(for: request)
                let status = (response as? HTTPURLResponse)?
                    .statusCode ?? 0
                if (200..<300).contains(status) { return data }
                let object = (try? JSONSerialization
                    .jsonObject(with: data)) as? [String: Any]
                let server = object?["error"] as? String
                let message: String
                switch status {
                case 401: message = "配对已失效，请重新配对"
                case 403: message = server ?? "没有权限执行这个操作"
                case 404: message = server ?? "内容不存在或已删除"
                case 429: message = "操作太频繁，稍等一下再试"
                case 500...599: message = "服务器忙，请稍后重试"
                default: message = server ?? "请求失败，请稍后重试"
                }
                last = Error(message: message, status: status)
                if status < 500 { throw last }
            } catch let error as Error {
                if error.status > 0 && error.status < 500 {
                    throw error
                }
                last = error
            } catch {
                if error is CancellationError { throw error }
                last = Error(message: friendly(error))
            }
        }
        throw last
    }

    static func json(_ request: URLRequest,
                     cacheTTL: TimeInterval = 0)
        async throws -> [String: Any] {
        let data = try await data(request, cacheTTL: cacheTTL)
        return await Task.detached(priority: .userInitiated) {
            ((try? JSONSerialization.jsonObject(with: data))
                as? [String: Any]) ?? [:]
        }.value
    }

    static func decode<T: Decodable>(
        _ type: T.Type, _ request: URLRequest,
        cacheTTL: TimeInterval = 0) async throws -> T {
        let data = try await data(request, cacheTTL: cacheTTL)
        return try await Task.detached(priority: .userInitiated) {
            try JSONDecoder().decode(T.self, from: data)
        }.value
    }
}
