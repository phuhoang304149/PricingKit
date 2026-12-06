import Foundation
import SwiftUI

@MainActor
final class Workspace: ObservableObject {
    @Published var platform = StorePlatform.google
    @Published var kind = ItemKind.product
    @Published var items: [PricingItem] = []
    @Published var selection: String?
    @Published var prices: [RegionPrice] = []
    @Published var options: [PriceOption] = []
    @Published var optionID = ""
    @Published var edits: [String: String] = [:]
    @Published private(set) var googlePackage = ""
    @Published private(set) var googleProfiles: [GoogleProfileSummary] = []
    @Published private(set) var activeGoogleProfileID: UUID?
    @Published var appleApps: [StoreApp] = []
    @Published var appleAppID = ""
    @Published var busy = false
    @Published var error: String?
    @Published var notice: String?
    @Published var overviewProducts: Int?
    @Published var overviewSubscriptions: Int?
    @Published var hasExchangeRateKey = false
    @Published var connectedGoogle = false
    @Published var connectedApple = false

    private let secrets = ConnectionStore()
    private var stored = StoredConnections()
    private var google: GooglePlay?
    private var apple: AppStore?
    private var restored = false
    private lazy var countryCodes = (try? PricingData())?.territories ?? [:]

    var currentItem: PricingItem? { items.first { $0.id == selection } }
    var activeGoogleProfile: GoogleProfileSummary? { googleProfiles.first { $0.id == activeGoogleProfileID } }
    var canBrowseApps: Bool { platform == .google ? !googlePackage.isEmpty : connectedApple }
    var connected: Bool { platform == .google ? connectedGoogle : connectedApple }
    var kinds: [ItemKind] { platform == .google ? [.product, .subscription] : ItemKind.allCases }
    var package: String { platform == .google ? googlePackage : appleApps.first { $0.id == appleAppID }?.reference ?? "" }

    func restore() {
        guard !restored, !busy else { return }
        restored = true
        perform {
            var connections = try self.secrets.load()
            let packages = UserDefaults.standard.stringArray(forKey: "googlePackages") ?? []
            if connections.migrateLegacyGoogle(packages: packages) {
                try self.secrets.save(connections)
            }
            self.applyGoogleConnections(connections)
            self.hasExchangeRateKey = !self.stored.exchangeRateKey.isEmpty
            if let credentials = self.stored.apple {
                self.apple = AppStore(credentials: credentials)
                self.connectedApple = true
            }
            if self.google != nil, !self.googlePackage.isEmpty { try await self.loadItems() }
        }
    }

    func switchPlatform(_ value: StorePlatform) {
        guard !busy, platform != value else { return }
        platform = value
        kind = .product
        resetOverview()
        resetCatalog()
        reload()
    }

    func switchKind(_ value: ItemKind) {
        guard !busy, kind != value else { return }
        kind = value
        resetCatalog()
        reload()
    }

    func addGoogleProfile(file: URL, name: String, package: String) {
        let package = package.trimmingCharacters(in: .whitespacesAndNewlines)
        guard package.isEmpty || validGooglePackage(package) else { return }
        perform {
            let credential = try JSONDecoder().decode(GoogleCredentials.self, from: Data(contentsOf: file))
            if self.stored.googleProfiles.contains(where: {
                $0.credentials.clientEmail == credential.clientEmail && $0.credentials.privateKeyID == credential.privateKeyID
            }) {
                throw PricingError("This JSON is already saved. Choose Use Saved JSON to add an app.")
            }
            let client = GooglePlay(credentials: credential)
            var products: [PricingItem] = []
            if package.isEmpty {
                _ = try await client.token()
            } else {
                products = try await client.list(package: package, kind: .product)
            }
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            let profile = GoogleProfile(name: clean.isEmpty ? credential.clientEmail : clean,
                                        credentials: credential, packages: package.isEmpty ? [] : [package])
            var connections = self.stored
            connections.googleProfiles.append(profile)
            if !package.isEmpty {
                self.select(package, under: profile.id, in: &connections)
            }
            let switchingPlatform = self.platform != .google
            try self.saveGoogleConnections(connections, client: connections.activeGoogleProfileID == profile.id ? client : nil)
            self.platform = .google
            if !package.isEmpty {
                self.kind = .product
                self.resetOverview()
                self.resetCatalog()
                self.items = products
                self.overviewProducts = products.count
            } else if switchingPlatform {
                self.kind = .product
                self.resetOverview()
                self.resetCatalog()
                if !self.googlePackage.isEmpty { try await self.loadItems() }
            }
            self.notice = "Added Google Play profile \(profile.name)."
        }
    }

    func selectGooglePackage(_ value: String, profileID: UUID, openProducts: Bool = false, completion: (() -> Void)? = nil) {
        let package = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard validGooglePackage(package), let profile = stored.googleProfiles.first(where: { $0.id == profileID }) else { return }
        perform {
            let client = (self.activeGoogleProfileID == profileID ? self.google : nil) ?? GooglePlay(credentials: profile.credentials)
            let kind = openProducts || self.platform != .google ? ItemKind.product : self.kind
            let items = try await client.list(package: package, kind: kind)
            var connections = self.stored
            guard let index = connections.googleProfiles.firstIndex(where: { $0.id == profileID }) else { return }
            if !connections.googleProfiles[index].packages.contains(package) {
                connections.googleProfiles[index].packages.append(package)
            }
            self.select(package, under: profileID, in: &connections)
            try self.saveGoogleConnections(connections, client: client)
            self.platform = .google
            self.kind = kind
            self.resetOverview()
            self.resetCatalog()
            self.items = items
            if kind == .product { self.overviewProducts = items.count }
            if kind == .subscription { self.overviewSubscriptions = items.count }
            completion?()
        }
    }

    func renameGoogleProfile(_ id: UUID, name: String) {
        let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty else { return }
        perform {
            var connections = self.stored
            guard let index = connections.googleProfiles.firstIndex(where: { $0.id == id }) else { return }
            connections.googleProfiles[index].name = clean
            try self.saveGoogleConnections(connections)
        }
    }

    func replaceGoogleJSON(_ id: UUID, file: URL) {
        perform {
            var connections = self.stored
            guard let index = connections.googleProfiles.firstIndex(where: { $0.id == id }) else { return }
            let credential = try JSONDecoder().decode(GoogleCredentials.self, from: Data(contentsOf: file))
            if connections.googleProfiles.contains(where: {
                $0.id != id && $0.credentials.clientEmail == credential.clientEmail
                    && $0.credentials.privateKeyID == credential.privateKeyID
            }) {
                throw PricingError("This JSON belongs to another saved profile.")
            }
            let client = GooglePlay(credentials: credential)
            _ = try await client.token()
            for package in connections.googleProfiles[index].packages {
                try await client.verify(package: package)
            }
            connections.googleProfiles[index].credentials = credential
            let active = connections.activeGoogleProfileID == id
            try self.saveGoogleConnections(connections, client: active ? client : nil)
            if active, self.platform == .google {
                self.resetOverview()
                self.resetCatalog()
                try await self.loadItems()
            }
            self.notice = "Updated JSON for \(connections.googleProfiles[index].name)."
        }
    }

    func removeGoogleProfile(_ id: UUID) {
        perform {
            var connections = self.stored
            connections.googleProfiles.removeAll { $0.id == id }
            let active = connections.activeGoogleProfileID == id
            if active {
                connections.activeGoogleProfileID = nil
                connections.activeGooglePackage = nil
            }
            try self.saveGoogleConnections(connections)
            if active, self.platform == .google { self.resetOverview(); self.resetCatalog() }
        }
    }

    private func validGooglePackage(_ value: String) -> Bool {
        guard value.range(of: #"^[A-Za-z][A-Za-z0-9_]*(\.[A-Za-z][A-Za-z0-9_]*)+$"#, options: .regularExpression) != nil else {
            error = "Enter the exact package name, including upper- and lowercase letters."
            return false
        }
        return true
    }

    func connectApple(file: URL, issuer: String, keyID: String) {
        let issuer = issuer.trimmingCharacters(in: .whitespacesAndNewlines)
        let keyID = keyID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard UUID(uuidString: issuer) != nil, !keyID.isEmpty else {
            error = "Nhập Issuer ID và Key ID từ App Store Connect."
            return
        }
        perform {
            let credential = AppleCredentials(issuerID: issuer, keyID: keyID, privateKey: try String(contentsOf: file, encoding: .utf8))
            let client = AppStore(credentials: credential)
            let apps = try await client.apps().sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            var updated = self.stored
            updated.apple = credential
            try self.secrets.save(updated)
            self.stored = updated
            self.apple = client
            self.connectedApple = true
            self.platform = .apple
            self.kind = .product
            self.resetOverview()
            self.resetCatalog()
            self.appleApps = apps
            self.appleAppID = apps.first?.id ?? ""
            try await self.loadItems()
            self.notice = "Đã kết nối App Store Connect."
        }
    }

    func disconnect() {
        perform {
            var updated = self.stored
            if self.platform == .google {
                updated.activeGoogleProfileID = nil
                updated.activeGooglePackage = nil
                try self.saveGoogleConnections(updated)
            } else {
                updated.apple = nil
                try self.secrets.save(updated)
                self.stored = updated
                self.apple = nil
                self.connectedApple = false
                self.appleApps = []
                self.appleAppID = ""
            }
            self.resetOverview()
            self.resetCatalog()
        }
    }

    func selectAppleApp(_ id: String) {
        guard !busy, id != appleAppID else { return }
        appleAppID = id
        resetOverview()
        resetCatalog()
        reload()
    }

    func reload() {
        guard connected else { return }
        perform { try await self.loadItems() }
    }

    func show(_ id: String) {
        guard !busy, canBrowseApps else { return }
        selection = id
        resetPrices()
        perform { try await self.loadPrices(id) }
    }

    func closeItem() {
        selection = nil
        resetPrices()
    }

    func loadOverview(force: Bool = false) {
        guard connected, force || overviewProducts == nil || overviewSubscriptions == nil else { return }
        perform {
            if self.platform == .google, let google = self.google, !self.googlePackage.isEmpty {
                if force || self.overviewProducts == nil {
                    let products = try await google.list(package: self.googlePackage, kind: .product)
                    if self.kind == .product { self.items = products }
                    self.overviewProducts = products.count
                }
                if force || self.overviewSubscriptions == nil {
                    let subscriptions = try await google.list(package: self.googlePackage, kind: .subscription)
                    if self.kind == .subscription { self.items = subscriptions }
                    self.overviewSubscriptions = subscriptions.count
                }
            } else if self.platform == .apple, let apple = self.apple {
                if self.appleApps.isEmpty { try await self.loadItems() }
                guard let app = self.appleApps.first(where: { $0.id == self.appleAppID }) else {
                    self.overviewProducts = 0
                    self.overviewSubscriptions = 0
                    return
                }
                if force || self.overviewProducts == nil {
                    let products = try await apple.list(app: app, kind: .product)
                    if self.kind == .product { self.items = products }
                    self.overviewProducts = products.count
                }
                if force || self.overviewSubscriptions == nil {
                    let subscriptions = try await apple.list(app: app, kind: .subscription)
                    if self.kind == .subscription { self.items = subscriptions }
                    self.overviewSubscriptions = subscriptions.count
                }
            }
        }
    }

    func chooseOption(_ value: String) {
        guard optionID != value else { return }
        optionID = value
        prices = options.first { $0.id == value }?.prices ?? []
        edits = [:]
    }

    func regionName(_ code: String) -> String {
        Locale(identifier: "vi_VN").localizedString(forRegionCode: countryCodes[code] ?? code) ?? code
    }

    func value(_ region: RegionPrice) -> String { edits[region.region] ?? priceText(region.amount) }

    func setValue(_ value: String, for region: RegionPrice) {
        edits[region.region] = value == priceText(region.amount) ? nil : value
    }

    func save(startDate: String?, preserve: Bool) {
        guard let id = selection else { return }
        perform {
            let changes = try self.prices.compactMap { row -> RegionPrice? in
                guard let edit = self.edits[row.region] else { return nil }
                guard let amount = readPrice(edit) else { throw PricingError("Giá không hợp lệ ở \(row.region).") }
                guard amount != row.amount else { return nil }
                return RegionPrice(region: row.region, currency: row.currency, amount: amount)
            }
            if changes.isEmpty {
                self.edits = [:]
                return
            }
            if self.platform == .google, let google = self.google {
                try await google.save(package: self.googlePackage, kind: self.kind, item: id, option: self.optionID, changes: changes)
            } else if let apple = self.apple {
                try await apple.save(kind: self.kind, id: id, changes: changes, startDate: startDate, preserve: preserve)
            } else {
                throw PricingError("Bạn chưa kết nối tài khoản.")
            }
            self.edits = [:]
            self.notice = "Đã lưu \(changes.count) vùng."
            try await self.loadPrices(id)
        }
    }

    func calculate(baseRegion: String, amount: String, strategy: PricingStrategy, custom: String, rounding: PriceRounding) {
        guard let base = readPrice(amount), let source = prices.first(where: { $0.region == baseRegion }) else {
            error = "Chọn vùng gốc và nhập giá lớn hơn 0."
            return
        }
        guard let factor = strategy == .custom ? readPrice(custom) : 1 else {
            error = "Hệ số tùy chỉnh phải lớn hơn 0."
            return
        }
        perform {
            let data = try PricingData()
            let rates = try await data.latestRates(key: self.stored.exchangeRateKey)
            var values = self.edits
            for region in self.prices {
                let amount = try data.price(region, base: base, source: source, strategy: strategy,
                                            custom: factor, rounding: rounding, exchange: rates)
                values[region.region] = amount == region.amount ? nil : priceText(amount)
            }
            self.edits = values
            self.notice = "Đã tính \(values.count) vùng. Kiểm tra bảng trước khi lưu."
        }
    }

    func exchangeRateKey(_ key: String) {
        perform {
            let clean = key.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { _ = try await PricingData().latestRates(key: clean) }
            var updated = self.stored
            updated.exchangeRateKey = clean
            try self.secrets.save(updated)
            self.stored = updated
            self.hasExchangeRateKey = !clean.isEmpty
            self.notice = clean.isEmpty ? "Đang dùng tỷ giá đi kèm." : "Đã lưu API key tỷ giá trong Keychain."
        }
    }

    private func select(_ package: String, under id: UUID, in connections: inout StoredConnections) {
        connections.activeGoogleProfileID = id
        connections.activeGooglePackage = package
    }

    private func saveGoogleConnections(_ connections: StoredConnections, client: GooglePlay? = nil) throws {
        try secrets.save(connections)
        applyGoogleConnections(connections, client: client)
    }

    private func applyGoogleConnections(_ connections: StoredConnections, client: GooglePlay? = nil) {
        let previousID = activeGoogleProfileID
        stored = connections
        googleProfiles = connections.googleProfiles.map(GoogleProfileSummary.init)
        connectedGoogle = !googleProfiles.isEmpty
        activeGoogleProfileID = connections.activeGoogleProfileID
        guard let profile = connections.googleProfiles.first(where: { $0.id == activeGoogleProfileID }),
              let package = connections.activeGooglePackage, profile.packages.contains(package) else {
            googlePackage = ""
            google = nil
            return
        }
        googlePackage = package
        google = client ?? (previousID == profile.id ? google : nil) ?? GooglePlay(credentials: profile.credentials)
    }

    private func loadItems() async throws {
        if platform == .google, let google, !googlePackage.isEmpty {
            items = try await google.list(package: googlePackage, kind: kind)
        } else if platform == .apple, let apple {
            if appleApps.isEmpty {
                let apps = try await apple.apps()
                appleApps = apps.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
                appleAppID = appleApps.first?.id ?? ""
            }
            if let app = appleApps.first(where: { $0.id == appleAppID }) {
                items = try await apple.list(app: app, kind: kind)
            }
        }
        if kind == .product { overviewProducts = items.count }
        if kind == .subscription { overviewSubscriptions = items.count }
        if let selected = selection, items.contains(where: { $0.id == selected }) {
            try await loadPrices(selected)
        } else {
            selection = nil
            resetPrices()
        }
    }

    private func loadPrices(_ id: String) async throws {
        if platform == .google, let google {
            options = try await google.options(package: googlePackage, kind: kind, item: id)
            let option = options.first { $0.id == optionID } ?? options.first
            optionID = option?.id ?? ""
            prices = option?.prices ?? []
        } else if let apple {
            prices = try await apple.prices(kind: kind, id: id)
        }
    }

    private func resetOverview() {
        overviewProducts = nil
        overviewSubscriptions = nil
    }

    private func resetCatalog() {
        items = []
        selection = nil
        resetPrices()
    }

    private func resetPrices() {
        prices = []
        options = []
        optionID = ""
        edits = [:]
    }

    private func perform(_ operation: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        notice = nil
        Task {
            let result = await Task { try await operation() }.result
            if case .failure(let failure) = result { error = failure.localizedDescription }
            busy = false
        }
    }
}
