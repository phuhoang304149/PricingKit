import AppKit
import SwiftUI

enum DashboardSection: String, CaseIterable, Identifiable {
    case overview = "Overview"
    case products = "Products"
    case subscriptions = "Subscriptions"
    case appPrice = "App Price"
    case settings = "Settings"

    var id: Self { self }

    var icon: String {
        switch self {
        case .overview: "square.grid.2x2"
        case .products: "shippingbox"
        case .subscriptions: "creditcard"
        case .appPrice: "dollarsign.circle"
        case .settings: "gearshape"
        }
    }

    var kind: ItemKind? {
        switch self {
        case .products: .product
        case .subscriptions: .subscription
        case .appPrice: .appPrice
        default: nil
        }
    }

    var title: String { self == .products ? "In-App Products" : rawValue }
}

private enum CatalogSort {
    case name, status, price, regions
}

struct DesktopView: View {
    @EnvironmentObject private var workspace: Workspace
    @EnvironmentObject private var updater: ReleaseUpdater
    @Environment(\.colorScheme) private var scheme
    @State private var section = DashboardSection.overview
    @State private var panel: WorkspacePanel?
    @State private var search = ""
    @State private var sort = CatalogSort.name
    @State private var ascending = true
    @State private var bulk = false
    @State private var scheduled = false
    @State private var startDate = Date()
    @State private var preserve = true
    @State private var confirmSave = false
    @State private var confirmDiscard = false
    @State private var pendingNavigation: (() -> Void)?
    @State private var confirmLogout = false
    @State private var ratesKey = ""
    @State private var profileToRemove: GoogleProfileSummary?

    private var currentItem: PricingItem? { section.kind == nil ? nil : workspace.currentItem }
    private var showSearch: Bool { section.kind != nil && section != .appPrice && currentItem == nil }
    private var sections: [DashboardSection] {
        DashboardSection.allCases.filter { $0 != .appPrice || workspace.platform == .apple }
    }
    private var visibleItems: [PricingItem] {
        let term = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let items = term.isEmpty ? workspace.items : workspace.items.filter {
            $0.name.localizedCaseInsensitiveContains(term) || $0.reference.localizedCaseInsensitiveContains(term)
        }
        return items.sorted { left, right in
            ordered(ascending ? left : right, before: ascending ? right : left)
        }
    }

    private var background: Color {
        scheme == .dark ? Color(red: 0.055, green: 0.06, blue: 0.085) : .white
    }
    private var surface: Color {
        scheme == .dark ? Color(red: 0.10, green: 0.11, blue: 0.145) : Color(red: 0.96, green: 0.965, blue: 0.975)
    }
    private var border: Color { Color.primary.opacity(scheme == .dark ? 0.15 : 0.12) }
    private var accent: Color {
        scheme == .dark ? Color(red: 0.25, green: 0.47, blue: 0.85) : Color(red: 0.16, green: 0.40, blue: 0.80)
    }

    var body: some View {
        HStack(spacing: 0) {
            sidebar.frame(width: 255)
            Rectangle().fill(border).frame(width: 1)
            VStack(spacing: 0) {
                header
                divider
                if workspace.busy {
                    ProgressView().progressViewStyle(.linear).labelsHidden().accessibilityLabel("Loading")
                }
                feedback
                content
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .background(background)
        .tint(accent)
        .sheet(item: $panel) { item in
            ConnectionPanel(mode: item).environmentObject(workspace)
        }
        .sheet(isPresented: $bulk) { BulkPanel().environmentObject(workspace) }
        .sheet(isPresented: $updater.visible) { UpdatePanel().environmentObject(updater) }
        .confirmationDialog("Save \(workspace.edits.count) regional prices?", isPresented: $confirmSave, titleVisibility: .visible) {
            Button("Save Changes") {
                let date = workspace.platform == .apple && workspace.kind == .subscription && scheduled ? utcDate(startDate) : nil
                workspace.save(startDate: date, preserve: preserve)
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if workspace.platform == .google, let profile = workspace.activeGoogleProfile {
                Text("Google Play · \(profile.name) · \(workspace.googlePackage)")
            } else {
                Text("App Store Connect will use the closest available price point.")
            }
        }
        .confirmationDialog("Discard unsaved price changes?", isPresented: $confirmDiscard, titleVisibility: .visible) {
            Button("Discard", role: .destructive) {
                workspace.edits = [:]
                let action = pendingNavigation
                pendingNavigation = nil
                action?()
            }
            Button("Cancel", role: .cancel) { pendingNavigation = nil }
        }
        .confirmationDialog("Log out of \(workspace.platform.rawValue)?", isPresented: $confirmLogout, titleVisibility: .visible) {
            Button("Logout", role: .destructive) {
                workspace.disconnect()
                section = .overview
            }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog(
            "Remove Google Play profile?",
            isPresented: Binding(get: { profileToRemove != nil }, set: { if !$0 { profileToRemove = nil } }),
            titleVisibility: .visible,
            presenting: profileToRemove
        ) { profile in
            Button("Remove Profile", role: .destructive) {
                workspace.removeGoogleProfile(profile.id)
                profileToRemove = nil
            }
        } message: { profile in
            Text("Remove \(profile.name) and its \(profile.packages.count) saved app(s) from PricingKit?")
        }
        .onChange(of: workspace.kind) { _, kind in
            guard section.kind != nil, section.kind != kind else { return }
            switch kind {
            case .product: section = .products
            case .subscription: section = .subscriptions
            case .appPrice: section = .appPrice
            }
            search = ""
        }
        .onChange(of: workspace.connected) { _, connected in
            if connected && section == .overview && workspace.platform == .apple { workspace.loadOverview() }
        }
        .onChange(of: workspace.busy) { _, busy in
            guard !busy, workspace.connected, workspace.error == nil else { return }
            if section == .overview && !workspace.package.isEmpty
                && (workspace.overviewProducts == nil || workspace.overviewSubscriptions == nil) {
                workspace.loadOverview()
            } else if section == .appPrice, workspace.selection == nil, let item = workspace.items.first {
                workspace.show(item.id)
            }
        }
    }

    private var sidebar: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button("PricingKit") { navigate(.overview) }
                .buttonStyle(.plain)
                .font(.system(size: 16, weight: .semibold))
                .padding(.horizontal, 16)
                .frame(height: 55)
            divider
            VStack(alignment: .leading, spacing: 8) {
                Text("PLATFORMS")
                    .font(.system(size: 11, weight: .medium))
                    .tracking(0.8)
                    .foregroundStyle(.secondary)
                    .padding(.leading, 3)
                platformCard(.google, connected: workspace.connectedGoogle, subtitle: googleSidebarSubtitle, icon: "play.fill")
                platformCard(.apple, connected: workspace.connectedApple, subtitle: appleReference, icon: "apple.logo")
                if workspace.connected { appMenu }
            }
            .padding(12)
            .disabled(workspace.busy)
            divider
            ScrollView {
                VStack(spacing: 4) {
                    ForEach(sections) { destination in
                        Button {
                            navigate(destination)
                        } label: {
                            Label(destination.rawValue, systemImage: destination.icon)
                                .font(.system(size: 14, weight: .medium))
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.horizontal, 12)
                                .frame(height: 37)
                                .foregroundStyle(section == destination ? Color.white : Color.secondary)
                                .background(section == destination ? accent : .clear, in: RoundedRectangle(cornerRadius: 7))
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.busy || (destination.kind != nil && !workspace.canBrowseApps))
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 14)
            }
        }
        .frame(maxHeight: .infinity)
    }

    private var googleSidebarSubtitle: String {
        if let active = workspace.activeGoogleProfile, !workspace.googlePackage.isEmpty {
            return "\(active.name) · \(workspace.googlePackage)"
        }
        return "\(workspace.googleProfiles.count) saved profiles"
    }

    private var appleReference: String {
        workspace.appleApps.first { $0.id == workspace.appleAppID }?.reference ?? ""
    }

    private func platformCard(_ platform: StorePlatform, connected: Bool, subtitle: String, icon: String) -> some View {
        let active = connected && workspace.platform == platform
        return Button {
            if connected {
                replacePlatform(platform)
            } else {
                panel = platform == .google ? .google : .apple
            }
        } label: {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(active ? Color.white : Color.secondary)
                    .frame(width: 33, height: 33)
                    .background(active ? accent : surface, in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(platform.rawValue).font(.system(size: 14, weight: .medium))
                    Text(connected ? (subtitle.isEmpty ? "Select app" : subtitle) : "Not connected")
                        .font(connected ? .caption.monospaced() : .caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                Spacer(minLength: 4)
                if active || !connected {
                    Image(systemName: active ? "checkmark" : "plus")
                        .foregroundStyle(active ? accent : .secondary)
                }
            }
            .padding(.horizontal, 10)
            .frame(height: 58)
            .background(active ? accent.opacity(0.075) : .clear, in: RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(active ? accent : (connected ? .clear : border),
                                  style: StrokeStyle(lineWidth: active ? 2 : 1.5, dash: connected ? [] : [4, 4]))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private var appMenu: some View {
        Menu {
            if workspace.platform == .google {
                ForEach(workspace.googleProfiles) { profile in
                    Section(profile.name) {
                        ForEach(profile.packages, id: \.self) { package in
                            Button {
                                openGoogleApp(package, profile: profile.id)
                            } label: {
                                if workspace.activeGoogleProfileID == profile.id && workspace.googlePackage == package {
                                    Label(package, systemImage: "checkmark")
                                } else {
                                    Text(package)
                                }
                            }
                        }
                        if profile.packages.isEmpty {
                            Button("Add app…") { safelyNavigate { panel = .package(profile.id) } }
                        }
                    }
                }
                Divider()
                Button("Use Saved JSON…") { safelyNavigate { panel = .package(workspace.activeGoogleProfileID) } }
                Button("Add New JSON…") { safelyNavigate { panel = .google } }
                Button("Manage profiles…") { navigate(.overview) }
            } else {
                ForEach(workspace.appleApps) { app in
                    Button(app.name) {
                        safelyNavigate { workspace.selectAppleApp(app.id) }
                    }
                }
                Divider()
                Button("Change App Store key…") { panel = .apple }
            }
        } label: {
            HStack(spacing: 7) {
                Text(workspace.platform == .google ? "GOOGLE" : "APPLE")
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 5)
                    .padding(.vertical, 2)
                    .background(surface, in: RoundedRectangle(cornerRadius: 4))
                Text(selectedAppName)
                    .font(.system(size: 14, weight: .medium))
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
        }
        .menuStyle(.borderlessButton)
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 8)
        .frame(height: 34)
        .background(background, in: RoundedRectangle(cornerRadius: 6))
        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(border) }
        .accessibilityLabel("Select app, \(selectedAppName)")
    }

    private var selectedAppName: String {
        if workspace.platform == .google {
            return workspace.googlePackage.isEmpty ? "Select app" : workspace.googlePackage
        }
        return workspace.appleApps.first { $0.id == workspace.appleAppID }?.name ?? "Select app"
    }

    private var header: some View {
        HStack(spacing: 12) {
            breadcrumb
            Spacer(minLength: 6)
            if showSearch {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                    TextField("Search...", text: $search)
                        .textFieldStyle(.plain)
                    if !search.isEmpty {
                        Button("Clear search", systemImage: "xmark.circle.fill") { search = "" }
                            .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
                    }
                }
                .padding(.horizontal, 9)
                .frame(width: 175, height: 31)
                .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(border) }
            }
            if workspace.connected && section != .settings && (section != .overview || workspace.platform == .apple) {
                Button("Refresh", systemImage: "arrow.clockwise") { safelyNavigate(refresh) }
                    .labelStyle(.iconOnly)
                    .buttonStyle(DashboardButton(border: border))
                    .help("Refresh")
            }
            if workspace.canBrowseApps {
                Button("Logout", systemImage: "rectangle.portrait.and.arrow.right") { confirmLogout = true }
                    .buttonStyle(DashboardButton(border: border))
            }
        }
        .disabled(workspace.busy)
        .padding(.horizontal, 24)
        .frame(height: 55)
    }

    private var breadcrumb: some View {
        HStack(spacing: 8) {
            Button("Dashboard", systemImage: "house") { navigate(.overview) }
                .labelStyle(.iconOnly).help("Dashboard")
            chevron
            Button("Dashboard") { navigate(.overview) }
            if workspace.connected && section != .settings {
                chevron
                Button(workspace.platform.rawValue) { navigate(.overview) }
                    .lineLimit(1)
            }
            if section.kind != nil, workspace.platform == .google, let profile = workspace.activeGoogleProfile {
                chevron
                Text(profile.name).lineLimit(1).help(profile.name)
                chevron
                Text(workspace.googlePackage).font(.caption.monospaced())
                    .lineLimit(1).truncationMode(.middle).help(workspace.googlePackage)
            }
            if section != .overview {
                chevron
                if currentItem != nil && section != .appPrice {
                    Button(section.rawValue) { backToList() }
                } else {
                    Text(section.rawValue).foregroundStyle(.primary).fontWeight(.medium)
                }
            }
            if let item = currentItem, section != .appPrice {
                chevron
                Text(item.reference).lineLimit(1)
                    .foregroundStyle(.primary).fontWeight(.medium)
            }
        }
        .font(.system(size: 13))
        .buttonStyle(.plain)
        .foregroundStyle(.secondary)
        .lineLimit(1)
    }

    private var chevron: some View {
        Image(systemName: "chevron.right").font(.system(size: 9, weight: .semibold))
            .accessibilityHidden(true)
    }

    @ViewBuilder private var feedback: some View {
        if let error = workspace.error {
            feedbackBar(error, icon: "exclamationmark.triangle.fill", color: .orange) { workspace.error = nil }
        } else if let notice = workspace.notice {
            feedbackBar(notice, icon: "checkmark.circle", color: .green) { workspace.notice = nil }
        }
    }

    private func feedbackBar(_ text: String, icon: String, color: Color, close: @escaping () -> Void) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: icon).foregroundStyle(color)
            Text(text).textSelection(.enabled)
            Spacer()
            Button("Dismiss", systemImage: "xmark", action: close).labelStyle(.iconOnly).buttonStyle(.plain)
        }
        .padding(12)
        .background(color.opacity(0.10))
    }

    @ViewBuilder private var content: some View {
        if let item = currentItem {
            itemDetail(item)
        } else {
            ScrollView {
                VStack(alignment: .leading, spacing: 20) {
                    switch section {
                    case .overview: overview
                    case .settings: settings
                    case .products, .subscriptions, .appPrice: catalog
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(24)
            }
            .scrollBounceBehavior(.basedOnSize)
        }
    }

    @ViewBuilder private var overview: some View {
        if workspace.platform == .google {
            googleProfilesOverview
        } else if workspace.connected {
            pageTitle("\(workspace.platform.rawValue) Dashboard", subtitle: "Overview for \(workspace.package)")
            HStack(alignment: .top, spacing: 16) {
                stat(.products, title: "In-App Products", count: workspace.overviewProducts)
                stat(.subscriptions, title: "Subscriptions", count: workspace.overviewSubscriptions)
            }
            if workspace.platform == .apple {
                Button("App Price", systemImage: "dollarsign.circle") { navigate(.appPrice) }
                    .buttonStyle(DashboardButton(border: border))
            }
        } else {
            pageTitle("Dashboard", subtitle: "Connect a platform to manage your app pricing.")
            HStack(spacing: 12) {
                Button("Connect Google Play", systemImage: "play.fill") { panel = .google }
                    .buttonStyle(DashboardButton(border: border, fill: accent))
                Button("Connect App Store", systemImage: "apple.logo") { panel = .apple }
                    .buttonStyle(DashboardButton(border: border))
            }
        }
    }

    private var googleProfilesOverview: some View {
        VStack(alignment: .leading, spacing: 20) {
            HStack(alignment: .center, spacing: 12) {
                pageTitle("Google Play Profiles", subtitle: "View your saved profiles and their apps in one place.")
                Spacer(minLength: 0)
                if workspace.connectedGoogle {
                    Button("Use Saved JSON", systemImage: "folder") { panel = .package(workspace.activeGoogleProfileID) }
                        .buttonStyle(DashboardButton(border: border))
                }
                Button("Add New JSON", systemImage: "plus") { panel = .google }
                    .buttonStyle(DashboardButton(border: border, fill: accent))
            }
            if workspace.googleProfiles.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Label("No Google Play profiles", systemImage: "person.crop.rectangle")
                        .font(.headline)
                    Text("Add a service account JSON to get started.")
                        .foregroundStyle(.secondary)
                }
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(border) }
            } else {
                VStack(alignment: .leading, spacing: 24) {
                    ForEach(workspace.googleProfiles) { profile in
                        googleProfileCard(profile)
                    }
                }
            }
        }
        .disabled(workspace.busy)
    }

    private func googleProfileCard(_ profile: GoogleProfileSummary) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "person.crop.rectangle")
                    .foregroundStyle(accent).frame(width: 30, height: 30)
                    .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(profile.name).font(.headline)
                    Text(profile.email).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(profile.email)
                }
                Spacer(minLength: 2)
                Menu {
                    Button("Rename…") { panel = .renameGoogle(profile.id) }
                    Button("Replace JSON…") { safelyNavigate { panel = .replaceGoogle(profile.id) } }
                    Divider()
                    Button("Remove Profile…", role: .destructive) { safelyNavigate { profileToRemove = profile } }
                } label: {
                    Image(systemName: "ellipsis")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .accessibilityLabel("Manage \(profile.name)")
                Button("Add App", systemImage: "plus") { panel = .package(profile.id) }
                    .buttonStyle(DashboardButton(border: border))
            }
            if profile.packages.isEmpty {
                Text("No apps added").font(.callout).foregroundStyle(.secondary)
            } else {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 240), spacing: 12, alignment: .topLeading)],
                          alignment: .leading, spacing: 12) {
                    ForEach(profile.packages, id: \.self) { package in
                        googleAppCard(package, profile: profile)
                    }
                }
            }
        }
    }

    private func googleAppCard(_ package: String, profile: GoogleProfileSummary) -> some View {
        let selected = workspace.activeGoogleProfileID == profile.id && workspace.googlePackage == package
        let title = package.split(separator: ".").last.map(String.init) ?? package
        return Button {
            openGoogleApp(package, profile: profile.id)
        } label: {
            HStack(spacing: 10) {
                Image(systemName: "shippingbox").foregroundStyle(accent).frame(width: 30, height: 30)
                    .background(accent.opacity(0.08), in: RoundedRectangle(cornerRadius: 6))
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline).lineLimit(1)
                    Text(package).font(.caption.monospaced()).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                Image(systemName: selected ? "checkmark.circle.fill" : "chevron.right")
                    .font(.caption).foregroundStyle(selected ? accent : Color.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? accent.opacity(0.08) : background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(selected ? accent : border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(package)
    }

    private func openGoogleApp(_ package: String, profile: UUID) {
        safelyNavigate {
            workspace.selectGooglePackage(package, profileID: profile, openProducts: true) {
                section = .products
                search = ""
            }
        }
    }

    private func stat(_ destination: DashboardSection, title: String, count: Int?) -> some View {
        Button {
            navigate(destination)
        } label: {
            VStack(alignment: .leading, spacing: 13) {
                HStack {
                    Text(title).font(.system(size: 14, weight: .medium))
                    Spacer()
                    Image(systemName: destination.icon).foregroundStyle(.secondary)
                }
                Text(count.map(String.init) ?? "–")
                    .font(.system(size: 25, weight: .semibold))
                    .monospacedDigit()
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background, in: RoundedRectangle(cornerRadius: 10))
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(border) }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(workspace.busy)
    }

    private var settings: some View {
        VStack(alignment: .leading, spacing: 18) {
            pageTitle("Settings", subtitle: "Configure your pricing tool settings")
            VStack(alignment: .leading, spacing: 14) {
                Label("Exchange Rates API", systemImage: "key")
                    .font(.system(size: 17, weight: .semibold))
                Text("Use an Open Exchange Rates API key for real-time currency conversion.")
                    .foregroundStyle(.secondary)
                if workspace.hasExchangeRateKey {
                    Label("API key configured", systemImage: "checkmark.circle")
                        .foregroundStyle(.green)
                }
                HStack {
                    SecureField("Open Exchange Rates API key", text: $ratesKey)
                        .textFieldStyle(.roundedBorder)
                        .frame(maxWidth: 360)
                    Button("Save", action: saveRatesKey)
                        .buttonStyle(DashboardButton(border: border, fill: accent))
                        .disabled(ratesKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    if workspace.hasExchangeRateKey {
                        Button("Remove") { workspace.exchangeRateKey("") }
                            .buttonStyle(DashboardButton(border: border))
                    }
                }
            }
            .disabled(workspace.busy)
            .padding(20)
            .frame(maxWidth: .infinity, alignment: .leading)
            .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(border) }
        }
    }

    @ViewBuilder private var catalog: some View {
        pageTitle(section.title, subtitle: catalogSubtitle)
        VStack(spacing: 0) {
            catalogRow(name: sortButton(section == .subscriptions ? "ID / Name" : "SKU / Name", column: .name),
                       status: sortButton("Status", column: .status),
                       basePrice: sortButton("Base Price", column: .price),
                       regions: sortButton("Regions", column: .regions), arrow: false)
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .background(surface)
            divider
            if visibleItems.isEmpty {
                Text(workspace.busy ? "Loading…" : "No matching items")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, minHeight: 85)
            } else {
                LazyVStack(spacing: 0) {
                    ForEach(visibleItems) { item in
                        Button {
                            workspace.show(item.id)
                        } label: {
                            catalogRow(
                                name: VStack(alignment: .leading, spacing: 4) {
                                    Text(item.name).font(.system(size: 14, weight: .medium)).lineLimit(1)
                                    if item.reference != item.name {
                                        Text(item.reference).font(.caption.monospaced()).foregroundStyle(.secondary).lineLimit(1)
                                    }
                                },
                                status: statusBadge(item.status),
                                basePrice: Text(item.defaultPrice.map(money) ?? "–"),
                                regions: Text(item.regionCount.map(String.init) ?? "–"),
                                arrow: true
                            )
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(workspace.busy)
                        divider
                    }
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(border) }
    }

    private var catalogSubtitle: String {
        switch section {
        case .products: "Manage pricing for one-time purchase products"
        case .subscriptions: "Manage pricing for subscriptions and base plans"
        case .appPrice: "Manage the price of your app across territories"
        default: ""
        }
    }

    private func sortButton(_ title: String, column: CatalogSort) -> some View {
        Button {
            if sort == column { ascending.toggle() }
            else { sort = column; ascending = true }
        } label: {
            Label(title, systemImage: sort == column ? (ascending ? "chevron.up" : "chevron.down") : "chevron.up.chevron.down")
        }
        .buttonStyle(.plain)
    }

    private func ordered(_ left: PricingItem, before right: PricingItem) -> Bool {
        switch sort {
        case .status:
            let a = left.status ?? "", b = right.status ?? ""
            if a != b { return a.localizedStandardCompare(b) == .orderedAscending }
        case .price:
            let a = left.defaultPrice?.amount ?? 0, b = right.defaultPrice?.amount ?? 0
            if a != b { return a < b }
        case .regions:
            let a = left.regionCount ?? 0, b = right.regionCount ?? 0
            if a != b { return a < b }
        case .name:
            break
        }
        return left.reference.localizedStandardCompare(right.reference) == .orderedAscending
    }

    private func catalogRow<Name: View, Status: View, Price: View, Regions: View>(
        name: Name, status: Status, basePrice: Price, regions: Regions, arrow: Bool
    ) -> some View {
        HStack(spacing: 10) {
            name.frame(maxWidth: .infinity, alignment: .leading)
            status.frame(width: 112, alignment: .leading)
            if workspace.platform == .google {
                basePrice.frame(width: 105, alignment: .leading)
                regions.frame(width: 70, alignment: .leading)
            }
            if arrow {
                Image(systemName: "chevron.right").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
                    .frame(width: 22)
            } else {
                Color.clear.frame(width: 22, height: 1)
            }
        }
        .padding(.horizontal, 14)
        .frame(minHeight: arrow ? 53 : 41)
    }

    private func itemDetail(_ item: PricingItem) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                HStack(spacing: 12) {
                    if section != .appPrice {
                        Button("Back to \(section.rawValue)", systemImage: "arrow.left", action: backToList)
                            .labelStyle(.iconOnly)
                            .buttonStyle(DashboardButton(border: border))
                            .help("Back to \(section.rawValue)")
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.name).font(.system(size: 24, weight: .bold))
                        Text(item.reference).font(.system(.callout, design: .monospaced))
                            .foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    if workspace.options.count > 1 {
                        Picker(workspace.kind == .subscription ? "Base plan" : "Purchase option",
                               selection: Binding(get: { workspace.optionID }, set: switchOption)) {
                            ForEach(workspace.options) { Text($0.id).tag($0.id) }
                        }
                        .fixedSize()
                        .disabled(workspace.busy)
                    }
                }
                detailsCard(item)
                if !workspace.edits.isEmpty { pendingCard }
                HStack(spacing: 8) {
                    Label("Regional Pricing", systemImage: "globe")
                        .font(.system(size: 15, weight: .medium))
                    Text("\(workspace.prices.count) regions")
                        .font(.caption.weight(.medium))
                        .padding(.vertical, 3)
                        .padding(.horizontal, 7)
                        .background(surface, in: Capsule())
                    Spacer()
                    Button("Bulk Edit Prices", systemImage: "calculator") { bulk = true }
                        .buttonStyle(DashboardButton(border: border))
                        .disabled(workspace.busy || workspace.prices.isEmpty)
                }
                if workspace.prices.isEmpty {
                    Text(workspace.busy ? "Loading prices…" : "No regional prices")
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 90)
                        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(border) }
                } else {
                    regionalTable
                }
            }
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func detailsCard(_ item: PricingItem) -> some View {
        VStack(alignment: .leading, spacing: 17) {
            Label(section == .products ? "Product Details" : "\(section.rawValue) Details",
                  systemImage: section.icon)
                .font(.system(size: 18, weight: .semibold))
            HStack(alignment: .top, spacing: 14) {
                detailMetric("Status") { statusBadge(item.status) }
                detailMetric("Type") { Text(item.type ?? section.rawValue).fontWeight(.medium) }
                detailMetric("Default Price") { Text(itemBasePrice(item).map(money) ?? "Not set").fontWeight(.medium) }
                detailMetric("Regional Prices") { Text("\(workspace.prices.count) regions").fontWeight(.medium) }
            }
            if let description = item.description, !description.isEmpty {
                divider
                VStack(alignment: .leading, spacing: 5) {
                    Text("Description").foregroundStyle(.secondary).font(.callout)
                    Text(description).textSelection(.enabled)
                }
            }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(background, in: RoundedRectangle(cornerRadius: 10))
        .overlay { RoundedRectangle(cornerRadius: 10).strokeBorder(border) }
    }

    private func itemBasePrice(_ item: PricingItem) -> RegionPrice? {
        workspace.prices.first { $0.region == "US" || $0.region == "USA" } ?? item.defaultPrice ?? workspace.prices.first
    }

    private func detailMetric<Content: View>(_ title: String, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).foregroundStyle(.secondary).font(.callout)
            content()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func statusBadge(_ status: String?) -> some View {
        let active = ["active", "approved"].contains(status?.lowercased() ?? "")
        return Text(status ?? "–")
            .font(.caption.weight(.medium))
            .lineLimit(1)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(active ? Color.white : Color.secondary)
            .background(active ? accent : surface, in: Capsule())
    }

    private var pendingCard: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("\(workspace.edits.count) unsaved changes", systemImage: "pencil.line")
                    .font(.system(size: 14, weight: .medium))
                Spacer()
                Button("Discard", systemImage: "xmark") { safelyNavigate {} }
                    .buttonStyle(DashboardButton(border: border))
                Button("Save Changes", systemImage: "checkmark") { confirmSave = true }
                    .buttonStyle(DashboardButton(border: border, fill: accent))
            }
            if workspace.platform == .apple && workspace.kind == .subscription {
                HStack {
                    Toggle("Keep current price for existing subscribers", isOn: $preserve)
                    Spacer()
                    Toggle("Schedule", isOn: $scheduled)
                    if scheduled {
                        DatePicker("Start date", selection: $startDate, in: Date()..., displayedComponents: .date)
                    }
                }
            }
        }
        .padding(14)
        .background(accent.opacity(0.06), in: RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(accent.opacity(0.3)) }
        .disabled(workspace.busy)
    }

    private var regionalTable: some View {
        VStack(spacing: 0) {
            regionRow(code: Text("Region"), name: Text("Country"), currency: Text("Currency"), value: Text("Price"), action: Text("Actions"))
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(.secondary)
                .background(surface)
            divider
            LazyVStack(spacing: 0) {
                ForEach(workspace.prices) { row in
                    let edited = workspace.edits[row.region] != nil
                    regionRow(
                        code: Text(row.region).font(.caption.monospaced()).padding(.horizontal, 6).padding(.vertical, 3)
                            .overlay { Capsule().strokeBorder(border) },
                        name: Text(workspace.regionName(row.region)),
                        currency: Text(row.currency).foregroundStyle(.secondary),
                        value: TextField("Price for \(row.region)", text: Binding(
                            get: { workspace.value(row) }, set: { workspace.setValue($0, for: row) }
                        ))
                        .labelsHidden()
                        .textFieldStyle(.plain)
                        .monospacedDigit()
                        .padding(.horizontal, 9)
                        .frame(width: 112, height: 31)
                        .background(background, in: RoundedRectangle(cornerRadius: 6))
                        .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(border) },
                        action: Button("Revert \(row.region) price change", systemImage: "xmark") {
                            workspace.edits[row.region] = nil
                        }
                        .buttonStyle(.plain)
                        .labelStyle(.iconOnly)
                        .help("Revert price change")
                        .opacity(edited ? 1 : 0)
                        .disabled(!edited)
                        .accessibilityHidden(!edited)
                    )
                    .background(edited ? Color.orange.opacity(0.09) : .clear)
                    divider
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay { RoundedRectangle(cornerRadius: 8).strokeBorder(border) }
        .disabled(workspace.busy)
    }

    private func regionRow<Code: View, Name: View, Currency: View, Value: View, Action: View>(
        code: Code, name: Name, currency: Currency, value: Value, action: Action
    ) -> some View {
        HStack(spacing: 12) {
            code.frame(width: 60, alignment: .leading)
            name.frame(maxWidth: .infinity, alignment: .leading)
            currency.frame(width: 86, alignment: .leading)
            value.frame(width: 125, alignment: .leading)
            action.frame(width: 52, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .frame(minHeight: 44)
    }

    private var divider: some View { Rectangle().fill(border).frame(height: 1) }

    private func pageTitle(_ title: String, subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.system(size: 24, weight: .bold))
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
    }

    private func money(_ price: RegionPrice) -> String {
        price.amount.formatted(.currency(code: price.currency).locale(Locale(identifier: "en_US")))
    }

    private func safelyNavigate(_ action: @escaping () -> Void) {
        guard !workspace.busy else { return }
        if workspace.edits.isEmpty {
            action()
        } else {
            pendingNavigation = action
            confirmDiscard = true
        }
    }

    private func navigate(_ destination: DashboardSection) {
        guard destination != section || currentItem != nil else { return }
        safelyNavigate {
            workspace.closeItem()
            section = destination
            search = ""
            sort = .name
            ascending = true
            if let kind = destination.kind {
                if workspace.kind != kind { workspace.switchKind(kind) }
                else if workspace.items.isEmpty { workspace.reload() }
                else if destination == .appPrice, let item = workspace.items.first { workspace.show(item.id) }
            } else if destination == .overview && workspace.platform == .apple {
                workspace.loadOverview()
            }
        }
    }

    private func replacePlatform(_ platform: StorePlatform) {
        guard platform != workspace.platform else { return }
        safelyNavigate {
            workspace.closeItem()
            section = .overview
            search = ""
            workspace.switchPlatform(platform)
        }
    }

    private func backToList() {
        safelyNavigate { workspace.closeItem() }
    }

    private func switchOption(_ value: String) {
        safelyNavigate { workspace.chooseOption(value) }
    }

    private func refresh() {
        if section == .overview {
            if workspace.platform == .apple { workspace.loadOverview(force: true) }
        } else {
            workspace.reload()
        }
    }

    private func saveRatesKey() {
        workspace.exchangeRateKey(ratesKey)
        ratesKey = ""
    }

    private func utcDate(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }
}

private struct DashboardButton: ButtonStyle {
    @Environment(\.isEnabled) private var enabled
    let border: Color
    var fill: Color? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(fill == nil ? Color.primary : Color.white)
            .padding(.horizontal, 10)
            .frame(minHeight: 31)
            .background(fill ?? (configuration.isPressed ? Color.primary.opacity(0.08) : .clear),
                        in: RoundedRectangle(cornerRadius: 6))
            .overlay { RoundedRectangle(cornerRadius: 6).strokeBorder(fill == nil ? border : .clear) }
            .contentShape(Rectangle())
            .opacity(enabled ? (configuration.isPressed ? 0.8 : 1) : 0.47)
    }
}
