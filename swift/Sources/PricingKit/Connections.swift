import CryptoKit
import Foundation
import Security

typealias JSONObject = [String: Any]

struct PricingError: LocalizedError {
    let message: String
    var errorDescription: String? { message }

    init(_ message: String) {
        self.message = message
    }
}

struct HTTPFailure: LocalizedError {
    let provider: String
    let status: Int
    let detail: String
    var errorDescription: String? { "\(provider) · HTTP \(status): \(detail)" }
}

struct GoogleCredentials: Codable {
    let clientEmail: String
    let privateKey: String
    let privateKeyID: String

    enum CodingKeys: String, CodingKey {
        case clientEmail = "client_email"
        case privateKey = "private_key"
        case privateKeyID = "private_key_id"
    }
}

struct AppleCredentials: Codable {
    let issuerID: String
    let keyID: String
    let privateKey: String
}

struct GoogleProfile: Codable, Identifiable {
    var id = UUID()
    var name: String
    var credentials: GoogleCredentials
    var packages: [String] = []
}

struct GoogleProfileSummary: Identifiable, Equatable {
    let id: UUID
    let name: String
    let email: String
    let packages: [String]

    init(_ profile: GoogleProfile) {
        id = profile.id
        name = profile.name
        email = profile.credentials.clientEmail
        packages = profile.packages
    }
}

struct StoredConnections: Codable {
    var google: GoogleCredentials?
    var googleProfiles: [GoogleProfile] = []
    var activeGoogleProfileID: UUID?
    var activeGooglePackage: String?
    var apple: AppleCredentials?
    var exchangeRateKey = ""

    init() {}

    init(from decoder: Decoder) throws {
        let data = try decoder.container(keyedBy: CodingKeys.self)
        google = try data.decodeIfPresent(GoogleCredentials.self, forKey: .google)
        googleProfiles = try data.decodeIfPresent([GoogleProfile].self, forKey: .googleProfiles) ?? []
        activeGoogleProfileID = try data.decodeIfPresent(UUID.self, forKey: .activeGoogleProfileID)
        activeGooglePackage = try data.decodeIfPresent(String.self, forKey: .activeGooglePackage)
        apple = try data.decodeIfPresent(AppleCredentials.self, forKey: .apple)
        exchangeRateKey = try data.decodeIfPresent(String.self, forKey: .exchangeRateKey) ?? ""
    }

    mutating func migrateLegacyGoogle(packages: [String]) -> Bool {
        guard let google else { return false }
        if googleProfiles.isEmpty {
            var seen: Set<String> = []
            let uniquePackages = packages.filter { !$0.isEmpty && seen.insert($0).inserted }
            let profile = GoogleProfile(name: "Default", credentials: google, packages: uniquePackages)
            googleProfiles = [profile]
            activeGoogleProfileID = profile.id
            activeGooglePackage = uniquePackages.first
        }
        self.google = nil
        return true
    }
}

struct ConnectionStore {
    private let query: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "asia.catgaming.pricingkit",
        kSecAttrAccount as String: "connections",
    ]

    func load() throws -> StoredConnections {
        var request = query
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        let status = SecItemCopyMatching(request as CFDictionary, &item)
        if status == errSecItemNotFound { return StoredConnections() }
        guard status == errSecSuccess, let data = item as? Data else { throw keychainError(status) }
        return try JSONDecoder().decode(StoredConnections.self, from: data)
    }

    func save(_ value: StoredConnections) throws {
        let data = try JSONEncoder().encode(value)
        let attributes: [String: Any] = [kSecValueData as String: data]
        let status = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if status == errSecItemNotFound {
            let item = query.merging(attributes) { _, new in new }
            let added = SecItemAdd(item as CFDictionary, nil)
            guard added == errSecSuccess else { throw keychainError(added) }
        } else if status != errSecSuccess {
            throw keychainError(status)
        }
    }

    private func keychainError(_ status: OSStatus) -> PricingError {
        PricingError("Keychain: \(SecCopyErrorMessageString(status, nil) as String? ?? String(status))")
    }
}

struct HTTPClient {
    let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func json(
        _ url: URL,
        provider: String,
        method: String = "GET",
        token: String? = nil,
        body: JSONObject? = nil,
        form: [String: String]? = nil
    ) async throws -> JSONObject {
        var request = URLRequest(url: url, timeoutInterval: 45)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let token { request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        if let body {
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let form {
            let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._~"))
            request.httpBody = Data(form.map { key, value in
                "\(key)=\(value.addingPercentEncoding(withAllowedCharacters: safe) ?? "")"
            }.joined(separator: "&").utf8)
            request.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        }
        let (data, reply) = try await session.data(for: request)
        guard let response = reply as? HTTPURLResponse else { throw PricingError("Invalid HTTP response from \(provider).") }
        let parsed = data.isEmpty ? nil : (try? JSONSerialization.jsonObject(with: data)) as? JSONObject
        guard (200..<300).contains(response.statusCode) else {
            let error = parsed?["error"] as? JSONObject
            let errors = parsed?["errors"] as? [JSONObject]
            let detail = error?["message"] as? String ?? errors?.first?["detail"] as? String
                ?? parsed?["error_description"] as? String ?? parsed?["description"] as? String
                ?? HTTPURLResponse.localizedString(forStatusCode: response.statusCode)
            throw HTTPFailure(provider: provider, status: response.statusCode, detail: detail)
        }
        if data.isEmpty { return [:] }
        guard let parsed else { throw PricingError("\(provider) returned an invalid JSON response.") }
        return parsed
    }
}

func endpoint(host: String, path: String, query: [String: String] = [:]) throws -> URL {
    var components = URLComponents()
    components.scheme = "https"
    components.host = host
    components.percentEncodedPath = path
    if !query.isEmpty {
        components.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
    }
    guard let url = components.url else { throw PricingError("Invalid API address.") }
    return url
}

func segment(_ value: String) -> String {
    let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
    return value.addingPercentEncoding(withAllowedCharacters: allowed) ?? ""
}

func jwtInput(header: JSONObject, claims: JSONObject) throws -> String {
    let headerData = try JSONSerialization.data(withJSONObject: header)
    let claimsData = try JSONSerialization.data(withJSONObject: claims)
    return "\(base64URL(headerData)).\(base64URL(claimsData))"
}

func base64URL(_ data: Data) -> String {
    data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
        .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
}

func googleSignature(for input: String, pem: String) throws -> Data {
    let lines = pem.split(whereSeparator: \.isNewline)
    let body = lines.filter { !$0.hasPrefix("-----") }.joined()
    guard let encoded = Data(base64Encoded: body) else { throw PricingError("Invalid Google service account private key.") }
    var keyData = encoded
    if pem.contains("BEGIN PRIVATE KEY") {
        var root = DERReader(encoded)
        var sequence = DERReader(try root.read(tag: 0x30))
        _ = try sequence.read(tag: 0x02)
        _ = try sequence.read(tag: 0x30)
        keyData = Data(try sequence.read(tag: 0x04))
    }
    var error: Unmanaged<CFError>?
    let attributes: [String: Any] = [
        kSecAttrKeyType as String: kSecAttrKeyTypeRSA,
        kSecAttrKeyClass as String: kSecAttrKeyClassPrivate,
    ]
    guard let key = SecKeyCreateWithData(keyData as CFData, attributes as CFDictionary, &error) else {
        _ = error?.takeRetainedValue()
        throw PricingError("Unable to import the Google RSA private key.")
    }
    guard let signature = SecKeyCreateSignature(key, .rsaSignatureMessagePKCS1v15SHA256, Data(input.utf8) as CFData, &error) else {
        _ = error?.takeRetainedValue()
        throw PricingError("Unable to sign the Google access token request.")
    }
    return signature as Data
}

struct DERReader {
    private let bytes: [UInt8]
    private var index = 0

    init<S: Sequence>(_ encoded: S) where S.Element == UInt8 {
        bytes = Array(encoded)
    }

    mutating func read(tag: UInt8) throws -> ArraySlice<UInt8> {
        let failure = PricingError("The Google key is not a valid DER-encoded RSA key.")
        guard index + 2 <= bytes.count, bytes[index] == tag else { throw failure }
        let marker = Int(bytes[index + 1])
        index += 2
        var length = marker
        if marker >= 128 {
            let count = marker - 128
            guard (1...4).contains(count), index + count <= bytes.count else { throw failure }
            length = 0
            for byte in bytes[index..<(index + count)] { length = length * 256 + Int(byte) }
            index += count
        }
        guard length <= bytes.count - index else { throw failure }
        let value = bytes[index..<(index + length)]
        index += length
        return value
    }
}
