import UIKit
import Display
import AsyncDisplayKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import SwiftSignalKit
import AvatarNode
import LocalizedPeerData
import DGSimpleSettings

final class DGAvatarShapeController: ViewController {
    private let context: AccountContext
    private var data: PresentationData
    private let scroll = UIScrollView()
    private let preview = UIView()
    private let avatar = AvatarNode(font: avatarPlaceholderFont(size: 44))
    private let name = UILabel()
    private let caption = UILabel()
    private let heading = UILabel()
    private var buttons: [UIButton] = []
    private let peerDisposable = MetaDisposable()
    private let themeDisposable = MetaDisposable()
    private var peer: EnginePeer?
    private typealias Category = DGSimpleSettings.AvatarCategory
    private var category: Category = .people
    private var shape: DGAvatarShape { DGAvatarShape.selected(for: self.category) }
    private var categoryButtons: [UIButton] = []
    private var categoryLabels: [UILabel] = []

    private func categoryTitle(_ category: Category, russian: Bool) -> String {
        switch category {
        case .people: return russian ? "Люди" : "People"
        case .bots: return russian ? "Боты" : "Bots"
        case .groups: return russian ? "Группы" : "Groups"
        case .channels: return russian ? "Каналы" : "Channels"
        case .forums: return russian ? "Форумы" : "Forums"
        }
    }

    private let labels = [
        ("Круг", "Circle"), ("Квадрат", "Square"), ("Скруглённый квадрат", "Rounded square"), ("Сквиркл", "Squircle"),
        ("Кот", "Cat"), ("Призрак", "Ghost"), ("Реплика", "Chat"), ("Билет", "Ticket"),
        ("Корона", "Crown"), ("Щит", "Shield"), ("Мишка", "Bear"), ("Телевизор", "TV"),
        ("Тост", "Toast"), ("Ракета", "Rocket"), ("Сатурн", "Saturn"), ("Печенье", "Cookie"),
        ("Пламя", "Flame"), ("Яблоко", "Apple"), ("Бабочка", "Butterfly"), ("Пазл", "Puzzle"),
        ("Тюльпан", "Tulip"), ("Летучая мышь", "Bat"), ("Камера", "Camera"), ("Сердце", "Heart")
    ]

    init(context: AccountContext) {
        self.context = context
        self.data = context.sharedContext.currentPresentationData.with { $0 }
        super.init(navigationBarPresentationData: NavigationBarPresentationData(presentationData: self.data))
        self.title = dgLocalized("Форма фото профиля", languageCode: self.data.strings.primaryComponent.languageCode)
    }

    required init(coder: NSCoder) {
        fatalError()
    }

    deinit {
        self.peerDisposable.dispose()
        self.themeDisposable.dispose()
    }

    override func loadDisplayNode() {
        self.displayNode = ASDisplayNode()
        self.scroll.contentInsetAdjustmentBehavior = .never
        self.displayNode.view.addSubview(self.scroll)
        self.preview.layer.cornerRadius = 20
        self.displayNode.view.addSubview(self.preview)
        self.preview.addSubview(self.avatar.view)
        self.name.font = .systemFont(ofSize: 17, weight: .semibold)
        self.caption.font = .systemFont(ofSize: 14)
        self.heading.font = .systemFont(ofSize: 14, weight: .medium)
        for label in [self.name, self.caption] {
            label.textAlignment = .center
            self.preview.addSubview(label)
        }
        for (index, _) in Category.allCases.enumerated() {
            let button = UIButton(type: .custom)
            button.tag = index
            button.layer.cornerRadius = 13
            let label = UILabel()
            label.font = .systemFont(ofSize: 12, weight: .medium)
            label.textAlignment = .center
            label.adjustsFontSizeToFitWidth = true
            label.minimumScaleFactor = 0.8
            button.addSubview(label)
            self.categoryLabels.append(label)
            button.addTarget(self, action: #selector(self.chooseCategory(_:)), for: .touchUpInside)
            let icon = CAShapeLayer()
            icon.name = "shape"
            button.layer.addSublayer(icon)
            self.categoryButtons.append(button)
            self.displayNode.view.addSubview(button)
        }
        self.scroll.addSubview(self.heading)
        for option in DGAvatarShape.allCases {
            let button = UIButton(type: .custom)
            button.tag = option.rawValue
            button.layer.cornerRadius = 16
            button.addTarget(self, action: #selector(self.choose(_:)), for: .touchUpInside)
            let icon = CAShapeLayer()
            icon.name = "shape"
            button.layer.addSublayer(icon)
            self.buttons.append(button)
            self.scroll.addSubview(button)
        }
        self.refresh()
        self.peerDisposable.set((self.context.engine.data.get(TelegramEngine.EngineData.Item.Peer.Peer(id: self.context.account.peerId))
        |> deliverOnMainQueue).start(next: { [weak self] peer in
            self?.peer = peer
            self?.refresh()
        }))
        self.themeDisposable.set((self.context.sharedContext.presentationData |> deliverOnMainQueue).start(next: { [weak self] data in
            guard let self else { return }
            self.data = data
            self.navigationBar?.updatePresentationData(NavigationBarPresentationData(presentationData: data), transition: .immediate)
            self.refresh()
        }))
        super.displayNodeDidLoad()
    }

    @objc private func chooseCategory(_ button: UIButton) {
        self.category = Category.allCases[button.tag]
        self.refresh()
    }

    @objc private func choose(_ button: UIButton) {
        guard let shape = DGAvatarShape(rawValue: button.tag), shape != self.shape else { return }
        DGSimpleSettings.shared.setAvatarShape(shape.rawValue, for: self.category)
        self.refresh()
    }

    private func refresh() {
        let theme = self.data.theme
        let lang = self.data.strings.primaryComponent.languageCode
        let russian = dgLocalized("Фигура", languageCode: lang) == "Фигура"
        self.title = dgLocalized("Форма фото профиля", languageCode: lang)
        let shape = self.shape
        self.heading.text = dgLocalized("Фигура", languageCode: lang)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for button in self.categoryButtons {
            let category = Category.allCases[button.tag]
            let selected = category == self.category
            let current = DGAvatarShape.selected(for: category)
            let label = self.labels[current.rawValue]
            let title = self.categoryLabels[button.tag]
            title.text = self.categoryTitle(category, russian: russian)
            button.accessibilityLabel = title.text
            button.accessibilityValue = russian ? label.0 : label.1
            button.isSelected = selected
            button.backgroundColor = theme.list.itemBlocksBackgroundColor
            button.layer.borderColor = theme.list.itemAccentColor.cgColor
            button.layer.borderWidth = selected ? 2 : 0
            title.textColor = selected ? theme.list.itemAccentColor : theme.list.itemPrimaryTextColor
            if let icon = self.icon(button) {
                icon.fillColor = theme.list.itemAccentColor.cgColor
                icon.path = current.path(in: icon.bounds)
            }
        }
        CATransaction.commit()
        self.displayNode.backgroundColor = theme.list.blocksBackgroundColor
        self.preview.backgroundColor = theme.list.itemBlocksBackgroundColor
        self.name.textColor = theme.list.itemPrimaryTextColor
        self.caption.textColor = theme.list.itemSecondaryTextColor
        self.heading.textColor = theme.list.itemAccentColor
        if let peer = self.peer {
            self.name.text = peer.compactDisplayTitle
            self.avatar.setPeer(context: self.context, theme: theme, peer: peer, clipStyle: AvatarNodeClipStyle.none, displayDimensions: CGSize(width: 112, height: 112))
        }
        let mask = CAShapeLayer()
        mask.path = shape.path(in: self.avatar.bounds)
        mask.frame = self.avatar.bounds
        self.avatar.layer.mask = mask
        for button in self.buttons {
            let selected = button.tag == shape.rawValue
            let label = self.labels[button.tag]
            button.accessibilityLabel = russian ? label.0 : label.1
            button.isSelected = selected
            button.backgroundColor = theme.list.itemBlocksBackgroundColor
            button.layer.borderColor = theme.list.itemAccentColor.cgColor
            button.layer.borderWidth = selected ? 2 : 0
            self.icon(button)?.fillColor = theme.list.itemAccentColor.cgColor
            if selected { self.caption.text = button.accessibilityLabel }
        }
    }

    private func icon(_ button: UIButton) -> CAShapeLayer? {
        button.layer.sublayers?.first(where: { $0.name == "shape" }) as? CAShapeLayer
    }

    override func containerLayoutUpdated(_ layout: ContainerViewLayout, transition: ContainedViewLayoutTransition) {
        super.containerLayoutUpdated(layout, transition: transition)
        let top = self.navigationLayout(layout: layout).navigationFrame.maxY + 8
        let width = min(480, layout.size.width - layout.safeInsets.left - layout.safeInsets.right - 28)
        let left = layout.safeInsets.left + floor((layout.size.width - layout.safeInsets.left - layout.safeInsets.right - width) / 2)
        let compact = layout.size.height < 550
        let side: CGFloat = compact ? 54 : 112
        self.preview.frame = CGRect(x: left, y: top, width: width, height: compact ? 74 : 190)
        self.avatar.frame = CGRect(x: compact ? 12 : floor((width - side) / 2), y: compact ? 10 : 14, width: side, height: side)
        let inset: CGFloat = compact ? 75 : 12
        self.name.frame = CGRect(x: inset, y: compact ? 13 : 134, width: width - inset - 12, height: 23)
        self.caption.frame = self.name.frame.offsetBy(dx: 0, dy: 23)
        let count = CGFloat(self.categoryButtons.count)
        let buttonWidth = floor((width - 5 * (count - 1)) / count)
        let rowTop = self.preview.frame.maxY + 10
        let rowHeight: CGFloat = compact ? 48 : 64
        let iconSide: CGFloat = compact ? 20 : 30
        for button in self.categoryButtons {
            button.frame = CGRect(x: left + CGFloat(button.tag) * (buttonWidth + 5), y: rowTop, width: buttonWidth, height: rowHeight)
            self.categoryLabels[button.tag].frame = CGRect(x: 2, y: rowHeight - 22, width: buttonWidth - 4, height: 17)
            self.icon(button)?.frame = CGRect(x: floor((buttonWidth - iconSide) / 2), y: compact ? 4 : 8, width: iconSide, height: iconSide)
        }
        let scrollTop = rowTop + rowHeight
        self.scroll.frame = CGRect(x: left, y: scrollTop, width: width, height: max(0, layout.size.height - scrollTop))
        self.heading.frame = CGRect(x: 12, y: 12, width: width - 24, height: 22)
        let cell = floor((width - 24) / 4)
        let padding = floor(cell * 0.18)
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for button in self.buttons {
            let x = CGFloat(button.tag % 4) * (cell + 8)
            let y = 44 + CGFloat(button.tag / 4) * (cell + 8)
            button.frame = CGRect(x: x, y: y, width: cell, height: cell)
            if let icon = self.icon(button), let option = DGAvatarShape(rawValue: button.tag) {
                icon.frame = button.bounds.insetBy(dx: padding, dy: padding)
                icon.path = option.path(in: icon.bounds)
            }
        }
        CATransaction.commit()
        self.scroll.contentSize = CGSize(width: width, height: (self.buttons.last?.frame.maxY ?? 0) + 18 + layout.safeInsets.bottom)
        self.refresh()
    }
}
