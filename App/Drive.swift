import AuthenticationServices
import CryptoKit
import Security
import SwiftUI

/// The copy in the owner's Google Drive. The app sees only the file it made itself, and nothing else there.
@MainActor
final class Drive: NSObject, ObservableObject, ASWebAuthenticationPresentationContextProviding {
    static let shared = Drive()
    /// The number of the app at Google (iOS client). It isn't a secret. Empty: the sign-in isn't offered.
    static let client = "578254667893-ndf0q3ef4soagc7jricr29pr1rfq69u9.apps.googleusercontent.com"
    static var ready: Bool { !client.isEmpty }
    nonisolated static let file = "Popcorn.popcornbackup"

    enum Trouble: LocalizedError {
        case out, net, refused
        var errorDescription: String? {
            switch self {
            case .out: return "החיבור לגוגל פג. צריך להתחבר שוב."
            case .net: return "אין תשובה מגוגל דרייב. אפשר לנסות שוב."
            case .refused: return "ההתחברות לגוגל לא הושלמה."
            }
        }
    }

    @Published private(set) var on = Drive.token() != nil
    private var access: (word: String, until: Date)?
    private var session: ASWebAuthenticationSession?

    // MARK: signing in

    func signIn() async throws {
        let scheme = "com.googleusercontent.apps." + Self.client.replacingOccurrences(of: ".apps.googleusercontent.com", with: ""), back = scheme + ":/oauth2redirect"
        let secret = Self.random(), state = Self.random()
        var u = URLComponents(string: "https://accounts.google.com/o/oauth2/v2/auth")!
        u.queryItems = ["client_id": Self.client, "redirect_uri": back, "response_type": "code", "scope": "https://www.googleapis.com/auth/drive.file", "state": state,
                        "code_challenge": Self.plain(Data(SHA256.hash(data: Data(secret.utf8)))), "code_challenge_method": "S256"].map { URLQueryItem(name: $0.key, value: $0.value) }
        let address = u.url!
        let answer: URL = try await withCheckedThrowingContinuation { k in
            let s = ASWebAuthenticationSession(url: address, callbackURLScheme: scheme) { url, _ in
                if let url { k.resume(returning: url) } else { k.resume(throwing: Trouble.refused) }
            }
            s.presentationContextProvider = self
            session = s
            if !s.start() { session = nil }         // it still tells through its answer
        }
        session = nil
        let q = URLComponents(url: answer, resolvingAgainstBaseURL: false)?.queryItems ?? []
        guard q.first(where: { $0.name == "state" })?.value == state, let code = q.first(where: { $0.name == "code" })?.value else { throw Trouble.refused }
        let j = try await ask(["code": code, "client_id": Self.client, "redirect_uri": back, "grant_type": "authorization_code", "code_verifier": secret])
        guard let keep = j["refresh_token"] as? String else { throw Trouble.refused }
        Self.keep(keep)
        on = true
    }
    func signOut() {
        if let t = Self.token() {
            var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/revoke")!)
            r.httpMethod = "POST"
            r.httpBody = Self.form(["token": t])
            r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
            Task { _ = try? await URLSession.shared.data(for: r) }
        }
        Self.keep(nil)
        access = nil
        on = false
    }
    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? ASPresentationAnchor()
    }

    private func ask(_ q: [String: String]) async throws -> [String: Any] {
        var r = URLRequest(url: URL(string: "https://oauth2.googleapis.com/token")!, timeoutInterval: 20)
        r.httpMethod = "POST"
        r.httpBody = Self.form(q)
        r.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        guard let (d, a) = try? await URLSession.shared.data(for: r) else { throw Trouble.net }
        let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
        guard (a as? HTTPURLResponse)?.statusCode == 200 else {
            if j["error"] as? String == "invalid_grant" { Self.keep(nil); access = nil; on = false; throw Trouble.out }
            throw Trouble.net
        }
        if let t = j["access_token"] as? String { access = (t, Date().addingTimeInterval((j["expires_in"] as? Double ?? 3000) - 120)) }
        return j
    }
    private func word() async throws -> String {
        if let a = access, a.until > Date() { return a.word }
        guard let t = Self.token() else { throw Trouble.out }
        _ = try await ask(["client_id": Self.client, "refresh_token": t, "grant_type": "refresh_token"])
        guard let a = access else { throw Trouble.net }
        return a.word
    }

    // MARK: the file

    private func call(_ address: String, _ method: String = "GET", _ body: Data? = nil, type: String? = nil) async throws -> Data {
        guard let u = URL(string: address) else { throw Trouble.net }
        var r = URLRequest(url: u, timeoutInterval: 30)
        r.httpMethod = method
        r.httpBody = body
        r.setValue("Bearer " + (try await word()), forHTTPHeaderField: "Authorization")
        if let type { r.setValue(type, forHTTPHeaderField: "Content-Type") }
        guard let (d, a) = try? await URLSession.shared.data(for: r), let code = (a as? HTTPURLResponse)?.statusCode else { throw Trouble.net }
        if code == 401 { access = nil }
        guard 200..<300 ~= code else { throw Trouble.net }
        return d
    }
    private func find() async throws -> String? {
        let q = "name = '\(Self.file)' and trashed = false".addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        let d = try await call("https://www.googleapis.com/drive/v3/files?q=\(q)&fields=files(id)&orderBy=modifiedTime%20desc&pageSize=1")
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any], let l = j["files"] as? [[String: Any]] else { throw Trouble.net }
        return l.first?["id"] as? String
    }
    /// What lies there is read first and joined with what is here, so no device writes over another.
    func exchange(_ join: (Data) throws -> Data?) async throws {
        let id = try await find()
        var old = Data()
        if let id { old = try await call("https://www.googleapis.com/drive/v3/files/\(id)?alt=media") }
        guard let new = try join(old) else { return }
        if let id {
            _ = try await call("https://www.googleapis.com/upload/drive/v3/files/\(id)?uploadType=media", "PATCH", new, type: "application/octet-stream")
        } else {
            let line = "popcorn" + UUID().uuidString
            var b = Data("--\(line)\r\nContent-Type: application/json; charset=UTF-8\r\n\r\n{\"name\":\"\(Self.file)\"}\r\n--\(line)\r\nContent-Type: application/octet-stream\r\n\r\n".utf8)
            b.append(new)
            b.append(Data("\r\n--\(line)--".utf8))
            _ = try await call("https://www.googleapis.com/upload/drive/v3/files?uploadType=multipart", "POST", b, type: "multipart/related; boundary=\(line)")
        }
    }

    // MARK: small things

    private static func random() -> String { plain(Data(SymmetricKey(size: .bits256).withUnsafeBytes { Array($0) })) }
    private static func plain(_ d: Data) -> String { d.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "") }
    private static func form(_ q: [String: String]) -> Data {
        let fine = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return Data(q.map { "\($0.key)=\($0.value.addingPercentEncoding(withAllowedCharacters: fine) ?? "")" }.joined(separator: "&").utf8)
    }
    /// The permission of this device, in its keychain only.
    private static let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: "popcorn.drive", kSecAttrAccount as String: "refresh"]
    private static func token() -> String? {
        var out: AnyObject?
        guard SecItemCopyMatching(query.merging([kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]) { $1 } as CFDictionary, &out) == errSecSuccess else { return nil }
        return (out as? Data).flatMap { String(data: $0, encoding: .utf8) }
    }
    private static func keep(_ t: String?) {
        SecItemDelete(query as CFDictionary)
        guard let t else { return }
        SecItemAdd(query.merging([kSecValueData as String: Data(t.utf8), kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly]) { $1 } as CFDictionary, nil)
    }
}
