import UIKit
import AsyncDisplayKit
import Display
import ItemListUI
import SwiftSignalKit
import TelegramPresentationData
import AccountContext
import ComponentFlow
import ComponentDisplayAdapters
import TabBarComponent
import UIKitRuntimeUtils
import NewsFeedSupport
import DGSimpleSettings
import AvatarNode
import TelegramCore

public func dgBindProfileTab(_ item: UITabBarItem, context: AccountContext) -> Disposable {
    let fallback = UIImage(systemName: "person.crop.circle.fill")
    item.image = fallback
    item.selectedImage = fallback
    item.ringSelection = true
    let account = context.account
    return (context.engine.data.subscribe(TelegramEngine.EngineData.Item.Peer.Peer(id: account.peerId))
    |> distinctUntilChanged
    |> mapToSignal { peer -> Signal<UIImage?, NoError> in
        guard let peer else { return .single(nil) }
        return peerAvatarCompleteImage(account: account, peer: peer, size: CGSize(width: 25.0, height: 25.0))
    }
    |> deliverOnMainQueue).start(next: { [weak item] image in
        let icon = image?.withRenderingMode(.alwaysOriginal) ?? fallback
        item?.image = icon
        item?.selectedImage = icon
    })
}

final class DGTabBarPreviewItem: ListViewItem, ItemListItem {
    let context: AccountContext
    let theme: PresentationTheme
    let strings: PresentationStrings
    let sectionId: ItemListSectionId
    let layout: DGTabBarLayout

    init(context: AccountContext, theme: PresentationTheme, strings: PresentationStrings, sectionId: ItemListSectionId, layout: DGTabBarLayout) {
        self.context = context
        self.theme = theme
        self.strings = strings
        self.sectionId = sectionId
        self.layout = layout
    }

    func nodeConfiguredForParams(async: @escaping (@escaping () -> Void) -> Void, params: ListViewItemLayoutParams, synchronousLoads: Bool, neighbors: ListViewItemNeighbors, completion: @escaping (ListViewItemNode, @escaping () -> (Signal<Void, NoError>?, (ListViewItemApply) -> Void)) -> Void) {
        async {
            let node = DGTabBarPreviewItemNode()
            let (layout, apply) = node.asyncLayout()(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
            node.contentSize = layout.contentSize
            node.insets = layout.insets
            Queue.mainQueue().async { completion(node, { (nil, { _ in apply(.immediate) }) }) }
        }
    }

    func updateNode(async: @escaping (@escaping () -> Void) -> Void, node: @escaping () -> ListViewItemNode, params: ListViewItemLayoutParams, neighbors: ListViewItemNeighbors, animation: ListViewItemUpdateAnimation, completion: @escaping (ListViewItemNodeLayout, @escaping (ListViewItemApply) -> Void) -> Void) {
        Queue.mainQueue().async {
            if let node = node() as? DGTabBarPreviewItemNode {
                let makeLayout = node.asyncLayout()
                async {
                    let (layout, apply) = makeLayout(self, params, itemListNeighbors(item: self, topFacet: neighbors.previous?.base(ItemListNeighborFacet.self), bottomFacet: neighbors.next?.base(ItemListNeighborFacet.self)))
                    Queue.mainQueue().async { completion(layout, { _ in apply(animation.transition) }) }
                }
            }
        }
    }
}

private final class DGTabBarPreviewItemNode: ListViewItemNode, ItemListItemNode {
    var tag: ItemListItemTag? { DGSettingItemTag(key: "tabBarPreview") }
    private let block = UIView()
    private let tabBar = ComponentView<Empty>()
    private let profileItem = UITabBarItem(title: nil, image: nil, selectedImage: nil)
    private var avatarDisposable: Disposable?

    deinit {
        self.avatarDisposable?.dispose()
    }

    private var tabs: [UITabBarItem] = []

    init() {
        super.init(layerBacked: false)
    }

    override func didLoad() {
        super.didLoad()
        self.view.addSubview(self.block)
        self.block.isUserInteractionEnabled = false
        self.block.layer.cornerRadius = 22.0
        self.block.layer.maskedCorners = [.layerMinXMinYCorner, .layerMaxXMinYCorner]
        self.block.clipsToBounds = true
    }

    func displayHighlight() {
        guard let theme = self.currentTheme else { return }
        dgDisplayHighlight(in: self.block, theme: theme)
    }

    private var currentTheme: PresentationTheme?

    func asyncLayout() -> (DGTabBarPreviewItem, ListViewItemLayoutParams, ItemListNeighbors) -> (ListViewItemNodeLayout, (ContainedViewLayoutTransition) -> Void) {
        return { [weak self] item, params, neighbors in
            let layout = ListViewItemNodeLayout(contentSize: CGSize(width: params.width, height: 112.0), insets: itemListNeighborsGroupedInsets(neighbors, params))
            return (layout, { [weak self] transition in
                self?.apply(item: item, params: params, transition: transition)
            })
        }
    }

    private func apply(item: DGTabBarPreviewItem, params: ListViewItemLayoutParams, transition: ContainedViewLayoutTransition) {
        let _ = self.view
        let firstLayout = self.tabBar.view == nil
        let transition: ContainedViewLayoutTransition = UIAccessibility.isReduceMotionEnabled || firstLayout ? .immediate : .animated(duration: 0.35, curve: .spring)
        self.currentTheme = item.theme
        self.block.backgroundColor = item.theme.list.itemBlocksBackgroundColor
        let width = max(1.0, params.width - params.leftInset - params.rightInset)
        transition.updateFrame(view: self.block, frame: CGRect(x: params.leftInset, y: 0.0, width: width, height: 112.0))

        let languageCode = item.strings.primaryComponent.languageCode
        if self.tabs.isEmpty {
            self.tabs = (0 ..< 5).map { _ in UITabBarItem(title: nil, image: nil, selectedImage: nil) }
        }
        let titles = [item.strings.Contacts_Title, item.strings.Calls_TabTitle, item.strings.News_Title, item.strings.DialogList_Title, item.strings.Settings_Title]
        let symbols = ["person.2.fill", "phone.fill", "newspaper.fill", "bubble.left.and.bubble.right.fill", "gearshape.fill"]
        let animations = ["TabContacts", "TabCalls", "TabNews", "TabChats", "TabSettings"]
        for (index, tab) in self.tabs.enumerated() {
            tab.title = titles[index]
            let image = UIImage(systemName: symbols[index], withConfiguration: UIImage.SymbolConfiguration(pointSize: 25.0, weight: .regular))
            tab.image = generateTintedImage(image: image, color: item.theme.rootController.tabBar.textColor)
            tab.selectedImage = generateTintedImage(image: image, color: item.theme.rootController.tabBar.selectedTextColor)
            tab.animationName = UIAccessibility.isReduceMotionEnabled ? nil : animations[index]
        }
        var visibleTabs: [UITabBarItem] = []
        if item.layout.contacts { visibleTabs.append(self.tabs[0]) }
        if item.layout.calls { visibleTabs.append(self.tabs[1]) }
        if item.layout.news && isNewsFeedEnabled(appConfiguration: item.context.currentAppConfiguration.with { $0 }, isPremium: item.context.isServerPremium) {
            visibleTabs.append(self.tabs[2])
        }
        visibleTabs.append(self.tabs[3])
        if item.layout.profile {
            self.profileItem.title = dgLocalized("Профиль", languageCode: languageCode)
            if self.avatarDisposable == nil {
                self.avatarDisposable = dgBindProfileTab(self.profileItem, context: item.context)
            }
            visibleTabs.append(self.profileItem)
        } else {
            self.avatarDisposable?.dispose()
            self.avatarDisposable = nil
        }
        visibleTabs.append(self.tabs[4])
        let size = self.tabBar.update(
            transition: ComponentTransition(transition),
            component: AnyComponent(TabBarComponent(
                theme: item.theme,
                isLiftedStateEnabled: false,
                strings: item.strings,
                items: visibleTabs.map { TabBarComponent.Item(content: .tabBarItem($0), action: { _ in }, doubleTapAction: nil, contextAction: nil) },
                search: nil,
                selectedId: AnyHashable(ObjectIdentifier(self.tabs[3])),
                outerInsets: .zero,
                axis: .horizontal,
                isCompact: false,
                layout: item.layout
            )),
            environment: {},
            containerSize: CGSize(width: max(1.0, width - (item.layout.wide ? 8.0 : 24.0)), height: 64.0)
        )
        if let tabBarView = self.tabBar.view {
            if tabBarView.superview == nil { self.block.addSubview(tabBarView) }
            transition.updateFrame(view: tabBarView, frame: CGRect(x: (width - size.width) * 0.5, y: 24.0, width: size.width, height: size.height))
            tabBarView.accessibilityElementsHidden = true
        }
    }
}
