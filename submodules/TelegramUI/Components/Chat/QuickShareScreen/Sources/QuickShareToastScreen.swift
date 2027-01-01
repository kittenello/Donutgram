import Foundation
import UIKit
import AsyncDisplayKit
import Display
import SwiftSignalKit
import TelegramCore
import TelegramPresentationData
import ComponentFlow
import ComponentDisplayAdapters
import AppBundle
import ViewControllerComponent
import AccountContext
import MultilineTextComponent
import AvatarNode
import Markdown
import LottieComponent
import PlainButtonComponent

private final class QuickShareToastScreenComponent: Component {
    let context: AccountContext
    let peer: EnginePeer?
    let sourceFrame: CGRect
    let text: String?
    let thumbnail: UIImage?
    weak var anchorAbove: UIView?
    let action: (QuickShareToastScreen.Action) -> Void
    
    init(
        context: AccountContext,
        peer: EnginePeer?,
        sourceFrame: CGRect,
        text: String?,
        thumbnail: UIImage?,
        anchorAbove: UIView?,
        action: @escaping (QuickShareToastScreen.Action) -> Void
    ) {
        self.context = context
        self.peer = peer
        self.sourceFrame = sourceFrame
        self.text = text
        self.thumbnail = thumbnail
        self.anchorAbove = anchorAbove
        self.action = action
    }
    
    static func ==(lhs: QuickShareToastScreenComponent, rhs: QuickShareToastScreenComponent) -> Bool {
        if lhs.peer != rhs.peer {
            return false
        }
        if lhs.sourceFrame != rhs.sourceFrame || lhs.text != rhs.text || lhs.thumbnail !== rhs.thumbnail || lhs.anchorAbove !== rhs.anchorAbove {
            return false
        }
        return true
    }
    
    final class View: UIView {
        private let contentView: UIView
        private let backgroundView: BlurredBackgroundView
        
        private let avatarNode: AvatarNode
        private let thumbnailView = UIImageView()
        private var flyingThumbnail: UIImageView?
        private let animation = ComponentView<Empty>()
        
        private let content = ComponentView<Empty>()
        private let actionButton = ComponentView<Empty>()
        
        private var isUpdating: Bool = false
        private var component: QuickShareToastScreenComponent?
        private var environment: EnvironmentType?
        private weak var state: EmptyComponentState?
                
        private var doneTimer: Foundation.Timer?
                
        override init(frame: CGRect) {
            self.backgroundView = BlurredBackgroundView(color: .clear, enableBlur: true)
            self.contentView = UIView()
            self.contentView.isUserInteractionEnabled = false
            self.avatarNode = AvatarNode(font: avatarPlaceholderFont(size: 15.0))
                        
            super.init(frame: frame)
            
            self.addSubview(self.backgroundView)
            self.backgroundView.addSubview(self.contentView)
            self.contentView.addSubview(self.avatarNode.view)
            self.thumbnailView.contentMode = .scaleAspectFill
            self.thumbnailView.clipsToBounds = true
            self.avatarNode.view.addSubview(self.thumbnailView)
            
            self.backgroundView.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(self.tapGesture)))
        }
        
        required init?(coder: NSCoder) {
            preconditionFailure()
        }
        
        deinit {
            self.doneTimer?.invalidate()
        }
        
        override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
            if !self.backgroundView.frame.contains(point) {
                return nil
            }
            return super.hitTest(point, with: event)
        }
        
        @objc private func tapGesture() {
            guard let component = self.component else {
                return
            }
            component.action(.info)
            self.doneTimer?.invalidate()
            self.environment?.controller()?.dismiss()
        }
        
        func animateIn() {
            guard let component = self.component, let environment = self.environment else {
                return
            }
            if let text = component.text {
                UIAccessibility.post(notification: .announcement, argument: text)
            }
            if component.text != nil, UIAccessibility.isReduceMotionEnabled || component.thumbnail == nil {
                self.backgroundView.layer.animateAlpha(from: 0.0, to: 1.0, duration: 0.18)
                HapticFeedback().success()
                return
            }
            if let thumbnail = component.thumbnail {
                self.animateThumbnailIn(thumbnail, sourceFrame: component.sourceFrame)
                return
            }
            func generateAvatarParabollicMotionKeyframes(from sourcePoint: CGPoint, to targetPosition: CGPoint, elevation: CGFloat) -> [CGPoint] {
                return (0 ..< 10).map { index in
                    let t = CGFloat(index) / 9.0
                    return CGPoint(
                        x: sourcePoint.x + (targetPosition.x - sourcePoint.x) * t,
                        y: sourcePoint.y + (targetPosition.y - sourcePoint.y) * t - 4.0 * elevation * t * (1.0 - t)
                    )
                }
            }
            
            let playIconAnimation: (Double) -> Void = { duration in
                self.avatarNode.contentNode.alpha = 0.0
                self.avatarNode.contentNode.layer.animateAlpha(from: 1.0, to: 0.0, duration: duration)
                self.avatarNode.contentNode.layer.animateScale(from: 1.0, to: 0.01, duration: duration, removeOnCompletion: false)
                
                if let view = self.animation.view as? LottieComponent.View {
                    view.alpha = 1.0
                    view.playOnce()
                }
            }
            
            if component.text == nil, component.peer?.id == component.context.account.peerId {
                playIconAnimation(0.2)
            }
            
            let offset = self.bounds.height - environment.inputHeight - self.backgroundView.frame.minY
            self.backgroundView.layer.animatePosition(from: CGPoint(x: 0.0, y: offset), to: CGPoint(), duration: 0.35, delay: 0.0, timingFunction: kCAMediaTimingFunctionSpring, removeOnCompletion: false, additive: true, completion: { _ in
                if component.text != nil || component.peer?.id != component.context.account.peerId {
                    playIconAnimation(0.1)
                }
                HapticFeedback().success()
            })
            
            if let component = self.component {
                let fromPoint = self.avatarNode.view.convert(component.sourceFrame.center, from: nil).offsetBy(dx: 0.0, dy: -offset)
                let positionValues = generateAvatarParabollicMotionKeyframes(from: fromPoint, to: .zero, elevation: 20.0)
                self.avatarNode.layer.animateKeyframes(values: positionValues.map { NSValue(cgPoint: $0) }, duration: 0.35, keyPath: "position", additive: true)
                let scale = component.text == nil ? component.sourceFrame.width / self.avatarNode.bounds.width : 0.95
                self.avatarNode.layer.animateScale(from: scale, to: 1.0, duration: 0.35)
            }
                        
            if !self.isUpdating {
                self.state?.updated(transition: .spring(duration: 0.5))
            }
        }

        private func animateThumbnailIn(_ image: UIImage, sourceFrame: CGRect) {
            let targetFrame = self.thumbnailView.convert(self.thumbnailView.bounds, to: self)
            let source = self.convert(sourceFrame.center, from: nil)
            let target = targetFrame.center
            let dx = target.x - source.x
            let dy = target.y - source.y
            let distance = hypot(dx, dy)
            let toastFadeDuration = 0.18
            guard distance > 1.0, targetFrame.width > 0.0 else {
                self.backgroundView.layer.animateAlpha(from: 0.0, to: 1.0, duration: toastFadeDuration)
                HapticFeedback().success()
                return
            }

            let thumbnail = UIImageView(image: image)
            thumbnail.frame = targetFrame
            thumbnail.contentMode = .scaleAspectFill
            thumbnail.clipsToBounds = true
            thumbnail.layer.cornerRadius = targetFrame.width * 0.5
            thumbnail.isUserInteractionEnabled = false
            self.addSubview(thumbnail)
            self.flyingThumbnail = thumbnail
            self.thumbnailView.alpha = 0.0

            let elevation = min(100.0, max(38.0, distance * 0.32))
            var bend: CGFloat
            if abs(dx) > distance * 0.25 {
                bend = dx > 0.0 ? 1.0 : -1.0
            } else {
                bend = (source.x + target.x) * 0.5 < self.bounds.midX ? 1.0 : -1.0
                if dy < 0.0 {
                    bend = -bend
                }
            }
            let flightDuration = 0.31
            let compressionDuration = 0.045
            let reboundDuration = 0.275
            let duration = flightDuration + compressionDuration + reboundDuration
            let startScale = min(2.2, max(1.0, sourceFrame.width / targetFrame.width))
            let flightSteps = 24
            let flightProgress = (0 ... flightSteps).map { Double($0) / Double(flightSteps) }
            let arcProgress = flightProgress.map { t in t + t * t * (1.0 - t) }
            var times = flightProgress.map { NSNumber(value: $0 * flightDuration / duration) }
            var positions = arcProgress.map { progress -> NSValue in
                let t = CGFloat(progress)
                let offset = 4.0 * elevation * bend * t * (1.0 - t) / distance
                return NSValue(cgPoint: CGPoint(x: source.x + dx * t + dy * offset, y: source.y + dy * t - dx * offset))
            }
            var scaleX = arcProgress.map { NSNumber(value: Double(1.0 + (startScale - 1.0) * CGFloat(pow(1.0 - $0, 1.5)))) }
            var scaleY = scaleX
            let compression: CGFloat = 1.5
            let rebound = targetFrame.height * 0.6
            for step in 1 ... 4 {
                let t = Double(step) / 4.0
                let squash = (1.0 - cos(.pi * t)) * 0.5
                times.append(NSNumber(value: (flightDuration + compressionDuration * t) / duration))
                positions.append(NSValue(cgPoint: target.offsetBy(dx: 0.0, dy: compression * CGFloat(squash))))
                scaleX.append(NSNumber(value: 1.0 + 0.07 * squash))
                scaleY.append(NSNumber(value: 1.0 - 0.09 * squash))
            }
            for step in 1 ... 24 {
                let t = Double(step) / 24.0
                let lift = pow(sin(.pi * t), 2.0)
                let recovery = (1.0 + cos(.pi * min(1.0, 3.0 * t))) * 0.5
                let squash = recovery - 0.28 * lift
                times.append(NSNumber(value: (flightDuration + compressionDuration + reboundDuration * t) / duration))
                positions.append(NSValue(cgPoint: target.offsetBy(dx: 0.0, dy: compression * CGFloat(recovery) - rebound * CGFloat(lift))))
                scaleX.append(NSNumber(value: 1.0 + 0.07 * squash))
                scaleY.append(NSNumber(value: 1.0 - 0.09 * squash))
            }

            thumbnail.layer.animateKeyframes(values: scaleX, keyTimes: times, duration: duration, keyPath: "transform.scale.x")
            thumbnail.layer.animateKeyframes(values: scaleY, keyTimes: times, duration: duration, keyPath: "transform.scale.y")
            thumbnail.layer.animateKeyframes(values: positions, keyTimes: times, duration: duration, keyPath: "position", completion: { [weak self, weak thumbnail] _ in
                guard let self, let thumbnail, self.flyingThumbnail === thumbnail else {
                    return
                }
                self.flyingThumbnail = nil
                self.thumbnailView.alpha = 1.0
                thumbnail.removeFromSuperview()
            })
            self.backgroundView.layer.animateAlpha(from: 0.0, to: 1.0, duration: toastFadeDuration, delay: flightDuration - toastFadeDuration, completion: { [weak self] completed in
                if completed, self?.flyingThumbnail != nil {
                    HapticFeedback().success()
                }
            })
        }
        
        func animateOut(completion: @escaping () -> Void) {
            let opacity = self.flyingThumbnail == nil ? 1.0 : CGFloat(self.backgroundView.layer.presentation()?.opacity ?? 1.0)
            let flyingThumbnail = self.flyingThumbnail
            self.flyingThumbnail = nil
            flyingThumbnail?.removeFromSuperview()
            self.backgroundView.layer.animateAlpha(from: opacity, to: 0.0, duration: 0.25, timingFunction: CAMediaTimingFunctionName.easeOut.rawValue, removeOnCompletion: false, completion: { _ in
                completion()
            })
            if self.component?.text == nil || !UIAccessibility.isReduceMotionEnabled {
                self.backgroundView.layer.animateScale(from: 1.0, to: 0.96, duration: 0.5, timingFunction: kCAMediaTimingFunctionSpring, removeOnCompletion: false)
            }
        }
        
        func update(component: QuickShareToastScreenComponent, availableSize: CGSize, state: EmptyComponentState, environment: Environment<ViewControllerComponentContainer.Environment>, transition: ComponentTransition) -> CGSize {
            self.isUpdating = true
            defer {
                self.isUpdating = false
            }
            
            let environment = environment[ViewControllerComponentContainer.Environment.self].value
            
            if self.component == nil {
                self.doneTimer = Foundation.Timer.scheduledTimer(withTimeInterval: 3.0, repeats: false, block: { [weak self] _ in
                    guard let self, let controller = self.environment?.controller() as? QuickShareToastScreen else {
                        return
                    }
                    controller.dismissWithCommitAction()
                })
            }
            
            self.component = component
            self.environment = environment
            self.state = state
            
            let contentInsets = UIEdgeInsets(top: 10.0, left: 12.0, bottom: 10.0, right: 10.0)
            
            let tabBarHeight = 49.0 + max(environment.safeInsets.bottom, environment.inputHeight)
            
            let containerInsets = UIEdgeInsets(
                top: environment.safeInsets.top,
                left: environment.safeInsets.left + 12.0,
                bottom: tabBarHeight + 3.0,
                right: environment.safeInsets.right + 12.0
            )
            
            // Narrower on a regular-width layout, centred.
            let toastHorizontalFrame = toastFrame(CGRect(x: containerInsets.left, y: 0.0, width: availableSize.width - containerInsets.left - containerInsets.right, height: 0.0), metrics: environment.metrics)
            let availableContentSize = CGSize(width: toastHorizontalFrame.width, height: availableSize.height - containerInsets.top - containerInsets.bottom)
            
            let spacing: CGFloat = 8.0
            
            let iconSize = CGSize(width: 30.0, height: 30.0)
            
            var tooltipText: String
            var overrideImage: AvatarNodeImageOverride?
            var animationName: String = "anim_forward"
            let isForwardToOtherPeer = component.peer.map { $0.id != component.context.account.peerId } ?? false
            if let peer = component.peer, isForwardToOtherPeer {
                tooltipText = environment.strings.Conversation_ForwardTooltip_Chat_One(peer.compactDisplayTitle).string
            } else {
                tooltipText = environment.strings.Conversation_ForwardTooltip_SavedMessages_One
                overrideImage = .savedMessagesIcon
                animationName = "anim_savedmessages"
            }
            
            tooltipText = component.text ?? tooltipText
            let actionButtonSize = self.actionButton.update(
                transition: .immediate,
                component: AnyComponent(PlainButtonComponent(
                    content: AnyComponent(MultilineTextComponent(
                        text: .plain(NSAttributedString(string: isForwardToOtherPeer ? environment.strings.Undo_Undo : "", font: Font.regular(17.0), textColor: environment.theme.list.itemAccentColor.withMultiplied(hue: 0.933, saturation: 0.61, brightness: 1.0)))
                    )),
                    effectAlignment: .center,
                    contentInsets: UIEdgeInsets(top: -8.0, left: -8.0, bottom: -8.0, right: -8.0),
                    action: { [weak self] in
                        guard let self, let _ = self.component else {
                            return
                        }
                        self.doneTimer?.invalidate()
                        self.environment?.controller()?.dismiss()
                    },
                    animateAlpha: true,
                    animateScale: false,
                    animateContents: false
                )),
                environment: {},
                containerSize: CGSize(width: availableContentSize.width - contentInsets.left - contentInsets.right - spacing - iconSize.width, height: availableContentSize.height)
            )
            
            let contentSize = self.content.update(
                transition: transition,
                component: AnyComponent(MultilineTextComponent(
                    text: .markdown(
                        text: tooltipText,
                        attributes: MarkdownAttributes(
                            body: MarkdownAttributeSet(font: Font.regular(14.0), textColor: .white),
                            bold: MarkdownAttributeSet(font: Font.semibold(14.0), textColor: environment.theme.list.itemAccentColor.withMultiplied(hue: 0.933, saturation: 0.61, brightness: 1.0)),
                            link: MarkdownAttributeSet(font: Font.regular(14.0), textColor: .white),
                            linkAttribute: { _ in return nil })
                    ),
                    maximumNumberOfLines: 2
                )),
                environment: {},
                containerSize: CGSize(width: availableContentSize.width - contentInsets.left - contentInsets.right - spacing - iconSize.width - actionButtonSize.width - 16.0 - 8.0, height: availableContentSize.height)
            )
            
            var contentHeight: CGFloat = 0.0
            contentHeight += contentInsets.top + contentInsets.bottom + max(iconSize.height, contentSize.height)
                        
            let avatarFrame = CGRect(origin: CGPoint(x: contentInsets.left, y: floor((contentHeight - iconSize.height) * 0.5)), size: iconSize)
            self.avatarNode.setPeer(context: component.context, theme: environment.theme, peer: component.peer, overrideImage: overrideImage, synchronousLoad: true)
            self.avatarNode.updateSize(size: avatarFrame.size)
            transition.setFrame(view: self.avatarNode.view, frame: avatarFrame)
            self.avatarNode.contentNode.isHidden = component.thumbnail != nil
            self.thumbnailView.image = component.thumbnail
            self.thumbnailView.isHidden = component.thumbnail == nil
            self.thumbnailView.frame = CGRect(origin: .zero, size: iconSize)
            self.thumbnailView.layer.cornerRadius = iconSize.width / 2.0
    
            let _ = self.animation.update(
                transition: transition,
                component: AnyComponent(LottieComponent(
                    content: LottieComponent.AppBundleContent(
                        name: animationName
                    ),
                    size: CGSize(width: 38.0, height: 38.0),
                    loop: false
                )),
                environment: {},
                containerSize: iconSize
            )
            if let animationView = self.animation.view {
                if animationView.superview == nil {
                    animationView.alpha = 0.0
                    self.avatarNode.view.addSubview(animationView)
                }
                animationView.frame = CGRect(origin: .zero, size: iconSize).insetBy(dx: -2.0, dy: -2.0)
            }
            
            if let contentView = self.content.view {
                if contentView.superview == nil {
                    self.contentView.addSubview(contentView)
                }
                transition.setFrame(view: contentView, frame: CGRect(origin: CGPoint(x: contentInsets.left + iconSize.width + spacing, y: floor((contentHeight - contentSize.height) * 0.5)), size: contentSize))
            }
            
            if let actionButtonView = self.actionButton.view {
                if actionButtonView.superview == nil {
                    self.backgroundView.addSubview(actionButtonView)
                }
                transition.setFrame(view: actionButtonView, frame: CGRect(origin: CGPoint(x: availableContentSize.width - contentInsets.right - 16.0 - actionButtonSize.width, y: floor((contentHeight - actionButtonSize.height) * 0.5)), size: actionButtonSize))
            }
            
            let size = CGSize(width: availableContentSize.width, height: contentHeight)
            var bottom = availableSize.height - containerInsets.bottom
            if let anchor = component.anchorAbove, anchor.window != nil, !anchor.isHidden {
                let anchorTop = self.convert(anchor.convert(anchor.bounds, to: nil), from: nil).minY
                if anchorTop > containerInsets.top, anchorTop < availableSize.height {
                    bottom = anchorTop - 8.0
                }
            }
            let backgroundFrame = CGRect(origin: CGPoint(x: toastHorizontalFrame.minX, y: max(containerInsets.top, bottom - size.height)), size: size)
            
            self.backgroundView.updateColor(color: UIColor(white: 0.0, alpha: 0.7), transition: transition.containedViewLayoutTransition)

            self.backgroundView.update(size: backgroundFrame.size, cornerRadius: backgroundFrame.height * 0.5, transition: transition.containedViewLayoutTransition)
            transition.setFrame(view: self.backgroundView, frame: backgroundFrame)
            transition.setFrame(view: self.contentView, frame: CGRect(origin: .zero, size: backgroundFrame.size))
            
            return availableSize
        }
    }
    
    func makeView() -> View {
        return View(frame: CGRect())
    }
    
    func update(view: View, availableSize: CGSize, state: EmptyComponentState, environment: Environment<ViewControllerComponentContainer.Environment>, transition: ComponentTransition) -> CGSize {
        return view.update(component: self, availableSize: availableSize, state: state, environment: environment, transition: transition)
    }
}

public final class QuickShareToastScreen: ViewControllerComponentContainer {
    public enum Action {
        case info
        case commit
    }
    
    private var processedDidAppear: Bool = false
    private var processedDidDisappear: Bool = false
    
    private let action: (Action) -> Void
    
    public init(
        context: AccountContext,
        peer: EnginePeer?,
        sourceFrame: CGRect,
        text: String? = nil,
        thumbnail: UIImage? = nil,
        anchorAbove: UIView? = nil,
        action: @escaping (Action) -> Void
    ) {
        self.action = action
        super.init(
            context: context,
            component: QuickShareToastScreenComponent(
                context: context,
                peer: peer,
                sourceFrame: sourceFrame,
                text: text,
                thumbnail: thumbnail,
                anchorAbove: anchorAbove,
                action: action
            ),
            navigationBarAppearance: .none,
            statusBarStyle: .ignore,
            presentationMode: .default,
            updatedPresentationData: nil
        )
        self.navigationPresentation = .flatModal
    }
    
    required init(coder aDecoder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }
    
    deinit {
    }
    
    public override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
    }
    
    public override func viewDidAppear(_ animated: Bool) {
        super.viewDidAppear(animated)
        
        if !self.processedDidAppear {
            self.processedDidAppear = true
            if let componentView = self.node.hostView.componentView as? QuickShareToastScreenComponent.View {
                componentView.animateIn()
            }
        }
    }
    
    private func superDismiss() {
        super.dismiss()
    }
    
    private var didCommit = false
    public func dismissWithCommitAction() {
        if !self.didCommit {
            self.didCommit = true
            self.action(.commit)
        }
        self.dismiss()
    }
    
    public override func dismiss(completion: (() -> Void)? = nil) {
        if !self.processedDidDisappear {
            self.processedDidDisappear = true
            
            if let componentView = self.node.hostView.componentView as? QuickShareToastScreenComponent.View {
                componentView.animateOut(completion: { [weak self] in
                    if let self {
                        self.superDismiss()
                    }
                    completion?()
                })
            } else {
                super.dismiss(completion: completion)
            }
        }
    }
}
