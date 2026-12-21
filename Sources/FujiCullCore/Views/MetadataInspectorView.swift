import SwiftUI

/// Toggleable right-hand Metadata Inspector showing Standard EXIF and Fujifilm Film Simulation / Recipe
/// MakerNote settings, with a "Customize Metadata Fields" popover persisting every toggle in UserDefaults.
public struct MetadataInspectorView: View {
    public let pair: PhotoPair
    public let metadata: PhotoMetadata?
    public let isLoading: Bool
    public let rawLensProfileSupported: Bool?
    public let visibleFields: Set<MetadataField>
    public let appearanceMode: AppAppearanceMode
    public let onToggleField: (MetadataField) -> Void
    public let onApplyFieldPreset: (Set<MetadataField>) -> Void
    public let onClose: () -> Void

    @ViewState private var showCustomizePopover = false

    public init(
        pair: PhotoPair,
        metadata: PhotoMetadata?,
        isLoading: Bool,
        rawLensProfileSupported: Bool?,
        visibleFields: Set<MetadataField>,
        appearanceMode: AppAppearanceMode = .dark,
        onToggleField: @escaping (MetadataField) -> Void,
        onApplyFieldPreset: @escaping (Set<MetadataField>) -> Void,
        onClose: @escaping () -> Void
    ) {
        self.pair = pair
        self.metadata = metadata
        self.isLoading = isLoading
        self.rawLensProfileSupported = rawLensProfileSupported
        self.visibleFields = visibleFields
        self.appearanceMode = appearanceMode
        self.onToggleField = onToggleField
        self.onApplyFieldPreset = onApplyFieldPreset
        self.onClose = onClose
    }

    public var body: some View {
        VStack(spacing: 0) {
            // Inspector header
            HStack(spacing: 8) {
                VStack(alignment: .leading, spacing: 1) {
                    Text("Metadata")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(CullTheme.primaryText)
                    Text(pair.baseName)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(CullTheme.secondaryText)
                        .lineLimit(1)
                }

                Spacer()

                Button {
                    showCustomizePopover.toggle()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(CullTheme.secondaryText)
                        .frame(width: 24, height: 24)
                        .background(
                            RoundedRectangle(cornerRadius: 5, style: .continuous)
                                .fill(CullTheme.elevatedSurface)
                                .overlay(
                                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                )
                        )
                }
                .buttonStyle(.plain)
                .help("Customize Metadata Fields")
                .accessibilityLabel("Customize Metadata Fields")
                .popover(isPresented: $showCustomizePopover, arrowEdge: .leading) {
                    customizeFieldsPopover
                }

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .semibold))
                        .foregroundStyle(CullTheme.secondaryText)
                        .frame(width: 22, height: 22)
                }
                .buttonStyle(.plain)
                .help("Hide Metadata Inspector (I)")
                .accessibilityLabel("Hide Metadata Inspector")
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 9)
            .background(CullTheme.surfaceBackground)

            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(height: 1)

            // Scrollable metadata body
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if isLoading && metadata == nil {
                        HStack(spacing: 8) {
                            ProgressView().controlSize(.small)
                            Text("Reading EXIF & MakerNote…")
                                .font(.system(size: 11))
                                .foregroundStyle(CullTheme.secondaryText)
                        }
                        .padding(.top, 16)
                    } else if let metadata {
                        // Standard EXIF Section
                        let enabledStandard = MetadataField.standardEXIFFields.filter { visibleFields.contains($0) }
                        if !enabledStandard.isEmpty {
                            metadataSection(
                                title: "EXIF & File",
                                fields: enabledStandard,
                                metadata: metadata
                            )
                        }

                        // Fujifilm Film Simulation / Recipe Section
                        let enabledFuji = MetadataField.fujifilmFields.filter { visibleFields.contains($0) }
                        if !enabledFuji.isEmpty {
                            metadataSection(
                                title: "Fujifilm Film Simulation & Recipe",
                                fields: enabledFuji,
                                metadata: metadata
                            )
                        }

                        if enabledStandard.isEmpty && enabledFuji.isEmpty {
                            Text("All metadata fields are hidden. Click the slider icon above to choose visible fields.")
                                .font(.system(size: 11))
                                .foregroundStyle(CullTheme.mutedText)
                                .padding(.top, 12)
                        }

                        if let rawLensProfileSupported, pair.hasRAW {
                            HStack(spacing: 6) {
                                Image(systemName: rawLensProfileSupported ? "checkmark.circle" : "info.circle")
                                    .font(.system(size: 10))
                                    .foregroundStyle(CullTheme.secondaryText)
                                Text(rawLensProfileSupported
                                     ? "Embedded RAW lens profile available"
                                     : "No embedded RAW lens profile")
                                    .font(.system(size: 10))
                                    .foregroundStyle(CullTheme.secondaryText)
                            }
                            .padding(8)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(
                                RoundedRectangle(cornerRadius: 5, style: .continuous)
                                    .fill(CullTheme.canvasBackground)
                                    .overlay(
                                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                                    )
                            )
                        }
                    } else {
                        Text("No readable metadata found.")
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.mutedText)
                    }
                }
                .padding(12)
            }
        }
        .frame(width: 276)
        .background(CullTheme.surfaceBackground)
        .overlay(alignment: .leading) {
            Rectangle()
                .fill(CullTheme.hairlineBorder)
                .frame(width: 1)
        }
    }

    private func metadataSection(
        title: String,
        fields: [MetadataField],
        metadata: PhotoMetadata
    ) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .tracking(0.5)
                .foregroundStyle(CullTheme.mutedText)

            VStack(spacing: 0) {
                ForEach(Array(fields.enumerated()), id: \.element.id) { idx, field in
                    let val = metadata.value(for: field)
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Text(field.displayName)
                            .font(.system(size: 11))
                            .foregroundStyle(CullTheme.secondaryText)
                        Spacer(minLength: 6)
                        Text(val ?? "—")
                            .font(.system(size: 11, weight: val != nil ? .medium : .regular, design: .monospaced))
                            .foregroundStyle(val != nil ? CullTheme.primaryText : CullTheme.mutedText)
                            .multilineTextAlignment(.trailing)
                            .lineLimit(2)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)

                    if idx < fields.count - 1 {
                        Rectangle()
                            .fill(CullTheme.hairlineBorder.opacity(0.6))
                            .frame(height: 0.5)
                            .padding(.horizontal, 8)
                    }
                }
            }
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(CullTheme.canvasBackground)
                    .overlay(
                        RoundedRectangle(cornerRadius: 6, style: .continuous)
                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )
        }
    }

    private var customizeFieldsPopover: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Customize Metadata Fields")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(CullTheme.primaryText)
                Spacer()
            }

            HStack(spacing: 6) {
                presetButton("All") {
                    onApplyFieldPreset(MetadataField.defaultVisibleFields)
                }
                presetButton("Minimal") {
                    onApplyFieldPreset(MetadataField.minimalVisibleFields)
                }
                presetButton("Fuji Recipe") {
                    onApplyFieldPreset(Set(MetadataField.fujifilmFields))
                }
                presetButton("None") {
                    onApplyFieldPreset([])
                }
            }

            Divider().overlay(CullTheme.hairlineBorder)

            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    toggleGroup("Standard EXIF", fields: MetadataField.standardEXIFFields)
                    toggleGroup("Fujifilm Film Simulation & Recipe", fields: MetadataField.fujifilmFields)
                }
                .padding(.trailing, 4)
            }
            .frame(maxHeight: 380)
        }
        .padding(14)
        .frame(width: 280)
        .background(CullTheme.surfaceBackground)
        .preferredColorScheme(appearanceMode.preferredColorScheme)
    }

    private func toggleGroup(_ title: String, fields: [MetadataField]) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title.uppercased())
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(CullTheme.mutedText)
                .padding(.bottom, 2)

            ForEach(fields) { field in
                Toggle(
                    field.displayName,
                    isOn: Binding(
                        get: { visibleFields.contains(field) },
                        set: { _ in onToggleField(field) }
                    )
                )
                .toggleStyle(.checkbox)
                .font(.system(size: 11))
                .foregroundStyle(CullTheme.primaryText)
            }
        }
    }

    private func presetButton(_ label: String, action: @escaping () -> Void) -> some View {
        Button(label, action: action)
            .font(.system(size: 10, weight: .medium))
            .foregroundStyle(CullTheme.primaryText)
            .padding(.horizontal, 7)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 4, style: .continuous)
                    .fill(CullTheme.elevatedSurface)
                    .overlay(
                        RoundedRectangle(cornerRadius: 4, style: .continuous)
                            .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                    )
            )
            .buttonStyle(.plain)
    }
}
