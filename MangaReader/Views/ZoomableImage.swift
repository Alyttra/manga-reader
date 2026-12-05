import SwiftUI
import UIKit

/// A page image with pinch zoom, double-tap zoom, and the chosen fit mode.
struct ZoomableImage: UIViewRepresentable {
    let image: UIImage
    let fit: FitMode

    func makeUIView(context: Context) -> ZoomScrollView {
        let v = ZoomScrollView()
        v.display(image, fit: fit)
        return v
    }

    func updateUIView(_ view: ZoomScrollView, context: Context) {
        view.display(image, fit: fit)
    }
}

final class ZoomScrollView: UIScrollView, UIScrollViewDelegate {
    private let imageView = UIImageView()
    private var fit: FitMode = .screen
    private var configuredFor: CGSize = .zero

    override init(frame: CGRect) {
        super.init(frame: frame)
        delegate = self
        showsVerticalScrollIndicator = false
        showsHorizontalScrollIndicator = false
        contentInsetAdjustmentBehavior = .never
        decelerationRate = .fast
        bouncesZoom = true
        backgroundColor = .clear
        imageView.contentMode = .scaleAspectFit
        addSubview(imageView)
        let doubleTap = UITapGestureRecognizer(target: self, action: #selector(handleDoubleTap(_:)))
        doubleTap.numberOfTapsRequired = 2
        addGestureRecognizer(doubleTap)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not used") }

    func display(_ image: UIImage, fit: FitMode) {
        guard imageView.image !== image || self.fit != fit else { return }
        self.fit = fit
        zoomScale = 1
        imageView.image = image
        imageView.frame = CGRect(origin: .zero, size: image.size)
        contentSize = image.size
        configuredFor = .zero
        setNeedsLayout()
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        if bounds.size != configuredFor, bounds.width > 0, bounds.height > 0 {
            configuredFor = bounds.size
            configureScale()
        }
        centerContent()
    }

    private func fitScale() -> CGFloat {
        guard let size = imageView.image?.size, size.width > 0, size.height > 0 else { return 1 }
        let sw = bounds.width / size.width
        let sh = bounds.height / size.height
        switch fit {
        case .screen: return min(sw, sh)
        case .width: return sw
        case .height: return sh
        case .original: return min(1, sw)
        }
    }

    private func configureScale() {
        let s = fitScale()
        minimumZoomScale = s
        maximumZoomScale = max(s * 5, 3)
        zoomScale = s
        contentOffset = .zero
    }

    private func centerContent() {
        let dx = max((bounds.width - contentSize.width) / 2, 0)
        let dy = max((bounds.height - contentSize.height) / 2, 0)
        imageView.center = CGPoint(x: contentSize.width / 2 + dx, y: contentSize.height / 2 + dy)
    }

    func viewForZooming(in scrollView: UIScrollView) -> UIView? { imageView }

    func scrollViewDidZoom(_ scrollView: UIScrollView) { centerContent() }

    @objc private func handleDoubleTap(_ g: UITapGestureRecognizer) {
        if zoomScale > minimumZoomScale * 1.05 {
            setZoomScale(minimumZoomScale, animated: true)
        } else {
            let target = min(maximumZoomScale, minimumZoomScale * 2.5)
            let p = g.location(in: imageView)
            let w = bounds.width / target, h = bounds.height / target
            zoom(to: CGRect(x: p.x - w / 2, y: p.y - h / 2, width: w, height: h), animated: true)
        }
    }
}
