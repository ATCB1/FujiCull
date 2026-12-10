import CoreGraphics
import Foundation

public enum ImageRole: String, Hashable, Sendable {
    case raw
    case jpeg

    public var cornerLabel: String {
        switch self {
        case .raw: return "RAW"
        case .jpeg: return "JPEG"
        }
    }
}

public enum ViewerMode: String, CaseIterable, Identifiable, Sendable {
    case rawOnly
    case jpegOnly
    case split
    case wipe

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .rawOnly: return "RAW"
        case .jpegOnly: return "JPEG"
        case .split: return "Split"
        case .wipe: return "Wipe"
        }
    }

    public var fullTitle: String {
        switch self {
        case .rawOnly: return "RAW Only"
        case .jpegOnly: return "JPEG Only"
        case .split: return "Split View"
        case .wipe: return "Continuous Wipe"
        }
    }

    public var shortcutKey: String {
        switch self {
        case .rawOnly: return "Q"
        case .jpegOnly: return "W"
        case .split: return "E"
        case .wipe: return "R"
        }
    }

    public var symbolName: String {
        switch self {
        case .rawOnly: return "camera.aperture"
        case .jpegOnly: return "photo"
        case .split: return "rectangle.split.2x1"
        case .wipe: return "slider.horizontal.below.rectangle"
        }
    }

    public func nextMode() -> ViewerMode {
        let all = Self.allCases
        guard let idx = all.firstIndex(of: self) else { return .split }
        return all[(idx + 1) % all.count]
    }
}

public enum SplitOrientation: String, CaseIterable, Identifiable, Sendable {
    case horizontal // Side-by-Side: RAW Left | JPEG Right (vertical divider)
    case vertical   // Top-Bottom: RAW Top / JPEG Bottom (horizontal divider)

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .horizontal: return "Side-by-Side"
        case .vertical: return "Top-Bottom"
        }
    }

    public var symbolName: String {
        switch self {
        case .horizontal: return "rectangle.split.2x1"
        case .vertical: return "rectangle.split.1x2"
        }
    }

    public func toggled() -> SplitOrientation {
        self == .horizontal ? .vertical : .horizontal
    }
}

/// Resolution-independent zoom and pan state.
/// - `scale == 1.0` represents true 100% (1:1 physical display pixel) magnification.
/// - `focalPoint` is stored in normalized upright image coordinates `[0, 1] x [0, 1]`,
///   enabling exact focal-point mirroring across panes of different sizes or aspect ratios.
public struct ViewportTransform: Equatable, Sendable {
    public var isFitToView: Bool
    public var scale: CGFloat
    public var focalPoint: CGPoint

    public static let minScale: CGFloat = 0.05
    public static let maxScale: CGFloat = 8.0

    public static let fit = ViewportTransform(
        isFitToView: true,
        scale: 1.0,
        focalPoint: CGPoint(x: 0.5, y: 0.5)
    )

    public static let oneToOne = ViewportTransform(
        isFitToView: false,
        scale: 1.0,
        focalPoint: CGPoint(x: 0.5, y: 0.5)
    )

    public init(isFitToView: Bool, scale: CGFloat, focalPoint: CGPoint) {
        self.isFitToView = isFitToView
        self.scale = min(max(scale, Self.minScale), Self.maxScale)
        self.focalPoint = CGPoint(
            x: min(max(focalPoint.x, 0.0), 1.0),
            y: min(max(focalPoint.y, 0.0), 1.0)
        )
    }

    /// Computes the fit-to-view scale factor for an image (in 1:1 point dimensions) inside a viewport.
    public static func fitScale(imageSizePt: CGSize, viewportSizePt: CGSize) -> CGFloat {
        guard imageSizePt.width > 0, imageSizePt.height > 0,
              viewportSizePt.width > 0, viewportSizePt.height > 0 else {
            return 1.0
        }
        return min(viewportSizePt.width / imageSizePt.width, viewportSizePt.height / imageSizePt.height)
    }

    /// Effective display scale given the viewport's fit scale.
    public func effectiveScale(forFitScale fitScale: CGFloat) -> CGFloat {
        isFitToView ? fitScale : scale
    }

    /// Clamps a normalized focal point so the image stays framed cleanly inside the viewport.
    public static func clampFocalPoint(
        _ focal: CGPoint,
        renderedSize: CGSize,
        viewportSize: CGSize
    ) -> CGPoint {
        let clampedX: CGFloat
        if renderedSize.width <= viewportSize.width || renderedSize.width <= 0 {
            clampedX = 0.5
        } else {
            let minX = (viewportSize.width * 0.5) / renderedSize.width
            clampedX = min(max(focal.x, minX), 1.0 - minX)
        }

        let clampedY: CGFloat
        if renderedSize.height <= viewportSize.height || renderedSize.height <= 0 {
            clampedY = 0.5
        } else {
            let minY = (viewportSize.height * 0.5) / renderedSize.height
            clampedY = min(max(focal.y, minY), 1.0 - minY)
        }

        return CGPoint(x: clampedX, y: clampedY)
    }

    /// Computes the rendered frame of the image inside the viewport in top-left flipped coordinates.
    public func imageRect(imageSizePt: CGSize, viewportSizePt: CGSize) -> CGRect {
        let fit = Self.fitScale(imageSizePt: imageSizePt, viewportSizePt: viewportSizePt)
        let effScale = effectiveScale(forFitScale: fit)
        let renderedW = imageSizePt.width * effScale
        let renderedH = imageSizePt.height * effScale
        let clamped = Self.clampFocalPoint(
            focalPoint,
            renderedSize: CGSize(width: renderedW, height: renderedH),
            viewportSize: viewportSizePt
        )
        let originX = (viewportSizePt.width * 0.5) - (clamped.x * renderedW)
        let originY = (viewportSizePt.height * 0.5) - (clamped.y * renderedH)
        return CGRect(x: originX, y: originY, width: renderedW, height: renderedH)
    }
}
