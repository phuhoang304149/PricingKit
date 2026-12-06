import AppKit
import CryptoKit
import SwiftUI

struct ReleaseManifest: Decodable {
    let version: String
    let file: String
    let size: Int64
    let sha256: String
}

struct ReleaseFeed {
    let root = URL(string: "https://data.catgaming.asia/PricingKit/release/")
    private let requirement = "anchor apple generic and identifier \"asia.catgaming.pricingkit\" and certificate leaf[subject.OU] = \"8P8VF9JX8F\" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"

    func latest() async throws -> ReleaseManifest {
        guard let root, var components = URLComponents(url: root.appendingPathComponent("latest.json"), resolvingAgainstBaseURL: false) else {
            throw PricingError("Không tìm thấy địa chỉ bản phát hành.")
        }
        components.queryItems = [URLQueryItem(name: "t", value: String(Int(Date().timeIntervalSince1970)))]
        guard let url = components.url else { throw PricingError("Địa chỉ manifest không hợp lệ.") }
        var request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        let (data, response) = try await URLSession.shared.data(for: request)
        try validate(response)
        guard data.count < 128_000 else { throw PricingError("Manifest cập nhật quá lớn.") }
        let manifest = try JSONDecoder().decode(ReleaseManifest.self, from: data)
        guard versionParts(manifest.version) != nil, manifest.file == "Pricing-Kit-\(manifest.version)-arm64.zip",
              (1...256_000_000).contains(manifest.size),
              manifest.sha256.range(of: "^[0-9a-f]{64}$", options: .regularExpression) != nil else {
            throw PricingError("Manifest cập nhật không hợp lệ.")
        }
        return manifest
    }

    func stage(_ manifest: ReleaseManifest, installed: URL) async throws -> URL {
        guard installed.pathExtension == "app", !installed.path.contains("/AppTranslocation/"), let root else {
            throw PricingError("Chuyển Pricing Kit vào thư mục Ứng dụng rồi thử lại.")
        }
        let parent = installed.deletingLastPathComponent()
        let manager = FileManager.default
        guard manager.isWritableFile(atPath: parent.path) else { throw PricingError("Không thể ghi vào thư mục chứa app.") }
        let staging = parent.appendingPathComponent(".pricing-kit-update-\(UUID().uuidString)")
        try manager.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        var keep = false
        defer { if !keep { try? manager.removeItem(at: staging) } }

        let url = root.appendingPathComponent(manifest.file)
        let request = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 120)
        let (temp, response) = try await URLSession.shared.download(for: request)
        defer { try? manager.removeItem(at: temp) }
        try validate(response)
        let values = try temp.resourceValues(forKeys: [.fileSizeKey])
        guard let size = values.fileSize, Int64(size) == manifest.size else { throw PricingError("Kích thước ZIP không khớp.") }
        let file = try FileHandle(forReadingFrom: temp)
        defer { try? file.close() }
        var digest = SHA256()
        while let block = try file.read(upToCount: 1024 * 1024), !block.isEmpty { digest.update(data: block) }
        let actual = digest.finalize().map { String(format: "%02x", $0) }.joined()
        guard actual == manifest.sha256 else { throw PricingError("SHA-256 của ZIP không khớp.") }

        try run("/usr/bin/ditto", ["-x", "-k", temp.path, staging.path])
        let replacement = staging.appendingPathComponent("Pricing Kit.app")
        try run("/usr/bin/codesign", ["--verify", "--deep", "--strict", "-R=\(requirement)", replacement.path])
        guard let bundle = Bundle(url: replacement), bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == manifest.version else {
            throw PricingError("Phiên bản của app trong ZIP không khớp.")
        }
        let helper = staging.appendingPathComponent("install.sh")
        guard let installer = Bundle.main.url(forResource: "install-update", withExtension: "sh") else {
            throw PricingError("Thiếu trình cài đặt bản cập nhật.")
        }
        try manager.copyItem(at: installer, to: helper)
        keep = true
        return staging
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.url?.host == root?.host, http.url?.scheme == "https" else {
            throw PricingError("Máy chủ cập nhật chuyển sang địa chỉ ngoài kênh phát hành.")
        }
        if http.statusCode == 404 { throw PricingError("Chưa có bản phát hành trên R2.") }
        guard (200..<300).contains(http.statusCode) else {
            throw HTTPFailure(provider: "R2", status: http.statusCode, detail: HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        }
    }

    private func run(_ binary: String, _ arguments: [String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: binary)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw PricingError("Không thể giải nén hoặc xác minh bản cập nhật.") }
    }
}

func versionParts(_ version: String) -> [Int]? {
    let fields = version.split(separator: ".", omittingEmptySubsequences: false)
    let values = fields.compactMap { field -> Int? in
        guard !field.isEmpty, field.count <= 8, field.allSatisfy(\.isASCII), field.allSatisfy(\.isNumber) else { return nil }
        return Int(field)
    }
    return fields.count == 3 && values.count == 3 ? values : nil
}

@MainActor
final class ReleaseUpdater: ObservableObject {
    @Published var visible = false
    @Published var busy = false
    @Published var message = ""
    @Published var available: ReleaseManifest?
    private let feed = ReleaseFeed()
    let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.0.0"

    func check() {
        visible = true
        guard !busy else { return }
        busy = true
        available = nil
        message = "Đang kiểm tra phiên bản…"
        Task {
            let result = await Task { try await feed.latest() }.result
            switch result {
            case .success(let manifest):
                if let current = versionParts(version), let newer = versionParts(manifest.version), current.lexicographicallyPrecedes(newer) {
                    available = manifest
                    message = "Có bản Pricing Kit \(manifest.version)."
                } else {
                    message = "Đang dùng phiên bản mới nhất."
                }
            case .failure(let error): message = error.localizedDescription
            }
            busy = false
        }
    }

    func install() {
        guard let available, !busy else { return }
        busy = true
        message = "Đang tải và kiểm tra chữ ký…"
        let installed = Bundle.main.bundleURL
        Task {
            let result = await Task.detached { [feed] in try await feed.stage(available, installed: installed) }.result
            switch result {
            case .failure(let error): message = error.localizedDescription
            case .success(let staging):
                let child = Process()
                child.executableURL = URL(fileURLWithPath: "/bin/bash")
                child.arguments = [
                    staging.appendingPathComponent("install.sh").path, String(ProcessInfo.processInfo.processIdentifier),
                    installed.path, staging.appendingPathComponent("Pricing Kit.app").path, staging.path,
                ]
                if (try? child.run()) != nil {
                    NSApplication.shared.terminate(nil)
                } else {
                    try? FileManager.default.removeItem(at: staging)
                    message = "Không thể mở trình cài đặt cập nhật."
                }
            }
            busy = false
        }
    }
}

struct UpdatePanel: View {
    @EnvironmentObject private var updater: ReleaseUpdater

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Cập nhật Pricing Kit").font(.title2.bold())
            Text("Phiên bản hiện tại \(updater.version)").foregroundStyle(.secondary)
            Text(updater.message)
            if updater.busy { ProgressView().progressViewStyle(.linear) }
            HStack {
                Spacer()
                Button("Đóng") { updater.visible = false }
                if updater.available != nil {
                    Button("Tải và cài đặt", action: updater.install).buttonStyle(.borderedProminent).disabled(updater.busy)
                }
            }
        }.padding(22).frame(width: 400)
    }
}
