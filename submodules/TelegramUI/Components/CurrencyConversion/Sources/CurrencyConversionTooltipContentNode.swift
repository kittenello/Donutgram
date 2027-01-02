import Foundation
import UIKit
import AsyncDisplayKit
import Display

public final class CurrencyConversionTooltipContentNode: ASDisplayNode, TooltipControllerCustomContentNode {
    private let value: Double
    private let currency: String
    private let valueFont: UIFont
    private let valueNode: ImmediateTextNode
    private let sourceNode: ImmediateTextNode
    private var animator: DisplayLinkAnimator?

    public init(value: Double, currency: String, source: String, baseFontSize: CGFloat) {
        self.value = value
        self.currency = currency
        self.valueFont = Font.with(size: floor(baseFontSize * 20.0 / 17.0), weight: .semibold, traits: .monospacedNumbers)

        self.valueNode = ImmediateTextNode()
        self.valueNode.displaysAsynchronously = false
        self.valueNode.isUserInteractionEnabled = false
        self.valueNode.textAlignment = .center

        self.sourceNode = ImmediateTextNode()
        self.sourceNode.displaysAsynchronously = false
        self.sourceNode.isUserInteractionEnabled = false
        self.sourceNode.attributedText = NSAttributedString(string: source, font: Font.regular(floor(baseFontSize * 13.0 / 17.0)), textColor: UIColor(white: 1.0, alpha: 0.6))

        super.init()

        self.setValueText(self.value)
        self.addSubnode(self.valueNode)
        self.addSubnode(self.sourceNode)
    }

    deinit {
        self.animator?.invalidate()
    }

    private func setValueText(_ value: Double) {
        self.valueNode.attributedText = NSAttributedString(string: "≈ " + CurrencyConversion.format(value, currency: self.currency), font: self.valueFont, textColor: .white)
    }

    public func updateLayout(size: CGSize) -> CGSize {
        let arrowInset: CGFloat = 9.0
        let sideInset: CGFloat = 16.0
        let maxWidth = size.width - 40.0 - sideInset * 2.0

        let valueSize = self.valueNode.updateLayout(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        let sourceSize = self.sourceNode.updateLayout(CGSize(width: maxWidth, height: .greatestFiniteMagnitude))
        let contentWidth = max(valueSize.width, sourceSize.width)
        let width = ceil(contentWidth + sideInset * 2.0)

        let valueFrame = CGRect(origin: CGPoint(x: floor((width - valueSize.width) * 0.5), y: arrowInset + 9.0), size: valueSize)
        self.valueNode.frame = valueFrame
        self.sourceNode.frame = CGRect(origin: CGPoint(x: floor((width - sourceSize.width) * 0.5), y: valueFrame.maxY + 1.0), size: sourceSize)

        return CGSize(width: width, height: ceil(self.sourceNode.frame.maxY + 9.0 + arrowInset))
    }

    public func animateIn() {
        let frame = self.valueNode.frame
        self.animator?.invalidate()
        self.animator = DisplayLinkAnimator(duration: 0.55, from: 0.0, to: 1.0, update: { [weak self] t in
            guard let self else {
                return
            }
            let eased = 1.0 - pow(1.0 - t, 3.0)
            self.setValueText(self.value * Double(eased))
            let size = self.valueNode.updateLayout(CGSize(width: 1000.0, height: 100.0))
            self.valueNode.frame = CGRect(origin: CGPoint(x: frame.midX - size.width * 0.5, y: frame.minY), size: size)
        }, completion: { [weak self] in
            guard let self else {
                return
            }
            self.setValueText(self.value)
            let size = self.valueNode.updateLayout(CGSize(width: 1000.0, height: 100.0))
            self.valueNode.frame = CGRect(origin: CGPoint(x: frame.midX - size.width * 0.5, y: frame.minY), size: size)
            self.animator = nil
        })
        self.sourceNode.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.3, delay: 0.1)
        self.sourceNode.layer.animatePosition(from: CGPoint(x: 0.0, y: 4.0), to: CGPoint(), duration: 0.4, delay: 0.1, timingFunction: kCAMediaTimingFunctionSpring, additive: true)
    }
}

public enum CurrencyConversionTooltip {
    public static weak var current: TooltipController?
}
