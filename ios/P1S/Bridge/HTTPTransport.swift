import Foundation

/// Does the HTTP for the Rust Explore code with URLSession.
///
/// Rust calls `send` from one of its own background threads and waits for
/// the answer, so this blocks that thread (never the main thread) until the
/// request finishes. Non-2xx answers are returned, not thrown: Rust decides
/// what a 401 or 429 means.
final class URLSessionTransport: NSObject, HttpTransport, URLSessionTaskDelegate, @unchecked Sendable {
    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 60 * 30
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    func send(request: HttpRequest) throws -> HttpResponse {
        guard let url = URL(string: request.url) else {
            throw TransportError.Failed(message: "bad address \(request.url)")
        }
        var urlRequest = URLRequest(url: url)
        urlRequest.httpMethod = request.method
        urlRequest.timeoutInterval = TimeInterval(request.timeoutSeconds)
        for header in request.headers {
            urlRequest.setValue(header.value, forHTTPHeaderField: header.name)
        }
        if !request.body.isEmpty { urlRequest.httpBody = request.body }

        // A download task writes the body to a file first, so its size can
        // be checked before it's loaded. A data task holds the whole body in
        // memory, and a wrong link to a multi-gigabyte file would get the app
        // killed before Rust's own size check ran.
        let done = DispatchSemaphore(value: 0)
        let box = ResultBox()
        let limit = Self.maxBodyBytes
        let task = session.downloadTask(with: urlRequest) { file, response, error in
            defer { done.signal() }
            if let error {
                box.result = .failure(TransportError.Failed(message: error.localizedDescription))
                return
            }
            guard let http = response as? HTTPURLResponse else {
                box.result = .failure(TransportError.Failed(message: "not an HTTP answer"))
                return
            }
            var body = Data()
            if let file {
                let size = (try? file.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                guard size <= limit else {
                    box.result = .failure(TransportError.Failed(message: "the file is too big for the iPad (over 500 MB)"))
                    return
                }
                do {
                    body = try Data(contentsOf: file, options: .mappedIfSafe)
                } catch {
                    box.result = .failure(TransportError.Failed(message: "couldn't read the download: \(error.localizedDescription)"))
                    return
                }
            }
            let headers = http.allHeaderFields.compactMap { key, value -> HttpHeader? in
                guard let name = key as? String else { return nil }
                return HttpHeader(name: name, value: "\(value)")
            }
            box.result = .success(HttpResponse(status: UInt16(clamping: http.statusCode), headers: headers, body: body))
        }
        task.resume()
        done.wait()
        return try box.result.get()
    }

    /// Same limit as the Rust side (`MAX_DOWNLOAD`, 500 MB).
    static let maxBodyBytes = 500 * 1024 * 1024

    /// Written once by the URLSession callback, read after the semaphore.
    private final class ResultBox: @unchecked Sendable {
        var result: Result<HttpResponse, Error> = .failure(TransportError.Failed(message: "no answer"))
    }

    /// Thingiverse downloads redirect to a file host. Keep the app token on
    /// the host it was meant for: drop Authorization when a redirect changes host.
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        var next = request
        let from = task.originalRequest?.url
        let movedHost = from?.host?.lowercased() != request.url?.host?.lowercased()
        let downgraded = from?.scheme == "https" && request.url?.scheme != "https"
        if movedHost || downgraded {
            next.setValue(nil, forHTTPHeaderField: "Authorization")
        }
        completionHandler(next)
    }

    /// The paired PC (`p1s-server`) has its own certificate: only that one
    /// is accepted for its address. Every other host gets the system's checks.
    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        PCServerClient.answerPinned(challenge, completionHandler)
    }
}
