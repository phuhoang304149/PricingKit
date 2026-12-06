import Foundation

enum StorePlatform: String, CaseIterable, Identifiable, Codable {
    case google = "Google Play"
    case apple = "App Store"
    var id: String { rawValue }
}

enum ItemKind: String, CaseIterable, Identifiable {
    case product = "Sản phẩm"
    case subscription = "Gói đăng ký"
    case appPrice = "Giá ứng dụng"

    var id: String { rawValue }
    var googleCollection: String { self == .subscription ? "subscriptions" : "oneTimeProducts" }
    var googleOptions: String { self == .subscription ? "basePlans" : "purchaseOptions" }
    var googleRegions: String { self == .subscription ? "regionalConfigs" : "regionalPricingAndAvailabilityConfigs" }
    var optionID: String { self == .subscription ? "basePlanId" : "purchaseOptionId" }
}

struct PricingItem: Identifiable, Hashable {
    let id: String
    let name: String
    let reference: String
    let status: String?
    let description: String?
    let defaultPrice: RegionPrice?
    let regionCount: Int?
    let type: String?

    init(id: String, name: String, reference: String, status: String? = nil, description: String? = nil,
         defaultPrice: RegionPrice? = nil, regionCount: Int? = nil, type: String? = nil) {
        self.id = id
        self.name = name
        self.reference = reference
        self.status = status
        self.description = description
        self.defaultPrice = defaultPrice
        self.regionCount = regionCount
        self.type = type
    }
}

struct StoreApp: Identifiable, Hashable {
    let id: String
    let name: String
    let reference: String
}

struct RegionPrice: Identifiable, Hashable {
    let region: String
    let currency: String
    let amount: Decimal
    var id: String { region }

    var name: String {
        Locale(identifier: "vi_VN").localizedString(forRegionCode: region) ?? region
    }
}

struct PriceOption: Identifiable {
    let id: String
    let prices: [RegionPrice]
}

actor GooglePlay {
    private let credentials: GoogleCredentials
    private let http: HTTPClient
    private var access: (token: String, expires: Date)?

    init(credentials: GoogleCredentials, http: HTTPClient = HTTPClient()) {
        self.credentials = credentials
        self.http = http
    }

    func token() async throws -> String {
        if let access, access.expires > Date().addingTimeInterval(60) { return access.token }
        let url = try endpoint(host: "oauth2.googleapis.com", path: "/token")
        let issued = Int(Date().timeIntervalSince1970)
        let input = try jwtInput(header: ["alg": "RS256", "typ": "JWT", "kid": credentials.privateKeyID], claims: [
            "iss": credentials.clientEmail,
            "scope": "https://www.googleapis.com/auth/androidpublisher",
            "aud": url.absoluteString,
            "iat": issued,
            "exp": issued + 3600,
        ])
        let assertion = try "\(input).\(base64URL(googleSignature(for: input, pem: credentials.privateKey)))"
        let result = try await http.json(url, provider: "Google OAuth", method: "POST", form: [
            "grant_type": "urn:ietf:params:oauth:grant-type:jwt-bearer", "assertion": assertion,
        ])
        guard let value = result["access_token"] as? String, !value.isEmpty else {
            throw PricingError("Google OAuth không trả về access token.")
        }
        let lifetime = result["expires_in"] as? Double ?? 3600
        access = (value, Date().addingTimeInterval(lifetime))
        return value
    }

    func verify(package: String) async throws {
        _ = try await request(package: package, path: "oneTimeProducts", query: ["pageSize": "1"])
    }

    func list(package: String, kind: ItemKind) async throws -> [PricingItem] {
        var items: [PricingItem] = []
        var page: String?
        var seen: Set<String> = []
        repeat {
            var query = ["pageSize": "100"]
            if let page { query["pageToken"] = page }
            let response = try await request(package: package, path: kind.googleCollection, query: query)
            let entries = response[kind.googleCollection] as? [JSONObject] ?? []
            for entry in entries {
                guard let id = entry["productId"] as? String else { continue }
                let existing = entry["listings"] as? [String: JSONObject] ?? [:]
                let listings = entry["listings"] as? [JSONObject] ?? []
                let listing = listings.first { ($0["languageCode"] as? String) == "en-US" }
                    ?? listings.first ?? existing["en-US"] ?? existing.sorted { $0.key < $1.key }.first?.value
                let option = (entry[kind.googleOptions] as? [JSONObject])?.first
                let prices = regionPrices(option?[kind.googleRegions] as? [JSONObject] ?? [])
                let state = (option?["state"] as? String)?.lowercased()
                let base = prices.first { $0.region == "US" } ?? prices.first
                items.append(PricingItem(id: id, name: listing?["title"] as? String ?? id, reference: id,
                                         status: state, description: listing?["description"] as? String,
                                         defaultPrice: base, regionCount: prices.count,
                                         type: kind == .product ? "Managed Product" : "Subscription"))
            }
            page = response["nextPageToken"] as? String
            if let next = page, !seen.insert(next).inserted {
                throw PricingError("Google Play lặp lại trang kết quả.")
            }
        } while page != nil
        return items
    }

    func options(package: String, kind: ItemKind, item: String) async throws -> [PriceOption] {
        let result = try await rawItem(package: package, kind: kind, item: item)
        let options = result[kind.googleOptions] as? [JSONObject] ?? []
        return options.enumerated().map { index, option in
            let id = option[kind.optionID] as? String ?? String(index)
            let configs = option[kind.googleRegions] as? [JSONObject] ?? []
            return PriceOption(id: id, prices: regionPrices(configs).sorted { $0.region < $1.region })
        }
    }

    func save(package: String, kind: ItemKind, item: String, option: String, changes: [RegionPrice]) async throws {
        guard !changes.isEmpty else { return }
        var raw = try await rawItem(package: package, kind: kind, item: item)
        var options = raw[kind.googleOptions] as? [JSONObject] ?? []
        guard let index = options.indices.first(where: { (options[$0][kind.optionID] as? String ?? String($0)) == option }) else {
            throw PricingError("Không tìm thấy tùy chọn giá \(option).")
        }
        var configs = options[index][kind.googleRegions] as? [JSONObject] ?? []
        for change in changes {
            guard let match = configs.firstIndex(where: { $0["regionCode"] as? String == change.region }),
                  let previous = configs[match]["price"] as? JSONObject,
                  previous["currencyCode"] as? String == change.currency else {
                throw PricingError("Vùng hoặc đơn vị tiền \(change.region) đã thay đổi. Tải lại giá trước khi lưu.")
            }
            configs[match]["price"] = try googleMoney(change)
        }
        options[index][kind.googleRegions] = configs
        raw[kind.googleOptions] = options
        let version = (raw["regionsVersion"] as? JSONObject)?["version"] as? String ?? "2025/03"
        let collection = kind == .subscription ? "subscriptions" : "onetimeproducts"
        let body: JSONObject = kind == .subscription
            ? ["packageName": package, "productId": item, "basePlans": options] : raw
        _ = try await request(package: package, path: "\(collection)/\(segment(item))", method: "PATCH", query: [
            "regionsVersion.version": version, "updateMask": kind.googleOptions,
        ], body: body)
    }

    private func regionPrices(_ configs: [JSONObject]) -> [RegionPrice] {
        configs.compactMap { config in
            guard let region = config["regionCode"] as? String,
                  let money = config["price"] as? JSONObject,
                  let currency = money["currencyCode"] as? String else { return nil }
            let units = Decimal(string: money["units"] as? String ?? "0") ?? 0
            let nanos = (money["nanos"] as? Int) ?? 0
            return RegionPrice(region: region, currency: currency, amount: units + Decimal(nanos) / 1_000_000_000)
        }
    }

    private func rawItem(package: String, kind: ItemKind, item: String) async throws -> JSONObject {
        try await request(package: package, path: "\(kind.googleCollection)/\(segment(item))")
    }

    private func request(
        package: String, path: String, method: String = "GET", query: [String: String] = [:], body: JSONObject? = nil
    ) async throws -> JSONObject {
        let url = try endpoint(host: "androidpublisher.googleapis.com",
                               path: "/androidpublisher/v3/applications/\(segment(package))/\(path)", query: query)
        return try await http.json(url, provider: "Google Play", method: method, token: token(), body: body)
    }
}

func googleMoney(_ value: RegionPrice) throws -> JSONObject {
    guard value.amount > 0, value.amount < Decimal(Int64.max) else { throw PricingError("Giá \(value.region) phải lớn hơn 0.") }
    var amount = value.amount
    var rounded = Decimal()
    NSDecimalRound(&rounded, &amount, 9, .plain)
    var whole = Decimal()
    NSDecimalRound(&whole, &rounded, 0, .down)
    return ["currencyCode": value.currency, "units": NSDecimalNumber(decimal: whole).stringValue,
            "nanos": NSDecimalNumber(decimal: (rounded - whole) * 1_000_000_000).intValue]
}
