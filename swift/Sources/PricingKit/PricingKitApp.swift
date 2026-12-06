import AppKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct PricingKitApp: App {
    @StateObject private var workspace = Workspace()
    @StateObject private var updater = ReleaseUpdater()

    var body: some Scene {
        WindowGroup("Pricing Kit") {
            DesktopView()
                .environmentObject(workspace)
                .environmentObject(updater)
                .frame(minWidth: 850, minHeight: 550)
                .task { workspace.restore() }
        }
        .defaultSize(width: 1160, height: 740)
        .commands {
            CommandGroup(after: .appInfo) {
                Button("Kiểm tra cập nhật…") { updater.check() }
            }
        }
    }
}

enum WorkspacePanel: Identifiable, Equatable {
    case google
    case apple
    case package(UUID?)
    case renameGoogle(UUID)
    case replaceGoogle(UUID)

    var id: String {
        switch self {
        case .google: "google"
        case .apple: "apple"
        case .package(let profile): "package-\(profile?.uuidString ?? "")"
        case .renameGoogle(let profile): "rename-\(profile)"
        case .replaceGoogle(let profile): "replace-\(profile)"
        }
    }
}

struct ConnectionPanel: View {
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    let mode: WorkspacePanel
    @State private var package = ""
    @State private var profileName = ""
    @State private var profileID: UUID?
    @State private var issuer = ""
    @State private var keyID = ""
    @State private var file: URL?
    @State private var dropTargeted = false
    @State private var fileError: String?

    private var title: String {
        switch mode {
        case .google: "Add New JSON"
        case .apple: "Connect to App Store Connect"
        case .package: "Use Saved JSON"
        case .renameGoogle: "Rename Profile"
        case .replaceGoogle: "Replace JSON"
        }
    }

    private var suffix: String { mode == .apple ? "p8" : "json" }

    private var validForm: Bool {
        switch mode {
        case .google, .replaceGoogle: file != nil
        case .apple:
            file != nil && !issuer.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                && !keyID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .package: profileID != nil && !package.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        case .renameGoogle: !profileName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
    }

    private var submitTitle: String {
        switch mode {
        case .google: "Add Profile"
        case .package: "Add App"
        case .apple: "Connect"
        case .renameGoogle, .replaceGoogle: "Save"
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text(title).font(.title2.bold())
            switch mode {
            case .google:
                field("Profile Name", placeholder: "Defaults to the service account email", value: $profileName)
                field("Package Name (Optional)", placeholder: "com.example.myapp", value: $package)
                keyInput
            case .apple:
                HStack(spacing: 12) {
                    field("Key ID", placeholder: "ABC123DEF4", value: $keyID)
                    field("Issuer ID", placeholder: "xxxxxxxx-xxxx-xxxx-xxxx-xxxxxxxxxxxx", value: $issuer)
                }
                keyInput
            case .package:
                Picker("Saved Profile", selection: $profileID) {
                    ForEach(workspace.googleProfiles) { profile in
                        Text(profile.name).tag(Optional(profile.id))
                    }
                }
                if let profile = workspace.googleProfiles.first(where: { $0.id == profileID }) {
                    Text(profile.email).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                }
                field("Package Name", placeholder: "com.example.myapp", value: $package)
            case .renameGoogle:
                field("Profile Name", placeholder: "Profile name", value: $profileName)
            case .replaceGoogle(let id):
                if let profile = workspace.googleProfiles.first(where: { $0.id == id }) {
                    Text("Profile: \(profile.name)").foregroundStyle(.secondary)
                }
                keyInput
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(submitTitle, action: submit)
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!validForm)
            }
        }
        .padding(22)
        .frame(width: 460)
        .textFieldStyle(.roundedBorder)
        .onAppear {
            switch mode {
            case .package(let preferred):
                profileID = preferred ?? workspace.activeGoogleProfileID ?? workspace.googleProfiles.first?.id
            case .renameGoogle(let id):
                profileName = workspace.googleProfiles.first { $0.id == id }?.name ?? ""
            default:
                break
            }
        }
    }

    private var keyInput: some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(mode == .apple ? "API Key (.p8 file)" : "Service Account JSON").fontWeight(.medium)
            dropZone
            if let fileError { Label(fileError, systemImage: "exclamationmark.circle").foregroundStyle(.red) }
        }
    }

    private func field(_ title: String, placeholder: String, value: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(title).fontWeight(.medium)
            TextField(placeholder, text: value)
                .accessibilityLabel(title)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dropZone: some View {
        let highlight = file != nil ? Color.green : Color.accentColor
        return Button(action: browse) {
            VStack(spacing: 7) {
                Image(systemName: file == nil ? "square.and.arrow.up" : (mode == .apple ? "key" : "doc.text"))
                    .font(.system(size: 24))
                    .foregroundStyle(file == nil ? Color.secondary : Color.green)
                Text(file?.lastPathComponent ?? "Drop your \(mode == .apple ? ".p8" : "JSON") file here")
                    .font(.callout.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(file == nil ? "or click to browse" : "Click or drag to replace")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 17)
            .background(highlight.opacity(dropTargeted ? 0.12 : (file != nil ? 0.07 : 0)),
                        in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(dropTargeted || file != nil ? highlight : Color.secondary.opacity(0.35),
                                  style: StrokeStyle(lineWidth: dropTargeted ? 2 : 1.5, dash: [5, 4]))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .dropDestination(for: URL.self) { urls, _ in
            selectFile(urls)
        } isTargeted: { dropTargeted = $0 }
    }

    private func browse() {
        let picker = NSOpenPanel()
        picker.allowedContentTypes = [UTType(filenameExtension: suffix) ?? .data]
        picker.canChooseFiles = true
        picker.canChooseDirectories = false
        picker.allowsMultipleSelection = false
        if picker.runModal() == .OK, let url = picker.url { _ = selectFile([url]) }
    }

    private func selectFile(_ urls: [URL]) -> Bool {
        guard urls.count == 1, let url = urls.first, url.isFileURL,
              url.pathExtension.lowercased() == suffix,
              (try? url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
            fileError = "Choose one .\(suffix) file from Finder."
            return false
        }
        file = url
        fileError = nil
        return true
    }

    private func submit() {
        switch mode {
        case .google:
            guard let file else { return }
            workspace.addGoogleProfile(file: file, name: profileName, package: package)
        case .apple:
            guard let file else { return }
            workspace.connectApple(file: file, issuer: issuer, keyID: keyID)
        case .package:
            guard let profileID else { return }
            workspace.selectGooglePackage(package, profileID: profileID, openProducts: true)
        case .renameGoogle(let id):
            workspace.renameGoogleProfile(id, name: profileName)
        case .replaceGoogle(let id):
            guard let file else { return }
            workspace.replaceGoogleJSON(id, file: file)
        }
        dismiss()
    }
}

struct BulkPanel: View {
    @EnvironmentObject private var workspace: Workspace
    @Environment(\.dismiss) private var dismiss
    @State private var region = ""
    @State private var amount = ""
    @State private var strategy = PricingStrategy.direct
    @State private var rounding = PriceRounding.cents
    @State private var factor = "1"

    var body: some View {
        VStack(alignment: .leading, spacing: 15) {
            Text("Bulk Edit Prices").font(.title2.bold())
            Picker("Base Region", selection: $region) {
                ForEach(workspace.prices) { row in Text("\(row.region) · \(row.currency)").tag(row.region) }
            }
            TextField("Base Price", text: $amount)
            Picker("Pricing Strategy", selection: $strategy) {
                ForEach(PricingStrategy.allCases) { Text(strategyLabel($0)).tag($0) }
            }
            if strategy == .custom { TextField("Multiplier", text: $factor) }
            Picker("Rounding", selection: $rounding) {
                ForEach(PriceRounding.allCases) { Text(roundingLabel($0)).tag($0) }
            }
            HStack {
                Spacer()
                Button("Cancel") { dismiss() }
                Button("Preview Prices") {
                    workspace.calculate(baseRegion: region, amount: amount, strategy: strategy, custom: factor, rounding: rounding)
                    dismiss()
                }.buttonStyle(.borderedProminent)
            }
        }.padding(22).frame(width: 440).textFieldStyle(.roundedBorder)
        .onAppear {
            region = workspace.prices.first(where: { $0.region == "US" || $0.region == "USA" })?.region
                ?? workspace.prices.first?.region ?? ""
        }
        .onChange(of: region) { _, value in
            if let row = workspace.prices.first(where: { $0.region == value }) { amount = workspace.value(row) }
        }
    }

    private func strategyLabel(_ value: PricingStrategy) -> String {
        switch value {
        case .direct: "Exchange Rate"
        case .custom: "Custom Multiplier"
        default: value.rawValue
        }
    }

    private func roundingLabel(_ value: PriceRounding) -> String {
        switch value {
        case .cents: "Currency Precision"
        case .ending99: "End in .99"
        case .whole: "Round Up"
        }
    }

}
