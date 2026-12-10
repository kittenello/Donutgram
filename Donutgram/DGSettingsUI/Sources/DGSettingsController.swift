import Foundation
import Darwin
import UIKit
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import SettingsUI
import UndoUI
import ContextUI
import AppBundle
import DGSimpleSettings
import DGPluginsUI
import DGPluginHost

struct DGListState: Equatable {
    var revision: Int = 0
    var searchQuery: String = ""
}

/// One choice in the menu of a `.menu` row. Picking it passes the key to the page's `select`, as a checkbox does.
struct DGMenuOption {
    let key: String
    let title: String
    let isSelected: Bool
    var separatorBefore = false
}

final class DGListArguments {
    let context: AccountContext
    let toggle: (String, Bool) -> Void
    let select: (String) -> Void
    let open: (String) -> Void
    let openMenu: (String) -> Void
    let textUpdated: (String, String) -> Void
    let toggleWhileDisabled: (String) -> Void
    let copyValue: (String) -> Void
    init(context: AccountContext, toggle: @escaping (String, Bool) -> Void, select: @escaping (String) -> Void, open: @escaping (String) -> Void, openMenu: @escaping (String) -> Void, textUpdated: @escaping (String, String) -> Void, toggleWhileDisabled: @escaping (String) -> Void, copyValue: @escaping (String) -> Void) {
        self.context = context
        self.toggle = toggle
        self.select = select
        self.open = open
        self.openMenu = openMenu
        self.textUpdated = textUpdated
        self.toggleWhileDisabled = toggleWhileDisabled
        self.copyValue = copyValue
    }
}

enum DGListEntry: ItemListNodeEntry {
    // A card with a close button, above the root's sections: the title, then the text. Closing it goes through `select`.
    case notice(Int32, Int32, String, String)
    case header(Int32, Int32, String)
    case toggle(Int32, Int32, String, String, Bool, Bool)
    case disclosure(Int32, Int32, String, String, String)
    case searchResult(Int32, Int32, String, String, String)
    // A section of the root: key, title and state, then Telegram's settings glyph (`Item List/Icons/<name>`) drawn in white
    // on the icon's RGB color. Only the root has icons: rows inside the sections have none, as in Telegram's own settings.
    case rootRow(Int32, Int32, String, String, String, String, UInt32)
    // A choice made in place: the row shows the current value and opens the page's `menu` for its key.
    case menu(Int32, Int32, String, String, String)
    // A one-off action, such as reading all messages: the page's `perform` runs it.
    case action(Int32, Int32, String, String)
    // A value to read, such as the app version. A tap copies it.
    case value(Int32, Int32, String, String, String)
    case info(Int32, Int32, String)
    case input(Int32, Int32, String, String, String)
    // The flags are diff keys: the bubbles read DGSimpleSettings at layout time.
    case messagePreview(Int32, Int32, DGMessagePreviewConfiguration, TelegramMediaFile?)
    case chatListPreview(Int32, Int32, Bool, Bool, Bool, Bool, Int)
    case tabBarPreview(Int32, Int32, DGTabBarLayout)
    // The Int is the current icon's DGSimpleSettings.appMarks index: a diff key, so the grid moves its selection.
    case appIcons(Int32, Int32, Int)
    case islandStyles(Int32, Int32, Int)
    case speedSlider(Int32, Int32, Int)
    case stickerSizeSlider(Int32, Int32, Int)
    // Size, time, checks, the raw reply options and the shape, then the message settings the preview's
    // bubbles show (tails, seconds, reply colors, premium emoji): diff keys, like messagePreview.
    case stickerPreview(Int32, Int32, Int, Bool, Bool, Int, Int, DGMessagePreviewConfiguration, TelegramMediaFile?, TelegramMediaFile?)
    case stickerShape(Int32, Int32, Int)
    // «Предпросмотр» on «Иконка и остров»: DGSimpleSettings.appMarks indices of the icon and of the island.
    case iconIslandPreview(Int32, Int32, Int, Int)
    // The team card on top of «О Donutgram»: its buttons open the rows «channel» and «sourceCode» through the page's `perform`.
    case aboutTeam(Int32, Int32)
    // A row of a profile: key, caption and text, the caption under the text. A link opens through the page's `perform`,
    // other text is copied on tap, like a `.value`.
    case profileRow(Int32, Int32, String, String, String, Bool)

    var section: ItemListSectionId {
        switch self {
        case let .notice(_, section, _, _), let .header(_, section, _), let .toggle(_, section, _, _, _, _), let .disclosure(_, section, _, _, _), let .searchResult(_, section, _, _, _), let .rootRow(_, section, _, _, _, _, _), let .menu(_, section, _, _, _), let .action(_, section, _, _), let .value(_, section, _, _, _), let .info(_, section, _), let .input(_, section, _, _, _), let .messagePreview(_, section, _, _), let .chatListPreview(_, section, _, _, _, _, _), let .tabBarPreview(_, section, _), let .appIcons(_, section, _), let .islandStyles(_, section, _), let .speedSlider(_, section, _), let .iconIslandPreview(_, section, _, _), let .aboutTeam(_, section), let .profileRow(_, section, _, _, _, _), let .stickerSizeSlider(_, section, _), let .stickerPreview(_, section, _, _, _, _, _, _, _, _), let .stickerShape(_, section, _): return section
        }
    }
    var stableId: Int32 {
        switch self {
        case let .notice(id, _, _, _), let .header(id, _, _), let .toggle(id, _, _, _, _, _), let .disclosure(id, _, _, _, _), let .searchResult(id, _, _, _, _), let .rootRow(id, _, _, _, _, _, _), let .menu(id, _, _, _, _), let .action(id, _, _, _), let .value(id, _, _, _, _), let .info(id, _, _), let .input(id, _, _, _, _), let .messagePreview(id, _, _, _), let .chatListPreview(id, _, _, _, _, _, _), let .tabBarPreview(id, _, _), let .appIcons(id, _, _), let .islandStyles(id, _, _), let .speedSlider(id, _, _), let .iconIslandPreview(id, _, _, _), let .aboutTeam(id, _), let .profileRow(id, _, _, _, _, _), let .stickerSizeSlider(id, _, _), let .stickerPreview(id, _, _, _, _, _, _, _, _, _), let .stickerShape(id, _, _): return id
        }
    }
    // The tag the row's node reports: the one item(presentationData:arguments:) gives the item,
    // or the fixed key of the speed slider and chat list preview nodes.
    var tag: ItemListItemTag? {
        switch self {
        case let .toggle(_, _, key, _, _, _), let .disclosure(_, _, key, _, _), let .rootRow(_, _, key, _, _, _, _), let .menu(_, _, key, _, _), let .action(_, _, key, _), let .value(_, _, key, _, _), let .input(_, _, key, _, _), let .profileRow(_, _, key, _, _, _): return DGSettingItemTag(key: key)
        case .appIcons: return DGSettingItemTag(key: "appIcon")
        case .islandStyles: return DGSettingItemTag(key: "islandStyle")
        case .speedSlider: return DGSettingItemTag(key: "downloadAcceleration")
        case .tabBarPreview: return DGSettingItemTag(key: "tabBarPreview")
        case .chatListPreview: return DGSettingItemTag(key: "chatListPreview")
        case .stickerSizeSlider: return DGSettingItemTag(key: "stickerSize")
        case .stickerShape: return DGSettingItemTag(key: "stickerShape")
        default: return nil
        }
    }
    static func < (lhs: DGListEntry, rhs: DGListEntry) -> Bool { lhs.stableId < rhs.stableId }

    func localized(languageCode: String) -> DGListEntry {
        func tr(_ text: String) -> String { dgLocalized(text, languageCode: languageCode) }
        switch self {
        case let .notice(id, section, title, text): return .notice(id, section, tr(title), tr(text))
        case let .header(id, section, title): return .header(id, section, tr(title))
        case let .toggle(id, section, key, title, value, enabled): return .toggle(id, section, key, tr(title), value, enabled)
        case let .disclosure(id, section, key, title, label): return .disclosure(id, section, key, tr(title), tr(label))
        case let .searchResult(id, section, key, title, path): return .searchResult(id, section, key, title, path)
        case let .rootRow(id, section, key, title, label, glyph, color): return .rootRow(id, section, key, tr(title), tr(label), glyph, color)
        case let .menu(id, section, key, title, label): return .menu(id, section, key, tr(title), tr(label))
        case let .action(id, section, key, title): return .action(id, section, key, tr(title))
        case let .value(id, section, key, title, value): return .value(id, section, key, tr(title), value)
        case let .info(id, section, text): return .info(id, section, tr(text))
        case let .input(id, section, key, value, placeholder): return .input(id, section, key, value, tr(placeholder))
        case let .profileRow(id, section, key, caption, text, isLink): return .profileRow(id, section, key, tr(caption), text, isLink)
        default: return self
        }
    }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let arguments = arguments as! DGListArguments
        let languageCode = presentationData.strings.primaryComponent.languageCode
        switch self {
        case let .notice(_, _, title, text):
            return ItemListInfoItem(presentationData: presentationData, systemStyle: .glass, title: title, text: .plain(text), style: .blocks, sectionId: self.section, closeAction: { arguments.select("dismissSectionsNotice") })
        case let .header(_, _, title):
            return ItemListSectionHeaderItem(presentationData: presentationData, text: title, sectionId: self.section)
        case let .toggle(_, _, key, title, value, enabled):
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, title: title, value: value, enableInteractiveChanges: enabled, enabled: enabled, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: { arguments.toggle(key, $0) }, activatedWhileDisabled: { arguments.toggleWhileDisabled(key) }, tag: DGSettingItemTag(key: key, title: title))
        case let .disclosure(_, _, key, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: { arguments.open(key) }, tag: DGSettingItemTag(key: key, title: title))
        case let .searchResult(_, _, key, title, path):
            let attributedTitle = NSAttributedString(string: title, font: Font.regular(presentationData.fontSize.itemListBaseFontSize), textColor: presentationData.theme.list.itemPrimaryTextColor)
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, attributedTitle: attributedTitle, label: path, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, action: { arguments.open(key) })
        case let .rootRow(_, _, key, title, label, glyph, color):
            let icon = PresentationResourcesSettings.donutgramIcon(glyph, color: UIColor(rgb: color))
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: icon, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .arrow, action: { arguments.open(key) }, tag: DGSettingItemTag(key: key, title: title))
        case let .menu(_, _, key, title, label):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: label, sectionId: self.section, style: .blocks, disclosureStyle: .optionArrows, action: { arguments.openMenu(key) }, tag: DGSettingItemTag(key: key, title: title))
        case let .action(_, _, key, title):
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: title, kind: .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { arguments.open(key) }, tag: DGSettingItemTag(key: key, title: title))
        case let .value(_, _, key, title, value):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: title, label: value, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: { arguments.copyValue(value) }, tag: DGSettingItemTag(key: key, title: title))
        case let .info(_, _, text):
            return ItemListTextItem(presentationData: presentationData, text: .markdown(text), sectionId: self.section)
        case let .input(_, _, key, value, placeholder):
            if key == "settingsSearch" {
                let title = dgSettingsSearchIcon(font: Font.regular(presentationData.fontSize.itemListBaseFontSize), color: presentationData.theme.list.itemSecondaryTextColor)
                return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: title, text: value, placeholder: placeholder, type: .regular(capitalization: false, autocorrection: false), returnKeyType: .search, spacing: 8.0, clearType: .always, sectionId: self.section, textUpdated: { arguments.textUpdated(key, $0) }, action: { arguments.open("dismissSearchKeyboard") })
            }
            let inputType: ItemListSingleLineInputItemType = key == "visualWalletBalance" ? .decimal : (key == "level" ? .number : .regular(capitalization: false, autocorrection: false))
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(), text: value, placeholder: placeholder, type: inputType, clearType: .always, tag: DGSettingItemTag(key: key, title: placeholder), sectionId: self.section, textUpdated: { arguments.textUpdated(key, $0) }, action: {})
        case let .messagePreview(_, _, _, emoji):
            return donutgramMessagePreviewItem(context: arguments.context, sectionId: self.section, emoji: emoji)
        case let .chatListPreview(_, _, snow, hideEmojiStatus, centerTitle, hideSearch, titleMode):
            return DGChatListPreviewItem(context: arguments.context, theme: presentationData.theme, sectionId: self.section, snow: snow, hideEmojiStatus: hideEmojiStatus, centerTitle: centerTitle, hideSearch: hideSearch, titleMode: titleMode)
        case let .tabBarPreview(_, _, layout):
            return DGTabBarPreviewItem(context: arguments.context, theme: presentationData.theme, strings: presentationData.strings, sectionId: self.section, layout: layout)
        case .appIcons:
            return donutgramAppIconItem(context: arguments.context, sectionId: self.section, tag: DGSettingItemTag(key: "appIcon"), updated: { arguments.select("refreshAppIcon") })
        case let .islandStyles(_, _, value):
            return DGIslandStyleItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, value: value, updated: { arguments.select("islandStyle:\($0)") })
        case let .speedSlider(_, _, value):
            return DGSpeedSliderItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, value: value, updated: { arguments.select("downloadAcceleration:\($0)") })
        case let .stickerSizeSlider(_, _, size):
            return DGStickerAppearanceItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, shapePicker: false, size: size, shape: 0, updated: { arguments.select($0) })
        case let .stickerPreview(_, _, _, _, _, _, _, _, sticker, emoji):
            return donutgramStickerPreviewItem(context: arguments.context, sectionId: self.section, sticker: sticker, emoji: emoji)
        case let .stickerShape(_, _, shape):
            return DGStickerAppearanceItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, shapePicker: true, size: DGSimpleSettings.shared.stickerSize, shape: shape, updated: { arguments.select($0) })
        case let .iconIslandPreview(_, _, iconMark, islandMark):
            return DGIconIslandPreviewItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, icon: DGSimpleSettings.appMarks[iconMark], island: DGSimpleSettings.appMarks[islandMark])
        case .aboutTeam:
            return DGAboutTeamItem(theme: presentationData.theme, languageCode: languageCode, sectionId: self.section, openChannel: { arguments.open("channel") }, openSourceCode: { arguments.open("sourceCode") })
        case let .profileRow(_, _, key, caption, text, isLink):
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, title: text, titleColor: isLink ? .accent : .primary, label: caption, labelStyle: .detailText, sectionId: self.section, style: .blocks, disclosureStyle: .none, action: {
                if isLink {
                    arguments.open(key)
                } else {
                    arguments.copyValue(text)
                }
            }, tag: DGSettingItemTag(key: key))
        }
    }
}

/// A page of the settings. `disabledToggleHint` is the notice a tap on a locked switch shows, such as the ghost options
/// while ghost mode is off.
func dgController(context: AccountContext, page: DGSettingsPage, title: String, focusKey: String?, entries: @escaping () -> [DGListEntry], restartRequiredKeys: Set<String> = [], disabledToggleHint: String? = nil, additionalUpdates: Signal<Void, NoError> = .single(()), toggle: @escaping (String, Bool) -> Void = { _, _ in }, select: @escaping (String) -> Void = { _ in }, menu: @escaping (String) -> [DGMenuOption] = { _ in [] }, textUpdated: @escaping (String, String) -> Void = { _, _ in }, open: @escaping (String) -> ViewController? = { _ in nil }, perform: @escaping (String, ViewController) -> Void = { _, _ in }) -> ViewController {
    let focusTag = focusKey.map { DGSettingItemTag(key: $0) }
    let initialState = DGListState()
    let statePromise = ValuePromise(initialState, ignoreRepeated: true)
    let stateValue = Atomic(value: initialState)
    let refresh = {
        statePromise.set(stateValue.modify { state in
            var state = state
            state.revision += 1
            return state
        })
    }
    var pushControllerImpl: ((ViewController) -> Void)?
    var performImpl: ((String) -> Void)?
    var presentMenuImpl: ((String) -> Void)?
    var presentRestartNoticeImpl: (() -> Void)?
    var presentNoticeImpl: ((UndoOverlayContent) -> Void)?
    func currentLanguageCode() -> String {
        return context.sharedContext.currentPresentationData.with { $0 }.strings.primaryComponent.languageCode
    }
    // Set when a sub-page is pushed: it can change a value this page shows (e.g. the transcription service label).
    var needsRefreshOnAppear = false
    let arguments = DGListArguments(context: context, toggle: { key, value in
        toggle(key, value)
        refresh()
        if restartRequiredKeys.contains(key) { presentRestartNoticeImpl?() }
    }, select: { key in select(key); refresh() }, open: { key in
        if let controller = open(key) {
            needsRefreshOnAppear = true
            pushControllerImpl?(controller)
        } else {
            performImpl?(key)
        }
    }, openMenu: { key in presentMenuImpl?(key) }, textUpdated: { key, value in
        if page == .root && key == "settingsSearch" {
            statePromise.set(stateValue.modify { state in
                var state = state
                state.searchQuery = value
                return state
            })
        } else {
            textUpdated(key, value)
        }
    }, toggleWhileDisabled: { _ in
        if let disabledToggleHint {
            presentNoticeImpl?(.info(title: nil, text: dgLocalized(disabledToggleHint, languageCode: currentLanguageCode()), timeout: nil, customUndoText: nil))
        }
    }, copyValue: { value in
        UIPasteboard.general.string = value
        presentNoticeImpl?(.copy(text: dgLocalized("Скопировано", languageCode: currentLanguageCode())))
    })
    let shownSearchQuery = Atomic<String>(value: initialState.searchQuery)
    let signal = combineLatest(context.sharedContext.presentationData, statePromise.get(), additionalUpdates)
    |> map { presentationData, state, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let languageCode = presentationData.strings.primaryComponent.languageCode
        let controllerState = ItemListControllerState(presentationData: ItemListPresentationData(presentationData), title: .text(dgLocalized(title, languageCode: languageCode)), leftNavigationButton: nil, rightNavigationButton: nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        var listEntries: [DGListEntry]
        if page == .root && !dgSettingsSearchWords(state.searchQuery).isEmpty {
            // Ids by place: the list diffs entries as sorted by id, and the results come by relevance, not in catalog order.
            listEntries = dgSettingsSearchItems(query: state.searchQuery, hasIsland: DeviceMetrics.deviceHasAppBadge).enumerated().map { place, item in
                return .searchResult(1000 + Int32(place), 0, "search:" + item.id, dgLocalized(item.title, languageCode: languageCode), item.path(languageCode: languageCode))
            }
            if listEntries.isEmpty {
                listEntries = [.info(999, 0, dgLocalized("Ничего не найдено", languageCode: languageCode))]
            }
        } else {
            listEntries = entries().map { $0.localized(languageCode: languageCode) }
        }
        if page == .root {
            listEntries.insert(.input(-3, -2, "settingsSearch", state.searchQuery, dgLocalized("Поиск", languageCode: languageCode)), at: 0)
        }
        // Scroll to a linked row by index: on open the list builds nodes only for the visible area plus 500 pt, and a lookup
        // by tag (ensureVisibleItemTag, itemNode(forTag:)) can't reach rows below that. The list applies this to the first state only.
        // .Down: with .Up, ListView snaps the gap a centered bottom row leaves under the list to the top, scrolling the row away.
        var focusScroll: ListViewScrollToItem?
        if let focusTag, let index = listEntries.firstIndex(where: { $0.tag?.isEqual(to: focusTag) ?? false }) {
            focusScroll = ListViewScrollToItem(index: index, position: .center(.top), animated: false, curve: .Default(duration: nil), directionHint: .Down)
        }
        // A keystroke swaps the results without animation; the other changes of the root animate, as on the other pages.
        let searchQueryChanged = shownSearchQuery.swap(state.searchQuery) != state.searchQuery
        let listState = ItemListNodeState(presentationData: ItemListPresentationData(presentationData), entries: listEntries, style: .blocks, initialScrollToItem: focusScroll, animateChanges: !searchQueryChanged)
        return (controllerState, (listState, arguments))
    }
    let controller = ItemListController(context: context, state: signal)
    let longPressHandler = DGSettingsLongPressHandler(context: context, controller: controller, page: page)
    // As in upstream theme settings: the chat preview item lays out views, so list updates must run on the main thread.
    controller.alwaysSynchronous = true
    // Re-read the entries on return from a sub-page, but not on other re-appearances (tab switches, dismissed modals):
    // that would overwrite a text field the user is still editing with its stored value.
    controller.didAppear = { firstTime in
        if firstTime {
            longPressHandler.install()
        }
        if !firstTime && needsRefreshOnAppear {
            needsRefreshOnAppear = false
            refresh()
        }
    }
    if let focusTag {
        // One shot: the first transaction has already scrolled to the row. A retry on later transactions would flash
        // a row that shows up only afterwards (e.g. when its parent toggle is switched on), long after the link was opened.
        var focusHandled = false
        controller.afterTransactionCompleted = { [weak controller] in
            guard !focusHandled, let controller else { return }
            focusHandled = true
            if let node = controller.itemNode(forTag: focusTag) {
                controller.ensureItemNodeVisible(node, animated: false)
                (node as? ItemListItemNode)?.displayHighlight()
            }
        }
    }
    pushControllerImpl = { [weak controller] pushed in
        controller?.view.endEditing(true)
        (controller?.navigationController as? NavigationController)?.pushViewController(pushed)
    }
    performImpl = { [weak controller] key in
        if let controller { perform(key, controller) }
    }
    // The options open from the row's value, as in Telegram's storage settings. Picking one goes through `select`,
    // so the row shows the new value at once.
    presentMenuImpl = { [weak controller] key in
        let options = menu(key)
        guard let controller, !options.isEmpty else {
            return
        }
        var sourceNode: ItemListDisclosureItemNode?
        controller.forEachItemNode { node in
            if sourceNode == nil, let node = node as? ItemListDisclosureItemNode, (node.tag as? DGSettingItemTag)?.key == key {
                sourceNode = node
            }
        }
        guard let sourceNode else {
            return
        }
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        let languageCode = presentationData.strings.primaryComponent.languageCode
        let items: [ContextMenuItem] = options.flatMap { option -> [ContextMenuItem] in
            let item = ContextMenuItem.action(ContextMenuActionItem(text: dgLocalized(option.title, languageCode: languageCode), icon: { theme in
                if option.isSelected {
                    return generateTintedImage(image: UIImage(bundleImageName: "Chat/Context Menu/Check"), color: theme.contextMenu.primaryColor)
                } else {
                    return UIImage()
                }
            }, action: { _, f in
                f(.default)
                select(option.key)
                refresh()
            }))
            return option.separatorBefore ? [.separator, item] : [item]
        }
        let contextController = makeContextController(presentationData: presentationData, source: .reference(DGMenuReferenceContentSource(sourceView: sourceNode.labelNode.view)), items: .single(ContextController.Items(content: .list(items))), gesture: nil)
        sourceNode.updateHasContextMenu(hasContextMenu: true)
        contextController.dismissed = { [weak sourceNode] in
            sourceNode?.updateHasContextMenu(hasContextMenu: false)
        }
        controller.presentInGlobalOverlay(contextController, with: nil)
    }
    // The button closes the app: iOS doesn't start it again, so it says so instead of «restart».
    presentRestartNoticeImpl = { [weak controller] in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(UndoOverlayController(
            presentationData: presentationData,
            content: .info(title: nil, text: dgLocalized("Изменение заработает после перезапуска приложения.", languageCode: presentationData.strings.primaryComponent.languageCode), timeout: 5.0, customUndoText: dgLocalized("Закрыть приложение", languageCode: presentationData.strings.primaryComponent.languageCode)),
            elevatedLayout: false,
            position: .bottom,
            action: { action in
                if case .undo = action {
                    Darwin.exit(0)
                }
                return false
            }
        ), in: .current)
    }
    presentNoticeImpl = { [weak controller] content in
        let presentationData = context.sharedContext.currentPresentationData.with { $0 }
        controller?.present(UndoOverlayController(presentationData: presentationData, content: content, elevatedLayout: false, position: .bottom, action: { _ in return false }), in: .current)
    }
    return controller
}

private final class DGMenuReferenceContentSource: ContextReferenceContentSource {
    private let sourceView: UIView

    init(sourceView: UIView) {
        self.sourceView = sourceView
    }

    // The screen the window is on, as in Telegram's storage settings: UIScreen.main is the cover screen of an unfolded iPhone Duo.
    func transitionInfo() -> ContextControllerReferenceViewInfo? {
        return ContextControllerReferenceViewInfo(referenceView: self.sourceView, contentAreaInScreenSpace: mainWindowScreenBounds, insets: UIEdgeInsets(top: -4.0, left: 0.0, bottom: -4.0, right: 0.0))
    }
}

/// The app version, as on the App Store: «13.0».
func dgAppVersion() -> String {
    return (Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) ?? ""
}

/// The root: fifteen sections in four groups, each named after the place in the app where its settings show.
/// A section's row tells its state where there is one to tell, so the root reads what is on without opening anything:
/// «Вкл»/«Выкл» for a feature, a count for a list, a level, an icon or a version as it is, nothing otherwise.
public func dgSettingsController(context: AccountContext, focusKey: String? = nil) -> ViewController {
    let s = DGSimpleSettings.shared
    dgBindPluginAccount(context: context)
    let pluginManager = DGPluginManager.shared(accountKey: String(context.account.id.int64))
    let pluginUpdates = Signal<Void, NoError> { subscriber in
        let observer = pluginManager.observe { subscriber.putNext(()) }
        subscriber.putNext(())
        return ActionDisposable { pluginManager.removeObserver(observer) }
    }
    let accountId = context.account.peerId.toInt64()
    let bindings = context.sharedContext.applicationBindings
    return dgController(context: context, page: .root, title: "Настройки Donutgram", focusKey: focusKey, entries: {
        // Every guard of the ghost page counts, «Автоматический «офлайн»» included: without it sending shows the account online.
        let hiddenByGhost = [!s.ghostReadMessages, !s.ghostReadStories, !s.ghostSendOnline, s.ghostAutomaticOffline, !s.ghostSendTyping].filter { $0 }.count
        let bypassed = [s.bypassForwardRestrictions, s.allowProtectedScreenshots, s.saveProtectedStories, s.gifUnlock, s.stickerUnlock, s.bypassContentRestrictions].filter { $0 }.count
        let isSaving = s.saveDeletedMessages || s.saveEditHistory || s.saveViewOnceMedia || s.showDisappearedGifts || s.keepBannedChats
        let shadowBanned = s.shadowBannedPeerIds.count
        let acceleration = ["", "Быстро", "Ультра"][s.downloadAcceleration]
        var localProfile = s.visualPhoneEnabled || s.localPremium(accountId: accountId)
        localProfile = localProfile || s.visualRatingLevel(accountId: accountId) != nil || !s.visualUsernames(accountId: accountId).isEmpty
        localProfile = localProfile || !s.visualProfileId(accountId: accountId).isEmpty || s.visualLabel(accountId: accountId) != DGVisualLabel.none
        localProfile = localProfile || s.localVerification(accountId: accountId) != .none
        localProfile = localProfile || s.visualWalletBalance(accountId: accountId) != nil
        let appIcon = DGSimpleSettings.appMarks[DGSimpleSettings.appMarkIndex(iconName: bindings.getAlternateIconName())].title

        var entries: [DGListEntry] = []
        if !s.settingsSectionsNoticeDismissed {
            entries.append(.notice(-1, -1, "Настройки разложены по разделам", "Каждый раздел назван по месту в приложении, где видны его настройки. Ссылки на настройки, скопированные раньше, открывают их на новом месте."))
        }
        entries.append(.header(0, 0, "ПРИВАТНОСТЬ"))
        entries.append(.rootRow(1, 0, "ghost", "Режим призрака", s.ghostModeEnabled ? "Вкл · \(hiddenByGhost) из 5" : "Выкл", "NoForward", 0x5E5CE6))
        entries.append(.rootRow(2, 0, "saving", "Удалённые и правки", isSaving ? "Вкл" : "Выкл", "Delete", 0xFF9F0A))
        entries.append(.rootRow(3, 0, "bypass", "Обход ограничений", bypassed == 0 ? "Выкл" : "Вкл · \(bypassed) из 6", "Key", 0x00C7BE))
        entries.append(.rootRow(4, 0, "shadowBan", "Теневой бан", shadowBanned == 0 ? "Нет" : "\(shadowBanned)", "Block", 0xFF453A))
        entries.append(.rootRow(5, 0, "security", "Подтверждения и статистика", "", "Checkbox", 0x8E8E93))
        entries.append(.header(10, 1, "ИНТЕРФЕЙС"))
        entries.append(.rootRow(11, 1, "mainScreen", "Список чатов", "", "Topics", 0x0A84FF))
        entries.append(.rootRow(12, 1, "messages", "Сообщения", "", "Messages", 0x34C759))
        entries.append(.rootRow(13, 1, "stickers", "Стикеры и реакции", "", "Sticker", 0xFF2D55))
        entries.append(.rootRow(14, 1, "profiles", "Профили", "", "Profile", 0xAF52DE))
        entries.append(.rootRow(15, 1, "localProfile", "Локальный профиль", localProfile ? "Вкл" : "", "Brush", 0x32ADE6))
        entries.append(.rootRow(16, 1, "iconAndIsland", donutgramIconAndIslandTitle(), appIcon, "Icons", 0xFFCC02))
        entries.append(.header(20, 2, "МЕДИА И СЕТЬ"))
        entries.append(.rootRow(21, 2, "media", "Запись и воспроизведение", "", "Microphone", 0xFF453A))
        entries.append(.rootRow(22, 2, "downloads", "Загрузки и сеть", acceleration, "Download", 0x34C759))
        entries.append(.header(25, 3, "РАСШИРЕНИЯ"))
        // «2 из 3» plugins running, «Выкл» when execution is stopped for all, nothing when none is installed
        // (dgLocalized translates both forms).
        let installedPlugins = pluginManager.installations
        let pluginStatus = installedPlugins.isEmpty ? "" : (pluginManager.globallyEnabled ? "\(installedPlugins.filter { $0.state == .running }.count) из \(installedPlugins.count)" : "Выкл")
        entries.append(.rootRow(26, 3, "plugins", "Плагины", pluginStatus, "Bot", 0x5E5CE6))
        entries.append(.header(30, 4, "ПРОЧЕЕ"))
        entries.append(.rootRow(31, 4, "adsAndGifts", "Реклама и подарки", "", "Gift", 0xAF52DE))
        entries.append(.rootRow(32, 4, "about", "О Donutgram", dgAppVersion(), "Faq", 0x0A84FF))
        return entries
    }, additionalUpdates: pluginUpdates, select: { key in
        if key == "dismissSectionsNotice" {
            s.settingsSectionsNoticeDismissed = true
        }
    }, open: { key in
        if key.hasPrefix("search:"), let item = dgSettingsSearchCatalog.first(where: { "search:" + $0.id == key }) {
            return dgSettingsControllerForLink(context: context, page: item.page, key: item.key)
        }
        return dgRootSectionPage(key).map { dgPageController($0, context: context, focusKey: nil) }
    }, perform: { key, controller in
        if key == "dismissSearchKeyboard" {
            controller.view.endEditing(true)
        }
    })
}

/// The page a section row of the root opens, by the row's key. A link to a section names this page.
func dgRootSectionPage(_ key: String) -> DGSettingsPage? {
    switch key {
    case "ghost": return .ghost
    case "saving": return .saving
    case "bypass": return .bypass
    case "shadowBan": return .shadowBan
    case "security": return .security
    case "mainScreen": return .mainScreen
    case "messages": return .messages
    case "stickers": return .stickers
    case "profiles": return .profiles
    case "localProfile": return .localProfile
    case "iconAndIsland": return .iconAndIsland
    case "media": return .media
    case "downloads": return .downloads
    case "adsAndGifts": return .adsAndGifts
    case "plugins": return .plugins
    case "about": return .about
    default: return nil
    }
}
