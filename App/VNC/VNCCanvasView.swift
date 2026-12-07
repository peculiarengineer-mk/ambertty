import CoreGraphics
import QuartzCore
import SwiftUI
import UIKit

/// Interaction mode for pointer gestures on the VNC canvas.
enum VNCInteractionMode: String, Equatable, Sendable {
    /// Relative mouse-follow trackpad: 1-finger drag moves the remote cursor without obscuring it.
    case trackpad
    /// Direct touch: taps click directly at the touched pixel; 1-finger drag pans when zoomed.
    case directTouch
}

/// Pure coordinate mapper translating touch locations in a container to exact remote VNC framebuffer pixels.
enum VNCCoordinateMapper: Sendable {
    /// Computes the aspect-fit centered rectangle for `imageSize` inside `bounds`.
    static func aspectFitRect(for imageSize: CGSize, in bounds: CGSize) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .zero
        }

        let scale = min(bounds.width / imageSize.width, bounds.height / imageSize.height)
        let fittedWidth = imageSize.width * scale
        let fittedHeight = imageSize.height * scale
        let originX = (bounds.width - fittedWidth) * 0.5
        let originY = (bounds.height - fittedHeight) * 0.5
        return CGRect(x: originX, y: originY, width: fittedWidth, height: fittedHeight)
    }

    /// Maps a point in `bounds` into clamped remote framebuffer pixel coordinates `(0..<width, 0..<height)`.
    static func mapPoint(
        _ point: CGPoint,
        in bounds: CGSize,
        imageSize: CGSize
    ) -> (x: UInt16, y: UInt16)? {
        let fitRect = aspectFitRect(for: imageSize, in: bounds)
        guard fitRect.width > 0, fitRect.height > 0 else { return nil }

        let clampedX = min(max(point.x, fitRect.minX), fitRect.maxX)
        let clampedY = min(max(point.y, fitRect.minY), fitRect.maxY)

        let normalizedX = (clampedX - fitRect.minX) / fitRect.width
        let normalizedY = (clampedY - fitRect.minY) / fitRect.height

        let maxPixelX = max(0, Int(imageSize.width.rounded(.down)) - 1)
        let maxPixelY = max(0, Int(imageSize.height.rounded(.down)) - 1)

        let pixelX = min(max(0, Int((normalizedX * CGFloat(maxPixelX)).rounded())), maxPixelX)
        let pixelY = min(max(0, Int((normalizedY * CGFloat(maxPixelY)).rounded())), maxPixelY)

        return (x: UInt16(clamping: pixelX), y: UInt16(clamping: pixelY))
    }
}

/// Pure relative-cursor math for trackpad (mouse-follow) pointer control.
enum VNCTrackpadMapper: Sendable {
    /// Returns the default centered cursor position in framebuffer pixel coordinates.
    static func defaultCursor(for imageSize: CGSize) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        let maxX = max(0, imageSize.width.rounded(.down) - 1)
        let maxY = max(0, imageSize.height.rounded(.down) - 1)
        let centerX = min(max(0, (imageSize.width * 0.5).rounded()), maxX)
        let centerY = min(max(0, (imageSize.height * 0.5).rounded()), maxY)
        return CGPoint(x: centerX, y: centerY)
    }

    /// Applies a relative finger translation delta scaled by `sensitivity` and clamps to
    /// `[0, imageSize.width - 1] × [0, imageSize.height - 1]`.
    static func applyDelta(
        cursor: CGPoint,
        translationDelta: CGPoint,
        sensitivity: CGFloat,
        imageSize: CGSize
    ) -> CGPoint {
        guard imageSize.width > 0, imageSize.height > 0 else { return .zero }
        guard cursor.x.isFinite, cursor.y.isFinite,
              translationDelta.x.isFinite, translationDelta.y.isFinite,
              sensitivity.isFinite else {
            return defaultCursor(for: imageSize)
        }

        let maxX = max(0, imageSize.width.rounded(.down) - 1)
        let maxY = max(0, imageSize.height.rounded(.down) - 1)

        let nextX = min(max(0, cursor.x + translationDelta.x * sensitivity), maxX)
        let nextY = min(max(0, cursor.y + translationDelta.y * sensitivity), maxY)
        return CGPoint(x: nextX, y: nextY)
    }

    /// Converts a floating-point framebuffer cursor coordinate into clamped RFB `(UInt16, UInt16)` coordinates.
    static func pixelCoordinates(
        for cursor: CGPoint,
        imageSize: CGSize
    ) -> (x: UInt16, y: UInt16)? {
        guard imageSize.width > 0, imageSize.height > 0 else { return nil }

        let maxPixelX = max(0, Int(imageSize.width.rounded(.down)) - 1)
        let maxPixelY = max(0, Int(imageSize.height.rounded(.down)) - 1)

        let safeX = cursor.x.isFinite ? cursor.x : 0
        let safeY = cursor.y.isFinite ? cursor.y : 0

        let pixelX = min(max(0, Int(safeX.rounded())), maxPixelX)
        let pixelY = min(max(0, Int(safeY.rounded())), maxPixelY)
        return (x: UInt16(clamping: pixelX), y: UInt16(clamping: pixelY))
    }

    /// Maps a framebuffer cursor coordinate back into `imageView.bounds` coordinates for reticle display.
    static func viewPoint(
        for cursor: CGPoint,
        in bounds: CGSize,
        imageSize: CGSize
    ) -> CGPoint? {
        let fitRect = VNCCoordinateMapper.aspectFitRect(for: imageSize, in: bounds)
        guard fitRect.width > 0, fitRect.height > 0 else { return nil }

        let maxX = max(0, imageSize.width.rounded(.down) - 1)
        let maxY = max(0, imageSize.height.rounded(.down) - 1)

        let clampedX = min(max(0, cursor.x.isFinite ? cursor.x : 0), maxX)
        let clampedY = min(max(0, cursor.y.isFinite ? cursor.y : 0), maxY)

        let normX = maxX > 0 ? clampedX / maxX : 0.5
        let normY = maxY > 0 ? clampedY / maxY : 0.5

        return CGPoint(
            x: fitRect.minX + normX * fitRect.width,
            y: fitRect.minY + normY * fitRect.height
        )
    }
}

/// 60fps zoomable/pannable VNC framebuffer canvas with Trackpad (mouse-follow) and Direct Touch gesture translation.
struct VNCCanvasView: UIViewRepresentable {
    let image: CGImage?
    let viewOnly: Bool
    let interactionMode: VNCInteractionMode
    let fitToScreenTrigger: Int
    let onPointer: (UInt16, UInt16, UInt8) -> Void

    init(
        image: CGImage?,
        viewOnly: Bool,
        interactionMode: VNCInteractionMode = .trackpad,
        fitToScreenTrigger: Int,
        onPointer: @escaping (UInt16, UInt16, UInt8) -> Void
    ) {
        self.image = image
        self.viewOnly = viewOnly
        self.interactionMode = interactionMode
        self.fitToScreenTrigger = fitToScreenTrigger
        self.onPointer = onPointer
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> VNCScrollContainerView {
        let scrollView = VNCScrollContainerView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 4.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never

        let coordinator = context.coordinator
        coordinator.scrollView = scrollView
        scrollView.onLayoutChanged = { [weak coordinator] in
            coordinator?.refreshCursorIndicator()
        }

        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1

        let singleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        singleTap.require(toFail: doubleTap)

        let twoFingerTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2

        let trackpadPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTrackpadPan(_:)))
        trackpadPan.minimumNumberOfTouches = 1
        trackpadPan.maximumNumberOfTouches = 1
        trackpadPan.delegate = coordinator
        coordinator.trackpadPanGesture = trackpadPan

        let twoFingerPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = coordinator
        coordinator.twoFingerPanGesture = twoFingerPan

        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleLongPressDrag(_:)))
        longPress.minimumPressDuration = 0.3
        longPress.allowableMovement = 18
        longPress.delegate = coordinator
        coordinator.longPressGesture = longPress

        scrollView.addGestureRecognizer(singleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(twoFingerTap)
        scrollView.addGestureRecognizer(trackpadPan)
        scrollView.addGestureRecognizer(twoFingerPan)
        scrollView.addGestureRecognizer(longPress)

        coordinator.syncInteractionMode(on: scrollView)
        return scrollView
    }

    func updateUIView(_ scrollView: VNCScrollContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.syncInteractionMode(on: scrollView)

        if let image {
            scrollView.updateFramebuffer(image)
            coordinator.syncCursorForImage(image)
        } else {
            scrollView.clearFramebuffer()
            coordinator.resetCursor()
        }

        if coordinator.lastFitTrigger != fitToScreenTrigger {
            coordinator.lastFitTrigger = fitToScreenTrigger
            scrollView.fitToScreen(animated: true)
        }

        coordinator.refreshCursorIndicator()
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: VNCCanvasView
        weak var scrollView: VNCScrollContainerView?
        weak var trackpadPanGesture: UIPanGestureRecognizer?
        weak var twoFingerPanGesture: UIPanGestureRecognizer?
        weak var longPressGesture: UILongPressGestureRecognizer?
        var lastFitTrigger: Int = 0

        private var cursorPosition: CGPoint = .zero
        private var hasInitializedCursor: Bool = false
        private var lastImageSize: CGSize = .zero
        private var accumulatedScrollY: CGFloat = 0
        private var lastPointerMoveTime: CFTimeInterval = 0
        private var lastSentPointer: (x: UInt16, y: UInt16)?
        private var isLongPressDragging: Bool = false
        private var longPressLastLocation: CGPoint?

        private static let minMoveInterval: CFTimeInterval = 1.0 / 60.0
        private static let trackpadComfortMultiplier: CGFloat = 1.15
        private static let edgeAutoPanMargin: CGFloat = 44.0

        init(parent: VNCCanvasView) {
            self.parent = parent
            self.lastFitTrigger = parent.fitToScreenTrigger
        }

        private var isTrackpadActive: Bool {
            parent.interactionMode == .trackpad && !parent.viewOnly
        }

        func syncInteractionMode(on scrollView: VNCScrollContainerView) {
            if isTrackpadActive {
                // Disable 1-finger scroll pan so 1-finger drag drives the remote mouse cursor;
                // 2-finger pan / pinch zoom remain available on the scroll view.
                scrollView.panGestureRecognizer.minimumNumberOfTouches = 2
                scrollView.panGestureRecognizer.maximumNumberOfTouches = 2
                trackpadPanGesture?.isEnabled = true
            } else {
                // Direct Touch (or View-Only): 1-finger pan scrolls zoomed viewport.
                scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
                scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
                trackpadPanGesture?.isEnabled = false
            }
        }

        func syncCursorForImage(_ image: CGImage) {
            let imageSize = CGSize(width: image.width, height: image.height)
            guard imageSize.width > 0, imageSize.height > 0 else { return }

            if !hasInitializedCursor {
                cursorPosition = VNCTrackpadMapper.defaultCursor(for: imageSize)
                hasInitializedCursor = true
                lastImageSize = imageSize
            } else if imageSize != lastImageSize {
                cursorPosition = VNCTrackpadMapper.applyDelta(
                    cursor: cursorPosition,
                    translationDelta: .zero,
                    sensitivity: 1.0,
                    imageSize: imageSize
                )
                lastImageSize = imageSize
            }
        }

        func resetCursor() {
            hasInitializedCursor = false
            lastImageSize = .zero
            cursorPosition = .zero
            lastSentPointer = nil
            isLongPressDragging = false
            longPressLastLocation = nil
            scrollView?.updateCursorIndicator(at: nil, visible: false, pressed: false)
        }

        func refreshCursorIndicator() {
            guard let scrollView else { return }
            guard isTrackpadActive, hasInitializedCursor, let image = parent.image else {
                scrollView.updateCursorIndicator(at: nil, visible: false, pressed: false)
                return
            }

            let imageSize = CGSize(width: image.width, height: image.height)
            let viewPoint = VNCTrackpadMapper.viewPoint(
                for: cursorPosition,
                in: scrollView.imageView.bounds.size,
                imageSize: imageSize
            )
            scrollView.updateCursorIndicator(
                at: viewPoint,
                visible: viewPoint != nil,
                pressed: isLongPressDragging
            )
        }

        // MARK: - UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? VNCScrollContainerView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? VNCScrollContainerView)?.centerImageIfNeeded()
            refreshCursorIndicator()
        }

        // MARK: - UIGestureRecognizerDelegate

        func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
            if gestureRecognizer === trackpadPanGesture {
                return isTrackpadActive && !isLongPressDragging
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Allow pinch zoom to coexist gracefully with 2-finger scroll pan if needed.
            if gestureRecognizer === twoFingerPanGesture || otherGestureRecognizer === twoFingerPanGesture {
                return otherGestureRecognizer is UIPinchGestureRecognizer || gestureRecognizer is UIPinchGestureRecognizer
            }
            return false
        }

        // MARK: - Gesture Actions

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            AppHaptics.impact(.light)
            parent.onPointer(coords.x, coords.y, 4)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleTrackpadPan(_ gesture: UIPanGestureRecognizer) {
            guard isTrackpadActive, !isLongPressDragging, let scrollView, let image = parent.image else { return }
            let imageSize = CGSize(width: image.width, height: image.height)

            switch gesture.state {
            case .began:
                gesture.setTranslation(.zero, in: scrollView)
                if let coords = currentCursorPixels(for: imageSize) {
                    sendPointerMove(coords, buttonMask: 0, force: true)
                }
            case .changed:
                let delta = gesture.translation(in: scrollView)
                gesture.setTranslation(.zero, in: scrollView)
                applyTrackpadDelta(delta, imageSize: imageSize, scrollView: scrollView, buttonMask: 0)
            case .ended, .cancelled, .failed:
                if let coords = currentCursorPixels(for: imageSize) {
                    sendPointerMove(coords, buttonMask: 0, force: true)
                }
            default:
                break
            }
        }

        @objc func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
            guard !parent.viewOnly, let scrollView else { return }
            // Avoid sending scroll-wheel ticks while actively pinch-zooming.
            if scrollView.isZooming {
                accumulatedScrollY = 0
                return
            }
            guard let coords = pointerLocation(for: gesture) else { return }

            switch gesture.state {
            case .began:
                accumulatedScrollY = 0
            case .changed:
                let translation = gesture.translation(in: scrollView)
                accumulatedScrollY += translation.y
                gesture.setTranslation(.zero, in: scrollView)

                let step: CGFloat = 24
                while abs(accumulatedScrollY) >= step {
                    // RFB button 4 (mask 8) = scroll up, button 5 (mask 16) = scroll down.
                    let buttonMask: UInt8 = accumulatedScrollY > 0 ? 8 : 16
                    parent.onPointer(coords.x, coords.y, buttonMask)
                    parent.onPointer(coords.x, coords.y, 0)
                    accumulatedScrollY += accumulatedScrollY > 0 ? -step : step
                }
            default:
                accumulatedScrollY = 0
            }
        }

        @objc func handleLongPressDrag(_ gesture: UILongPressGestureRecognizer) {
            guard !parent.viewOnly, let scrollView, let image = parent.image else { return }
            let imageSize = CGSize(width: image.width, height: image.height)

            if isTrackpadActive {
                switch gesture.state {
                case .began:
                    isLongPressDragging = true
                    longPressLastLocation = gesture.location(in: scrollView)
                    AppHaptics.impact(.medium)
                    refreshCursorIndicator()
                    if let coords = currentCursorPixels(for: imageSize) {
                        sendPointerMove(coords, buttonMask: 1, force: true)
                    }
                case .changed:
                    let currentLocation = gesture.location(in: scrollView)
                    let delta: CGPoint
                    if let previous = longPressLastLocation {
                        delta = CGPoint(x: currentLocation.x - previous.x, y: currentLocation.y - previous.y)
                    } else {
                        delta = .zero
                    }
                    longPressLastLocation = currentLocation
                    applyTrackpadDelta(delta, imageSize: imageSize, scrollView: scrollView, buttonMask: 1)
                case .ended, .cancelled, .failed:
                    isLongPressDragging = false
                    longPressLastLocation = nil
                    refreshCursorIndicator()
                    if let coords = currentCursorPixels(for: imageSize) {
                        sendPointerMove(coords, buttonMask: 0, force: true)
                    }
                default:
                    break
                }
                return
            }

            // Direct Touch mode: hold left button at the touched pixel.
            guard let coords = mappedLocation(for: gesture) else { return }
            cursorPosition = CGPoint(x: CGFloat(coords.x), y: CGFloat(coords.y))
            hasInitializedCursor = true

            switch gesture.state {
            case .began:
                AppHaptics.impact(.medium)
                parent.onPointer(coords.x, coords.y, 1)
                lastSentPointer = coords
            case .changed:
                parent.onPointer(coords.x, coords.y, 1)
                lastSentPointer = coords
            case .ended, .cancelled, .failed:
                parent.onPointer(coords.x, coords.y, 0)
                lastSentPointer = coords
            default:
                break
            }
        }

        // MARK: - Trackpad Cursor & Auto-Pan Helpers

        private func applyTrackpadDelta(
            _ delta: CGPoint,
            imageSize: CGSize,
            scrollView: VNCScrollContainerView,
            buttonMask: UInt8
        ) {
            let sensitivity = trackpadSensitivity(for: imageSize, in: scrollView)
            cursorPosition = VNCTrackpadMapper.applyDelta(
                cursor: cursorPosition,
                translationDelta: delta,
                sensitivity: sensitivity,
                imageSize: imageSize
            )
            hasInitializedCursor = true

            refreshCursorIndicator()
            autoPanIfNeeded(for: imageSize, in: scrollView)

            if let coords = currentCursorPixels(for: imageSize) {
                sendPointerMove(coords, buttonMask: buttonMask, force: false)
            }
        }

        private func trackpadSensitivity(for imageSize: CGSize, in scrollView: VNCScrollContainerView) -> CGFloat {
            let fitRect = VNCCoordinateMapper.aspectFitRect(
                for: imageSize,
                in: scrollView.imageView.bounds.size
            )
            guard fitRect.width > 0 else { return Self.trackpadComfortMultiplier }
            let pixelsPerPoint = imageSize.width / max(1, fitRect.width * scrollView.zoomScale)
            return pixelsPerPoint * Self.trackpadComfortMultiplier
        }

        private func autoPanIfNeeded(for imageSize: CGSize, in scrollView: VNCScrollContainerView) {
            guard scrollView.zoomScale > 1.05 else { return }
            guard let viewPoint = VNCTrackpadMapper.viewPoint(
                for: cursorPosition,
                in: scrollView.imageView.bounds.size,
                imageSize: imageSize
            ) else { return }

            let pointInContent = scrollView.imageView.convert(viewPoint, to: scrollView)
            let visibleX = pointInContent.x - scrollView.contentOffset.x
            let visibleY = pointInContent.y - scrollView.contentOffset.y

            let margin = Self.edgeAutoPanMargin
            var targetOffset = scrollView.contentOffset

            if visibleX < margin {
                targetOffset.x -= (margin - visibleX)
            } else if visibleX > scrollView.bounds.width - margin {
                targetOffset.x += (visibleX - (scrollView.bounds.width - margin))
            }

            if visibleY < margin {
                targetOffset.y -= (margin - visibleY)
            } else if visibleY > scrollView.bounds.height - margin {
                targetOffset.y += (visibleY - (scrollView.bounds.height - margin))
            }

            let maxOffsetX = max(0, scrollView.contentSize.width - scrollView.bounds.width)
            let maxOffsetY = max(0, scrollView.contentSize.height - scrollView.bounds.height)
            targetOffset.x = min(max(0, targetOffset.x), maxOffsetX)
            targetOffset.y = min(max(0, targetOffset.y), maxOffsetY)

            if abs(targetOffset.x - scrollView.contentOffset.x) > 0.5
                || abs(targetOffset.y - scrollView.contentOffset.y) > 0.5 {
                scrollView.setContentOffset(targetOffset, animated: false)
            }
        }

        private func sendPointerMove(_ coords: (x: UInt16, y: UInt16), buttonMask: UInt8, force: Bool) {
            let now = CACurrentMediaTime()
            if !force {
                guard now - lastPointerMoveTime >= Self.minMoveInterval else { return }
                if let last = lastSentPointer, last.x == coords.x, last.y == coords.y, buttonMask == 0 {
                    return
                }
            }
            lastPointerMoveTime = now
            lastSentPointer = coords
            parent.onPointer(coords.x, coords.y, buttonMask)
        }

        private func currentCursorPixels(for imageSize: CGSize) -> (x: UInt16, y: UInt16)? {
            if !hasInitializedCursor {
                cursorPosition = VNCTrackpadMapper.defaultCursor(for: imageSize)
                hasInitializedCursor = true
            }
            return VNCTrackpadMapper.pixelCoordinates(for: cursorPosition, imageSize: imageSize)
        }

        private func pointerLocation(for gesture: UIGestureRecognizer) -> (x: UInt16, y: UInt16)? {
            guard let cgImage = parent.image else { return nil }
            let imageSize = CGSize(width: cgImage.width, height: cgImage.height)

            if isTrackpadActive {
                return currentCursorPixels(for: imageSize)
            }

            guard let coords = mappedLocation(for: gesture) else { return nil }
            cursorPosition = CGPoint(x: CGFloat(coords.x), y: CGFloat(coords.y))
            hasInitializedCursor = true
            return coords
        }

        private func mappedLocation(for gesture: UIGestureRecognizer) -> (x: UInt16, y: UInt16)? {
            guard let scrollView, let cgImage = parent.image else { return nil }
            let location = gesture.location(in: scrollView.imageView)
            let imageSize = CGSize(width: cgImage.width, height: cgImage.height)
            return VNCCoordinateMapper.mapPoint(
                location,
                in: scrollView.imageView.bounds.size,
                imageSize: imageSize
            )
        }
    }
}

/// Subtle, high-contrast translucent amber/white cursor reticle rendered in Trackpad mode.
private final class VNCCursorIndicatorView: UIView {
    private let ringLayer = CAShapeLayer()
    private let dotLayer = CAShapeLayer()

    override init(frame: CGRect) {
        let reticleFrame = CGRect(x: 0, y: 0, width: 20, height: 20)
        super.init(frame: reticleFrame)
        isUserInteractionEnabled = false
        backgroundColor = .clear
        isHidden = true

        let ringPath = UIBezierPath(ovalIn: reticleFrame.insetBy(dx: 2, dy: 2))
        ringLayer.path = ringPath.cgPath
        ringLayer.fillColor = UIColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 0.12).cgColor
        ringLayer.strokeColor = UIColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 0.92).cgColor
        ringLayer.lineWidth = 1.75
        ringLayer.shadowColor = UIColor.black.cgColor
        ringLayer.shadowOpacity = 0.65
        ringLayer.shadowRadius = 2.0
        ringLayer.shadowOffset = .zero
        layer.addSublayer(ringLayer)

        let dotRect = CGRect(x: 8, y: 8, width: 4, height: 4)
        dotLayer.path = UIBezierPath(ovalIn: dotRect).cgPath
        dotLayer.fillColor = UIColor.white.withAlphaComponent(0.95).cgColor
        dotLayer.strokeColor = UIColor.black.withAlphaComponent(0.45).cgColor
        dotLayer.lineWidth = 0.5
        layer.addSublayer(dotLayer)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    func setPressed(_ pressed: Bool) {
        ringLayer.fillColor = UIColor(
            red: 1.0,
            green: 0.72,
            blue: 0.2,
            alpha: pressed ? 0.32 : 0.12
        ).cgColor
    }
}

/// Custom `UIScrollView` hosting the VNC framebuffer `UIImageView` with linear magnification filtering.
final class VNCScrollContainerView: UIScrollView {
    let imageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleAspectFit
        view.backgroundColor = .clear
        view.layer.magnificationFilter = .linear
        view.layer.minificationFilter = .linear
        view.isUserInteractionEnabled = true
        return view
    }()

    private let cursorIndicator = VNCCursorIndicatorView()
    private var lastBoundsSize: CGSize = .zero
    var onLayoutChanged: (() -> Void)?

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(imageView)
        imageView.addSubview(cursorIndicator)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != lastBoundsSize, bounds.width > 0, bounds.height > 0 {
            lastBoundsSize = bounds.size
            if abs(zoomScale - 1.0) < 0.01 {
                imageView.frame = CGRect(origin: .zero, size: bounds.size)
                contentSize = bounds.size
            }
        }
        centerImageIfNeeded()
        onLayoutChanged?()
    }

    func updateFramebuffer(_ cgImage: CGImage) {
        imageView.image = UIImage(cgImage: cgImage)
        if imageView.frame.isEmpty, bounds.width > 0, bounds.height > 0 {
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }

    func clearFramebuffer() {
        imageView.image = nil
        cursorIndicator.isHidden = true
    }

    func updateCursorIndicator(at viewPoint: CGPoint?, visible: Bool, pressed: Bool) {
        guard visible, let viewPoint else {
            cursorIndicator.isHidden = true
            return
        }
        cursorIndicator.isHidden = false
        cursorIndicator.center = viewPoint
        cursorIndicator.setPressed(pressed)

        let invScale = 1.0 / max(zoomScale, 0.01)
        let pressScale: CGFloat = pressed ? 1.15 : 1.0
        cursorIndicator.transform = CGAffineTransform(
            scaleX: invScale * pressScale,
            y: invScale * pressScale
        )
    }

    func fitToScreen(animated: Bool) {
        setZoomScale(1.0, animated: animated)
        setContentOffset(.zero, animated: animated)
        if bounds.width > 0, bounds.height > 0 {
            imageView.frame = CGRect(origin: .zero, size: bounds.size)
            contentSize = bounds.size
        }
    }

    func centerImageIfNeeded() {
        let boundsSize = bounds.size
        var frameToCenter = imageView.frame

        if frameToCenter.size.width < boundsSize.width {
            frameToCenter.origin.x = (boundsSize.width - frameToCenter.size.width) * 0.5
        } else {
            frameToCenter.origin.x = 0
        }

        if frameToCenter.size.height < boundsSize.height {
            frameToCenter.origin.y = (boundsSize.height - frameToCenter.size.height) * 0.5
        } else {
            frameToCenter.origin.y = 0
        }

        imageView.frame = frameToCenter
    }
}
