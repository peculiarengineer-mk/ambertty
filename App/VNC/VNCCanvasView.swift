import CoreGraphics
import SwiftUI
import UIKit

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

/// 60fps zoomable/pannable VNC framebuffer canvas with touch-to-pointer gesture translation.
struct VNCCanvasView: UIViewRepresentable {
    let image: CGImage?
    let viewOnly: Bool
    let fitToScreenTrigger: Int
    let onPointer: (UInt16, UInt16, UInt8) -> Void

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
        // 1-finger pan scrolls zoomed viewport; 2-finger pan sends remote scroll wheel.
        scrollView.panGestureRecognizer.maximumNumberOfTouches = 1

        let coordinator = context.coordinator
        coordinator.scrollView = scrollView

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

        let twoFingerPan = UIPanGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleTwoFingerPan(_:)))
        twoFingerPan.minimumNumberOfTouches = 2
        twoFingerPan.maximumNumberOfTouches = 2
        twoFingerPan.delegate = coordinator

        let longPress = UILongPressGestureRecognizer(target: coordinator, action: #selector(Coordinator.handleLongPressDrag(_:)))
        longPress.minimumPressDuration = 0.3
        longPress.allowableMovement = 18

        scrollView.addGestureRecognizer(singleTap)
        scrollView.addGestureRecognizer(doubleTap)
        scrollView.addGestureRecognizer(twoFingerTap)
        scrollView.addGestureRecognizer(twoFingerPan)
        scrollView.addGestureRecognizer(longPress)

        return scrollView
    }

    func updateUIView(_ scrollView: VNCScrollContainerView, context: Context) {
        context.coordinator.parent = self

        if let image {
            scrollView.updateFramebuffer(image)
        } else {
            scrollView.clearFramebuffer()
        }

        if context.coordinator.lastFitTrigger != fitToScreenTrigger {
            context.coordinator.lastFitTrigger = fitToScreenTrigger
            scrollView.fitToScreen(animated: true)
        }
    }

    final class Coordinator: NSObject, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var parent: VNCCanvasView
        weak var scrollView: VNCScrollContainerView?
        var lastFitTrigger: Int = 0
        private var accumulatedScrollY: CGFloat = 0

        init(parent: VNCCanvasView) {
            self.parent = parent
            self.lastFitTrigger = parent.fitToScreenTrigger
        }

        // MARK: - UIScrollViewDelegate

        func viewForZooming(in scrollView: UIScrollView) -> UIView? {
            (scrollView as? VNCScrollContainerView)?.imageView
        }

        func scrollViewDidZoom(_ scrollView: UIScrollView) {
            (scrollView as? VNCScrollContainerView)?.centerImageIfNeeded()
        }

        // MARK: - UIGestureRecognizerDelegate

        func gestureRecognizer(
            _ gestureRecognizer: UIGestureRecognizer,
            shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer
        ) -> Bool {
            // Allow pinch zoom to coexist gracefully with 2-finger scroll pan if needed.
            otherGestureRecognizer is UIPinchGestureRecognizer
        }

        // MARK: - Gesture Actions

        @objc func handleSingleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = mappedLocation(for: gesture) else { return }
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
        }

        @objc func handleDoubleTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = mappedLocation(for: gesture) else { return }
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
            parent.onPointer(coords.x, coords.y, 1)
            parent.onPointer(coords.x, coords.y, 0)
        }

        @objc func handleTwoFingerTap(_ gesture: UITapGestureRecognizer) {
            guard !parent.viewOnly, let coords = mappedLocation(for: gesture) else { return }
            AppHaptics.impact(.light)
            parent.onPointer(coords.x, coords.y, 4)
            parent.onPointer(coords.x, coords.y, 0)
        }

        @objc func handleTwoFingerPan(_ gesture: UIPanGestureRecognizer) {
            guard !parent.viewOnly, let scrollView, let coords = mappedLocation(for: gesture) else { return }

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
            guard !parent.viewOnly, let coords = mappedLocation(for: gesture) else { return }

            switch gesture.state {
            case .began:
                AppHaptics.impact(.medium)
                parent.onPointer(coords.x, coords.y, 1)
            case .changed:
                parent.onPointer(coords.x, coords.y, 1)
            case .ended, .cancelled, .failed:
                parent.onPointer(coords.x, coords.y, 0)
            default:
                break
            }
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

    private var lastBoundsSize: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        addSubview(imageView)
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
