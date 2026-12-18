import CryptoKit
import Foundation
import Security
import UIKit

/// The person's PC, paired with `p1s-server pair`.
struct PCPairing: Codable, Equatable {
    /// `https://192.168.1.20:8766`
    var url: String
    /// SHA-256 of the PC's certificate, lower-case hex. Nothing else is trusted.
    var fingerprint: String
    /// The PC's host name.
    var name: String
    var pairedAt: Date

    var host: String? { URL(string: url)?.host() }
    var port: Int? { URL(string: url)?.port }
    /// The first 16 characters, as `p1s-server pair` prints them.
    var shortFingerprint: String { String(fingerprint.prefix(16)) }
}

/// Talks to the paired PC: pairing, health, and camera frames for failure
/// detection. Every connection is HTTPS pinned to the PC's certificate.
///
/// `analyse` is called on the camera thread; the rest from the main actor.
final class PCServerClient: NSObject, URLSessionDelegate, @unchecked Sendable {
    static let shared = PCServerClient()

    private static let pairingKey = "pc.pairing"
    private static let keychainService = "app.p1s.pcserver"

    private let lock = NSLock()
    private var pairing: PCPairing?
    private var token: String?
    /// One frame at a time; frames that come while one is out are measured
    /// on the iPad instead, so detection never falls behind.
    private var frameInFlight = false
    /// After a failure, frames stay on the iPad until then.
    private var offlineUntil: Date = .distantPast
    private var _lastError: String?
    private var _framesSent = 0
    /// Why the last frame stayed on the iPad, if it did.
    var lastError: String? { lock.withLock { _lastError } }
    /// Frames the PC has measured since launch.
    var framesSent: Int { lock.withLock { _framesSent } }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForRequest = 4
        config.waitsForConnectivity = false
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    override init() {
        super.init()
        if let data = UserDefaults.standard.data(forKey: Self.pairingKey),
           let saved = try? JSONDecoder().decode(PCPairing.self, from: data) {
            pairing = saved
            token = Keychain.read(service: Self.keychainService, account: "token")
        }
    }

    var current: PCPairing? {
        lock.lock(); defer { lock.unlock() }
        return token == nil ? nil : pairing
    }

    /// The fingerprint to require for this host and port, if it is the PC.
    static func pinnedFingerprint(host: String, port: Int) -> String? {
        guard let p = shared.current, p.host?.lowercased() == host.lowercased(), p.port == port else { return nil }
        return p.fingerprint
    }

    static func fingerprint(of trust: SecTrust) -> String? {
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate], let leaf = chain.first else {
            return nil
        }
        let der = SecCertificateCopyData(leaf) as Data
        return SHA256.hash(data: der).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: Pairing

    enum PairFailure: LocalizedError {
        case message(String)
        var errorDescription: String? {
            switch self { case .message(let m): m }
        }
    }

    /// Pair with what the person scanned or typed. `address` is used when
    /// the input is a bare code. Returns the saved pairing.
    @MainActor
    func pair(input: String, address: String?) async throws -> PCPairing {
        let ticket = try pairingParse(input: input)
        guard let url = ticket.url ?? Self.addressURL(address) else {
            throw PairFailure.message("Type the PC's address, shown by p1s-server pair, like 192.168.1.20:8766")
        }
        let deviceName = UIDevice.current.name
        let checker = PairingChecker(input: input)
        let pairSession = URLSession(configuration: .ephemeral, delegate: checker, delegateQueue: nil)
        defer { pairSession.finishTasksAndInvalidate() }

        guard let endpoint = URL(string: url + "/v1/pair") else {
            throw PairFailure.message("\(url) isn't an address the app can use")
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 10
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = try JSONSerialization.data(withJSONObject: ["code": ticket.code, "device_name": deviceName])
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await pairSession.data(for: request)
        } catch {
            if checker.refused {
                throw PairFailure.message("The computer at \(url) has a different certificate than the code was made for. Check the address, or run p1s-server pair again.")
            }
            throw PairFailure.message("Couldn't reach \(url): \(error.localizedDescription). Check the PC is on, p1s-server is running and both are on the same Wi-Fi.")
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        guard status == 200, let token = json?["token"] as? String, token.count >= 32,
              let fingerprint = checker.seen else {
            let message = (json?["error"] as? String) ?? "the PC answered \(status)"
            throw PairFailure.message(message.prefix(1).uppercased() + message.dropFirst())
        }
        let pairing = PCPairing(url: url, fingerprint: fingerprint,
                                name: (json?["name"] as? String) ?? "PC", pairedAt: Date())
        try Keychain.write(token, service: Self.keychainService, account: "token")
        if let encoded = try? JSONEncoder().encode(pairing) {
            UserDefaults.standard.set(encoded, forKey: Self.pairingKey)
        }
        remember(pairing, token: token)
        return pairing
    }

    private func remember(_ pairing: PCPairing, token: String) {
        lock.withLock {
            self.pairing = pairing
            self.token = token
            offlineUntil = .distantPast
            _lastError = nil
        }
    }

    func unpair() {
        lock.lock()
        pairing = nil
        token = nil
        lock.unlock()
        UserDefaults.standard.removeObject(forKey: Self.pairingKey)
        Keychain.delete(service: Self.keychainService, account: "token")
    }

    /// The device token, for the slice client.
    var deviceToken: String? {
        lock.lock(); defer { lock.unlock() }
        return token
    }

    static func addressURL(_ address: String?) -> String? {
        var s = (address ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if let r = s.range(of: "://") { s = String(s[r.upperBound...]) }
        while s.hasSuffix("/") { s.removeLast() }
        guard !s.isEmpty, !s.contains(where: { "/?#@ ".contains($0) }) else { return nil }
        let hasPort: Bool
        if s.hasPrefix("[") {
            hasPort = s.contains("]:")
        } else if s.filter({ $0 == ":" }).count > 1 {
            // A bare IPv6 address needs brackets before a port can follow.
            s = "[\(s)]"
            hasPort = false
        } else {
            hasPort = s.split(separator: ":").count == 2 && Int(s.split(separator: ":")[1]) != nil
        }
        return hasPort ? "https://\(s)" : "https://\(s):\(pairingDefaultPort())"
    }

    // MARK: Health

    struct Health {
        var name: String
        var slicer: String
        var meshProfiles: Bool
        var version: String
    }

    func health() async throws -> Health {
        guard let p = current, let token = deviceToken else { throw PairFailure.message("Not paired") }
        guard let endpoint = URL(string: p.url + "/v1/health") else { throw PairFailure.message("Pair again") }
        var request = URLRequest(url: endpoint)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.timeoutInterval = 5
        let (data, response) = try await session.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 401 {
            throw PairFailure.message("The PC no longer knows this iPad. Pair again.")
        }
        guard status == 200, let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw PairFailure.message("The PC answered \(status)")
        }
        return Health(name: json["name"] as? String ?? p.name,
                      slicer: json["slicer"] as? String ?? "",
                      meshProfiles: json["mesh_profiles"] as? Bool ?? false,
                      version: json["version"] as? String ?? "")
    }

    // MARK: Failure detection frames

    /// Measure a camera frame for the detector: on the PC when one is paired
    /// and answering, otherwise here. `done` runs once the detector has it.
    func analyse(jpeg: Data, into watch: FailureWatch, done: @escaping @Sendable () -> Void) {
        lock.lock()
        let usePC = Prefs.watchUsePC && token != nil && pairing != nil && !frameInFlight && Date() >= offlineUntil
        let url = pairing.map { $0.url + "/v1/detect/frame" }
        let token = self.token
        if usePC { frameInFlight = true }
        lock.unlock()

        guard usePC, let url, let token, let endpoint = URL(string: url) else {
            try? watch.addFrame(jpeg: jpeg)
            done()
            return
        }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 3
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("image/jpeg", forHTTPHeaderField: "Content-Type")
        session.uploadTask(with: request, from: jpeg) { [weak self] data, response, error in
            let status = (response as? HTTPURLResponse)?.statusCode ?? 0
            var handled = false
            if error == nil, status == 200, let data, let json = String(data: data, encoding: .utf8) {
                handled = (try? watch.addSampleJson(json: json)) != nil
            }
            self?.finishFrame(ok: handled, status: status, error: error)
            if !handled { try? watch.addFrame(jpeg: jpeg) }
            done()
        }.resume()
    }

    private func finishFrame(ok: Bool, status: Int, error: Error?) {
        lock.lock()
        frameInFlight = false
        if ok {
            _framesSent += 1
            _lastError = nil
        } else {
            // A sleeping PC costs one timeout a minute, not one per frame.
            offlineUntil = Date().addingTimeInterval(60)
            _lastError = error?.localizedDescription ?? (status == 401 ? "The PC no longer knows this iPad" : "HTTP \(status)")
        }
        lock.unlock()
    }

    // MARK: URLSessionDelegate

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        Self.answerPinned(challenge, completionHandler)
    }

    /// Accept only the paired PC's certificate; anything else gets the
    /// system's normal checks.
    static func answerPinned(_ challenge: URLAuthenticationChallenge,
                             _ completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        let space = challenge.protectionSpace
        guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = space.serverTrust,
              let pinned = pinnedFingerprint(host: space.host, port: space.port) else {
            completionHandler(.performDefaultHandling, nil)
            return
        }
        if fingerprint(of: trust) == pinned {
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}

/// During pairing: accept the certificate only if the code or QR code was
/// made for it, and remember its fingerprint.
private final class PairingChecker: NSObject, URLSessionDelegate, @unchecked Sendable {
    let input: String
    private let lock = NSLock()
    private var _seen: String?
    private var _refused = false

    init(input: String) { self.input = input }

    var seen: String? { lock.lock(); defer { lock.unlock() }; return _seen }
    var refused: Bool { lock.lock(); defer { lock.unlock() }; return _refused }

    func urlSession(_ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
                    completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let trust = challenge.protectionSpace.serverTrust,
              let fp = PCServerClient.fingerprint(of: trust) else {
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }
        if pairingAccepts(input: input, seen: fp) {
            lock.lock(); _seen = fp; lock.unlock()
            completionHandler(.useCredential, URLCredential(trust: trust))
        } else {
            lock.lock(); _refused = true; lock.unlock()
            completionHandler(.cancelAuthenticationChallenge, nil)
        }
    }
}
