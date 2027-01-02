import DGSimpleSettings
import Foundation
import UIKit
import Display

enum ConceptsPinchKind: String {
    case emoji
    case stickers
    case gif
}

struct ConceptsPinchLevel {
    static func levels(_ kind: ConceptsPinchKind) -> [Int] {
        switch kind {
        case .emoji:
            return [3, 5, 8, 12]
        case .stickers:
            return [1, 3, 5, 6, 8]
        case .gif:
            return [1, 2, 3, 4, 5, 7]
        }
    }

    static func initial(_ kind: ConceptsPinchKind) -> Int {
        switch kind {
        case .emoji:
            return 8
        case .stickers:
            return 5
        case .gif:
            return 3
        }
    }

    static let levelScale: Double = 1.4

    static func target(_ kind: ConceptsPinchKind, _ columns: Int, _ scale: CGFloat) -> Int {
        let values = self.levels(kind)
        let index = values.firstIndex(of: columns) ?? 0
        return values[max(0, min(values.count - 1, index + (scale > 1.0 ? -1 : 1)))]
    }

    static func commit(_ progress: CGFloat, cancelled: Bool) -> Bool {
        return !cancelled && progress >= 0.3
    }
}

final class ConceptsPinchRecognizer: UIPinchGestureRecognizer {
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if self.numberOfTouches >= 2 {
            var ancestor: UIView? = self.view
            while let view = ancestor {
                for recognizer in view.gestureRecognizers ?? [] {
                    if let context = recognizer as? ContextGesture {
                        context.cancel()
                    }
                }
                ancestor = view.superview
            }
        }
    }
}

final class ConceptsMediaPinch: NSObject, UIGestureRecognizerDelegate {
    struct Tile {
        let frame: CGRect
        let image: UIImage
    }

    static var enabled: Bool { DGSimpleSettings.shared.mediaPinch }

    static func saved(_ kind: ConceptsPinchKind) -> Int {
        let value = UserDefaults.standard.integer(forKey: "ConceptsPinchColumns." + kind.rawValue)
        return ConceptsPinchLevel.levels(kind).contains(value) ? value : ConceptsPinchLevel.initial(kind)
    }

    static func tile(layer: CALayer, in scroll: UIView, host: UIView, frozenImage: UIImage? = nil, frameOnly: Bool = false) -> Tile? {
        guard layer.bounds.width > 0.0, layer.bounds.height > 0.0 else {
            return nil
        }
        let frame = scroll.convert(layer.frame, to: host)
        if frameOnly {
            return Tile(frame: frame, image: UIImage())
        }
        if frozenImage == nil, layer.sublayers?.isEmpty != false, layer.opacity == 1.0,
            layer.cornerRadius == 0.0, layer.borderWidth == 0.0,
            let image = self.currentFrame(of: layer), abs(image.size.width / image.size.height - layer.bounds.width / layer.bounds.height) < 0.02 {
            return Tile(frame: frame, image: image)
        }
        let format = UIGraphicsImageRendererFormat()
        format.scale = UIScreen.main.scale
        let image = UIGraphicsImageRenderer(size: layer.bounds.size, format: format).image { context in
            if let frozenImage {
                let size = frozenImage.size.aspectFilled(layer.bounds.size)
                frozenImage.draw(in: CGRect(x: (layer.bounds.width - size.width) / 2.0, y: (layer.bounds.height - size.height) / 2.0, width: size.width, height: size.height))
            } else {
                context.cgContext.translateBy(x: -layer.bounds.minX, y: -layer.bounds.minY)
                layer.render(in: context.cgContext)
            }
        }
        return Tile(frame: frame, image: image)
    }

    static func currentFrame(of layer: CALayer) -> UIImage? {
        guard let contents = layer.contents, CFGetTypeID(contents as CFTypeRef) == CGImage.typeID else {
            return nil
        }
        let decoded = contents as! CGImage
        let rect = layer.contentsRect
        let pixels = CGRect(x: rect.minX * CGFloat(decoded.width), y: rect.minY * CGFloat(decoded.height), width: rect.width * CGFloat(decoded.width), height: rect.height * CGFloat(decoded.height)).integral
        guard let image = decoded.cropping(to: pixels) else {
            return nil
        }
        return UIImage(cgImage: image, scale: UIScreen.main.scale, orientation: .up)
    }

    weak var host: UIView?
    let kind: ConceptsPinchKind
    var columns: Int

    var count: () -> Int = { 0 }
    var capture: (Set<AnyHashable>) -> [AnyHashable: Tile] = { _ in [:] }
    var live: () -> [AnyHashable: UIImage] = { [:] }
    var relayout: (Int, CGPoint) -> Void = { _, _ in }
    var position: () -> CGPoint = { .zero }
    var restorePosition: (CGPoint) -> Void = { _ in }
    var hideContent: (Bool) -> Void = { _ in }
    var viewport: () -> CGRect = { .zero }

    private(set) var active = false
    private var settling = false
    private var oldColumns: Int
    private var targetColumns: Int
    private var progress: CGFloat = 0.0
    private var anchor = CGPoint.zero
    private var initialPosition = CGPoint.zero
    private var frozenImages: [AnyHashable: UIImage] = [:]
    private var oldTiles: [AnyHashable: Tile] = [:]
    private var newTiles: [AnyHashable: Tile] = [:]
    private var oldViews: [AnyHashable: UIImageView] = [:]
    private var newViews: [AnyHashable: UIImageView] = [:]

    private struct WholeGrids {
        let from: UIView
        let to: UIView
        let center: CGPoint
        let ratio: CGFloat
    }
    private var wholeGrids: WholeGrids?
    private var overlay: UIView?
    private var blocked: [UIGestureRecognizer] = []

    private lazy var gesture: UIPinchGestureRecognizer = {
        return ConceptsPinchRecognizer(target: self, action: #selector(self.pinch(_:)))
    }()

    init(host: UIView, kind: ConceptsPinchKind) {
        self.host = host
        self.kind = kind
        self.columns = ConceptsMediaPinch.saved(kind)
        self.oldColumns = self.columns
        self.targetColumns = self.columns
        super.init()
        self.gesture.delegate = self
        self.gesture.cancelsTouchesInView = true
        host.isMultipleTouchEnabled = true
        func enableMultiTouch(_ view: UIView) {
            if view is UIScrollView {
                view.isMultipleTouchEnabled = true
            }
            for child in view.subviews {
                enableMultiTouch(child)
            }
        }
        enableMultiTouch(host)
        host.addGestureRecognizer(self.gesture)
    }

    deinit {
        for recognizer in self.blocked {
            recognizer.isEnabled = true
        }
    }

    func detach() {
        self.host?.removeGestureRecognizer(self.gesture)
    }

    func gestureRecognizerShouldBegin(_ gestureRecognizer: UIGestureRecognizer) -> Bool {
        guard Self.enabled else { return false }
        guard let host = self.host else {
            return false
        }
        return !self.active && !self.settling && self.count() >= self.columns && self.viewport().contains(gestureRecognizer.location(in: host))
    }

    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        return true
    }

    private func begin(at point: CGPoint, continuing: Bool = false) {
        guard !self.active, !self.settling, let host = self.host, self.count() >= self.columns else {
            return
        }
        self.active = true
        self.oldColumns = self.columns
        func freezeScrolling(_ view: UIView) {
            if let scroll = view as? UIScrollView {
                scroll.setContentOffset(scroll.contentOffset, animated: false)
            }
            for child in view.subviews {
                freezeScrolling(child)
            }
        }
        freezeScrolling(host)
        self.initialPosition = self.position()
        self.targetColumns = self.columns
        self.progress = 0.0
        self.anchor = point
        if !continuing {
            self.frozenImages.removeAll()
        }
        let captured = self.capture(Set(self.frozenImages.keys))
        self.oldTiles = Dictionary(uniqueKeysWithValues: captured.map { key, tile in
            (key, Tile(frame: tile.frame, image: self.frozenImages[key] ?? tile.image))
        })
        for (key, tile) in self.oldTiles {
            self.frozenImages[key] = tile.image
        }
        func block(_ view: UIView) {
            for recognizer in view.gestureRecognizers ?? [] where recognizer !== self.gesture && recognizer.isEnabled {
                if recognizer is UIPanGestureRecognizer || recognizer is UILongPressGestureRecognizer || recognizer is UITapGestureRecognizer || recognizer is ContextGesture {
                    self.blocked.append(recognizer)
                    recognizer.isEnabled = false
                }
            }
        }
        var ancestor: UIView? = host
        while let view = ancestor {
            block(view)
            ancestor = view.superview
        }
        func blockDescendants(_ view: UIView) {
            for child in view.subviews {
                block(child)
                blockDescendants(child)
            }
        }
        blockDescendants(host)
    }

    private func prepare(_ target: Int) {
        guard let host = self.host else {
            return
        }
        self.targetColumns = target
        self.relayout(target, self.anchor)
        self.newTiles = self.capture(Set(self.oldTiles.keys))
        for (key, tile) in self.newTiles where self.oldTiles[key] == nil {
            self.frozenImages[key] = tile.image
        }
        self.oldViews.removeAll()
        self.newViews.removeAll()
        self.wholeGrids = nil
        self.overlay?.removeFromSuperview()
        let overlay = UIView(frame: self.viewport())
        overlay.clipsToBounds = true
        overlay.isUserInteractionEnabled = false
        self.overlay = overlay
        host.addSubview(overlay)
        func ordered(_ tiles: [AnyHashable: Tile]) -> [(key: AnyHashable, value: Tile)] {
            return tiles.sorted {
                if $0.value.frame.minY != $1.value.frame.minY {
                    return $0.value.frame.minY < $1.value.frame.minY
                }
                return $0.value.frame.minX < $1.value.frame.minX
            }
        }
        if self.kind == .gif {
            let origin = overlay.frame.origin
            func grid(_ tiles: [AnyHashable: Tile], old: Bool) -> UIView {
                let view = UIView(frame: overlay.bounds)
                for (key, tile) in ordered(tiles) {
                    let image = UIImageView(image: old ? tile.image : (self.frozenImages[key] ?? tile.image))
                    image.contentMode = .scaleAspectFill
                    image.clipsToBounds = true
                    image.frame = tile.frame.offsetBy(dx: -origin.x, dy: -origin.y)
                    view.addSubview(image)
                }
                overlay.addSubview(view)
                return view
            }
            let from = grid(self.oldTiles, old: true)
            let to = grid(self.newTiles, old: false)
            self.wholeGrids = WholeGrids(from: from, to: to, center: CGPoint(x: self.anchor.x - origin.x, y: self.anchor.y - origin.y), ratio: CGFloat(self.oldColumns) / CGFloat(self.targetColumns))
            self.hideContent(true)
            return
        }
        for (key, tile) in ordered(self.oldTiles) {
            let view = UIImageView(image: tile.image)
            view.contentMode = .scaleToFill
            view.clipsToBounds = true
            self.oldViews[key] = view
            overlay.addSubview(view)
        }
        for (key, tile) in ordered(self.newTiles) where self.oldTiles[key] == nil {
            let view = UIImageView(image: tile.image)
            view.contentMode = .scaleToFill
            view.clipsToBounds = true
            self.newViews[key] = view
            overlay.addSubview(view)
        }
        self.hideContent(true)
    }

    private func draw(_ value: CGFloat) {
        self.progress = value
        let origin = self.overlay?.frame.origin ?? .zero
        let ratio = CGFloat(self.oldColumns) / CGFloat(self.targetColumns)
        if let grids = self.wholeGrids {
            func place(_ view: UIView, scale: CGFloat) {
                let c = CGPoint(x: view.bounds.midX, y: view.bounds.midY)
                view.transform = CGAffineTransform(a: scale, b: 0.0, c: 0.0, d: scale, tx: (1.0 - scale) * (grids.center.x - c.x), ty: (1.0 - scale) * (grids.center.y - c.y))
            }
            place(grids.from, scale: 1.0 + (grids.ratio - 1.0) * value)
            place(grids.to, scale: 1.0 / grids.ratio + (1.0 - 1.0 / grids.ratio) * value)
            grids.to.alpha = value
            grids.from.alpha = 1.0 - max(0.0, value - 0.7) / 0.3
            return
        }
        func fallback(_ rect: CGRect, scale: CGFloat) -> CGRect {
            return CGRect(x: self.anchor.x + (rect.minX - self.anchor.x) * scale, y: self.anchor.y + (rect.minY - self.anchor.y) * scale, width: rect.width * scale, height: rect.height * scale)
        }
        func interpolate(_ a: CGRect, _ b: CGRect) -> CGRect {
            return CGRect(x: a.minX + (b.minX - a.minX) * value - origin.x, y: a.minY + (b.minY - a.minY) * value - origin.y, width: a.width + (b.width - a.width) * value, height: a.height + (b.height - a.height) * value)
        }
        let frames = self.live()
        if !frames.isEmpty {
            for (key, view) in self.oldViews {
                if let image = frames[key] {
                    view.image = image
                }
            }
            for (key, view) in self.newViews {
                if let image = frames[key] {
                    view.image = image
                }
            }
        }
        for (key, view) in self.oldViews {
            guard let old = self.oldTiles[key] else {
                continue
            }
            view.frame = interpolate(old.frame, self.newTiles[key]?.frame ?? fallback(old.frame, scale: ratio))
            view.alpha = self.newTiles[key] != nil ? 1.0 : (1.0 - value)
        }
        for (key, view) in self.newViews {
            guard let new = self.newTiles[key] else {
                continue
            }
            view.frame = interpolate(self.oldTiles[key]?.frame ?? fallback(new.frame, scale: 1.0 / ratio), new.frame)
            view.alpha = value
        }
    }

    private func change(scale: CGFloat) {
        guard self.active else {
            return
        }
        if abs(scale - 1.0) < 0.005 {
            self.draw(0.0)
            return
        }
        let target = ConceptsPinchLevel.target(self.kind, self.oldColumns, scale)
        if target == self.oldColumns {
            if self.overlay != nil {
                self.draw(0.0)
            }
            return
        }
        if target != self.targetColumns {
            if self.overlay != nil {
                self.hideContent(false)
                self.relayout(self.oldColumns, self.anchor)
                self.restorePosition(self.initialPosition)
            }
            self.prepare(target)
        }
        let span = (target < self.oldColumns ? 1.0 : -1.0) * Foundation.log(ConceptsPinchLevel.levelScale)
        self.draw(max(0.0, min(1.0, CGFloat(Foundation.log(Double(scale)) / span))))
    }

    private func finish(cancelled: Bool) {
        guard self.active else {
            return
        }
        let commit = ConceptsPinchLevel.commit(self.progress, cancelled: cancelled) && self.targetColumns != self.oldColumns
        let finalColumns = commit ? self.targetColumns : self.oldColumns
        self.settling = true
        let complete: (Bool) -> Void = { _ in
            self.columns = finalColumns
            if !commit {
                self.relayout(finalColumns, self.anchor)
                self.restorePosition(self.initialPosition)
            }
            self.hideContent(false)
            if commit, let overlay = self.overlay {
                UIView.animate(withDuration: 0.2, delay: 0.0, options: [.curveEaseInOut], animations: {
                    overlay.alpha = 0.0
                }, completion: { _ in
                    overlay.removeFromSuperview()
                })
            } else {
                self.overlay?.removeFromSuperview()
            }
            self.overlay = nil
            self.wholeGrids = nil
            self.oldViews.removeAll()
            self.newViews.removeAll()
            self.oldTiles.removeAll()
            self.newTiles.removeAll()
            self.active = false
            self.settling = false
            for recognizer in self.blocked {
                recognizer.isEnabled = true
            }
            self.blocked.removeAll()
            UserDefaults.standard.set(finalColumns, forKey: "ConceptsPinchColumns." + self.kind.rawValue)
        }
        if commit && self.progress >= 0.99 {
            self.draw(1.0)
            complete(true)
            return
        }
        UIView.animate(withDuration: 0.2, delay: 0.0, options: [.curveEaseInOut, .beginFromCurrentState], animations: {
            self.draw(commit ? 1.0 : 0.0)
        }, completion: complete)
    }

    @objc private func pinch(_ recognizer: UIPinchGestureRecognizer) {
        guard let host = self.host else {
            return
        }
        switch recognizer.state {
        case .began:
            self.begin(at: recognizer.location(in: host))
        case .changed:
            self.change(scale: recognizer.scale)
            if self.active && self.progress >= 0.99 && self.targetColumns != self.oldColumns {
                let levelScale = CGFloat(ConceptsPinchLevel.levelScale)
                let rest = recognizer.scale > 1.0 ? recognizer.scale / levelScale : recognizer.scale * levelScale
                self.finish(cancelled: false)
                self.begin(at: self.anchor, continuing: true)
                recognizer.scale = rest
                self.change(scale: rest)
            }
        case .ended:
            self.change(scale: recognizer.scale)
            self.finish(cancelled: false)
        case .cancelled, .failed:
            self.finish(cancelled: true)
        default:
            break
        }
    }
}
