import AppKit
import CoreGraphics
import SwiftUI

public struct ViewerCanvasView: View {
    public let pair: PhotoPair
    public let viewerMode: ViewerMode
    public let splitOrientation: SplitOrientation
    @Binding public var splitRatio: CGFloat
    @Binding public var wipeFraction: CGFloat

    public let rawDecoded: DecodedPhotoImage?
    public let jpegDecoded: DecodedPhotoImage?
    public let isLoadingRAW: Bool
    public let isLoadingJPEG: Bool
    public let isUpgradingRAWFullRes: Bool
    public let isUpgradingJPEGFullRes: Bool
    public let rawError: String?
    public let jpegError: String?

    public let lensCorrectionEnabled: Bool
    public let canvasBackgroundColor: Color
    public let nsCanvasBackgroundColor: NSColor

    public let rawTransform: ViewportTransform
    public let jpegTransform: ViewportTransform
    public let isMirrorEnabled: Bool

    public let onRAWTransformChange: (ViewportTransform) -> Void
    public let onJPEGTransformChange: (ViewportTransform) -> Void
    public let onFitScaleMeasured: (CGFloat) -> Void
    public let onRetryRAWDecode: (() -> Void)?
    public let onRetryJPEGDecode: (() -> Void)?

    public init(
        pair: PhotoPair,
        viewerMode: ViewerMode,
        splitOrientation: SplitOrientation,
        splitRatio: Binding<CGFloat>,
        wipeFraction: Binding<CGFloat>,
        rawDecoded: DecodedPhotoImage?,
        jpegDecoded: DecodedPhotoImage?,
        isLoadingRAW: Bool,
        isLoadingJPEG: Bool,
        isUpgradingRAWFullRes: Bool,
        isUpgradingJPEGFullRes: Bool,
        rawError: String?,
        jpegError: String?,
        lensCorrectionEnabled: Bool,
        canvasBackgroundColor: Color,
        nsCanvasBackgroundColor: NSColor,
        rawTransform: ViewportTransform,
        jpegTransform: ViewportTransform,
        isMirrorEnabled: Bool,
        onRAWTransformChange: @escaping (ViewportTransform) -> Void,
        onJPEGTransformChange: @escaping (ViewportTransform) -> Void,
        onFitScaleMeasured: @escaping (CGFloat) -> Void,
        onRetryRAWDecode: (() -> Void)? = nil,
        onRetryJPEGDecode: (() -> Void)? = nil
    ) {
        self.pair = pair
        self.viewerMode = viewerMode
        self.splitOrientation = splitOrientation
        self._splitRatio = splitRatio
        self._wipeFraction = wipeFraction
        self.rawDecoded = rawDecoded
        self.jpegDecoded = jpegDecoded
        self.isLoadingRAW = isLoadingRAW
        self.isLoadingJPEG = isLoadingJPEG
        self.isUpgradingRAWFullRes = isUpgradingRAWFullRes
        self.isUpgradingJPEGFullRes = isUpgradingJPEGFullRes
        self.rawError = rawError
        self.jpegError = jpegError
        self.lensCorrectionEnabled = lensCorrectionEnabled
        self.canvasBackgroundColor = canvasBackgroundColor
        self.nsCanvasBackgroundColor = nsCanvasBackgroundColor
        self.rawTransform = rawTransform
        self.jpegTransform = jpegTransform
        self.isMirrorEnabled = isMirrorEnabled
        self.onRAWTransformChange = onRAWTransformChange
        self.onJPEGTransformChange = onJPEGTransformChange
        self.onFitScaleMeasured = onFitScaleMeasured
        self.onRetryRAWDecode = onRetryRAWDecode
        self.onRetryJPEGDecode = onRetryJPEGDecode
    }

    public var body: some View {
        ZStack {
            canvasBackgroundColor

            switch viewerMode {
            case .rawOnly:
                singlePane(
                    role: .raw,
                    hasFile: pair.hasRAW,
                    fileExtension: pair.rawExtensionLabel,
                    decoded: rawDecoded,
                    isLoading: isLoadingRAW,
                    isUpgradingFullRes: isUpgradingRAWFullRes,
                    errorMessage: rawError,
                    transform: rawTransform,
                    labelAlignment: .topLeading,
                    onTransformChange: onRAWTransformChange
                )

            case .jpegOnly:
                singlePane(
                    role: .jpeg,
                    hasFile: pair.hasJPEG,
                    fileExtension: pair.jpegExtensionLabel,
                    decoded: jpegDecoded,
                    isLoading: isLoadingJPEG,
                    isUpgradingFullRes: isUpgradingJPEGFullRes,
                    errorMessage: jpegError,
                    transform: jpegTransform,
                    labelAlignment: .topLeading,
                    onTransformChange: onJPEGTransformChange
                )

            case .split:
                resizableSplitView

            case .wipe:
                continuousWipeView
            }
        }
        .clipped()
    }

    // MARK: - Single Pane

    @ViewBuilder
    private func singlePane(
        role: ImageRole,
        hasFile: Bool,
        fileExtension: String,
        decoded: DecodedPhotoImage?,
        isLoading: Bool,
        isUpgradingFullRes: Bool,
        errorMessage: String?,
        transform: ViewportTransform,
        labelAlignment: Alignment,
        onTransformChange: @escaping (ViewportTransform) -> Void
    ) -> some View {
        ZStack {
            canvasBackgroundColor

            if !hasFile {
                missingFilePlaceholder(role: role)
            } else if let errorMessage, decoded == nil {
                decodeErrorPlaceholder(
                    role: role,
                    message: errorMessage,
                    onRetry: role == .raw ? onRetryRAWDecode : onRetryJPEGDecode
                )
            } else {
                PhotoViewportRepresentable(
                    content: .single(decoded: decoded),
                    transform: transform,
                    backgroundColor: nsCanvasBackgroundColor,
                    onTransformChange: onTransformChange,
                    onFitScaleMeasured: onFitScaleMeasured
                )

                if decoded == nil && isLoading {
                    loadingOverlay(label: role == .raw ? "Decoding RAW…" : "Loading JPEG…")
                }

                if let errorMessage, decoded?.isFallbackEmbeddedPreview == true {
                    fallbackPreviewBanner(
                        message: errorMessage,
                        onRetry: role == .raw ? onRetryRAWDecode : onRetryJPEGDecode
                    )
                }
            }

            // Subtle corner label + optional lens-profile / 1:1 status notice
            VStack {
                HStack {
                    if labelAlignment == .topTrailing { Spacer() }
                    cornerBadge(
                        text: role == .raw ? "RAW" : "JPEG",
                        detail: hasFile ? fileExtension : nil,
                        zoomText: transformBadgeText(transform),
                        statusTag: paneStatusTag(role: role, decoded: decoded, isUpgradingFullRes: isUpgradingFullRes)
                    )
                    if labelAlignment == .topLeading { Spacer() }
                }
                Spacer()
            }
            .padding(10)
            .allowsHitTesting(false)
        }
    }

    // MARK: - Resizable Dual-Pane Split View

    private var resizableSplitView: some View {
        GeometryReader { geo in
            let dividerThickness: CGFloat = 9.0
            let clampedRatio = min(max(splitRatio, 0.15), 0.85)

            if splitOrientation == .horizontal {
                let availableW = max(1, geo.size.width - dividerThickness)
                let rawW = availableW * clampedRatio
                let jpegW = availableW - rawW

                HStack(spacing: 0) {
                    singlePane(
                        role: .raw,
                        hasFile: pair.hasRAW,
                        fileExtension: pair.rawExtensionLabel,
                        decoded: rawDecoded,
                        isLoading: isLoadingRAW,
                        isUpgradingFullRes: isUpgradingRAWFullRes,
                        errorMessage: rawError,
                        transform: rawTransform,
                        labelAlignment: .topLeading,
                        onTransformChange: onRAWTransformChange
                    )
                    .frame(width: rawW, height: geo.size.height)

                    SplitDividerHandle(
                        orientation: .horizontal,
                        totalLength: availableW,
                        backgroundColor: canvasBackgroundColor,
                        ratio: $splitRatio
                    )
                    .frame(width: dividerThickness, height: geo.size.height)

                    singlePane(
                        role: .jpeg,
                        hasFile: pair.hasJPEG,
                        fileExtension: pair.jpegExtensionLabel,
                        decoded: jpegDecoded,
                        isLoading: isLoadingJPEG,
                        isUpgradingFullRes: isUpgradingJPEGFullRes,
                        errorMessage: jpegError,
                        transform: isMirrorEnabled ? rawTransform : jpegTransform,
                        labelAlignment: .topTrailing,
                        onTransformChange: onJPEGTransformChange
                    )
                    .frame(width: jpegW, height: geo.size.height)
                }
            } else {
                let availableH = max(1, geo.size.height - dividerThickness)
                let rawH = availableH * clampedRatio
                let jpegH = availableH - rawH

                VStack(spacing: 0) {
                    singlePane(
                        role: .raw,
                        hasFile: pair.hasRAW,
                        fileExtension: pair.rawExtensionLabel,
                        decoded: rawDecoded,
                        isLoading: isLoadingRAW,
                        isUpgradingFullRes: isUpgradingRAWFullRes,
                        errorMessage: rawError,
                        transform: rawTransform,
                        labelAlignment: .topLeading,
                        onTransformChange: onRAWTransformChange
                    )
                    .frame(width: geo.size.width, height: rawH)

                    SplitDividerHandle(
                        orientation: .vertical,
                        totalLength: availableH,
                        backgroundColor: canvasBackgroundColor,
                        ratio: $splitRatio
                    )
                    .frame(width: geo.size.width, height: dividerThickness)

                    singlePane(
                        role: .jpeg,
                        hasFile: pair.hasJPEG,
                        fileExtension: pair.jpegExtensionLabel,
                        decoded: jpegDecoded,
                        isLoading: isLoadingJPEG,
                        isUpgradingFullRes: isUpgradingJPEGFullRes,
                        errorMessage: jpegError,
                        transform: isMirrorEnabled ? rawTransform : jpegTransform,
                        labelAlignment: .topLeading,
                        onTransformChange: onJPEGTransformChange
                    )
                    .frame(width: geo.size.width, height: jpegH)
                }
            }
        }
    }

    // MARK: - Continuous Wipe / Curtain Compare View

    private var continuousWipeView: some View {
        ZStack {
            canvasBackgroundColor

            if !pair.hasRAW && !pair.hasJPEG {
                missingFilePlaceholder(role: .raw)
            } else if !pair.hasRAW || !pair.hasJPEG {
                let availableDecoded = rawDecoded ?? jpegDecoded
                let role: ImageRole = pair.hasRAW ? .raw : .jpeg
                let isLoading = pair.hasRAW ? isLoadingRAW : isLoadingJPEG
                let isUpgrading = pair.hasRAW ? isUpgradingRAWFullRes : isUpgradingJPEGFullRes

                PhotoViewportRepresentable(
                    content: .single(decoded: availableDecoded),
                    transform: rawTransform,
                    backgroundColor: nsCanvasBackgroundColor,
                    onTransformChange: onRAWTransformChange,
                    onFitScaleMeasured: onFitScaleMeasured
                )

                if availableDecoded == nil && isLoading {
                    loadingOverlay(label: role == .raw ? "Decoding RAW…" : "Loading JPEG…")
                }

                VStack {
                    HStack {
                        cornerBadge(
                            text: role.cornerLabel,
                            detail: "Only \(role.cornerLabel) available for wipe",
                            zoomText: transformBadgeText(rawTransform),
                            statusTag: paneStatusTag(role: role, decoded: availableDecoded, isUpgradingFullRes: isUpgrading)
                        )
                        Spacer()
                    }
                    Spacer()
                }
                .padding(10)
                .allowsHitTesting(false)
            } else {
                PhotoViewportRepresentable(
                    content: .wipe(
                        rawDecoded: rawDecoded,
                        jpegDecoded: jpegDecoded,
                        orientation: splitOrientation,
                        wipeFraction: wipeFraction
                    ),
                    transform: rawTransform,
                    backgroundColor: nsCanvasBackgroundColor,
                    onTransformChange: onRAWTransformChange,
                    onWipeFractionChange: { wipeFraction = $0 },
                    onFitScaleMeasured: onFitScaleMeasured
                )

                if (rawDecoded == nil && isLoadingRAW) || (jpegDecoded == nil && isLoadingJPEG) {
                    loadingOverlay(label: rawDecoded == nil ? "Decoding RAW…" : "Loading JPEG…")
                } else if let jpegError, jpegDecoded == nil, rawDecoded != nil {
                    // A side with no picture at all matters more than a RAW showing its embedded preview.
                    fallbackPreviewBanner(message: jpegError, onRetry: onRetryJPEGDecode)
                } else if let rawError, rawDecoded == nil || rawDecoded?.isFallbackEmbeddedPreview == true {
                    fallbackPreviewBanner(message: rawError, onRetry: onRetryRAWDecode)
                }

                if splitOrientation == .horizontal {
                    VStack {
                        HStack {
                            cornerBadge(
                                text: "RAW",
                                detail: pair.rawExtensionLabel,
                                zoomText: transformBadgeText(rawTransform),
                                statusTag: paneStatusTag(role: .raw, decoded: rawDecoded, isUpgradingFullRes: isUpgradingRAWFullRes)
                            )
                            Spacer()
                            cornerBadge(
                                text: "JPEG",
                                detail: pair.jpegExtensionLabel,
                                zoomText: nil,
                                statusTag: paneStatusTag(role: .jpeg, decoded: jpegDecoded, isUpgradingFullRes: isUpgradingJPEGFullRes)
                            )
                        }
                        Spacer()
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                } else {
                    VStack {
                        HStack {
                            cornerBadge(
                                text: "RAW",
                                detail: pair.rawExtensionLabel,
                                zoomText: transformBadgeText(rawTransform),
                                statusTag: paneStatusTag(role: .raw, decoded: rawDecoded, isUpgradingFullRes: isUpgradingRAWFullRes)
                            )
                            Spacer()
                        }
                        Spacer()
                        HStack {
                            cornerBadge(
                                text: "JPEG",
                                detail: pair.jpegExtensionLabel,
                                zoomText: nil,
                                statusTag: paneStatusTag(role: .jpeg, decoded: jpegDecoded, isUpgradingFullRes: isUpgradingJPEGFullRes)
                            )
                            Spacer()
                        }
                    }
                    .padding(10)
                    .allowsHitTesting(false)
                }
            }
        }
    }

    // MARK: - Subtle Neutral Overlays

    private func paneStatusTag(
        role: ImageRole,
        decoded: DecodedPhotoImage?,
        isUpgradingFullRes: Bool
    ) -> String? {
        if isUpgradingFullRes {
            return "Loading 1:1…"
        }
        if role == .raw, let decoded {
            if decoded.isFallbackEmbeddedPreview {
                return "Embedded Preview (Fallback)"
            }
            if !decoded.isLensCorrectionSupported {
                return "No embedded profile"
            }
            if !lensCorrectionEnabled {
                return "Lens Corr: OFF"
            }
        }
        return nil
    }

    private func cornerBadge(
        text: String,
        detail: String?,
        zoomText: String?,
        statusTag: String?
    ) -> some View {
        HStack(spacing: 6) {
            Text(text)
                .font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(Color.white.opacity(0.94))

            if let detail, !detail.isEmpty, detail != text {
                Text(detail)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.72))
            }

            if let zoomText {
                Text("·")
                    .foregroundStyle(Color.white.opacity(0.48))
                Text(zoomText)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(Color.white.opacity(0.75))
            }

            if let statusTag {
                Text("·")
                    .foregroundStyle(Color.white.opacity(0.48))
                Text(statusTag)
                    .font(.system(size: 10, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.75))
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 4)
        .background(
            RoundedRectangle(cornerRadius: 5, style: .continuous)
                .fill(Color(white: 0.10, opacity: 0.80))
                .overlay(
                    RoundedRectangle(cornerRadius: 5, style: .continuous)
                        .stroke(Color(white: 0.35, opacity: 0.55), lineWidth: 0.5)
                )
        )
    }

    private func transformBadgeText(_ transform: ViewportTransform) -> String? {
        if transform.isFitToView { return nil }
        return "\(Int(round(transform.scale * 100)))%"
    }

    private func loadingOverlay(label: String) -> some View {
        HStack(spacing: 8) {
            ProgressView()
                .controlSize(.small)
                .tint(CullTheme.secondaryText)
            Text(label)
                .font(.system(size: 12, weight: .medium))
                .foregroundStyle(CullTheme.secondaryText)
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(CullTheme.surfaceBackground.opacity(0.92))
                .overlay(
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .stroke(CullTheme.hairlineBorder, lineWidth: 1)
                )
        )
        .allowsHitTesting(false)
    }

    private func missingFilePlaceholder(role: ImageRole) -> some View {
        VStack(spacing: 8) {
            Image(systemName: role == .raw ? "camera.aperture" : "photo")
                .font(.system(size: 26, weight: .light))
                .foregroundStyle(CullTheme.mutedText)
            Text("No \(role.cornerLabel) file")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CullTheme.secondaryText)
            Text(pair.baseName)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(CullTheme.mutedText)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func fallbackPreviewBanner(message: String, onRetry: (() -> Void)?) -> some View {
        VStack {
            Spacer()
            HStack(spacing: 8) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 11))
                    .foregroundStyle(CullFlag.keepBoth.badgeColor)
                Text(message)
                    .font(.system(size: 11, weight: .medium))
                    .foregroundStyle(Color.white.opacity(0.92))
                    .lineLimit(2)
                if let onRetry {
                    Button("Retry Decode", action: onRetry)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(Color.white)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3.5)
                        .background(
                            RoundedRectangle(cornerRadius: 4, style: .continuous)
                                .fill(Color(white: 0.28))
                                .overlay(
                                    RoundedRectangle(cornerRadius: 4, style: .continuous)
                                        .stroke(Color.white.opacity(0.28), lineWidth: 0.75)
                                )
                        )
                        .buttonStyle(.plain)
                }
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(white: 0.10, opacity: 0.88))
                    .overlay(
                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                            .stroke(CullFlag.keepBoth.badgeColor.opacity(0.55), lineWidth: 1)
                    )
            )
            .padding(12)
        }
    }

    private func decodeErrorPlaceholder(
        role: ImageRole,
        message: String,
        onRetry: (() -> Void)?
    ) -> some View {
        VStack(spacing: 10) {
            Image(systemName: "exclamationmark.triangle")
                .font(.system(size: 24, weight: .light))
                .foregroundStyle(CullFlag.keepBoth.badgeColor)
            Text("Could not decode \(role.cornerLabel)")
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(CullTheme.primaryText)
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(CullTheme.secondaryText)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 340)
            if let onRetry {
                Button("Retry Decode", action: onRetry)
                    .controlSize(.small)
            }
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Draggable neutral divider handle for resizing Split View panes (double-click resets to 50/50).
private struct SplitDividerHandle: View {
    let orientation: SplitOrientation
    let totalLength: CGFloat
    let backgroundColor: Color
    @Binding var ratio: CGFloat

    @ViewState private var isHovering = false
    @ViewState private var didPushCursor = false
    @ViewState private var dragStartRatio: CGFloat?

    var body: some View {
        ZStack {
            backgroundColor

            Rectangle()
                .fill(isHovering ? CullTheme.strongBorder : CullTheme.hairlineBorder)
                .frame(
                    width: orientation == .horizontal ? 1 : nil,
                    height: orientation == .vertical ? 1 : nil
                )

            RoundedRectangle(cornerRadius: 2, style: .continuous)
                .fill(isHovering ? CullTheme.secondaryText : CullTheme.mutedText)
                .frame(
                    width: orientation == .horizontal ? 3 : 28,
                    height: orientation == .horizontal ? 28 : 3
                )
        }
        .contentShape(Rectangle())
        .onHover { hovering in
            isHovering = hovering
            if hovering {
                if !didPushCursor {
                    (orientation == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
                    didPushCursor = true
                }
            } else {
                if didPushCursor {
                    NSCursor.pop()
                    didPushCursor = false
                }
            }
        }
        .onChange(of: orientation) { _, newOrientation in
            if didPushCursor {
                NSCursor.pop()
                (newOrientation == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).push()
            }
        }
        .onDisappear {
            if didPushCursor {
                NSCursor.pop()
                didPushCursor = false
            }
            isHovering = false
        }
        .onTapGesture(count: 2) {
            ratio = 0.5
        }
        .gesture(
            DragGesture(minimumDistance: 1, coordinateSpace: .global)
                .onChanged { value in
                    if dragStartRatio == nil {
                        dragStartRatio = ratio
                    }
                    guard let start = dragStartRatio, totalLength > 1 else { return }
                    let delta = orientation == .horizontal ? value.translation.width : value.translation.height
                    let updated = start + (delta / totalLength)
                    ratio = min(max(updated, 0.15), 0.85)
                }
                .onEnded { _ in
                    dragStartRatio = nil
                }
        )
    }
}
