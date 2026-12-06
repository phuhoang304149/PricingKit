import Foundation

enum PricingStrategy: String, CaseIterable, Identifiable {
    case direct = "Quy đổi tỷ giá"
    case ppp = "PPP"
    case bigMac = "Big Mac"
    case netflix = "Netflix"
    case custom = "Hệ số tùy chỉnh"
    var id: String { rawValue }
}

enum PriceRounding: String, CaseIterable, Identifiable {
    case cents = "Theo đơn vị tiền"
    case ending99 = "Kết thúc .99"
    case whole = "Làm tròn lên"
    var id: String { rawValue }
}

struct PricingData: Decodable {
    let rates: [String: Decimal]
    let ppp: [String: Decimal]
    let minimum: [String: Decimal]
    let bigMac: [String: Decimal]
    let netflix: [String: Decimal]
    let territories: [String: String]

    init() throws {
        guard let url = Bundle.module.url(forResource: "PricingData", withExtension: "json") else {
            throw PricingError("Không tìm thấy dữ liệu tỷ giá đi kèm.")
        }
        self = try JSONDecoder().decode(PricingData.self, from: Data(contentsOf: url))
    }

    func latestRates(key: String) async throws -> [String: Decimal] {
        guard !key.isEmpty else { return rates }
        let url = try endpoint(host: "openexchangerates.org", path: "/api/latest.json", query: ["app_id": key])
        let response = try await HTTPClient().json(url, provider: "Open Exchange Rates")
        guard let values = response["rates"] as? [String: NSNumber], values["USD"]?.intValue == 1 else {
            throw PricingError("Open Exchange Rates trả về bảng tỷ giá không hợp lệ.")
        }
        return values.mapValues(\.decimalValue)
    }

    func price(
        _ region: RegionPrice, base: Decimal, source: RegionPrice, strategy: PricingStrategy,
        custom: Decimal, rounding: PriceRounding, exchange: [String: Decimal]
    ) throws -> Decimal {
        guard let rate = exchange[region.currency], let sourceRate = exchange[source.currency], sourceRate > 0, rate > 0 else {
            throw PricingError("Thiếu tỷ giá \(source.currency) hoặc \(region.currency).")
        }
        if region.region == source.region { return base }
        let code = territories[region.region] ?? region.region
        let sourceCode = territories[source.region] ?? source.region
        let ratios: [String: Decimal]
        switch strategy {
        case .ppp: ratios = ppp
        case .bigMac: ratios = bigMac
        case .netflix: ratios = netflix
        default: ratios = [:]
        }
        let target = ratios[code] ?? (ratios.isEmpty ? 1 : Decimal(string: "0.70") ?? 1)
        let sourceMultiplier = ratios[sourceCode] ?? 1
        let multiplier = strategy == .custom ? custom : target / sourceMultiplier
        var value = base * rate / sourceRate * multiplier
        let formatter = NumberFormatter()
        formatter.numberStyle = .currency
        formatter.currencyCode = region.currency
        let digits = formatter.maximumFractionDigits
        var result = Decimal()
        switch rounding {
        case .whole: NSDecimalRound(&result, &value, 0, .up)
        case .cents: NSDecimalRound(&result, &value, digits, .plain)
        case .ending99:
            if digits == 0 {
                NSDecimalRound(&result, &value, 0, .plain)
            } else {
                value += Decimal(string: "0.01") ?? 0
                NSDecimalRound(&result, &value, 0, .plain)
                result = max(result - (Decimal(string: "0.01") ?? 0), Decimal(string: "0.99") ?? 1)
            }
        }
        let minPrice = strategy == .ppp ? (minimum[code] ?? 0) : 0
        return max(result, minPrice, digits == 0 ? 1 : Decimal(string: "0.01") ?? 1)
    }
}

func priceText(_ value: Decimal) -> String {
    NSDecimalNumber(decimal: value).stringValue
}

func readPrice(_ value: String) -> Decimal? {
    let normalized = value.trimmingCharacters(in: .whitespacesAndNewlines).replacingOccurrences(of: ",", with: ".")
    guard normalized.range(of: #"^\d+(\.\d{1,9})?$"#, options: .regularExpression) != nil,
          let amount = Decimal(string: normalized, locale: Locale(identifier: "en_US_POSIX")), amount > 0,
          amount < Decimal(Int64.max) else { return nil }
    return amount
}
