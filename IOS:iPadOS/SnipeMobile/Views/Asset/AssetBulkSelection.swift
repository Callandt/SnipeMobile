//
//  AssetBulkSelection.swift
//  SnipeMobile
//

import SwiftUI
import UIKit

// MARK: - Selection section

// Picker and scanner live outside the Form. A sheet inside a lazy list gets dropped.
struct AssetBulkSelectionSection: View {
    @ObservedObject var apiClient: SnipeITAPIClient
    @Binding var selectedAssetIds: Set<Int>
    @Binding var showPicker: Bool
    @Binding var showScanner: Bool
    var allowsScanning: Bool = true
    @Environment(\.cardLayouts) private var cardLayouts

    private var selectedAssets: [Asset] {
        apiClient.assets
            .filter { selectedAssetIds.contains($0.id) }
            .sorted { $0.decodedAssetTag.localizedCaseInsensitiveCompare($1.decodedAssetTag) == .orderedAscending }
    }

    var body: some View {
        Section {
            Button {
                showPicker = true
            } label: {
                HStack {
                    Label(L10n.string("select_assets"), systemImage: "checklist")
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.caption)
                        .foregroundStyle(.tertiary)
                }
            }
            .foregroundStyle(.primary)

            if allowsScanning {
                Button {
                    showScanner = true
                } label: {
                    Label(L10n.string("scan_assets"), systemImage: "qrcode.viewfinder")
                }
                .foregroundStyle(.primary)
            }
        } header: {
            HStack {
                Text(L10n.string("assets"))
                Spacer()
                Text(L10n.string("assets_selected_count", selectedAssetIds.count))
                    .foregroundStyle(.secondary)
                    .textCase(nil)
            }
        }

        if !selectedAssetIds.isEmpty {
            Section {
                ForEach(selectedAssets) { asset in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(AssetListDisplay.title(for: asset, layouts: cardLayouts))
                            .font(.body)
                        let subtitle = AssetListDisplay.compactSubtitle(for: asset, layouts: cardLayouts)
                        if !subtitle.isEmpty {
                            Text(subtitle)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .onDelete { offsets in
                    let ids = offsets.map { selectedAssets[$0].id }
                    for id in ids { selectedAssetIds.remove(id) }
                }
                Button(role: .destructive) {
                    selectedAssetIds.removeAll()
                } label: {
                    Text(L10n.string("clear_selection"))
                }
            }
        }
    }
}

extension View {
    // Attach to the Form (not a Section) so the stack always sees the destination.
    func assetBulkSelectionDestinations(
        apiClient: SnipeITAPIClient,
        selectedAssetIds: Binding<Set<Int>>,
        showPicker: Binding<Bool>,
        showScanner: Binding<Bool>
    ) -> some View {
        self
            .navigationDestination(isPresented: showPicker) {
                AssetMultiSelectView(assets: apiClient.assets, selectedAssetIds: selectedAssetIds)
            }
            .fullScreenCover(isPresented: showScanner) {
                ContinuousScannerSheet(apiClient: apiClient, selectedAssetIds: selectedAssetIds)
            }
    }
}

// MARK: - Searchable multi-select

// Searchable multi-select list.
struct AssetMultiSelectView: View {
    let assets: [Asset]
    @Binding var selectedAssetIds: Set<Int>
    @Environment(\.cardLayouts) private var cardLayouts

    @State private var searchText: String = ""

    private var filteredAssets: [Asset] {
        if searchText.isEmpty { return assets }
        return assets.filter { SearchHelpers.assetMatches($0, query: searchText) }
    }

    var body: some View {
        List {
            Section {
                HStack {
                    Text(L10n.string("assets_selected_count", selectedAssetIds.count))
                        .foregroundStyle(.secondary)
                    Spacer()
                    if !selectedAssetIds.isEmpty {
                        Button(L10n.string("clear_selection")) {
                            selectedAssetIds.removeAll()
                        }
                        .font(.subheadline)
                    }
                }
            }
            Section {
                ForEach(filteredAssets) { asset in
                    Button {
                        toggle(asset.id)
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: selectedAssetIds.contains(asset.id) ? "checkmark.circle.fill" : "circle")
                                .foregroundStyle(selectedAssetIds.contains(asset.id) ? Color.accentColor : Color.secondary)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(AssetListDisplay.title(for: asset, layouts: cardLayouts))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                let subtitle = AssetListDisplay.compactSubtitle(for: asset, layouts: cardLayouts)
                                if !subtitle.isEmpty {
                                    Text(subtitle)
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                            }
                            Spacer()
                        }
                    }
                    .foregroundStyle(.primary)
                }
            }
        }
        .searchable(
            text: $searchText,
            placement: .navigationBarDrawer(displayMode: .always),
            prompt: L10n.string("search_assets")
        )
        .navigationTitle(L10n.string("select_assets"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func toggle(_ id: Int) {
        if selectedAssetIds.contains(id) {
            selectedAssetIds.remove(id)
        } else {
            selectedAssetIds.insert(id)
        }
    }
}

// MARK: - Continuous scanner sheet

// Keeps scanning and adds each resolved asset to the selection.
struct ContinuousScannerSheet: View {
    @ObservedObject var apiClient: SnipeITAPIClient
    @Binding var selectedAssetIds: Set<Int>

    @Environment(\.dismiss) private var dismiss
    @Environment(\.cardLayouts) private var cardLayouts

    @AppStorage("bulkAuditExternalScanner") private var useExternalScanner = false
    @FocusState private var manualFieldFocused: Bool

    @State private var addedAssets: [Asset] = []
    @State private var manualTag: String = ""
    @State private var statusMessage: String?
    @State private var statusIsError = false
    // onSubmit drops focus.
    @State private var focusRequest = 0
    @State private var focusDelayNanoseconds: UInt64 = 100_000_000

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Picker(L10n.string("bulk_audit_input_mode"), selection: $useExternalScanner) {
                    Text(L10n.string("bulk_audit_input_camera")).tag(false)
                    Text(L10n.string("bulk_audit_input_external")).tag(true)
                }
                .pickerStyle(.segmented)
                .padding(.horizontal)
                .padding(.vertical, 8)

                if useExternalScanner {
                    externalFeedback
                } else {
                    cameraPreview
                }

                List {
                    Section {
                        manualEntryRow
                    }
                    Section {
                        if addedAssets.isEmpty {
                            Text(L10n.string("bulk_audit_empty"))
                                .foregroundStyle(.secondary)
                        } else {
                            ForEach(addedAssets) { asset in
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(AssetListDisplay.title(for: asset, layouts: cardLayouts))
                                        .font(.body)
                                    let subtitle = AssetListDisplay.compactSubtitle(for: asset, layouts: cardLayouts)
                                    if !subtitle.isEmpty {
                                        Text(subtitle)
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                    } header: {
                        HStack {
                            Text(L10n.string("added_assets"))
                            Spacer()
                            Text("\(addedAssets.count)")
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .scrollDismissesKeyboard(useExternalScanner ? .never : .automatic)
            }
            .navigationTitle(L10n.string("scan_assets"))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button(L10n.string("done")) { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .onAppear {
                if useExternalScanner {
                    // Sheet isn't up yet.
                    refocusManualField(after: 400)
                }
            }
            .onChange(of: useExternalScanner) { _, external in
                if external {
                    refocusManualField()
                } else {
                    releaseManualField()
                }
            }
            .task(id: focusRequest) {
                guard focusRequest > 0 else { return }
                let delay = focusDelayNanoseconds
                do {
                    try await Task.sleep(nanoseconds: delay)
                } catch {
                    return
                }
                guard focusRequest > 0, !Task.isCancelled else { return }
                manualFieldFocused = true
            }
        }
    }

    // Not in the tree in external mode, so the session stops.
    private var cameraPreview: some View {
        ZStack(alignment: .bottom) {
            ZoomableQRScannerView(
                completion: handleScan(_:),
                supportedTypes: [.qr, .dataMatrix, .code39, .code128, .ean13, .upce],
                continuous: true
            )
            .frame(height: 260)
            .clipped()

            statusBanner
                .padding(.bottom, 12)
        }
        .frame(height: 260)
    }

    private var manualEntryRow: some View {
        HStack {
            TextField(L10n.string("bulk_audit_manual_placeholder"), text: $manualTag)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.none)
                .focused($manualFieldFocused)
                .onSubmit { addManualTag(restoreFocus: true) }
            Button(L10n.string("add")) {
                addManualTag(restoreFocus: manualFieldFocused || useExternalScanner)
            }
            .disabled(manualTag.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        }
    }

    @ViewBuilder
    private var externalFeedback: some View {
        if let statusMessage {
            Text(statusMessage)
                .font(.caption.weight(.medium))
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background((statusIsError ? Color.red : Color.green).opacity(0.9), in: Capsule())
                .frame(maxWidth: .infinity)
                .padding(.horizontal)
                .padding(.bottom, 8)
        }
    }

    @ViewBuilder
    private var statusBanner: some View {
        if let statusMessage {
            Text(statusMessage)
                .font(.caption)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background((statusIsError ? Color.red : Color.green).opacity(0.85), in: Capsule())
        } else {
            Text(L10n.string("bulk_audit_scan_hint"))
                .font(.caption)
                .foregroundStyle(.white)
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(.black.opacity(0.55), in: Capsule())
        }
    }

    // MARK: Adding

    private func handleScan(_ result: Result<ScanResult, ScanError>) {
        guard case .success(let scan) = result else { return }
        Task { await add(raw: scan.string) }
    }

    private func addManualTag(restoreFocus: Bool) {
        let value = manualTag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !value.isEmpty else {
            if restoreFocus { refocusManualField() }
            return
        }
        manualTag = ""
        if restoreFocus {
            refocusManualField()
        }
        Task { await add(raw: value) }
    }

    private func refocusManualField(after milliseconds: UInt64 = 100) {
        focusDelayNanoseconds = milliseconds * 1_000_000
        focusRequest += 1
    }

    private func releaseManualField() {
        focusRequest = 0
        manualFieldFocused = false
    }

    @MainActor
    private func add(raw: String) async {
        let (tag, localAsset) = derive(from: raw)
        let cleanTag = tag.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanTag.isEmpty else { return }

        var asset = localAsset
        if asset == nil {
            asset = await apiClient.fetchHardwareByTag(assetTag: cleanTag)
        }

        guard let asset else {
            show(L10n.string("asset_not_found_short", cleanTag), error: true)
            return
        }

        let label = asset.decodedAssetTag.isEmpty ? cleanTag : asset.decodedAssetTag
        if selectedAssetIds.contains(asset.id) {
            show(L10n.string("asset_already_added", label), error: true)
            return
        }

        selectedAssetIds.insert(asset.id)
        addedAssets.insert(asset, at: 0)
        show(L10n.string("asset_added", label), error: false)
    }

    private func show(_ message: String, error: Bool) {
        statusMessage = message
        statusIsError = error
        let generator = UINotificationFeedbackGenerator()
        generator.notificationOccurred(error ? .warning : .success)
    }

    // MARK: Resolving

    private func derive(from raw: String) -> (tag: String, asset: Asset?) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if let asset = resolveLocally(trimmed) {
            return (asset.decodedAssetTag.isEmpty ? trimmed : asset.decodedAssetTag, asset)
        }

        if let link = SnipeITQRLink.parse(trimmed) {
            switch link {
            case .hardware(let id):
                if let asset = apiClient.assets.first(where: { $0.id == id }) {
                    return (asset.decodedAssetTag.isEmpty ? String(id) : asset.decodedAssetTag, asset)
                }
                if let tagged = resolveLocally(String(id)) {
                    return (tagged.decodedAssetTag.isEmpty ? String(id) : tagged.decodedAssetTag, tagged)
                }
                return (String(id), nil)
            case .hardwareByTag(let tag):
                if let asset = resolveLocally(tag) {
                    return (asset.decodedAssetTag.isEmpty ? tag : asset.decodedAssetTag, asset)
                }
                return (tag, nil)
            default:
                break
            }
        }

        return (trimmed, nil)
    }

    private func resolveLocally(_ raw: String) -> Asset? {
        let normalized = raw.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !normalized.isEmpty else { return nil }
        return apiClient.assets.first { asset in
            asset.decodedAssetTag.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized ||
            asset.decodedSerial.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalized ||
            (asset.altBarcode?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() ?? "") == normalized
        }
    }
}
