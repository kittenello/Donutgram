import UIKit

@MainActor
public enum DGDialMotion {
    public static let springCurve = UICubicTimingParameters(controlPoint1: CGPoint(x: 0.38, y: 0.70),
                                                            controlPoint2: CGPoint(x: 0.125, y: 1.0))

    public static func spring(_ duration: TimeInterval, delay: TimeInterval = 0, _ animations: @escaping () -> Void,
                              completion: ((Bool) -> Void)? = nil) {
        let animator = UIViewPropertyAnimator(duration: duration, timingParameters: springCurve)
        animator.addAnimations(animations)
        if let completion { animator.addCompletion { completion($0 == .end) } }
        animator.startAnimation(afterDelay: delay)
    }
}
