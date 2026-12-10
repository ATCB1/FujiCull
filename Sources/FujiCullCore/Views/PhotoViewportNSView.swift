import AppKit
import CoreGraphics
import QuartzCore
import SwiftUI

public enum PhotoViewportContent {
    case single(decoded: DecodedPhotoImage?)
    case wipe(
        rawDecoded: DecodedPhotoImage?,
        jpegDecoded: DecodedPhotoImage?,
        orientation: SplitOrientation,
        wipeFraction: CGFloat
    )
}

/// High-performance Core Animation photo viewport backed by AppKit `NSView`.
/// Uses `nativePixelSize` for all zoom/pan math so Stage 1 screen proxies and Stage 2 full 1:1
/// decodes swap in seamlessly with zero scale shift or pan jump.
public struct PhotoViewportRepresentable: NSViewRepresentable {
    public let content: PhotoViewportContent
    public let transform: ViewportTransform
    public let backgroundColor: NSColor
    public let onTransformChange: (ViewportTransform) -> Void
    public let onWipeFractionChange: ((CGFloat) -> Void)?
    public let onFitScaleMeasured: ((CGFloat) -> Void)?

    public init(
        content: PhotoViewportContent,
        transform: ViewportTransform,
        backgroundColor: NSColor = CullTheme.nsCanvasBackground,
        onTransformChange: @escaping (ViewportTransform) -> Void,
        onWipeFractionChange: ((CGFloat) -> Void)? = nil,
        onFitScaleMeasured: ((CGFloat) -> Void)? = nil
    ) {
        self.content = content
        self.transform = transform
        self.backgroundColor = backgroundColor
        self.onTransformChange = onTransformChange
        self.onWipeFractionChange = onWipeFractionChange
        self.onFitScaleMeasured = onFitScaleMeasured
    }

    public func makeNSView(context: Context) -> PhotoViewportNSView {
        let view = PhotoViewportNSView()
        view.onTransformChange = onTransformChange
        view.onWipeFractionChange = onWipeFractionChange
        view.onFitScaleMeasured = onFitScaleMeasured
        view.apply(content: content, transform: transform, backgroundColor: backgroundColor)
        return view
    }

    public func updateNSView(_ nsView: PhotoViewportNSView, context: Context) {
        nsView.onTransformChange = onTransformChange
        nsView.onWipeFractionChange = onWipeFractionChange
        nsView.onFitScaleMeasured = onFitScaleMeasured
        nsView.apply(content: content, transform: transform, backgroundColor: backgroundColor)
    }
}

public final class PhotoViewportNSView: NSView {
    private enum DragMode {
        case none
        case pan(startPoint: CGPoint, startFocal: CGPoint, renderedSize: CGSize)
        case wipeDivider
    }

    public var onTransformChange: ((ViewportTransform) -> Void)?
    public var onWipeFractionChange: ((CGFloat) -> Void)?
    public var onFitScaleMeasured: ((CGFloat) -> Void)?

    private var content: PhotoViewportContent = .single(decoded: nil)
    private var currentTransform: ViewportTransform = .fit
    private var canvasBGColor: NSColor = CullTheme.nsCanvasBackground
    private var dragMode: DragMode = .none
    private var lastReportedFitScale: CGFloat = 0

    // Core Animation sublayers for zero-lag GPU compositing
    private let rawImageLayer = CALayer()
    private let jpegClipContainerLayer = CALayer()
    private let jpegImageLayer = CALayer()
    private let dividerShadowLayer = CALayer()
    private let dividerLineLayer = CALayer()
    private let dividerHandleLayer = CALayer()
    private let dividerGripBar1 = CALayer()
    private let dividerGripBar2 = CALayer()

    private var trackingAreaRef: NSTrackingArea?

    public override var isFlipped: Bool { true }
    public override var acceptsFirstResponder: Bool { false }

    public override init(frame frameRect: NSRect) {
        super.init(frame: frameRect)
        setupLayers()
    }

    public required init?(coder: NSCoder) {
        super.init(coder: coder)
        setupLayers()
    }

    private func setupLayers() {
        wantsLayer = true
        layer?.backgroundColor = canvasBGColor.cgColor
        layer?.masksToBounds = true

        configureImageLayer(rawImageLayer)
        configureImageLayer(jpegImageLayer)

        jpegClipContainerLayer.masksToBounds = true
        jpegClipContainerLayer.backgroundColor = NSColor.clear.cgColor
        jpegClipContainerLayer.addSublayer(jpegImageLayer)

        dividerShadowLayer.backgroundColor = NSColor(white: 0.0, alpha: 0.55).cgColor
        dividerLineLayer.backgroundColor = NSColor(white: 0.92, alpha: 0.88).cgColor

        dividerHandleLayer.backgroundColor = NSColor(srgbRed: 38.0 / 255.0, green: 38.0 / 255.0, blue: 38.0 / 255.0, alpha: 0.92).cgColor
        dividerHandleLayer.borderColor = NSColor(white: 0.85, alpha: 0.75).cgColor
        dividerHandleLayer.borderWidth = 1.0
        dividerHandleLayer.cornerRadius = 12.0
        dividerHandleLayer.shadowColor = NSColor.black.cgColor
        dividerHandleLayer.shadowOpacity = 0.45
        dividerHandleLayer.shadowRadius = 4.0
        dividerHandleLayer.shadowOffset = CGSize(width: 0, height: 1)

        dividerGripBar1.backgroundColor = NSColor(white: 0.88, alpha: 0.9).cgColor
        dividerGripBar1.cornerRadius = 0.75
        dividerGripBar2.backgroundColor = NSColor(white: 0.88, alpha: 0.9).cgColor
        dividerGripBar2.cornerRadius = 0.75
        dividerHandleLayer.addSublayer(dividerGripBar1)
        dividerHandleLayer.addSublayer(dividerGripBar2)

        layer?.addSublayer(rawImageLayer)
        layer?.addSublayer(jpegClipContainerLayer)
        layer?.addSublayer(dividerShadowLayer)
        layer?.addSublayer(dividerLineLayer)
        layer?.addSublayer(dividerHandleLayer)
    }

    private func configureImageLayer(_ imageLayer: CALayer) {
        imageLayer.contentsGravity = .resize
        imageLayer.minificationFilter = .trilinear
        imageLayer.magnificationFilter = .linear
        imageLayer.backgroundColor = NSColor.clear.cgColor
    }

    public override func updateTrackingAreas() {
        super.updateTrackingAreas()
        if let existing = trackingAreaRef {
            removeTrackingArea(existing)
        }
        let area = NSTrackingArea(
            rect: bounds,
            options: [.mouseMoved, .mouseEnteredAndExited, .activeInKeyWindow, .inVisibleRect],
            owner: self,
            userInfo: nil
        )
        addTrackingArea(area)
        trackingAreaRef = area
    }

    public func apply(
        content: PhotoViewportContent,
        transform: ViewportTransform,
        backgroundColor: NSColor
    ) {
        self.content = content
        self.currentTransform = transform
        self.canvasBGColor = backgroundColor
        layoutImageLayers()
    }

    public override func layout() {
        super.layout()
        layoutImageLayers()
    }

    public override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        layoutImageLayers()
    }

    // MARK: - Geometry Helpers (Native Pixel Resolution Invariant)

    private var backingScale: CGFloat {
        window?.backingScaleFactor ?? NSScreen.main?.backingScaleFactor ?? 2.0
    }

    private var primaryDecoded: DecodedPhotoImage? {
        switch content {
        case .single(let decoded):
            return decoded
        case .wipe(let rawDecoded, let jpegDecoded, _, _):
            return rawDecoded ?? jpegDecoded
        }
    }

    /// Always computes 1:1 point dimensions from `nativePixelSize` so Stage 1 proxies and
    /// Stage 2 full-resolution images map to the exact same screen coordinates.
    private func basePointSize(for decoded: DecodedPhotoImage) -> CGSize {
        let scale = max(backingScale, 1.0)
        return CGSize(
            width: decoded.nativePixelSize.width / scale,
            height: decoded.nativePixelSize.height / scale
        )
    }

    private func currentFitScale() -> CGFloat {
        guard let decoded = primaryDecoded else { return 1.0 }
        return ViewportTransform.fitScale(
            imageSizePt: basePointSize(for: decoded),
            viewportSizePt: bounds.size
        )
    }

    private func currentPrimaryImageRect() -> CGRect {
        guard let decoded = primaryDecoded else { return .zero }
        return currentTransform.imageRect(
            imageSizePt: basePointSize(for: decoded),
            viewportSizePt: bounds.size
        )
    }

    private func isPannable() -> Bool {
        let rect = currentPrimaryImageRect()
        return rect.width > bounds.width + 1.0 || rect.height > bounds.height + 1.0
    }

    // MARK: - Layer Layout

    private func layoutImageLayers() {
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        defer { CATransaction.commit() }

        layer?.backgroundColor = canvasBGColor.cgColor

        let viewSize = bounds.size
        guard viewSize.width > 0, viewSize.height > 0 else { return }

        let scale = max(backingScale, 1.0)
        rawImageLayer.contentsScale = scale
        jpegImageLayer.contentsScale = scale
        dividerLineLayer.contentsScale = scale
        dividerHandleLayer.contentsScale = scale

        if let primary = primaryDecoded {
            let fit = ViewportTransform.fitScale(
                imageSizePt: basePointSize(for: primary),
                viewportSizePt: viewSize
            )
            if abs(fit - lastReportedFitScale) > 0.0005 {
                lastReportedFitScale = fit
                let callback = onFitScaleMeasured
                DispatchQueue.main.async {
                    callback?(fit)
                }
            }
        }

        let primaryRect = currentPrimaryImageRect()
        let effectiveScale = currentTransform.effectiveScale(forFitScale: currentFitScale())

        switch content {
        case .single(let decoded):
            rawImageLayer.isHidden = (decoded == nil)
            rawImageLayer.contents = decoded?.image
            rawImageLayer.frame = primaryRect
            // Nearest-neighbor only when displaying genuine full-res above 200%; linear for proxies
            rawImageLayer.magnificationFilter = (decoded?.coversFullResolution == true && effectiveScale >= 2.0) ? .nearest : .linear

            jpegClipContainerLayer.isHidden = true
            jpegImageLayer.contents = nil
            dividerShadowLayer.isHidden = true
            dividerLineLayer.isHidden = true
            dividerHandleLayer.isHidden = true

        case .wipe(let rawDecoded, let jpegDecoded, let orientation, let fraction):
            let clampedFraction = min(max(fraction, 0.02), 0.98)

            rawImageLayer.isHidden = (rawDecoded == nil)
            rawImageLayer.contents = rawDecoded?.image
            rawImageLayer.frame = primaryRect
            rawImageLayer.magnificationFilter = (rawDecoded?.coversFullResolution == true && effectiveScale >= 2.0) ? .nearest : .linear

            let jpegFullRect: CGRect
            if let raw = rawDecoded, let jpeg = jpegDecoded,
               raw.nativePixelSize.height > 0, jpeg.nativePixelSize.height > 0 {
                let rawAspect = raw.nativePixelSize.width / raw.nativePixelSize.height
                let jpegAspect = jpeg.nativePixelSize.width / jpeg.nativePixelSize.height
                if abs(rawAspect - jpegAspect) < 0.025 {
                    jpegFullRect = primaryRect
                } else {
                    let fittedW: CGFloat
                    let fittedH: CGFloat
                    if jpegAspect > rawAspect {
                        fittedW = primaryRect.width
                        fittedH = primaryRect.width / jpegAspect
                    } else {
                        fittedH = primaryRect.height
                        fittedW = primaryRect.height * jpegAspect
                    }
                    jpegFullRect = CGRect(
                        x: primaryRect.midX - fittedW * 0.5,
                        y: primaryRect.midY - fittedH * 0.5,
                        width: fittedW,
                        height: fittedH
                    )
                }
            } else {
                jpegFullRect = primaryRect
            }

            jpegClipContainerLayer.isHidden = (jpegDecoded == nil)
            jpegImageLayer.contents = jpegDecoded?.image
            jpegImageLayer.magnificationFilter = (jpegDecoded?.coversFullResolution == true && effectiveScale >= 2.0) ? .nearest : .linear

            switch orientation {
            case .horizontal:
                let splitX = round(viewSize.width * clampedFraction)
                jpegClipContainerLayer.frame = CGRect(
                    x: splitX,
                    y: 0,
                    width: max(0, viewSize.width - splitX),
                    height: viewSize.height
                )
                jpegImageLayer.frame = jpegFullRect.offsetBy(dx: -splitX, dy: 0)

                dividerShadowLayer.isHidden = false
                dividerLineLayer.isHidden = false
                dividerHandleLayer.isHidden = false

                dividerShadowLayer.frame = CGRect(x: splitX - 1.5, y: 0, width: 3.0, height: viewSize.height)
                dividerLineLayer.frame = CGRect(x: splitX - 0.5, y: 0, width: 1.0, height: viewSize.height)

                let handleW: CGFloat = 24
                let handleH: CGFloat = 40
                dividerHandleLayer.frame = CGRect(
                    x: splitX - handleW * 0.5,
                    y: viewSize.height * 0.5 - handleH * 0.5,
                    width: handleW,
                    height: handleH
                )
                dividerHandleLayer.cornerRadius = 12
                dividerGripBar1.frame = CGRect(x: 8.5, y: 12, width: 1.5, height: 16)
                dividerGripBar2.frame = CGRect(x: 14.0, y: 12, width: 1.5, height: 16)

            case .vertical:
                let splitY = round(viewSize.height * clampedFraction)
                jpegClipContainerLayer.frame = CGRect(
                    x: 0,
                    y: splitY,
                    width: viewSize.width,
                    height: max(0, viewSize.height - splitY)
                )
                jpegImageLayer.frame = jpegFullRect.offsetBy(dx: 0, dy: -splitY)

                dividerShadowLayer.isHidden = false
                dividerLineLayer.isHidden = false
                dividerHandleLayer.isHidden = false

                dividerShadowLayer.frame = CGRect(x: 0, y: splitY - 1.5, width: viewSize.width, height: 3.0)
                dividerLineLayer.frame = CGRect(x: 0, y: splitY - 0.5, width: viewSize.width, height: 1.0)

                let handleW: CGFloat = 40
                let handleH: CGFloat = 24
                dividerHandleLayer.frame = CGRect(
                    x: viewSize.width * 0.5 - handleW * 0.5,
                    y: splitY - handleH * 0.5,
                    width: handleW,
                    height: handleH
                )
                dividerHandleLayer.cornerRadius = 12
                dividerGripBar1.frame = CGRect(x: 12, y: 8.5, width: 16, height: 1.5)
                dividerGripBar2.frame = CGRect(x: 12, y: 14.0, width: 16, height: 1.5)
            }
        }
    }

    // MARK: - Hit Testing & Cursor Feedback

    private func isPointNearWipeDivider(_ point: CGPoint) -> Bool {
        guard case .wipe(_, _, let orientation, let fraction) = content else { return false }
        let clamped = min(max(fraction, 0.02), 0.98)
        let hitSlop: CGFloat = 14.0
        switch orientation {
        case .horizontal:
            return abs(point.x - (bounds.width * clamped)) <= hitSlop
        case .vertical:
            return abs(point.y - (bounds.height * clamped)) <= hitSlop
        }
    }

    private func updateCursor(for point: CGPoint) {
        switch dragMode {
        case .pan:
            NSCursor.closedHand.set()
            return
        case .wipeDivider:
            if case .wipe(_, _, let orientation, _) = content {
                (orientation == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
            }
            return
        case .none:
            break
        }

        if case .wipe(_, _, let orientation, _) = content, isPointNearWipeDivider(point) {
            (orientation == .horizontal ? NSCursor.resizeLeftRight : NSCursor.resizeUpDown).set()
        } else if isPannable() {
            NSCursor.openHand.set()
        } else {
            NSCursor.arrow.set()
        }
    }

    public override func mouseMoved(with event: NSEvent) {
        updateCursor(for: convert(event.locationInWindow, from: nil))
    }

    public override func mouseExited(with event: NSEvent) {
        if case .none = dragMode {
            NSCursor.arrow.set()
        }
    }

    // MARK: - Pointer Panning & Wipe Dragging

    public override func mouseDown(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        if case .wipe = content, isPointNearWipeDivider(point) {
            if event.clickCount == 2 {
                onWipeFractionChange?(0.5)
            } else {
                dragMode = .wipeDivider
                updateCursor(for: point)
            }
            return
        }

        if event.clickCount == 2 {
            toggleFitAndOneToOne(at: point)
            return
        }

        if isPannable() {
            let rect = currentPrimaryImageRect()
            let clampedStartFocal = ViewportTransform.clampFocalPoint(
                currentTransform.focalPoint,
                renderedSize: rect.size,
                viewportSize: bounds.size
            )
            dragMode = .pan(startPoint: point, startFocal: clampedStartFocal, renderedSize: rect.size)
            NSCursor.closedHand.set()
        }
    }

    public override func mouseDragged(with event: NSEvent) {
        let point = convert(event.locationInWindow, from: nil)

        switch dragMode {
        case .none:
            break

        case .wipeDivider:
            guard case .wipe(_, _, let orientation, _) = content else { return }
            let rawFraction: CGFloat
            switch orientation {
            case .horizontal:
                rawFraction = bounds.width > 0 ? point.x / bounds.width : 0.5
            case .vertical:
                rawFraction = bounds.height > 0 ? point.y / bounds.height : 0.5
            }
            onWipeFractionChange?(min(max(rawFraction, 0.02), 0.98))

        case .pan(let startPoint, let startFocal, let renderedSize):
            guard renderedSize.width > 0, renderedSize.height > 0 else { return }
            let dx = point.x - startPoint.x
            let dy = point.y - startPoint.y
            let rawFocal = CGPoint(
                x: startFocal.x - (dx / renderedSize.width),
                y: startFocal.y - (dy / renderedSize.height)
            )
            let clamped = ViewportTransform.clampFocalPoint(
                rawFocal,
                renderedSize: renderedSize,
                viewportSize: bounds.size
            )

            var updated = currentTransform
            updated.focalPoint = clamped
            currentTransform = updated
            layoutImageLayers()
            onTransformChange?(updated)
        }
    }

    public override func mouseUp(with event: NSEvent) {
        dragMode = .none
        updateCursor(for: convert(event.locationInWindow, from: nil))
    }

    // MARK: - Trackpad Pinch & Scroll-Wheel Zoom/Pan

    public override func magnify(with event: NSEvent) {
        let cursor = convert(event.locationInWindow, from: nil)
        let factor = max(0.25, 1.0 + event.magnification)
        applyZoom(byFactor: factor, anchorInView: cursor)
    }

    public override func scrollWheel(with event: NSEvent) {
        let modifiers = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
        let isZoomScroll = modifiers.contains(.option) || modifiers.contains(.command)

        if isZoomScroll {
            let cursor = convert(event.locationInWindow, from: nil)
            let delta = event.hasPreciseScrollingDeltas ? event.scrollingDeltaY * 0.008 : event.scrollingDeltaY * 0.06
            guard abs(delta) > 0.0001 else { return }
            applyZoom(byFactor: exp(delta), anchorInView: cursor)
        } else if isPannable() {
            let rect = currentPrimaryImageRect()
            guard rect.width > 0, rect.height > 0 else { return }
            let scaleFactor: CGFloat = event.hasPreciseScrollingDeltas ? 1.0 : 12.0
            let dx = event.scrollingDeltaX * scaleFactor
            let dy = event.scrollingDeltaY * scaleFactor
            guard abs(dx) > 0.01 || abs(dy) > 0.01 else { return }

            let baseFocal = ViewportTransform.clampFocalPoint(
                currentTransform.focalPoint,
                renderedSize: rect.size,
                viewportSize: bounds.size
            )
            let rawFocal = CGPoint(
                x: baseFocal.x - (dx / rect.width),
                y: baseFocal.y - (dy / rect.height)
            )
            let clamped = ViewportTransform.clampFocalPoint(
                rawFocal,
                renderedSize: rect.size,
                viewportSize: bounds.size
            )

            var updated = currentTransform
            updated.focalPoint = clamped
            currentTransform = updated
            layoutImageLayers()
            onTransformChange?(updated)
        } else {
            super.scrollWheel(with: event)
        }
    }

    private func applyZoom(byFactor factor: CGFloat, anchorInView anchor: CGPoint) {
        guard let decoded = primaryDecoded else { return }
        let baseSize = basePointSize(for: decoded)
        let fit = ViewportTransform.fitScale(imageSizePt: baseSize, viewportSizePt: bounds.size)
        let oldScale = currentTransform.effectiveScale(forFitScale: fit)
        let oldRect = currentTransform.imageRect(imageSizePt: baseSize, viewportSizePt: bounds.size)

        let rawNewScale = oldScale * factor
        let clampedNewScale = min(max(rawNewScale, ViewportTransform.minScale), ViewportTransform.maxScale)

        if factor < 1.0 && clampedNewScale <= fit * 1.01 {
            let snapped = ViewportTransform.fit
            currentTransform = snapped
            layoutImageLayers()
            onTransformChange?(snapped)
            updateCursor(for: anchor)
            return
        }

        let normX: CGFloat
        let normY: CGFloat
        if oldRect.width > 0 && oldRect.height > 0 {
            normX = min(max((anchor.x - oldRect.minX) / oldRect.width, 0.0), 1.0)
            normY = min(max((anchor.y - oldRect.minY) / oldRect.height, 0.0), 1.0)
        } else {
            normX = 0.5
            normY = 0.5
        }

        let newRenderedW = baseSize.width * clampedNewScale
        let newRenderedH = baseSize.height * clampedNewScale
        let newOriginX = anchor.x - (normX * newRenderedW)
        let newOriginY = anchor.y - (normY * newRenderedH)
        let rawFocal = CGPoint(
            x: (bounds.width * 0.5 - newOriginX) / newRenderedW,
            y: (bounds.height * 0.5 - newOriginY) / newRenderedH
        )
        let clampedFocal = ViewportTransform.clampFocalPoint(
            rawFocal,
            renderedSize: CGSize(width: newRenderedW, height: newRenderedH),
            viewportSize: bounds.size
        )

        let updated = ViewportTransform(
            isFitToView: false,
            scale: clampedNewScale,
            focalPoint: clampedFocal
        )
        currentTransform = updated
        layoutImageLayers()
        onTransformChange?(updated)
        updateCursor(for: anchor)
    }

    private func toggleFitAndOneToOne(at point: CGPoint) {
        guard let decoded = primaryDecoded else { return }
        if !currentTransform.isFitToView {
            let snapped = ViewportTransform.fit
            currentTransform = snapped
            layoutImageLayers()
            onTransformChange?(snapped)
            updateCursor(for: point)
            return
        }

        let baseSize = basePointSize(for: decoded)
        let oldRect = currentTransform.imageRect(imageSizePt: baseSize, viewportSizePt: bounds.size)
        let normX: CGFloat = oldRect.width > 0 ? min(max((point.x - oldRect.minX) / oldRect.width, 0.0), 1.0) : 0.5
        let normY: CGFloat = oldRect.height > 0 ? min(max((point.y - oldRect.minY) / oldRect.height, 0.0), 1.0) : 0.5

        let targetScale: CGFloat = 1.0
        let newRendered = CGSize(width: baseSize.width * targetScale, height: baseSize.height * targetScale)
        let clampedFocal = ViewportTransform.clampFocalPoint(
            CGPoint(x: normX, y: normY),
            renderedSize: newRendered,
            viewportSize: bounds.size
        )

        let updated = ViewportTransform(isFitToView: false, scale: targetScale, focalPoint: clampedFocal)
        currentTransform = updated
        layoutImageLayers()
        onTransformChange?(updated)
        updateCursor(for: point)
    }
}
