import Foundation
import UIKit

public final class CurrencyAmountHighlightView: UIView {
    public let overlayView = UIView()
    public var glyphSnapshot: ((CGRect) -> UIImage?)?

    private let fillLayer = CAShapeLayer()
    private let revealMask = CALayer()
    private let shimmerContainer = CALayer()
    private let shimmerMask = CAShapeLayer()
    private var currentRects: [CGRect] = []
    private var currentColor: UIColor?

    override public init(frame: CGRect) {
        super.init(frame: frame)
        self.isUserInteractionEnabled = false
        self.overlayView.isUserInteractionEnabled = false
        self.layer.addSublayer(self.fillLayer)
        self.revealMask.backgroundColor = UIColor.black.cgColor
        self.shimmerContainer.mask = self.shimmerMask
        self.layer.addSublayer(self.shimmerContainer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    public func update(rects: [CGRect], color: UIColor, animationDelay: Double?) {
        let chips = rects
        if chips != self.currentRects || color != self.currentColor {
            self.currentRects = chips
            self.currentColor = color
            let path = UIBezierPath()
            for chip in chips {
                path.append(UIBezierPath(roundedRect: chip, cornerRadius: min(6.0, chip.height * 0.5)))
            }
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            self.fillLayer.frame = self.bounds
            self.fillLayer.path = path.cgPath
            self.fillLayer.fillColor = color.withAlphaComponent(0.16).cgColor
            self.shimmerContainer.frame = self.bounds
            self.shimmerMask.frame = self.bounds
            self.shimmerMask.path = path.cgPath
            CATransaction.commit()
        }
        if let animationDelay, let union = chips.first.map({ chips.dropFirst().reduce($0) { $0.union($1) } }) {
            self.playReveal(union: union, color: color, delay: animationDelay)
        }
    }

    private func playReveal(union: CGRect, color: UIColor, delay: Double) {
        self.revealMask.removeAllAnimations()
        self.revealMask.anchorPoint = CGPoint(x: 0.0, y: 0.5)
        self.revealMask.frame = union.insetBy(dx: -2.0, dy: -2.0)
        self.fillLayer.mask = self.revealMask
        let reveal = CABasicAnimation(keyPath: "bounds.size.width")
        reveal.fromValue = 0.0
        reveal.toValue = self.revealMask.bounds.width
        reveal.duration = 0.45
        reveal.beginTime = CACurrentMediaTime() + delay
        reveal.fillMode = .backwards
        reveal.timingFunction = CAMediaTimingFunction(name: .easeOut)
        reveal.isRemovedOnCompletion = true
        CATransaction.begin()
        CATransaction.setCompletionBlock({ [weak self] in
            if let self, self.fillLayer.mask === self.revealMask {
                self.fillLayer.mask = nil
            }
        })
        self.revealMask.add(reveal, forKey: "reveal")
        CATransaction.commit()

        let bandWidth = max(36.0, union.width * 0.6)
        let band = CAGradientLayer()
        band.startPoint = CGPoint(x: 0.0, y: 0.5)
        band.endPoint = CGPoint(x: 1.0, y: 0.5)
        band.colors = [color.withAlphaComponent(0.0).cgColor, color.withAlphaComponent(0.35).cgColor, color.withAlphaComponent(0.0).cgColor]
        band.frame = CGRect(x: union.minX - bandWidth, y: union.minY - 2.0, width: bandWidth, height: union.height + 4.0)
        self.shimmerContainer.addSublayer(band)
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = union.minX - bandWidth * 0.5
        move.toValue = union.maxX + bandWidth * 0.5
        move.duration = 0.85
        move.beginTime = CACurrentMediaTime() + delay + 0.3
        move.fillMode = .backwards
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock({ [weak band] in
            band?.removeFromSuperlayer()
        })
        band.position = CGPoint(x: union.maxX + bandWidth * 0.5, y: band.position.y)
        band.add(move, forKey: "move")
        CATransaction.commit()

        DispatchQueue.main.asyncAfter(deadline: .now() + delay + 0.25, execute: { [weak self] in
            self?.playGlyphWave(union: union, color: color)
        })
    }

    private func playGlyphWave(union: CGRect, color: UIColor) {
        let rect = union.insetBy(dx: -1.0, dy: -1.0)
        guard let image = self.glyphSnapshot?(rect)?.cgImage else {
            return
        }
        let container = CALayer()
        container.frame = rect
        let mask = CALayer()
        mask.frame = container.bounds
        mask.contents = image
        container.mask = mask
        let waveWidth = max(30.0, rect.width * 0.55)
        let wave = CAGradientLayer()
        wave.startPoint = CGPoint(x: 0.0, y: 0.5)
        wave.endPoint = CGPoint(x: 1.0, y: 0.5)
        wave.colors = [color.withAlphaComponent(0.0).cgColor, color.cgColor, color.withAlphaComponent(0.0).cgColor]
        wave.frame = CGRect(x: -waveWidth, y: 0.0, width: waveWidth, height: rect.height)
        container.addSublayer(wave)
        self.overlayView.layer.addSublayer(container)
        let move = CABasicAnimation(keyPath: "position.x")
        move.fromValue = -waveWidth * 0.5
        move.toValue = rect.width + waveWidth * 0.5
        move.duration = 0.9
        move.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
        CATransaction.begin()
        CATransaction.setCompletionBlock({ [weak container] in
            container?.removeFromSuperlayer()
        })
        wave.position = CGPoint(x: rect.width + waveWidth * 0.5, y: wave.position.y)
        wave.add(move, forKey: "move")
        CATransaction.commit()
    }

    override public func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        self.fillLayer.frame = self.bounds
        self.shimmerContainer.frame = self.bounds
        self.shimmerMask.frame = self.bounds
        CATransaction.commit()
    }
}
