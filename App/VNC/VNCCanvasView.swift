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

/// Display scaling modes controlling how the remote framebuffer matches the local viewport.
enum VNCDisplayScaleMode: String, CaseIterable, Sendable {
    /// Exact remote machine aspect ratio fitted cleanly inside the viewport.
    case fit
    /// Aspect-fill edge-to-edge matching the viewport without distortion.
    case fill
    /// 1:1 native remote framebuffer pixels (`imageSize / screenScale`) for crisp Retina/4K text.
    case native

    var title: String {
        switch self {
        case .fit: return "Match Machine"
        case .fill: return "Fill Screen"
        case .native: return "1:1 Native"
        }
    }

    var shortTitle: String {
        switch self {
        case .fit: return "Fit"
        case .fill: return "Fill"
        case .native: return "1:1"
        }
    }

    var symbolName: String {
        switch self {
        case .fit: return "aspectratio"
        case .fill: return "arrow.up.left.and.arrow.down.right"
        case .native: return "1.square"
        }
    }

    var subtitle: String {
        switch self {
        case .fit: return "Exact remote aspect ratio fitted in view"
        case .fill: return "Edge-to-edge aspect fill without distortion"
        case .native: return "1:1 native remote pixels for crisp Retina text"
        }
    }
}

/// High-level actions emitted by multi-touch finger gestures on `VNCCanvasView`.
enum VNCGestureAction: Equatable, Sendable {
    case toggleKeyboard
    case toggleFullscreen
    case switchSpaceLeft
    case switchSpaceRight
    case missionControl
    case fitDisplay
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

    /// Computes the exact display rectangle for `imageSize` inside `bounds` for the given `VNCDisplayScaleMode`.
    static func displayRect(
        for imageSize: CGSize,
        in bounds: CGSize,
        mode: VNCDisplayScaleMode,
        screenScale: CGFloat
    ) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .zero
        }

        switch mode {
        case .fit:
            return aspectFitRect(for: imageSize, in: bounds)

        case .fill:
            let scale = max(bounds.width / imageSize.width, bounds.height / imageSize.height)
            let width = imageSize.width * scale
            let height = imageSize.height * scale
            let originX = (bounds.width - width) * 0.5
            let originY = (bounds.height - height) * 0.5
            return CGRect(x: originX, y: originY, width: width, height: height)

        case .native:
            let safeScale = screenScale > 0 ? screenScale : 1.0
            let width = imageSize.width / safeScale
            let height = imageSize.height / safeScale
            let originX = (bounds.width - width) * 0.5
            let originY = (bounds.height - height) * 0.5
            return CGRect(x: originX, y: originY, width: width, height: height)
        }
    }

    /// Computes a dynamic maximum zoom scale so Retina/4K remote displays can always zoom past 1:1 native pixels.
    static func maximumZoomScale(
        for imageSize: CGSize,
        in bounds: CGSize,
        screenScale: CGFloat
    ) -> CGFloat {
        guard bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return 5.0
        }
        let safeScale = screenScale > 0 ? screenScale : 1.0
        let fitRect = aspectFitRect(for: imageSize, in: bounds)
        guard fitRect.width > 0 else { return 5.0 }
        let nativePixelScale = (imageSize.width / safeScale) / fitRect.width
        return max(5.0, nativePixelScale * 2.5)
    }

    /// Returns the active image content rect within `bounds`.
    /// When `bounds` already matches `imageSize`'s aspect ratio (e.g. an exact display-rect `imageView`),
    /// returns the full `bounds` rect with zero sub-pixel drift; otherwise returns `aspectFitRect`.
    fileprivate static func contentRect(for imageSize: CGSize, in bounds: CGSize) -> CGRect {
        guard bounds.width > 0, bounds.height > 0, imageSize.width > 0, imageSize.height > 0 else {
            return .zero
        }
        let boundsAspect = bounds.width / bounds.height
        let imageAspect = imageSize.width / imageSize.height
        if abs(boundsAspect - imageAspect) < 1e-4 {
            return CGRect(origin: .zero, size: bounds)
        }
        return aspectFitRect(for: imageSize, in: bounds)
    }

    /// Maps a point in `bounds` into clamped remote framebuffer pixel coordinates `(0..<width, 0..<height)`.
    static func mapPoint(
        _ point: CGPoint,
        in bounds: CGSize,
        imageSize: CGSize
    ) -> (x: UInt16, y: UInt16)? {
        let fitRect = contentRect(for: imageSize, in: bounds)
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

    /// Velocity-aware precision multiplier: finer control at slow speeds, faster traversal on brisk flicks.
    static func velocityGain(for speedPointsPerSecond: CGFloat) -> CGFloat {
        guard speedPointsPerSecond.isFinite, speedPointsPerSecond > 0 else { return 0.75 }
        if speedPointsPerSecond <= 120 {
            return 0.75
        } else if speedPointsPerSecond <= 500 {
            let t = (speedPointsPerSecond - 120) / (500 - 120)
            return 0.75 + t * (1.25 - 0.75)
        } else {
            let t = min(1.0, (speedPointsPerSecond - 500) / (1400 - 500))
            return 1.25 + t * (2.0 - 1.25)
        }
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
        let fitRect = VNCCoordinateMapper.contentRect(for: imageSize, in: bounds)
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

/// Pure mapper converting accumulated 2-finger pan deltas into RFB scroll-wheel button masks.
/// - Vertical: button 4 (mask `8`, up) / button 5 (mask `16`, down).
/// - Horizontal: button 6 (mask `32`, left) / button 7 (mask `64`, right).
enum VNCScrollMapper: Sendable {
    static let scrollUpMask: UInt8 = 8
    static let scrollDownMask: UInt8 = 16
    static let scrollLeftMask: UInt8 = 32
    static let scrollRightMask: UInt8 = 64

    static func scrollSteps(
        accumulatedX: CGFloat,
        accumulatedY: CGFloat,
        stepThreshold: CGFloat = 24
    ) -> (buttonMasks: [UInt8], remainingX: CGFloat, remainingY: CGFloat) {
        guard stepThreshold > 0, accumulatedX.isFinite, accumulatedY.isFinite else {
            return ([], 0, 0)
        }

        var remX = accumulatedX
        var remY = accumulatedY
        var masks: [UInt8] = []

        while abs(remY) >= stepThreshold {
            masks.append(remY > 0 ? scrollUpMask : scrollDownMask)
            remY += remY > 0 ? -stepThreshold : stepThreshold
        }

        while abs(remX) >= stepThreshold {
            masks.append(remX > 0 ? scrollLeftMask : scrollRightMask)
            remX += remX > 0 ? -stepThreshold : stepThreshold
        }

        return (masks, remX, remY)
    }
}

/// 60fps zoomable/pannable VNC framebuffer canvas with display-matching and full multi-touch finger gestures.
struct VNCCanvasView: UIViewRepresentable {
    let image: CGImage?
    let viewOnly: Bool
    let interactionMode: VNCInteractionMode
    let displayScaleMode: VNCDisplayScaleMode
    let fitToScreenTrigger: Int
    let onPointer: (UInt16, UInt16, UInt8) -> Void
    let onGestureAction: (VNCGestureAction) -> Void

    init(
        image: CGImage?,
        viewOnly: Bool,
        interactionMode: VNCInteractionMode = .trackpad,
        displayScaleMode: VNCDisplayScaleMode = .fit,
        fitToScreenTrigger: Int,
        onPointer: @escaping (UInt16, UInt16, UInt8) -> Void,
        onGestureAction: @escaping (VNCGestureAction) -> Void = { _ in }
    ) {
        self.image = image
        self.viewOnly = viewOnly
        self.interactionMode = interactionMode
        self.displayScaleMode = displayScaleMode
        self.fitToScreenTrigger = fitToScreenTrigger
        self.onPointer = onPointer
        self.onGestureAction = onGestureAction
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(parent: self)
    }

    func makeUIView(context: Context) -> VNCScrollContainerView {
        let scrollView = VNCScrollContainerView()
        scrollView.delegate = context.coordinator
        scrollView.minimumZoomScale = 1.0
        scrollView.maximumZoomScale = 5.0
        scrollView.bouncesZoom = true
        scrollView.showsHorizontalScrollIndicator = false
        scrollView.showsVerticalScrollIndicator = false
        scrollView.backgroundColor = .clear
        scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.panGestureRecognizer.allowedScrollTypesMask = .all

        let coordinator = context.coordinator
        coordinator.scrollView = scrollView
        scrollView.onLayoutChanged = { [weak coordinator] in
            coordinator?.refreshCursorIndicator()
        }

        // 1-finger taps (left click & double click)
        let doubleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        doubleTap.numberOfTouchesRequired = 1

        let singleTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleSingleTap(_:)))
        singleTap.numberOfTapsRequired = 1
        singleTap.numberOfTouchesRequired = 1
        singleTap.require(toFail: doubleTap)

        // 2-finger taps (right click & fit display)
        let twoFingerDoubleTap = UITapGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleTwoFingerDoubleTap(_:))
        )
        twoFingerDoubleTap.numberOfTapsRequired = 2
        twoFingerDoubleTap.numberOfTouchesRequired = 2

        let twoFingerTap = UITapGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoFingerTap(_:)))
        twoFingerTap.numberOfTapsRequired = 1
        twoFingerTap.numberOfTouchesRequired = 2
        twoFingerTap.require(toFail: twoFingerDoubleTap)

        // 1-finger trackpad pan
        let trackpadPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTrackpadPan(_:)))
        trackpadPan.minimumNumberOfTouches = 1
        trackpadPan.maximumNumberOfTouches = 1
        trackpadPan.delegate = coordinator
        coordinator.trackpadPanGesture = trackpadPan

        // 2-finger remote scroll pan (vertical + horizontal)
        let twoFingerPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.allowedScrollTypesMask = .all
        twoFingerPan.delegate = coordinator
        coordinator.twoFingerPanGesture = twoFingerPan

        // 1-finger long-press & drag
        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleLongPressDrag(_:)))
        longPress.minimumPressDuration = 0.3
        longPress.allowableMovement = 18
        longPress.delegate = coordinator
        coordinator.longPressGesture = longPress

        // 3-finger tap (toggle keyboard)
        let threeFingerTap = UITapGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleThreeFingerTap(_:))
        )
        threeFingerTap.numberOfTapsRequired = 1
        threeFingerTap.numberOfTouchesRequired = 3

        // 3-finger swipes (Spaces, Mission Control, Fullscreen)
        let swipeLeft = UISwipeGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleThreeFingerSwipe(_:))
        )
        swipeLeft.direction = .left
        swipeLeft.numberOfTouchesRequired = 3

        let swipeRight = UISwipeGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleThreeFingerSwipe(_:))
        )
        swipeRight.direction = .right
        swipeRight.numberOfTouchesRequired = 3

        let swipeUp = UISwipeGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleThreeFingerSwipe(_:))
        )
        swipeUp.direction = .up
        swipeUp.numberOfTouchesRequired = 3

        let swipeDown = UISwipeGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleThreeFingerSwipe(_:))
        )
        swipeDown.direction = .down
        swipeDown.numberOfTouchesRequired = 3

        for swipe in [swipeLeft, swipeRight, swipeUp, swipeDown] {
            threeFingerTap.require(toFail: swipe)
            twoFingerPan.require(toFail: swipe)
            scrollView.addGestureRecognizer(swipe)
        }

        scrollView.addGestureRecognizer(singleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(twoFingerTap)
        scrollView.addGestureRecognizer(twoFingerDoubleTap)
        scrollView.addGestureRecognizer(trackpadPan)
        scrollView.addGestureRecognizer(twoFingerPan)
        scrollView.addGestureRecognizer(longPress)
        scrollView.addGestureRecognizer(threeFingerTap)

        // Mac Catalyst / iPad pointer hover and secondary mouse button right-click
        let hover = UIHoverGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleHover(_:)))
        scrollView.addGestureRecognizer(hover)

        let secondaryClick = UITapGestureRecognizer(
            target: coordinator,
            action: #selector(Coordinator.handleSecondaryClick(_:))
        )
        secondaryClick.numberOfTapsRequired = 1
        secondaryClick.buttonMaskRequired = .secondary
        scrollView.addGestureRecognizer(secondaryClick)

        coordinator.syncInteractionMode(on: scrollView)
        scrollView.updateScaleMode(displayScaleMode)
        return scrollView
    }

    func updateUIView(_ scrollView: VNCScrollContainerView, context: Context) {
        let coordinator = context.coordinator
        coordinator.parent = self
        coordinator.syncInteractionMode(on: scrollView)
        scrollView.updateScaleMode(displayScaleMode)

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
        private var accumulatedScrollX: CGFloat = 0
        private var accumulatedScrollY: CGFloat = 0
        private var lastPointerMoveTime: CFTimeInterval = 0
        private var lastSentPointer: (x: UInt16, y: UInt16)?
        private var isLongPressDragging: Bool = false
        private var longPressLastLocation: CGPoint?

        private static let minMoveInterval: CFTimeInterval = 1.0 / 60.0
        private static let scrollStepThreshold: CGFloat = 24.0
        private static let edgeAutoPanMargin: CGFloat = 44.0

        init(parent: VNCCanvasView) {
            self.parent = parent
            self.lastFitTrigger = parent.fitToScreenTrigger
        }

        private var isTrackpadActive: Bool {
            parent.interactionMode == .trackpad && !parent.viewOnly
        }

        func syncInteractionMode(on scrollView: VNCScrollContainerView) {
            if parent.viewOnly {
                // View-Only: let UIScrollView handle 1- or 2-finger panning directly.
                scrollView.panGestureRecognizer.isEnabled = true
                scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
                scrollView.panGestureRecognizer.maximumNumberOfTouches = 2
                trackpadPanGesture?.isEnabled = false
                twoFingerPanGesture?.isEnabled = false
            } else if isTrackpadActive {
                // Interactive Trackpad: 1-finger drag moves remote cursor, 2-finger pan scrolls remote machine,
                // pinch zoom remains active on scrollView, and edge auto-pan follows the cursor when zoomed.
                scrollView.panGestureRecognizer.isEnabled = false
                trackpadPanGesture?.isEnabled = true
                twoFingerPanGesture?.isEnabled = true
            } else {
                // Interactive Direct Touch: 1-finger pans zoomed viewport; 2-finger pan scrolls remote machine.
                scrollView.panGestureRecognizer.isEnabled = true
                scrollView.panGestureRecognizer.minimumNumberOfTouches = 1
                scrollView.panGestureRecognizer.maximumNumberOfTouches = 1
                trackpadPanGesture?.isEnabled = false
                twoFingerPanGesture?.isEnabled = true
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
            if gestureRecognizer === twoFingerPanGesture {
                return !parent.viewOnly
            }
            return true
        }

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Allow pinch zoom to coexist gracefully with 2-finger remote scroll pan.
            if gestureRecognizer === twoFingerPanGesture || otherGestureRecognizer === twoFingerPanGesture {
                return otherGestureRecognizer is UIPinchGestureRecognizer || gestureRecognizer is UIPinchGestureRecognizer
            }
            return false
        }

        // MARK: - Gesture Actions

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            showRipple(for: gesture, coords: coords, style: .primary)
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            showRipple(for: gesture, coords: coords, style: .primary)
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = pointerLocation(for: gesture) else { return }
            AppHaptics.impact(.light)
            showRipple(for: gesture, coords: coords, style: .secondary)
            parent.onPointer(coords.x, coords.y, 4)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleSecondaryClick(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = mappedLocation(for: gesture) ?? pointerLocation(for: gesture) else {
                return
            }
            cursorPosition = CGPoint(x: CGFloat(coords.x), y: CGFloat(coords.y))
            hasInitializedCursor = true
            AppHaptics.impact(.light)
            showRipple(for: gesture, coords: coords, style: .secondary)
            parent.onPointer(coords.x, coords.y, 4)
            parent.onPointer(coords.x, coords.y, 0)
            lastSentPointer = coords
        }

        @objc func handleHover(_ gesture: UIHoverGestureRecognizer) {
            guard !parent.viewOnly else { return }
            switch gesture.state {
            case .began, .changed:
                guard let coords = mappedLocation(for: gesture) else { return }
                cursorPosition = CGPoint(x: CGFloat(coords.x), y: CGFloat(coords.y))
                hasInitializedCursor = true
                sendPointerMove(coords, buttonMask: 0, force: gesture.state == .began)
            default:
                break
            }
        }

        @objc func handleTwoFingerDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard let scrollView else { return }
            AppHaptics.impact(.light)
            scrollView.fitToScreen(animated: true)
            parent.onGestureAction(.fitDisplay)
        }

        @objc func handleThreeFingerTap(_ gesture: UITapGestureRecognizer) {
            AppHaptics.impact(.light)
            parent.onGestureAction(.toggleKeyboard)
        }

        @objc func handleThreeFingerSwipe(_ gesture: UISwipeGestureRecognizer) {
            AppHaptics.impact(.light)
            switch gesture.direction {
            case .left:
                parent.onGestureAction(.switchSpaceLeft)
            case .right:
                parent.onGestureAction(.switchSpaceRight)
            case .up:
                parent.onGestureAction(.missionControl)
            case .down:
                parent.onGestureAction(.toggleFullscreen)
            default:
                break
            }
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
                let velocity = gesture.velocity(in: scrollView)
                let speed = hypot(velocity.x, velocity.y)
                gesture.setTranslation(.zero, in: scrollView)
                applyTrackpadDelta(delta, speed: speed, imageSize: imageSize, scrollView: scrollView, buttonMask: 0)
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
            // Suppress scroll-wheel events while actively pinch-zooming.
            let pinchScale = scrollView.pinchGestureRecognizer?.scale ?? 1.0
            if scrollView.isZooming || abs(pinchScale - 1.0) > 0.08 {
                accumulatedScrollX = 0
                accumulatedScrollY = 0
                return
            }
            guard let coords = pointerLocation(for: gesture) else { return }

            switch gesture.state {
            case .began:
                accumulatedScrollX = 0
                accumulatedScrollY = 0
            case .changed:
                let translation = gesture.translation(in: scrollView)
                accumulatedScrollX += translation.x
                accumulatedScrollY += translation.y
                gesture.setTranslation(.zero, in: scrollView)

                let result = VNCScrollMapper.scrollSteps(
                    accumulatedX: accumulatedScrollX,
                    accumulatedY: accumulatedScrollY,
                    stepThreshold: Self.scrollStepThreshold
                )
                accumulatedScrollX = result.remainingX
                accumulatedScrollY = result.remainingY

                for buttonMask in result.buttonMasks {
                    parent.onPointer(coords.x, coords.y, buttonMask)
                    parent.onPointer(coords.x, coords.y, 0)
                }
            default:
                accumulatedScrollX = 0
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
                    applyTrackpadDelta(delta, speed: 240, imageSize: imageSize, scrollView: scrollView, buttonMask: 1)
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

        // MARK: - Visual Feedback & Trackpad Helpers

        private func showRipple(
            for gesture: UIGestureRecognizer,
            coords: (x: UInt16, y: UInt16),
            style: VNCTapRippleView.Style
        ) {
            guard let scrollView, let image = parent.image else { return }
            let imageSize = CGSize(width: image.width, height: image.height)
            let pointInImage: CGPoint
            if isTrackpadActive,
               let vp = VNCTrackpadMapper.viewPoint(
                   for: CGPoint(x: CGFloat(coords.x), y: CGFloat(coords.y)),
                   in: scrollView.imageView.bounds.size,
                   imageSize: imageSize
               ) {
                pointInImage = vp
            } else {
                pointInImage = gesture.location(in: scrollView.imageView)
            }
            scrollView.showTapRipple(at: pointInImage, style: style)
        }

        private func applyTrackpadDelta(
            _ delta: CGPoint,
            speed: CGFloat,
            imageSize: CGSize,
            scrollView: VNCScrollContainerView,
            buttonMask: UInt8
        ) {
            let sensitivity = trackpadSensitivity(for: imageSize, speed: speed, in: scrollView)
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

        private func trackpadSensitivity(
            for imageSize: CGSize,
            speed: CGFloat,
            in scrollView: VNCScrollContainerView
        ) -> CGFloat {
            let contentRect = VNCCoordinateMapper.contentRect(
                for: imageSize,
                in: scrollView.imageView.bounds.size
            )
            let gain = VNCTrackpadMapper.velocityGain(for: speed)
            guard contentRect.width > 0 else { return gain }
            let pixelsPerPoint = imageSize.width / max(1, contentRect.width * scrollView.zoomScale)
            return pixelsPerPoint * gain
        }

        private func autoPanIfNeeded(for imageSize: CGSize, in scrollView: VNCScrollContainerView) {
            guard scrollView.contentSize.width > scrollView.bounds.width + 1
                    || scrollView.contentSize.height > scrollView.bounds.height + 1 else {
                return
            }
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

/// Subtle expanding ripple visual feedback for 1-finger left clicks (amber) and 2-finger right clicks (mint/blue).
final class VNCTapRippleView: UIView {
    enum Style {
        case primary
        case secondary

        var strokeColor: UIColor {
            switch self {
            case .primary: return UIColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 0.92)
            case .secondary: return UIColor(red: 0.30, green: 0.85, blue: 0.80, alpha: 0.92)
            }
        }

        var fillColor: UIColor {
            switch self {
            case .primary: return UIColor(red: 1.0, green: 0.72, blue: 0.2, alpha: 0.20)
            case .secondary: return UIColor(red: 0.30, green: 0.85, blue: 0.80, alpha: 0.20)
            }
        }
    }

    init(center: CGPoint, style: Style, inverseZoomScale: CGFloat) {
        let size: CGFloat = 34
        super.init(frame: CGRect(x: 0, y: 0, width: size, height: size))
        self.center = center
        isUserInteractionEnabled = false
        backgroundColor = style.fillColor
        layer.cornerRadius = size * 0.5
        layer.borderWidth = 1.75
        layer.borderColor = style.strokeColor.cgColor

        let startScale = max(0.05, 0.35 * inverseZoomScale)
        let endScale = max(0.15, 1.35 * inverseZoomScale)
        transform = CGAffineTransform(scaleX: startScale, y: startScale)
        alpha = 0.95

        UIView.animate(
            withDuration: 0.28,
            delay: 0,
            options: [.curveEaseOut, .allowUserInteraction],
            animations: {
                self.transform = CGAffineTransform(scaleX: endScale, y: endScale)
                self.alpha = 0
            },
            completion: { _ in
                self.removeFromSuperview()
            }
        )
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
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

/// Custom `UIScrollView` hosting the VNC framebuffer `UIImageView` sized directly to the exact aspect-matched display rect.
final class VNCScrollContainerView: UIScrollView {
    let imageView: UIImageView = {
        let view = UIImageView()
        view.contentMode = .scaleToFill
        view.backgroundColor = .clear
        view.layer.magnificationFilter = .linear
        view.layer.minificationFilter = .linear
        view.isUserInteractionEnabled = true
        return view
    }()

    private let cursorIndicator = VNCCursorIndicatorView()
    private var lastBoundsSize: CGSize = .zero
    private var currentImageSize: CGSize = .zero
    private(set) var scaleMode: VNCDisplayScaleMode = .fit
    var onLayoutChanged: (() -> Void)?

    private var effectiveScreenScale: CGFloat {
        if let scale = window?.screen.scale, scale > 0 { return scale }
        if traitCollection.displayScale > 0 { return traitCollection.displayScale }
        return 2.0
    }

    override init(frame: CGRect) {
        super.init(frame: frame)
        panGestureRecognizer.allowedScrollTypesMask = .all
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
            if abs(zoomScale - 1.0) < 0.01 || imageView.frame.isEmpty {
                applyDisplayLayout(resetZoom: false, centerOffset: true)
            } else {
                updateZoomLimits()
            }
        }
        centerImageIfNeeded()
        onLayoutChanged?()
    }

    func updateScaleMode(_ mode: VNCDisplayScaleMode) {
        guard mode != scaleMode else { return }
        scaleMode = mode
        applyDisplayLayout(resetZoom: true, centerOffset: true)
    }

    func updateFramebuffer(_ cgImage: CGImage) {
        let newSize = CGSize(width: cgImage.width, height: cgImage.height)
        let dimensionsChanged = newSize != currentImageSize
        currentImageSize = newSize
        imageView.image = UIImage(cgImage: cgImage)

        if dimensionsChanged || imageView.frame.isEmpty {
            applyDisplayLayout(resetZoom: dimensionsChanged, centerOffset: dimensionsChanged)
        }
    }

    func clearFramebuffer() {
        imageView.image = nil
        currentImageSize = .zero
        cursorIndicator.isHidden = true
    }

    func showTapRipple(at viewPoint: CGPoint, style: VNCTapRippleView.Style) {
        let invScale = 1.0 / max(zoomScale, 0.01)
        let ripple = VNCTapRippleView(center: viewPoint, style: style, inverseZoomScale: invScale)
        imageView.addSubview(ripple)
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
        applyDisplayLayout(resetZoom: false, centerOffset: true)
    }

    private func updateZoomLimits() {
        guard bounds.width > 0, bounds.height > 0, currentImageSize.width > 0, currentImageSize.height > 0 else {
            maximumZoomScale = 5.0
            return
        }
        maximumZoomScale = VNCCoordinateMapper.maximumZoomScale(
            for: currentImageSize,
            in: bounds.size,
            screenScale: effectiveScreenScale
        )
    }

    private func applyDisplayLayout(resetZoom: Bool, centerOffset: Bool) {
        guard bounds.width > 0, bounds.height > 0 else { return }

        if resetZoom && abs(zoomScale - 1.0) > 0.001 {
            zoomScale = 1.0
        }

        updateZoomLimits()

        let targetSize: CGSize
        if currentImageSize.width > 0, currentImageSize.height > 0 {
            let rect = VNCCoordinateMapper.displayRect(
                for: currentImageSize,
                in: bounds.size,
                mode: scaleMode,
                screenScale: effectiveScreenScale
            )
            targetSize = rect.size
        } else {
            targetSize = bounds.size
        }

        // Size imageView directly to the exact display rect (no black letterbox padding inside imageView).
        imageView.transform = .identity
        imageView.frame = CGRect(origin: .zero, size: targetSize)
        contentSize = targetSize
        centerImageIfNeeded()

        if centerOffset {
            let offsetX = max(0, (contentSize.width - bounds.width) * 0.5)
            let offsetY = max(0, (contentSize.height - bounds.height) * 0.5)
            setContentOffset(CGPoint(x: offsetX, y: offsetY), animated: false)
        }
        onLayoutChanged?()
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
