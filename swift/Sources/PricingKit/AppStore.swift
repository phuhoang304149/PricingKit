import CryptoKit
import Foundation

private struct ApplePrice {
    let price: RegionPrice
    let pointID: String
    let startDate: String?
    let endDate: String?
}

actor AppStore {
    private let credentials: AppleCredentials
    private let http: HTTPClient
    private let host = "api.appstoreconnect.apple.com"
    private var access: (token: String, expires: Date)?

    init(credentials: AppleCredentials, http: HTTPClient = HTTPClient()) {
        self.credentials = credentials
        self.http = http
    }

    func apps() async throws -> [StoreApp] {
        try await pages("/v1/apps", query: ["limit": "200"]).flatMap { page in
            entries(page).compactMap { entry in
                guard let id = entry["id"] as? String, let bundle = attributes(entry)["bundleId"] as? String else { return nil }
                return StoreApp(id: id, name: attributes(entry)["name"] as? String ?? bundle, reference: bundle)
            }
        }
    }

    func list(app: StoreApp, kind: ItemKind) async throws -> [PricingItem] {
        if kind == .appPrice {
            return [PricingItem(id: app.id, name: app.name, reference: app.reference)]
        }
        if kind == .product {
            return try await pages("/v1/apps/\(segment(app.id))/inAppPurchasesV2", query: ["limit": "200"])
                .flatMap(entries).compactMap(item)
        }
        let groups = try await pages("/v1/apps/\(segment(app.id))/subscriptionGroups", query: ["limit": "200"]).flatMap(entries)
        var result: [PricingItem] = []
        for group in groups {
            guard let id = group["id"] as? String else { continue }
            result += try await pages("/v1/subscriptionGroups/\(segment(id))/subscriptions", query: ["limit": "200"])
                .flatMap(entries).compactMap(item)
        }
        return result
    }

    func prices(kind: ItemKind, id: String) async throws -> [RegionPrice] {
        let now = ISO8601DateFormatter().string(from: Date()).prefix(10)
        let records: [ApplePrice]
        if kind == .subscription {
            records = try await prices(at: "/v1/subscriptions/\(segment(id))/prices", point: "subscriptionPricePoint")
        } else {
            let schedule = try await schedule(kind: kind, id: id)
            let point = kind == .appPrice ? "appPricePoint" : "inAppPurchasePricePoint"
            let manual = try await prices(at: "\(schedule.path)/manualPrices", point: point)
            let automatic = try await prices(at: "\(schedule.path)/automaticPrices", point: point)
            records = manual + automatic
        }
        var byRegion: [String: ApplePrice] = [:]
        for record in records {
            if let start = record.startDate, start > now { continue }
            if let end = record.endDate, end <= now { continue }
            let key = record.price.region
            if let previous = byRegion[key], (previous.startDate ?? "") >= (record.startDate ?? "") { continue }
            byRegion[key] = record
        }
        return byRegion.values.map(\.price).sorted { $0.region < $1.region }
    }

    func save(kind: ItemKind, id: String, changes: [RegionPrice], startDate: String?, preserve: Bool) async throws {
        guard !changes.isEmpty else { return }
        var points: [String: String] = [:]
        for change in changes {
            points[change.region] = try await closestPoint(kind: kind, id: id, price: change)
        }
        if kind == .subscription {
            var applied = 0
            for change in changes {
                guard let point = points[change.region] else { continue }
                let result = await Task {
                    try await self.request("/v1/subscriptionPrices", method: "POST", body: [
                        "data": [
                            "type": "subscriptionPrices",
                            "attributes": ["startDate": startDate as Any? ?? NSNull(), "preserveCurrentPrice": preserve],
                            "relationships": [
                                "subscription": self.relationship(id, "subscriptions"),
                                "subscriptionPricePoint": self.relationship(point, "subscriptionPricePoints"),
                                "territory": self.relationship(change.region, "territories"),
                            ],
                        ],
                    ])
                }.result
                switch result {
                case .success: applied += 1
                case .failure(let error):
                    throw PricingError("Đã lưu \(applied)/\(changes.count) vùng. \(change.region): \(error.localizedDescription)")
                }
            }
            return
        }

        let schedule = try await schedule(kind: kind, id: id)
        let isApp = kind == .appPrice
        let pointName = isApp ? "appPricePoint" : "inAppPurchasePricePoint"
        let records = try await prices(at: "\(schedule.path)/manualPrices", point: pointName)
        let utc = ISO8601DateFormatter().string(from: Date()).prefix(10)
        if records.contains(where: { ($0.startDate ?? "") > utc || ($0.endDate ?? "") > utc }) {
            throw PricingError("Bảng giá đã có lịch trong tương lai. Cần xử lý lịch hiện có trong App Store Connect trước khi lưu.")
        }
        for record in records {
            if let end = record.endDate, end <= utc { continue }
            if points[record.price.region] == nil { points[record.price.region] = record.pointID }
        }
        guard points[schedule.base] != nil else {
            throw PricingError("Không tìm thấy mức giá gốc \(schedule.base) cần để lưu.")
        }
        let priceType = isApp ? "appPrices" : "inAppPurchasePrices"
        let scheduleType = isApp ? "appPriceSchedules" : "inAppPurchasePriceSchedules"
        let sortedPoints = points.sorted { $0.key < $1.key }
        let included: [JSONObject] = sortedPoints.enumerated().map { index, price in
            ["id": "${price-\(index)}", "type": priceType,
             "attributes": ["startDate": NSNull()],
             "relationships": [pointName: relationship(price.value, pointName + "s")]]
        }
        let refs = included.map { ["type": priceType, "id": $0["id"]] }
        let resourceName = isApp ? "app" : "inAppPurchase"
        _ = try await request("/v1/\(scheduleType)", method: "POST", body: [
            "data": ["type": scheduleType, "relationships": [
                resourceName: relationship(id, isApp ? "apps" : "inAppPurchases"),
                "manualPrices": ["data": refs],
                "baseTerritory": relationship(schedule.base, "territories"),
            ]],
            "included": included,
        ])
    }

    private func schedule(kind: ItemKind, id: String) async throws -> (path: String, base: String) {
        if kind == .appPrice {
            let info = try await request("/v1/apps/\(segment(id))/appPriceSchedule", query: ["include": "baseTerritory"])
            guard let data = info["data"] as? JSONObject,
                  let schedule = data["id"] as? String,
                  let base = related(data, "baseTerritory") else { throw PricingError("Không tìm thấy bảng giá gốc của app.") }
            return ("/v1/appPriceSchedules/\(segment(schedule))", base)
        }
        let path = "/v1/inAppPurchasePriceSchedules/\(segment(id))"
        let info = try await request(path + "/baseTerritory")
        guard let base = (info["data"] as? JSONObject)?["id"] as? String else { throw PricingError("Không tìm thấy vùng giá gốc.") }
        return (path, base)
    }

    private func prices(at path: String, point: String) async throws -> [ApplePrice] {
        var output: [ApplePrice] = []
        for page in try await pages(path, query: ["include": "territory,\(point)", "limit": "200"]) {
            let included = page["included"] as? [JSONObject] ?? []
            var objects: [String: JSONObject] = [:]
            for entry in included {
                if let id = entry["id"] as? String { objects[id] = entry }
            }
            for record in entries(page) {
                let recordID = record["id"] as? String ?? ""
                guard let region = related(record, "territory") ?? priceTerritory(recordID) else { continue }
                let pointID = related(record, point) ?? included.first { entry in
                    guard entry["type"] as? String == point + "s", let id = entry["id"] as? String else { return false }
                    return (related(entry, "territory") ?? priceTerritory(id)) == region
                }?["id"] as? String
                guard let pointID, let pricePoint = objects[pointID], let amount = decimal(attributes(pricePoint)["customerPrice"]),
                      let territory = objects[region], let currency = attributes(territory)["currency"] as? String else {
                    throw PricingError("App Store Connect thiếu dữ liệu mức giá hoặc tiền tệ cho \(region).")
                }
                let info = attributes(record)
                output.append(ApplePrice(price: RegionPrice(region: region, currency: currency, amount: amount),
                                         pointID: pointID, startDate: info["startDate"] as? String,
                                         endDate: info["endDate"] as? String))
            }
        }
        return output
    }

    private func closestPoint(kind: ItemKind, id: String, price: RegionPrice) async throws -> String {
        let path: String
        switch kind {
        case .product: path = "/v2/inAppPurchases/\(segment(id))/pricePoints"
        case .subscription: path = "/v1/subscriptions/\(segment(id))/pricePoints"
        case .appPrice: path = "/v1/apps/\(segment(id))/appPricePoints"
        }
        let candidates = try await pages(path, query: ["filter[territory]": price.region, "limit": "200"]).flatMap(entries)
        let options = candidates.compactMap { entry -> (id: String, distance: Decimal)? in
            guard let point = entry["id"] as? String, let amount = decimal(attributes(entry)["customerPrice"]) else { return nil }
            let delta = amount - price.amount
            return (point, delta < 0 ? -delta : delta)
        }
        guard let closest = options.min(by: { $0.distance < $1.distance }) else {
            throw PricingError("Không có bậc giá App Store cho \(price.region).")
        }
        return closest.id
    }

    private func request(_ path: String, query: [String: String] = [:], method: String = "GET", body: JSONObject? = nil) async throws -> JSONObject {
        let url = try endpoint(host: host, path: path, query: query)
        return try await http.json(url, provider: "App Store Connect", method: method, token: token(), body: body)
    }

    private func pages(_ path: String, query: [String: String]) async throws -> [JSONObject] {
        var result: [JSONObject] = []
        var seen: Set<URL> = []
        var next: URL? = try endpoint(host: host, path: path, query: query)
        while let url = next {
            guard url.scheme == "https", url.host == host, seen.insert(url).inserted, seen.count <= 100 else {
                throw PricingError("Trang tiếp theo từ App Store Connect không hợp lệ.")
            }
            let page = try await http.json(url, provider: "App Store Connect", token: token())
            result.append(page)
            next = ((page["links"] as? JSONObject)?["next"] as? String).flatMap { URL(string: $0, relativeTo: url)?.absoluteURL }
        }
        return result
    }

    private func token() throws -> String {
        if let access, access.expires > Date().addingTimeInterval(30) { return access.token }
        let now = Int(Date().timeIntervalSince1970)
        let key = try P256.Signing.PrivateKey(pemRepresentation: credentials.privateKey)
        let input = try jwtInput(header: ["alg": "ES256", "kid": credentials.keyID, "typ": "JWT"], claims: [
            "iss": credentials.issuerID, "iat": now, "exp": now + 900, "aud": "appstoreconnect-v1",
        ])
        let signature = try key.signature(for: Data(input.utf8))
        let value = "\(input).\(base64URL(signature.rawRepresentation))"
        access = (value, Date().addingTimeInterval(900))
        return value
    }

    private func entries(_ object: JSONObject) -> [JSONObject] { object["data"] as? [JSONObject] ?? [] }
    private func attributes(_ object: JSONObject) -> JSONObject { object["attributes"] as? JSONObject ?? [:] }

    private func item(_ object: JSONObject) -> PricingItem? {
        guard let id = object["id"] as? String else { return nil }
        let values = attributes(object)
        return PricingItem(id: id, name: (values["name"] ?? values["referenceName"]) as? String ?? id,
                           reference: values["productId"] as? String ?? id,
                           status: (values["state"] as? String)?.lowercased().replacingOccurrences(of: "_", with: " "),
                           description: values["description"] as? String,
                           type: (values["inAppPurchaseType"] as? String)?.replacingOccurrences(of: "_", with: " ").capitalized)
    }

    private func related(_ object: JSONObject, _ edge: String) -> String? {
        let relations = object["relationships"] as? JSONObject
        let relation = relations?[edge] as? JSONObject
        return (relation?["data"] as? JSONObject)?["id"] as? String
    }

    private func relationship(_ id: String, _ type: String) -> JSONObject { ["data": ["id": id, "type": type]] }

    private func priceTerritory(_ id: String) -> String? {
        var text = id.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        text += String(repeating: "=", count: (4 - text.count % 4) % 4)
        guard let data = Data(base64Encoded: text),
              let value = (try? JSONSerialization.jsonObject(with: data)) as? JSONObject else { return nil }
        return value["t"] as? String
    }

    private func decimal(_ value: Any?) -> Decimal? {
        if let number = value as? NSNumber { return number.decimalValue }
        if let text = value as? String { return Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) }
        return nil
    }
}
