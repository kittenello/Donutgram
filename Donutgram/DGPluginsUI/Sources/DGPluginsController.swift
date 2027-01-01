import Foundation
import UIKit
import ImageIO
import Display
import SwiftSignalKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import ItemListUI
import PresentationDataUtils
import OverlayStatusController
import UndoUI
import DGPluginModel
import DGPluginInstaller
import DGPluginHost

private extension DGPluginJSON {
    var uiNumberValue: Double? { if case let .number(value) = self { return value }; return nil }
}

private extension String {
    /// The text with its first letter upper-cased, for status words shown on their own line.
    var dgSentenceStart: String { return self.prefix(1).uppercased() + self.dropFirst() }
}

private struct DGPluginRow: ItemListNodeEntry {
    enum Kind: Int32 { case header, text, disclosure, toggle, input, multiline, markdown, card, slider, stepper, image, action, destructive, plugin }
    let index: Int32
    enum RowId: Hashable {
        case input(UUID)
        case keyed(String, Kind)
        case position(Int32, Kind)
    }

    var stableId: RowId {
        if let inputToken { return .input(inputToken) }
        if self.key.hasPrefix("render:") || self.key.hasPrefix("setting:") { return .keyed(self.key, self.kind) }
        return .position(self.index, self.kind)
    }
    let section: ItemListSectionId
    let kind: Kind
    let key: String
    let title: String
    var detail: String = ""
    var value: Bool = false
    var enabled: Bool = true
    var iconKey: String = ""
    var number: Double = 0
    var minimum: Double = 0
    var maximum: Double = 1
    var step: Double = 1
    var epoch: Int = 0
    var maxText: Int = 4096
    var summary: String = ""
    var toggleEnabled: Bool = true
    var inputToken: UUID?
    var settingsDigest: String?

    static func < (lhs: DGPluginRow, rhs: DGPluginRow) -> Bool { return lhs.index < rhs.index }

    func item(presentationData: ItemListPresentationData, arguments: Any) -> ListViewItem {
        let page = arguments as! DGPluginPage
        let action = { if page.accepts(self.epoch) { page.action(self.key) } }
        let toggle: (Bool) -> Void = { if page.accepts(self.epoch) { page.toggle(self.key, $0) } }
        let input: (String) -> Void = { if page.acceptsInput(self.epoch, self.key, self.inputToken) { page.input(self.key, $0, digest: self.settingsDigest) } }
        let liveText: () -> String? = {
            if self.key == "search", case .list = page.mode { return page.query }
            if self.key.hasPrefix("setting:") { return page.liveSettingText(String(self.key.dropFirst(8)), digest: self.settingsDigest) }
            guard let token = self.inputToken, case let .rendered(state) = page.mode else { return nil }
            let id = String(self.key.dropFirst(7))
            guard state.inputTokens[id] == token else { return nil }
            return state.values[id]?.stringValue ?? state.node(id)?.value.stringValue
        }
        let numericInput: () -> (DGPluginRenderedState, DGPluginRenderNode)? = {
            guard let token = self.inputToken, case let .rendered(state) = page.mode,
                  let node = state.numericInput(id: String(self.key.dropFirst(7)), token: token, minimum: self.minimum, maximum: self.maximum, step: self.step) else { return nil }
            return (state, node)
        }
        let liveNumber: () -> Double? = {
            guard let (state, node) = numericInput() else { return nil }
            return (state.values[node.id] ?? node.value).uiNumberValue
        }
        let number: (Double) -> Void = { value in
            guard !page.busy, value.isFinite else { return }
            if let (state, node) = numericInput() {
                guard value >= node.minimum, value <= node.maximum else { return }
                state.invoke(node, value: .number(value))
                page.refresh()
            } else if self.key.hasPrefix("setting:") {
                page.number(self.key, value, digest: self.settingsDigest)
            }
        }
        switch self.kind {
        case .header:
            return ItemListSectionHeaderItem(presentationData: presentationData, text: self.title, sectionId: self.section)
        case .text:
            return ItemListTextItem(presentationData: presentationData, text: .plain(self.title), sectionId: self.section)
        case .disclosure:
            return ItemListDisclosureItem(presentationData: presentationData, systemStyle: .glass, icon: self.iconKey.isEmpty ? nil : page.icon(self.iconKey), title: self.title, label: self.detail, labelStyle: .multilineDetailText, sectionId: self.section, style: .blocks, action: action)
        case .toggle:
            return ItemListSwitchItem(presentationData: presentationData, systemStyle: .glass, icon: self.iconKey.isEmpty ? nil : page.icon(self.iconKey, size: 32), title: self.title, text: self.detail.isEmpty ? nil : self.detail, value: self.value, enableInteractiveChanges: self.enabled, enabled: self.enabled, maximumNumberOfLines: 0, sectionId: self.section, style: .blocks, updated: toggle)
        case .input:
            return ItemListSingleLineInputItem(presentationData: presentationData, systemStyle: .glass, title: NSAttributedString(string: self.key == "search" ? "" : self.title), text: self.detail, placeholder: self.title, type: .regular(capitalization: false, autocorrection: false), clearType: .always, sectionId: self.section, liveText: liveText, textUpdated: input, shouldUpdateText: { $0.utf16.count <= self.maxText }, action: {})
        case .multiline:
            return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .multiline(self.title, self.detail, self.maxText, self.key.hasPrefix("setting:")), scale: presentationData.fontSize.itemListBaseFontSize / 17, accentColor: page.renderedAccent, liveText: liveText, textUpdated: input)
        case .markdown:
            return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .markdown(self.title), scale: presentationData.fontSize.itemListBaseFontSize / 17)
        case .card:
            return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .card(page.icon(self.iconKey, size: 68), self.title, self.detail, page.cardDescription()), scale: presentationData.fontSize.itemListBaseFontSize / 17)
        case .plugin:
            let content = DGPluginListContent(icon: page.icon(self.iconKey, size: 44), title: self.title, subtitle: self.detail, description: self.summary, enabled: self.value, interactive: self.enabled, toggleEnabled: self.toggleEnabled, actions: [page.tr("Настройки", "Settings"), page.tr("Поделиться", "Share"), page.tr("Удалить", "Remove")])
            return DGPluginListItem(sectionId: self.section, theme: presentationData.theme, content: content, scale: presentationData.fontSize.itemListBaseFontSize / 17, open: action, toggle: { value in
                if page.accepts(self.epoch) { page.toggle("enabled:" + self.iconKey, value) }
            }, action: { index in
                guard page.accepts(self.epoch), (0 ..< 3).contains(index) else { return }
                page.action(["settings:", "share:", "remove:"][index] + self.iconKey)
            })
        case .slider, .stepper:
            return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .number(self.title, self.number, self.minimum, self.maximum, self.step, self.kind == .slider), scale: presentationData.fontSize.itemListBaseFontSize / 17, accentColor: page.renderedAccent, liveNumber: liveNumber, numberUpdated: number)
        case .image:
            if let image = page.renderedImages[self.iconKey] { return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .image(image, self.title), scale: presentationData.fontSize.itemListBaseFontSize / 17) }
            return DGPluginNativeItem(theme: presentationData.theme, sectionId: self.section, content: .markdown(page.tr("Изображение недоступно", "Image unavailable")), scale: presentationData.fontSize.itemListBaseFontSize / 17)
        case .action, .destructive:
            return ItemListActionItem(presentationData: presentationData, systemStyle: .glass, title: self.title, kind: self.kind == .destructive ? .destructive : .generic, alignment: .natural, sectionId: self.section, style: .blocks, action: { if self.enabled { action() } })
        }
    }
}

private enum DGPluginPageMode {
    case list
    case blockedPublishers
    case details(String)
    case permissions(String)
    case settings(String)
    case advanced(String)
    case logs(String)
    case rendered(DGPluginRenderedState)
}

private final class DGPluginPresentedPage {
    weak var controller: ViewController?
    let token: UUID
    init(controller: ViewController, token: UUID) { self.controller = controller; self.token = token }
}

private final class DGPluginPage {
    let context: AccountContext
    let manager: DGPluginManager
    let revision = ValuePromise<Int>(0, ignoreRepeated: false)
    weak var controller: ItemListController?
    var mode: DGPluginPageMode
    var query = ""
    var busy = false
    var observer: UUID?
    var logObserver: UUID?
    private var sequence = 0
    var renderedImages: [String: UIImage] = [:]
    var renderedAccent: UIColor?
    private var presentedPages: [String: DGPluginPresentedPage] = [:]
    /// The alert of the last failed page callback. While it is on screen, further failures are not stacked on it.
    private weak var callbackErrorAlert: ViewController?
    private var pendingRemoval: DGPluginInstallation?
    private let settingsOwner = UUID()
    private var settingsPrepared = false
    private var settingsLoading = false
    private var enableRequests: [String: UUID] = [:]
    /// Text typed into a string setting, by setting key, shown until its delayed save completes: a snapshot published for
    /// an older keystroke must not replace what the user has typed since.
    private var settingsDigest: String?
    private var settingDrafts: [String: String] = [:]
    private var settingDraftRevisions: [String: UUID] = [:]
    private var settingDraftCommittedValues: [String: DGPluginJSON] = [:]
    private var invalidNumericDrafts = Set<String>()
    private var pendingSettingsCommand: DGPluginCommandDescriptor?
    private var savingDrafts: [String: UUID] = [:]
    private var settingDraftSaves: [String: DispatchWorkItem] = [:]

    init(context: AccountContext, mode: DGPluginPageMode) {
        self.context = context
        self.manager = DGPluginManager.shared(accountKey: String(context.account.id.int64))
        self.mode = mode
        if case .settings = mode { self.settingsLoading = true }
        self.observer = self.manager.observe { [weak self] in self?.refresh() }
        if case let .logs(id) = mode {
            self.logObserver = self.manager.observeLogs(id: id) { [weak self] in self?.refresh() }
        }
    }

    deinit {
        // Text still waiting for its delayed save is saved now; nothing created here may capture `self`.
        if case let .settings(id) = self.mode, let digest = self.settingsDigest, let item = self.manager.installations.first(where: { $0.id == id && $0.digest == digest }) {
            for (setting, save) in self.settingDraftSaves {
                save.cancel()
                if let text = self.settingDrafts[setting], let value = try? dgPluginSettingDraftValue(text, schema: item.manifest.settingsSchema?.objectValue?["properties"]?.objectValue?[setting]) {
                    self.manager.updateSetting(id: id, key: setting, value: value, reviewedDigest: digest) { _ in }
                }
            }
        }
        if case let .settings(id) = self.mode { self.manager.closeSettings(id: id, owner: self.settingsOwner) }
        if case let .rendered(state) = self.mode { state.close() }
        self.unbindNativeHost()
        if let observer = self.observer { self.manager.removeObserver(observer) }
        if let logObserver = self.logObserver { self.manager.removeObserver(logObserver) }
    }

    var russian: Bool {
        return self.context.sharedContext.currentPresentationData.with { $0 }.strings.primaryComponent.languageCode.hasPrefix("ru")
    }

    func tr(_ ru: String, _ en: String) -> String {
        return self.russian ? ru : en
    }

    func refresh() {
        self.sequence += 1
        self.revision.set(self.sequence)
    }

    func accepts(_ epoch: Int) -> Bool { return epoch == self.sequence && !self.busy }

    func acceptsInput(_ epoch: Int, _ key: String, _ token: UUID? = nil) -> Bool {
        guard !self.busy else { return false }
        if let token {
            guard key.hasPrefix("render:"), case let .rendered(state) = self.mode else { return false }
            return state.inputTokens[String(key.dropFirst(7))] == token
        }
        if key == "search" {
            if case .list = self.mode { return true }
            return false
        }
        if key.hasPrefix("setting:") {
            if case .settings = self.mode { return true }
            return false
        }
        return self.accepts(epoch)
    }

    func liveSettingText(_ key: String, digest: String?) -> String? {
        guard case let .settings(id) = self.mode, let item = self.installation(id), item.digest == digest else { return nil }
        let current = item.settings[key] ?? item.manifest.settingsSchema?.objectValue?["properties"]?.objectValue?[key]?.objectValue?["default"] ?? .null
        return dgPluginSettingLiveText(draft: self.settingDrafts[key], savedValue: self.settingDraftCommittedValues[key], currentValue: current)
    }

    func prepareSettings() {
        guard case let .settings(id) = self.mode, !self.settingsPrepared else { return }
        self.settingsPrepared = true
        self.settingsLoading = true
        self.refresh()
        self.manager.prepareSettings(id: id, owner: self.settingsOwner) { [weak self] result in
            guard let self else { return }
            self.settingsLoading = false
            self.complete(result)
        }
    }

    func unbindNativeHost() {
        self.manager.unbindNativeRequest(owner: self.settingsOwner)
    }

    func closeSettings() {
        guard case let .settings(id) = self.mode else { return }
        for (setting, save) in self.settingDraftSaves { save.cancel(); self.saveSettingDraft(setting) }
        self.pendingSettingsCommand = nil
        self.settingsPrepared = false
        self.manager.closeSettings(id: id, owner: self.settingsOwner)
    }

    func bindNativeHost() {
        if case .rendered = self.mode { return }
        let reportError: (String, String, DGPluginError) -> Void = { [weak self] installationId, pageId, error in
            guard let self, let owner = self.controller else { return }
            // One alert at a time: a page whose handler fails on every keystroke would stack them.
            if let shown = self.callbackErrorAlert, shown.isNodeLoaded, shown.view.window != nil { return }
            let page = self.presentedPages[installationId + ":" + pageId]?.controller
            let presenter = page.flatMap { $0.isNodeLoaded && $0.view.window != nil ? $0 : nil } ?? owner
            guard presenter.isNodeLoaded, presenter.view.window != nil else { return }
            let alert = textAlertController(context: self.context, title: self.installation(installationId)?.manifest.name ?? self.tr("Плагин", "Plugin"), text: dgPluginErrorDescription(error, russian: self.russian), actions: [TextAlertAction(type: .defaultAction, title: self.tr("Закрыть", "Close"), action: {})])
            self.callbackErrorAlert = alert
            presenter.present(alert, in: .window(.root))
        }
        let request: DGPluginNativeRequest = { [weak self] installationId, method, params, validity, completion in
            guard let self, let controller = self.controller, controller.isNodeLoaded, controller.view.window != nil, validity() else { completion(.failure(DGPluginError(code: "cancelled", message: "plugin management screen is not active"))); return }
            guard method == "ui.toast" else { completion(.failure(DGPluginError(code: "feature_unavailable", message: "this adapter requires an active chat"))); return }
            guard let values = params.objectValue, Set(values.keys) == ["text"], let text = values["text"]?.stringValue, !text.isEmpty, text.utf16.count <= 512 else { completion(.failure(DGPluginError(code: "invalid_argument", message: "invalid plugin notice"))); return }
            let name = dgPluginNoticeTitle(pluginName: self.installation(installationId)?.manifest.name, russian: self.russian)
            guard validity() else { completion(.failure(DGPluginError(code: "cancelled", message: "plugin stopped"))); return }
            // A toast, not a modal alert: notices never block the screen.
            let page = self.presentedPages.first(where: { $0.key.hasPrefix(installationId + ":") })?.value.controller
            let presenter = page.flatMap { $0.isNodeLoaded && $0.view.window != nil ? $0 : nil } ?? controller
            presenter.present(UndoOverlayController(presentationData: self.context.sharedContext.currentPresentationData.with { $0 }, content: .info(title: String(name.prefix(64)), text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false }), in: .current)
            completion(.success(.null))
        }
        let render: DGPluginNativeRenderer = { [weak self] installationId, page, pluginName, validity, assets, callback, onClose in
            guard let self, let owner = self.controller, owner.isNodeLoaded, owner.view.window != nil, validity(), let pageId = page.objectValue?["id"]?.stringValue else { return .failure(DGPluginError(code: "cancelled", message: "plugin management screen is not active")) }
            do {
                let key = installationId + ":" + pageId
                let token = UUID()
                let closed = { [weak self] in
                    if self?.presentedPages[key]?.token == token { self?.presentedPages.removeValue(forKey: key) }
                    onClose()
                }
                let rendered: ViewController
                if let existing = self.presentedPages[key]?.controller, try dgUpdatePluginRenderedController(existing, page: page, pluginName: pluginName, validity: validity, onCallback: callback, assetProvider: assets, onClose: closed) { rendered = existing }
                else {
                    rendered = try dgPluginRenderedController(context: self.context, page: page, pluginName: pluginName, validity: validity, onCallback: callback, assetProvider: assets, onClose: closed)
                    guard validity() else { return .failure(DGPluginError(code: "cancelled", message: "plugin page cancelled")) }
                    owner.present(rendered, in: .window(.root))
                }
                self.presentedPages[key] = DGPluginPresentedPage(controller: rendered, token: token)
                return .success({ [weak self, weak rendered] in
                    if let self { guard self.presentedPages[key]?.token == token else { return }; self.presentedPages.removeValue(forKey: key) }
                    rendered?.dismiss()
                })
            } catch let error as DGPluginError { return .failure(error) }
            catch { return .failure(DGPluginError(code: "invalid_argument", message: "invalid plugin page")) }
        }
        self.manager.bindNativeRequest(owner: self.settingsOwner, render: render, callbackError: reportError, request: request)
    }

    func installation(_ id: String) -> DGPluginInstallation? {
        return self.manager.installations.first(where: { $0.id == id })
    }

    var title: String {
        switch self.mode {
        case .list: return self.tr("Плагины", "Plugins")
        case .blockedPublishers: return self.tr("Заблокированные издатели", "Blocked publishers")
        case .permissions: return self.tr("Возможности плагина", "Plugin capabilities")
        case .settings: return self.tr("Настройки плагина", "Plugin settings")
        case .logs: return self.tr("Логи плагина", "Plugin logs")
        case .advanced: return self.tr("Дополнительно", "Advanced")
        case let .details(id): return self.installation(id)?.manifest.name ?? self.tr("Плагин удалён", "Plugin removed")
        case let .rendered(state): return state.title
        }
    }

    func rows() -> [DGPluginRow] {
        var rows: [DGPluginRow] = []
        func add(_ section: Int32, _ kind: DGPluginRow.Kind, _ key: String, _ title: String, detail: String = "", value: Bool = false, enabled: Bool = true, icon: String = "") {
            rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: kind, key: key, title: title, detail: detail, value: value, enabled: enabled && !self.busy, iconKey: icon))
        }
        switch self.mode {
        case .list:
            if self.manager.pausedByPowerSaving { add(0, .text, "", self.tr("Плагины приостановлены: включено энергосбережение. Они запустятся, когда оно выключится.", "Plugins are paused while power saving is on. They start again when it turns off.")) }
            if let error = self.manager.persistenceError { add(0, .text, "", dgPluginStoredReason(error, russian: self.russian)) }
            add(0, .toggle, "global", self.tr("Плагины", "Plugins"), value: self.manager.globallyEnabled, icon: "__plugins")
            if !self.manager.blockedPublishers.isEmpty {
                add(0, .disclosure, "blocked", self.tr("Заблокированные издатели", "Blocked publishers"))
            }
            let installations = self.manager.installations
            if installations.count >= 5 {
                add(1, .input, "search", self.tr("Поиск", "Search"), detail: self.query)
            } else {
                self.query = ""
            }
            add(2, .header, "", self.tr("УСТАНОВЛЕННЫЕ", "INSTALLED"))
            let matches = installations.filter { self.query.isEmpty || ($0.manifest.name + " " + $0.manifest.id + " " + ($0.manifest.author?.name ?? "")).localizedCaseInsensitiveContains(self.query) }
            if matches.isEmpty && !self.query.isEmpty {
                add(2, .text, "", self.tr("Ничего не найдено", "Nothing found"))
            }
            for (index, item) in matches.enumerated() {
                let section = Int32(index + 2)
                let status = self.manager.globallyEnabled && [.failed, .quarantined, .permissionRequired, .removing].contains(item.state) ? " · " + self.stateText(item) : ""
                rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: .plugin, key: "details:" + item.id, title: item.manifest.name, detail: (item.manifest.author?.name ?? self.tr("Автор не указан", "Author not specified")) + " · " + item.manifest.version + status, value: item.enabled, enabled: !self.busy, iconKey: item.id, summary: item.manifest.description, toggleEnabled: self.manager.globallyEnabled && item.state != .removing && item.trust != "revoked"))
            }
        case let .details(id):
            guard let item = self.installation(id) ?? (self.pendingRemoval?.id == id ? self.pendingRemoval : nil) else { add(0, .text, "", self.tr("Этот плагин удалён.", "This plugin has been removed.")); break }
            self.appendCard(manifest: item.manifest, trust: item.trust, iconKey: id, add: add)
            add(4, .toggle, "enabled:" + id, self.tr("Включён", "Enabled"), value: item.enabled, enabled: self.manager.globallyEnabled && item.state != .removing && item.trust != "revoked")
            if self.manager.globallyEnabled { add(4, .text, "", self.stateText(item).dgSentenceStart) }
            if let error = item.lastError { add(4, .text, "", dgPluginStoredReason(error, russian: self.russian)) }
            add(5, .disclosure, "settings:" + id, self.tr("Настройки плагина", "Plugin settings"))
            add(5, .action, "share:" + id, self.tr("Поделиться", "Share"))
            let placements = Set(self.manager.commands.filter { $0.installationId == id }.map { $0.placement })
            var commandPlaces: [String] = []
            if !placements.isDisjoint(with: ["composer", "chatToolbar"]) { commandPlaces.append(self.tr("команды для чата — в меню, которое открывается долгим нажатием на аватар в шапке чата", "chat commands are in the menu that opens when you long-press the avatar in the chat header")) }
            if !placements.isDisjoint(with: ["messageMenu", "selection"]) { commandPlaces.append(self.tr("команды для сообщений — в меню сообщения", "message commands are in a message's menu")) }
            if !commandPlaces.isEmpty { add(6, .text, "", (commandPlaces.joined(separator: "; ") + ".").dgSentenceStart) }
            if let changelog = item.manifest.changelog, !changelog.isEmpty { add(7, .header, "", self.tr("ЧТО НОВОГО", "WHAT'S NEW")); add(7, .text, "", changelog) }
            add(8, .disclosure, "advanced:" + id, self.tr("Дополнительно", "Advanced"))
            add(9, .destructive, "remove:" + id, self.tr("Удалить плагин", "Remove plugin"))
        case let .advanced(id):
            guard let item = self.installation(id) else { break }
            add(0, .disclosure, "permissions:" + id, self.tr("Доступ к функциям", "Feature access"))
            add(1, .action, "reset:" + id, self.tr("Сбросить настройки и данные", "Reset settings and data"))
            add(2, .text, "", self.tr("Для обновления откройте новую версию плагина в чате.", "To update, open a new version of the plugin in a chat."))
            if self.manager.canRollback(id: id) { add(7, .action, "rollback:" + id, self.tr("Вернуться к предыдущей версии", "Restore previous version")) }
            if let publisher = self.manager.publisherIdentity(id: id), publisher.hasPrefix("ed25519:") {
                add(7, .action, "publisher:" + id, item.trust == "revoked" ? self.tr("Разблокировать издателя", "Unblock publisher") : self.tr("Заблокировать издателя", "Block publisher"))
            }
            add(8, .disclosure, "logs:" + id, self.tr("Логи плагина", "Plugin logs"))
            let diagnostics = self.manager.diagnostics(id: id)
            if !diagnostics.isEmpty {
                add(8, .header, "", self.tr("ЖУРНАЛ ОШИБОК", "ERROR HISTORY"))
                for entry in diagnostics.prefix(20) { add(8, .text, "", String(dgPluginStoredReason(entry, russian: self.russian).prefix(512))) }
            }
        case .blockedPublishers:
            let publishers = self.manager.blockedPublishers
            if publishers.isEmpty { add(0, .text, "", self.tr("Нет заблокированных издателей.", "No blocked publishers.")) }
            for (index, key) in publishers.enumerated() {
                add(Int32(index), .text, "", key)
                add(Int32(index), .action, "unblock:" + key, self.tr("Разблокировать издателя", "Unblock publisher"))
            }
        case let .logs(id):
            guard let item = self.installation(id) else { break }
            add(0, .header, "", item.manifest.name)
            let lines = self.manager.logs(id: id)
            if lines.isEmpty {
                add(0, .text, "", self.tr("Плагин пока ничего не записал в консоль.", "The plugin hasn't written to the console yet."))
            } else {
                for line in lines.reversed() { add(0, .text, "", line) }
            }
        case let .permissions(id):
            guard let item = self.installation(id) else { break }
            add(0, .text, "", self.tr("Без обязательных разрешений плагин не работает: если отключить одно из них, плагин выключится. После других изменений включённый плагин перезапускается.", "The plugin cannot run without its required permissions: turning one off turns the plugin off. Other changes restart a plugin that is on."))
            // A grant matches by capability, scope and origins, as in the host: an update may reword the reason of a
            // permission the user already granted.
            let granted = Set(item.grants.map(DGPluginPolicy.permissionKey))
            let settingsGrants = Set((item.settingsGrants ?? []).map(DGPluginPolicy.permissionKey))
            for (index, permission) in (item.manifest.permissions + item.manifest.optionalPermissions).enumerated() {
                let section = Int32(index + 1)
                let key = DGPluginPolicy.permissionKey(permission)
                let settingsOnly = !granted.contains(key) && settingsGrants.contains(key)
                add(section, .toggle, "grant:\(index)", dgPluginPermissionTitle(permission, russian: self.russian), value: granted.contains(key) || settingsOnly, enabled: item.trust != "revoked")
                var detail = dgPluginPermissionDetail(permission, required: index < item.manifest.permissions.count, russian: self.russian)
                if settingsOnly {
                    detail += "\n" + self.tr("Разрешено только в настройках плагина.", "Allowed only in plugin settings.")
                }
                add(section, .text, "", permission.reason.isEmpty ? detail : detail + "\n" + permission.reason)
            }
        case let .settings(id):
            guard let item = self.installation(id) else { break }
            if self.settingsDigest != item.digest {
                self.settingDraftSaves.values.forEach { $0.cancel() }
                self.settingDraftSaves.removeAll()
                self.settingDraftRevisions.removeAll()
                self.savingDrafts.removeAll()
                self.settingDrafts.removeAll()
                self.settingDraftCommittedValues.removeAll()
                self.invalidNumericDrafts.removeAll()
                self.pendingSettingsCommand = nil
                self.settingsDigest = item.digest
            }
            let properties = item.manifest.settingsSchema?.objectValue?["properties"]?.objectValue ?? [:]
            let commands = self.manager.commands.filter { $0.installationId == id && $0.placement == "settings" }
            for command in commands { add(0, .action, "command:" + command.registrationId.uuidString, command.title) }
            if commands.isEmpty && self.manager.pausedByPowerSaving && item.settingsGrants?.contains(where: { $0.capability == "ui.contribute" }) == true {
                add(0, .text, "", self.tr("Команды плагина недоступны в режиме энергосбережения.", "Plugin commands are unavailable in Low Power Mode."))
            } else if properties.isEmpty && commands.isEmpty {
                add(0, .text, "", self.settingsLoading ? self.tr("Загрузка настроек…", "Loading settings…") : self.tr("У плагина нет настроек.", "This plugin has no settings."))
            }
            for (index, key) in properties.keys.sorted().enumerated() {
                guard let schema = properties[key]?.objectValue else { continue }
                let title = schema["title"]?.stringValue ?? key
                let value = item.settings[key] ?? schema["default"] ?? .null
                let section = Int32(index + 1)
                if case .array? = schema["enum"] {
                    add(section, .disclosure, "enum:" + key, title, detail: self.settingText(value))
                    continue
                }
                switch schema["type"]?.stringValue {
                case "boolean":
                    if case let .bool(flag) = value {
                        add(section, .toggle, "setting:" + key, title, value: flag)
                    } else {
                        add(section, .disclosure, "enum:" + key, title, detail: self.tr("Не задано", "Not set"))
                    }
                case "string":
                    let limit = Int(min(4096, max(0, schema["maxLength"]?.uiNumberValue ?? 4096)))
                    rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: .multiline, key: "setting:" + key, title: title, detail: self.settingDrafts[key] ?? self.settingText(value), maxText: limit))
                case "number", "integer":
                    if dgPluginSettingDisplayedDraft(self.settingDrafts[key], savedValue: self.settingDraftCommittedValues[key], currentValue: value) == nil {
                        self.settingDrafts.removeValue(forKey: key)
                        self.settingDraftCommittedValues.removeValue(forKey: key)
                    }
                    if self.settingDrafts[key] == nil, let bounds = dgPluginIntegerStepper(schema, current: value.uiNumberValue) {
                        rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: .stepper, key: "setting:" + key, title: title, number: bounds.value, minimum: bounds.minimum, maximum: bounds.maximum, step: 1))
                    } else { add(section, .input, "setting:" + key, title, detail: self.settingDrafts[key] ?? self.settingText(value)) }
                    if self.invalidNumericDrafts.contains(key) {
                        add(section, .text, "", self.tr("Значение не сохранено. Проверьте формат и диапазон числа.", "Value not saved. Check the number format and range."))
                    }
                default:
                    add(section, .text, "", title + ": " + self.tr("этот тип настройки пока недоступен", "this setting type is unavailable"))
                }
                if let description = schema["description"]?.stringValue { add(section, .text, "", description) }
            }
        case let .rendered(state):
            guard state.validity() else { add(0, .text, "", self.tr("Плагин остановлен или доступ отозван. Закройте эту страницу.", "The plugin stopped or permission was revoked. Close this page.")); break }
            add(0, .text, "", self.tr("Страница плагина «", "A page of the plugin “") + state.pluginName + self.tr("». Не вводите здесь коды входа и пароли от Telegram.", "”. Do not enter Telegram login codes or passwords here."))
            var section: Int32 = 1
            func append(_ nodes: [DGPluginRenderNode]) {
                for node in nodes {
                    let key = "render:" + node.id
                    let value = state.values[node.id] ?? node.value
                    switch node.type {
                    case "section", "list":
                        section += 1
                        if !node.title.isEmpty { add(section, .header, "", node.title) }
                        if !node.text.isEmpty { add(section, .text, "", node.text) }
                        append(node.children)
                        section += 1
                    case "text": add(section, .text, "", node.text.isEmpty ? node.title : node.text)
                    case "markdown": add(section, .markdown, "", node.text)
                    case "button": add(section, .action, key, node.title)
                    case "toggle": add(section, .toggle, key, node.title, value: value == .bool(true))
                    case "input", "multiline":
                        rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: node.type == "input" ? .input : .multiline, key: key, title: node.title, detail: self.settingText(value), inputToken: state.inputToken(for: node.id)))
                    case "slider", "stepper":
                        rows.append(DGPluginRow(index: Int32(rows.count), section: section, kind: node.type == "slider" ? .slider : .stepper, key: key, title: node.title, number: value.uiNumberValue ?? node.minimum, minimum: node.minimum, maximum: node.maximum, step: node.step, inputToken: state.inputToken(for: node.id)))
                    case "image": add(section, .image, "", node.title, icon: node.asset ?? "")
                    case "select": add(section, .disclosure, key, node.title, detail: node.options.first(where: { $0.value == value })?.title ?? self.settingText(value))
                    default: break
                    }
                }
            }
            append(state.nodes)
        }
        return rows.map { row in var row = row; row.epoch = self.sequence; row.settingsDigest = self.settingsDigest; return row }
    }

    private func appendCard(manifest: DGPluginManifest, trust: String, iconKey: String, add: (Int32, DGPluginRow.Kind, String, String, String, Bool, Bool, String) -> Void) {
        let author = manifest.author.map { $0.name + ($0.username.map { " (@\($0))" } ?? "") } ?? self.tr("не указан", "not specified")
        add(0, .card, "", manifest.name, author + " · " + manifest.version + (trust == "revoked" ? "\n" + self.tr("Издатель заблокирован", "Publisher blocked") : ""), false, true, iconKey)
    }

    private func settingText(_ value: DGPluginJSON) -> String {
        switch value { case let .string(text): return text; case let .number(number): return dgPluginNumericText(number); case let .bool(value): return value ? self.tr("Да", "Yes") : self.tr("Нет", "No"); default: return "" }
    }

    private func stateText(_ item: DGPluginInstallation) -> String {
        if !self.manager.globallyEnabled { return self.tr("выполнение остановлено для всех плагинов", "all plugin execution is stopped") }
        if item.enabled && item.state == .installedDisabled && self.manager.pausedByPowerSaving { return self.tr("приостановлен: энергосбережение", "paused: power saving") }
        switch item.state {
        case .running: return self.tr("работает", "running")
        case .starting: return self.tr("запускается", "starting")
        case .failed: return self.tr("ошибка выполнения", "execution failed")
        case .quarantined: return self.tr("изолирован после сбоя", "quarantined after failure")
        case .permissionRequired: return self.tr("включите и подтвердите доступ", "enable and confirm access")
        case .incompatible: return self.tr("несовместим", "incompatible")
        case .updating: return self.tr("обновляется", "updating")
        case .removing: return self.tr("удаление не завершено, повторите удаление", "removal incomplete, retry deletion")
        case .removed: return self.tr("удалён", "removed")
        default: return self.tr("выключен", "disabled")
        }
    }

    func cardDescription() -> String {
        switch self.mode {
        case let .details(id): return self.installation(id)?.manifest.description ?? self.pendingRemoval?.manifest.description ?? ""
        default: return ""
        }
    }

    func icon(_ key: String, size: CGFloat = 40) -> UIImage {
        guard let item = self.installation(key) ?? (self.pendingRemoval?.id == key ? self.pendingRemoval : nil) else {
            return dgPluginIcon(data: nil, id: key, name: "dg", size: size)
        }
        let cacheKey = (item.digest + ":" + String(describing: size)) as NSString
        if let image = dgPluginInstalledIconCache.object(forKey: cacheKey) { return image }
        let data = self.manager.iconData(id: key)
        let image = dgPluginIcon(data: data, id: item.manifest.id, name: item.manifest.name, size: size)
        if let bitmap = image.cgImage, self.installation(key)?.digest == item.digest, data != nil || item.manifest.icon == nil {
            dgPluginInstalledIconCache.setObject(image, forKey: cacheKey, cost: bitmap.bytesPerRow * bitmap.height)
        }
        return image
    }

    func action(_ key: String) {
        guard !self.busy else { return }
        if key.hasPrefix("render:"), case let .rendered(state) = self.mode, let node = state.node(String(key.dropFirst(7))), state.validity() {
            if node.type == "select" {
                self.presentChoices(title: node.title, titles: node.options.map { $0.title }) { [weak self] index in
                    let choice = node.options[index]
                    guard let self, case let .rendered(current) = self.mode, current.validity(),
                          let selected = current.node(node.id), selected.type == "select", selected.callbackId == node.callbackId,
                          selected.options.contains(where: { $0.value == choice.value && $0.title == choice.title }) else { return }
                    current.invoke(selected, value: choice.value)
                    self.refresh()
                }
            } else { state.invoke(node, value: .null) }
            return
        }
        if key == "blocked" { self.push(.blockedPublishers); return }
        if key.hasPrefix("unblock:"), case .blockedPublishers = self.mode {
            let identity = String(key.dropFirst(8))
            guard self.manager.blockedPublishers.contains(identity) else { return }
            self.confirm(title: self.tr("Разблокировать издателя?", "Unblock publisher?"), text: identity, destructive: false) { [weak self] in
                self?.manager.setPublisherRevoked(identity, revoked: false) { [weak self] result in self?.complete(result) }
            }
            return
        }
        if key.hasPrefix("details:") { self.push(.details(String(key.dropFirst(8)))); return }
        if key.hasPrefix("permissions:") { self.push(.permissions(String(key.dropFirst(12)))); return }
        if key.hasPrefix("settings:") { self.push(.settings(String(key.dropFirst(9)))); return }
        if key.hasPrefix("logs:") { self.push(.logs(String(key.dropFirst(5)))); return }
        if key.hasPrefix("advanced:") { self.push(.advanced(String(key.dropFirst(9)))); return }
        if key.hasPrefix("share:") { self.share(String(key.dropFirst(6))); return }
        if key.hasPrefix("remove:") {
            let id = String(key.dropFirst(7))
            self.confirm(title: self.tr("Удалить плагин «", "Remove plugin “") + (self.installation(id)?.manifest.name ?? "") + self.tr("»?", "”?"), text: self.tr("Код и данные этого плагина для всех аккаунтов на устройстве будут удалены. Это действие нельзя отменить.", "This plugin's code and data for every account on this device will be removed. This cannot be undone."), destructive: true) { [weak self] in
                guard let self else { return }
                self.pendingRemoval = self.installation(id)
                self.busy = true
                self.refresh()
                self.manager.remove(id: id) { [weak self] result in
                    guard let self else { return }
                    self.busy = false
                    self.pendingRemoval = nil
                    switch result {
                    case .success: self.returnToListAfterRemoval()
                    case .failure: self.complete(result)
                    }
                }
            }
        } else if key.hasPrefix("reset:") {
            let id = String(key.dropFirst(6))
            self.confirm(title: self.tr("Сбросить данные плагина?", "Reset plugin data?"), text: self.tr("Настройки и локальные данные плагина для текущего аккаунта будут удалены. Плагин будет остановлен.", "The plugin's settings and local data for this account will be removed. The plugin will stop."), destructive: true) { [weak self] in
                self?.manager.resetData(id: id) { [weak self] result in self?.complete(result) }
            }
        } else if key.hasPrefix("rollback:") {
            let id = String(key.dropFirst(9))
            self.confirm(title: self.tr("Вернуться к предыдущей версии?", "Restore previous version?"), text: self.tr("Плагин выключится на всех аккаунтах устройства. Настройки и данные плагина во всех аккаунтах вернутся к состоянию на момент обновления. Более поздние изменения будут потеряны. Проверьте разрешения перед повторным включением.", "The plugin will stop for all accounts on this device. Plugin settings and data for every account will revert to the time of the update. Later changes will be lost. Review permissions before enabling it again."), destructive: true) { [weak self] in
                self?.manager.rollback(id: id) { [weak self] result in self?.complete(result) }
            }
        } else if key.hasPrefix("publisher:") {
            let id = String(key.dropFirst(10))
            guard let identity = self.manager.publisherIdentity(id: id), identity.hasPrefix("ed25519:") else { return }
            let revoked = self.installation(id)?.trust != "revoked"
            self.confirm(title: revoked ? self.tr("Заблокировать издателя?", "Block publisher?") : self.tr("Разблокировать издателя?", "Unblock publisher?"), text: self.tr("Это изменит доверие ко всем плагинам этого ключа на устройстве. Блокировка немедленно остановит их.", "This changes trust for every plugin signed by this key on this device. Blocking stops them immediately."), destructive: revoked) { [weak self] in
                self?.manager.setPublisherRevoked(identity, revoked: revoked) { [weak self] result in self?.complete(result) }
            }
        } else if key.hasPrefix("command:"), case let .settings(id) = self.mode {
            guard self.pendingSettingsCommand == nil, let command = self.manager.commands.first(where: {
                $0.installationId == id && $0.placement == "settings" && $0.registrationId.uuidString == String(key.dropFirst(8))
            }) else { return }
            self.pendingSettingsCommand = command
            for setting in Array(self.settingDraftRevisions.keys) {
                self.settingDraftSaves[setting]?.cancel()
                self.saveSettingDraft(setting)
            }
            self.runPendingSettingsCommand()
        } else if key.hasPrefix("enum:"), case let .settings(id) = self.mode, let item = self.installation(id) {
            let setting = String(key.dropFirst(5))
            guard let schema = item.manifest.settingsSchema?.objectValue?["properties"]?.objectValue?[setting]?.objectValue else { return }
            let choices: [DGPluginJSON]
            if case let .array(values)? = schema["enum"], values.count <= 32 {
                choices = values
            } else if schema["type"] == .string("boolean") {
                choices = [.bool(true), .bool(false)]
            } else { return }
            let title = schema["title"]?.stringValue ?? setting
            self.presentChoices(title: title, titles: choices.map { self.settingText($0) }) { [weak self] index in
                self?.manager.updateSetting(id: id, key: setting, value: choices[index], reviewedDigest: item.digest) { [weak self] result in self?.complete(result) }
            }
        }
    }

    private func presentChoices(title: String, titles: [String], select: @escaping (Int) -> Void) {
        guard let controller = self.controller else { return }
        controller.view.endEditing(true)
        let sheet = ActionSheetController(presentationData: self.context.sharedContext.currentPresentationData.with { $0 })
        var items: [ActionSheetItem] = [ActionSheetTextItem(title: title, parseMarkdown: false)]
        for (index, label) in titles.enumerated() {
            items.append(ActionSheetButtonItem(title: label.isEmpty ? self.tr("Пустое значение", "Empty value") : label) { [weak sheet] in
                sheet?.dismissAnimated()
                select(index)
            })
        }
        let cancel = ActionSheetButtonItem(title: self.tr("Отмена", "Cancel"), font: .bold) { [weak sheet] in sheet?.dismissAnimated() }
        sheet.setItemGroups([ActionSheetItemGroup(items: items), ActionSheetItemGroup(items: [cancel])])
        controller.present(sheet, in: .window(.root))
    }

    func toggle(_ key: String, _ value: Bool) {
        guard !self.busy else { return }
        if key.hasPrefix("render:"), case let .rendered(state) = self.mode, let node = state.node(String(key.dropFirst(7))), node.type == "toggle" { state.invoke(node, value: .bool(value)); self.refresh(); return }
        if key == "global" { self.manager.setGloballyEnabled(value); return }
        if key.hasPrefix("enabled:") {
            let id = String(key.dropFirst(8))
            guard self.manager.globallyEnabled, let item = self.installation(id) else { self.refresh(); return }
            // Turning a plugin on grants the required permissions it does not hold yet: all of them the first time, the
            // ones an update added, the ones the user revoked. The switch names them and asks first.
            let granted = Set(item.grants.map(DGPluginPolicy.permissionKey))
            let missing = value ? item.manifest.permissions.filter({ !granted.contains(DGPluginPolicy.permissionKey($0)) }) : []
            let enable = { [weak self] in
                guard let self else { return }
                let request = UUID()
                self.enableRequests[id] = request
                self.manager.setEnabled(id: id, enabled: value, reviewedDigest: item.digest, approved: missing) { [weak self] result in
                    guard let self, self.enableRequests[id] == request else { return }
                    self.enableRequests.removeValue(forKey: id)
                    self.complete(result)
                }
            }
            if missing.isEmpty {
                enable()
            } else if let controller = self.controller {
                dgConfirmPluginAccess(context: self.context, controller: controller, name: item.manifest.name, missing: missing, cancel: { [weak self] in self?.refresh() }, enable: enable)
            } else {
                self.refresh()
            }
        } else if key.hasPrefix("grant:"), case let .permissions(id) = self.mode, let item = self.installation(id), let index = Int(key.dropFirst(6)) {
            let requested = item.manifest.permissions + item.manifest.optionalPermissions
            guard requested.indices.contains(index) else { return }
            self.manager.setGrant(id: id, permission: requested[index], granted: value, reviewedDigest: item.digest) { [weak self] result in
                self?.complete(result)
            }
        } else if key.hasPrefix("setting:"), case let .settings(id) = self.mode, let item = self.installation(id) {
            self.manager.updateSetting(id: id, key: String(key.dropFirst(8)), value: .bool(value), reviewedDigest: item.digest) { [weak self] result in self?.complete(result) }
        }
    }

    func input(_ key: String, _ value: String, digest: String?) {
        if key.hasPrefix("render:"), case let .rendered(state) = self.mode, let node = state.node(String(key.dropFirst(7))), node.type == "input" || node.type == "multiline" { state.invoke(node, value: .string(String(value.prefix(4096)))); return }
        if key == "search" { self.query = String(value.prefix(128)); self.refresh(); return }
        guard key.hasPrefix("setting:"), case let .settings(id) = self.mode, let digest, digest == self.settingsDigest, digest == self.installation(id)?.digest else { return }
        let setting = String(key.dropFirst(8))
        self.pendingSettingsCommand = nil
        self.settingDraftCommittedValues.removeValue(forKey: setting)
        self.settingDraftRevisions[setting] = UUID()
        self.settingDrafts[setting] = String(String.UnicodeScalarView(value.unicodeScalars.prefix(4096)))
        self.settingDraftSaves[setting]?.cancel()
        let save = DispatchWorkItem { [weak self] in self?.saveSettingDraft(setting) }
        self.settingDraftSaves[setting] = save
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: save)
    }

    private func saveSettingDraft(_ setting: String) {
        self.settingDraftSaves.removeValue(forKey: setting)
        guard case let .settings(id) = self.mode, let digest = self.settingsDigest, let item = self.installation(id), item.digest == digest, let text = self.settingDrafts[setting] else { return }
        guard let revision = self.settingDraftRevisions[setting], self.savingDrafts[setting] != revision else { return }
        let schema = item.manifest.settingsSchema?.objectValue?["properties"]?.objectValue?[setting]
        let value: DGPluginJSON
        do { value = try dgPluginSettingDraftValue(text, schema: schema) }
        catch {
            self.pendingSettingsCommand = nil
            if self.invalidNumericDrafts.insert(setting).inserted { self.refresh() }
            return
        }
        if self.invalidNumericDrafts.remove(setting) != nil { self.refresh() }
        self.savingDrafts[setting] = revision
        self.manager.updateSetting(id: id, key: setting, value: value, reviewedDigest: digest) { [weak self] result in
            guard let self, self.savingDrafts[setting] == revision else { return }
            self.savingDrafts.removeValue(forKey: setting)
            guard self.settingDraftRevisions[setting] == revision else { return }
            if case .failure = result { self.pendingSettingsCommand = nil }
            // A newer draft typed while this one was saving stays shown.
            if case .success = result {
                self.settingDraftRevisions.removeValue(forKey: setting)
                if schema?.objectValue?["type"]?.stringValue == "string" {
                    self.settingDrafts.removeValue(forKey: setting)
                } else {
                    self.settingDraftCommittedValues[setting] = value
                }
            }
            self.complete(result)
            self.runPendingSettingsCommand()
        }
    }

    func number(_ key: String, _ value: Double, digest: String?) {
        guard case let .settings(id) = self.mode, let item = self.installation(id), item.digest == digest else { return }
        self.manager.updateSetting(id: id, key: String(key.dropFirst(8)), value: .number(value), reviewedDigest: item.digest) { [weak self] result in self?.complete(result) }
    }

    private func returnToListAfterRemoval() {
        if let navigation = self.controller?.navigationController as? NavigationController {
            for (index, candidate) in navigation.viewControllers.enumerated().reversed() {
                guard let candidate = candidate as? ViewController, let page = dgPluginPages.object(forKey: candidate), case .list = page.mode else { continue }
                navigation.setViewControllers(Array(navigation.viewControllers.prefix(index + 1)), animated: true)
                return
            }
        }
        self.mode = .list
        self.refresh()
    }

    private func runPendingSettingsCommand() {
        guard self.settingDraftRevisions.isEmpty, let command = self.pendingSettingsCommand, case let .settings(id) = self.mode else { return }
        self.pendingSettingsCommand = nil
        self.bindNativeHost()
        self.manager.runCommand(installationId: id, commandId: command.id, registrationId: command.registrationId, input: .null) { [weak self] result in self?.complete(result) }
    }

    private func share(_ id: String) {
        self.busy = true
        self.refresh()
        self.manager.exportPackage(id: id) { [weak self] result in
            guard let self else { return }
            switch result {
            case let .failure(error): self.busy = false; self.showError(error); self.refresh()
            case let .success(package):
                let context = self.context
                DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                    let resource = LocalFileMediaResource(fileId: Int64.random(in: Int64.min ... Int64.max))
                    let resourceId = EngineMediaResource.Id(resource.id)
                    context.engine.resources.storeResourceData(id: resourceId, data: package.data, synchronous: true)
                    let stored = context.engine.resources.completedResourcePath(id: resourceId) != nil
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        self.busy = false
                        self.refresh()
                        guard stored else {
                            self.showError(DGPluginError(code: "storage_error", message: "unable to prepare the plugin file"))
                            return
                        }
                        guard let controller = self.controller, controller.isNodeLoaded, controller.view.window != nil else { return }
                        let file = TelegramMediaFile(fileId: EngineMedia.Id(namespace: Namespaces.Media.LocalFile, id: resource.fileId), partialReference: nil, resource: resource, previewRepresentations: [], videoThumbnails: [], immediateThumbnailData: nil, mimeType: "application/octet-stream", size: Int64(package.data.count), attributes: [.FileName(fileName: package.fileName)], alternativeRepresentations: [])
                        let share = context.sharedContext.makeShareScreen(context: context, params: ShareControllerParams(subject: .media(.standalone(media: file), nil), externalShare: false))
                        controller.present(share, in: .window(.root))
                    }
                }
            }
        }
    }

    private func complete(_ result: Result<Void, DGPluginError>) {
        if case let .failure(error) = result, error.code != "cancelled" { self.showError(error) }
        self.refresh()
    }

    private func showError(_ error: DGPluginError) {
        guard let controller = self.controller else { return }
        controller.present(textAlertController(context: self.context, title: self.tr("Не удалось", "Unable to complete"), text: dgPluginErrorDescription(error, russian: self.russian), actions: [TextAlertAction(type: .defaultAction, title: self.tr("Закрыть", "Close"), action: {})]), in: .window(.root))
    }

    private func confirm(title: String, text: String, destructive: Bool, action: @escaping () -> Void) {
        self.controller?.present(textAlertController(context: self.context, title: title, text: text, actions: [TextAlertAction(type: .genericAction, title: self.tr("Отмена", "Cancel"), action: {}), TextAlertAction(type: destructive ? .destructiveAction : .defaultAction, title: self.tr("Подтвердить", "Confirm"), action: action)]), in: .window(.root))
    }

    private func push(_ mode: DGPluginPageMode) {
        (self.controller?.navigationController as? NavigationController)?.pushViewController(dgMakePluginPage(context: self.context, mode: mode))
    }
}

func dgConfirmPluginAccess(context: AccountContext, controller: ViewController, name: String, missing: [DGPluginPermission], cancel: @escaping () -> Void, enable: @escaping () -> Void) {
    let russian = context.sharedContext.currentPresentationData.with { $0.strings.primaryComponent.languageCode.hasPrefix("ru") }
    let lines = missing.map { permission -> String in
        let line = "• " + dgPluginPermissionTitle(permission, russian: russian)
        return permission.origins.isEmpty ? line : line + " (" + permission.origins.joined(separator: ", ") + ")"
    }
    let title = russian ? "Включить «\(name)»?" : "Turn on “\(name)”?"
    let text = lines.joined(separator: "\n")
    controller.view.endEditing(true)
    controller.present(dgPluginConfirmationController(context: context, title: title, text: text, confirmTitle: russian ? "Разрешить" : "Allow", cancel: cancel, confirm: enable), in: .window(.root))
}

private final class DGPluginPageController: ItemListController {
    var standalone = false
    private var appeared = false
    private var closing = false

    override func loadDisplayNode() {
        super.loadDisplayNode()
        if self.standalone { self.isOpaqueWhenInOverlay = false }
    }

    func animateFirstAppearance() {
        guard self.standalone, !self.appeared, !self.closing else { return }
        self.appeared = true
        let fade = UIAccessibility.isReduceMotionEnabled
        if fade { self.view.alpha = 0 }
        else { self.view.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height) }
        UIView.animate(withDuration: fade ? 0.15 : 0.3, delay: 0, options: [.curveEaseOut, .beginFromCurrentState, .allowUserInteraction], animations: {
            self.view.alpha = 1
            self.view.transform = .identity
        })
    }

    override func dismiss(completion: (() -> Void)? = nil) {
        guard self.standalone, self.appeared, self.viewIfLoaded?.window != nil else {
            super.dismiss(completion: completion)
            return
        }
        guard !self.closing else { return }
        self.closing = true
        let fade = UIAccessibility.isReduceMotionEnabled
        UIView.animate(withDuration: fade ? 0.15 : 0.22, delay: 0, options: [.curveEaseIn, .beginFromCurrentState], animations: {
            if fade { self.view.alpha = 0 }
            else { self.view.transform = CGAffineTransform(translationX: 0, y: self.view.bounds.height) }
        }, completion: { [weak self] _ in
            self?.presentingViewController?.dismiss(animated: false, completion: completion)
        })
    }
}

private let dgPluginPages = NSMapTable<ViewController, DGPluginPage>.weakToWeakObjects()

private func dgMakePluginPage(context: AccountContext, mode: DGPluginPageMode) -> ItemListController {
    let page = DGPluginPage(context: context, mode: mode)
    return dgMakePluginPage(page: page)
}

private func dgMakePluginPage(page: DGPluginPage, standalone: Bool = false) -> ItemListController {
    let context = page.context
    dgBindPluginAccount(context: context)
    // On the main queue: the state reads the page and its controller, and the theme can change on another queue.
    let signal = combineLatest(context.sharedContext.presentationData, page.revision.get())
    |> deliverOnMainQueue
    |> map { [page] presentationData, _ -> (ItemListControllerState, (ItemListNodeState, Any)) in
        let data = ItemListPresentationData(presentationData)
        let close = ItemListNavigationButton(content: .text(page.tr("Закрыть", "Close")), style: .regular, enabled: !page.busy, action: { [weak page] in
            guard let controller = page?.controller else { return }
            if case let .rendered(state)? = page?.mode { state.close() }
            if let navigation = controller.navigationController as? NavigationController { let _ = navigation.popViewController(animated: true) }
            else { controller.dismiss() }
        })
        // Inside a navigation stack the bar already has a button of its own: back for a pushed page, a cross for a
        // sheet. «Закрыть» is only for a page presented on its own, such as a plugin's page over the chat, where
        // nothing else leads out. A page joins its stack before it first builds this state.
        let showClose = standalone || page.controller?.navigationController == nil
        let state = ItemListControllerState(presentationData: data, title: .text(page.title), leftNavigationButton: nil, rightNavigationButton: showClose ? close : nil, backNavigationButton: ItemListBackButton(title: presentationData.strings.Common_Back))
        return (state, (ItemListNodeState(presentationData: data, entries: page.rows(), style: .blocks, animateChanges: false), page))
    }
    let controller = DGPluginPageController(context: context, state: signal)
    controller.standalone = standalone
    if standalone { controller.isOpaqueWhenInOverlay = false }
    controller.alwaysSynchronous = true
    page.controller = controller
    controller.didAppear = { [weak page, weak controller] firstTime in
        if firstTime { controller?.animateFirstAppearance() }
        page?.bindNativeHost()
        page?.prepareSettings()
    }
    dgPluginPages.setObject(page, forKey: controller)
    controller.didDisappear = { [weak page, weak controller] _ in
        guard let page, let controller else { return }
        if let navigation = controller.navigationController, navigation.viewControllers.contains(where: { $0 === controller }) { return }
        page.unbindNativeHost()
        page.closeSettings()
        if case let .rendered(state) = page.mode { state.close() }
    }
    return controller
}

public func dgPluginsController(context: AccountContext) -> ViewController {
    return dgMakePluginPage(context: context, mode: .list)
}

public func dgPluginInstallController(context: AccountContext, package: DGVerifiedPluginPackage) -> ViewController {
    return DGPluginInstallController(context: context, package: package)
}

func dgInstalledPluginSettingsController(context: AccountContext, id: String) -> ViewController {
    return dgMakePluginPage(page: DGPluginPage(context: context, mode: .settings(id)), standalone: true)
}

public func dgPluginRenderedController(context: AccountContext, page: DGPluginJSON, pluginName: String, validity: @escaping () -> Bool, onCallback: @escaping (String, DGPluginJSON) -> Void, assetProvider: @escaping (String) -> Data? = { _ in nil }, onClose: (() -> Void)? = nil) throws -> ViewController {
    guard validity() else { throw DGPluginError(code: "cancelled", message: "plugin page is no longer current") }
    let envelope = dgPluginNativePageEnvelope(page)
    let state = try DGPluginRenderedState(page: envelope.page, pluginName: pluginName, validity: validity, assetProvider: assetProvider, onClose: onClose, callback: onCallback)
    let session = DGPluginPage(context: context, mode: .rendered(state))
    session.renderedAccent = dgPluginAccent(envelope.accent)
    session.renderedImages = try dgPluginResolveImages(state)
    return dgMakePluginPage(page: session, standalone: true)
}

public func dgUpdatePluginRenderedController(_ controller: ViewController, page: DGPluginJSON, pluginName: String, validity: @escaping () -> Bool, onCallback: @escaping (String, DGPluginJSON) -> Void, assetProvider: @escaping (String) -> Data? = { _ in nil }, onClose: (() -> Void)? = nil) throws -> Bool {
    guard validity(), let session = dgPluginPages.object(forKey: controller), case let .rendered(oldState) = session.mode else { return false }
    let envelope = dgPluginNativePageEnvelope(page)
    let state = try DGPluginRenderedState(page: envelope.page, pluginName: pluginName, validity: validity, assetProvider: assetProvider, onClose: onClose, callback: onCallback)
    let images = try dgPluginResolveImages(state)
    guard validity() else { return false }
    state.inheritInputs(from: oldState, acknowledgedThrough: envelope.inputTime)
    oldState.supersede()
    session.mode = .rendered(state)
    session.renderedImages = images
    session.renderedAccent = dgPluginAccent(envelope.accent)
    session.refresh()
    return true
}

private func dgPluginAccent(_ name: String?) -> UIColor? {
    switch name { case "blue": return .systemBlue; case "green": return .systemGreen; case "purple": return .systemPurple; case "orange": return .systemOrange; default: return nil }
}

private func dgPluginResolveImages(_ state: DGPluginRenderedState) throws -> [String: UIImage] {
    var images: [String: UIImage] = [:]
    func visit(_ nodes: [DGPluginRenderNode]) throws {
        for node in nodes {
            if let handle = node.asset {
                if images[handle] != nil { continue }
                guard images.count < 8 else { throw DGPluginError(code: "quota_exceeded", message: "too many local images") }
                guard state.validity(), let data = state.assetProvider(handle), let image = dgPluginRasterImage(data: data, maximumPixelSize: 512) else { throw DGPluginError(code: "stale_handle", message: "local image asset is unavailable") }
                images[handle] = image
            }
            try visit(node.children)
        }
    }
    try visit(state.nodes)
    return images
}

private let dgPluginMemoryObserver = NotificationCenter.default.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: nil) { _ in
    dgPluginDocumentIconCache.removeAllObjects()
    dgPluginInstalledIconCache.removeAllObjects()
    DGPluginManager.handleMemoryWarning()
}

private var dgPluginAccountBindings: [String: Disposable] = [:]

public func dgRemovePluginAccount(key: String) {
    precondition(Thread.isMainThread)
    dgPluginAccountBindings.removeValue(forKey: key)?.dispose()
    dgPluginDocumentImports.removeValue(forKey: key)?.finish(nil)
    DGPluginManager.removeAccount(key: key)
}

public func dgBindPluginAccount(context: AccountContext) {
    precondition(Thread.isMainThread)
    let key = String(context.account.id.int64)
    _ = dgPluginMemoryObserver
    guard dgPluginAccountBindings[key] == nil else { return }
    let manager = DGPluginManager.shared(accountKey: key)
    manager.setPowerSaving(context.sharedContext.energyUsageSettings.enhancedPowerSaving)
    dgPluginAccountBindings[key] = (combineLatest(context.sharedContext.applicationBindings.applicationInForeground, context.sharedContext.presentationData)
    |> deliverOnMainQueue).start(next: { foreground, presentation in
        manager.updateEnvironment(locale: presentation.strings.primaryComponent.languageCode, appearance: presentation.theme.overallDarkAppearance ? "dark" : "light")
        manager.setForegroundActive(foreground)
    })
}

private var dgPluginDocumentImports: [String: DGPluginDocumentOperation<DGVerifiedPluginPackage>] = [:]

public func dgOpenPluginDocument(context: AccountContext, file: FileMediaReference, present: @escaping (ViewController) -> Void, presentOverlay: @escaping (ViewController) -> Void) -> Bool {
    let fileName = file.media.fileName ?? ""
    guard dgIsPluginDocument(fileName: fileName) else { return false }
    precondition(Thread.isMainThread)
    let presentationData = context.sharedContext.currentPresentationData.with { $0 }
    let russian = presentationData.strings.primaryComponent.languageCode.hasPrefix("ru")
    let showError: (String) -> Void = { text in
        presentOverlay(textAlertController(context: context, title: russian ? "Не удалось открыть плагин" : "Unable to open plugin", text: text, actions: [TextAlertAction(type: .defaultAction, title: presentationData.strings.Common_OK, action: {})]))
    }
    let key = String(context.account.id.int64)
    dgPluginDocumentImports[key]?.finish(nil)
    let limit = 8 * 1024 * 1024
    if let size = file.media.size, size > Int64(limit) {
        showError(russian ? "Файл плагина больше 8 МБ." : "The plugin file is larger than 8 MB.")
        return true
    }
    var cancel: (() -> Void)?
    let overlay = OverlayStatusController(style: presentationData.theme.overallDarkAppearance ? .dark : .light, type: .loading(cancelled: { cancel?() }))
    let operation = DGPluginDocumentOperation<DGVerifiedPluginPackage> { [weak overlay] result in
        dgPluginDocumentImports.removeValue(forKey: key)
        overlay?.dismiss()
        guard let result else { return }
        switch result {
        case let .success(package):
            present(dgPluginInstallController(context: context, package: package))
        case let .failure(error):
            showError(error.code == "validation_timeout" ? (russian ? "Не удалось подготовить плагин за 30 секунд. Откройте файл ещё раз." : "The plugin could not be prepared within 30 seconds. Open the file again.") : dgPluginErrorDescription(error, russian: russian))
        }
    }
    cancel = { [weak operation] in operation?.finish(nil) }
    dgPluginDocumentImports[key] = operation
    presentOverlay(overlay)
    let resource = file.media.resource
    let source = Signal<EngineMediaResource.ResourceData?, NoError> { subscriber in
        let read = (context.engine.resources.data(resource: EngineMediaResource(resource))
        |> filter { $0.isComplete }
        |> take(1)).start(next: { data in subscriber.putNext(data); subscriber.putCompletion() })
        let fetch = context.engine.resources.fetch(reference: file.abstract.resourceReference(resource), userLocation: .other, userContentType: .file).start(error: { _ in subscriber.putNext(nil); subscriber.putCompletion() })
        return ActionDisposable { read.dispose(); fetch.dispose() }
    }
    operation.disposable.set((dgPluginValidateDocument(source: source, validate: { resourceData -> DGVerifiedPluginPackage in
        guard let resourceData else { throw DGPluginError(code: "download_failed", message: "unable to download plugin document") }
        let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: resourceData.path))
        defer { try? handle.close() }
        let data = try handle.read(upToCount: limit + 1) ?? Data()
        guard data.count <= limit else { throw DGPluginError(code: "package_too_large", message: "plugin document exceeds 8 mib") }
        return try DGPluginInstaller.preview(data: data, fileName: fileName)
    })
    |> deliverOnMainQueue).start(next: { [weak operation] result in operation?.finish(result) }))
    return true
}

private let dgPluginInstalledIconCache = dgPluginIconCache()
private let dgPluginDocumentIconCache = dgPluginIconCache()

private func dgPluginIconCache() -> NSCache<NSString, UIImage> {
    let cache = NSCache<NSString, UIImage>()
    cache.countLimit = 64
    cache.totalCostLimit = 4 * 1024 * 1024
    return cache
}

private let dgPluginDocumentIconQueue = Queue(name: "donutgram.plugin.document-icon", qos: .utility)

public func dgPluginDocumentIcon(context: AccountContext, file: TelegramMediaFile) -> Signal<UIImage?, NoError> {
    let name = file.fileName ?? ""
    guard dgIsPluginDocument(fileName: name) else { return .single(nil) }
    // Keyed by the resource, so a known file is neither read nor parsed again; a hit still arrives asynchronously.
    let key = EngineMediaResource.Id(file.resource.id).stringRepresentation as NSString
    if let image = dgPluginDocumentIconCache.object(forKey: key) { return Signal<UIImage?, NoError>.single(image) |> deliverOn(dgPluginDocumentIconQueue) }
    return context.engine.resources.data(resource: EngineMediaResource(file.resource))
    |> filter { $0.isComplete }
    |> take(1)
    |> deliverOn(dgPluginDocumentIconQueue)
    |> map { resource -> UIImage? in
        do {
            let handle = try FileHandle(forReadingFrom: URL(fileURLWithPath: resource.path))
            defer { try? handle.close() }
            let bytes = try handle.read(upToCount: 8 * 1024 * 1024 + 1) ?? Data()
            guard bytes.count <= 8 * 1024 * 1024 else { return nil }
            let package = try DGPluginInstaller.preview(data: bytes, fileName: name)
            let image = dgPluginIcon(data: package.iconData, id: package.manifest.id, name: package.manifest.name, size: 44)
            let cost = image.cgImage.map { $0.bytesPerRow * $0.height } ?? 44 * 44 * 4
            dgPluginDocumentIconCache.setObject(image, forKey: key, cost: cost)
            return image
        } catch { return nil }
    }
}

private func dgPluginRasterImage(data: Data, maximumPixelSize: Int) -> UIImage? {
    if data.count <= 262144, let source = CGImageSourceCreateWithData(data as CFData, nil), CGImageSourceGetCount(source) == 1,
       let type = CGImageSourceGetType(source) as String?, ["public.png", "public.jpeg"].contains(type),
       let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
       let width = properties[kCGImagePropertyPixelWidth] as? Int, let height = properties[kCGImagePropertyPixelHeight] as? Int,
       width > 0, height > 0, width <= 1024, height <= 1024,
       let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: maximumPixelSize, kCGImageSourceCreateThumbnailWithTransform: true] as CFDictionary) {
        return UIImage(cgImage: image)
    }
    return nil
}

public func dgPluginIcon(data: Data?, id: String, name: String, size: CGFloat = 40) -> UIImage {
    let dimension = min(96, max(20, size))
    if let data, let image = dgPluginRasterImage(data: data, maximumPixelSize: Int(dimension * 3)), let bitmap = image.cgImage {
        return UIGraphicsImageRenderer(size: CGSize(width: dimension, height: dimension)).image { _ in
            let width = CGFloat(bitmap.width)
            let height = CGFloat(bitmap.height)
            let scale = min(dimension / width, dimension / height)
            image.draw(in: CGRect(x: (dimension - width * scale) / 2, y: (dimension - height * scale) / 2, width: width * scale, height: height * scale))
        }
    }
    var hash: UInt32 = 2166136261
    for byte in id.utf8 { hash = (hash ^ UInt32(byte)) &* 16777619 }
    let renderer = UIGraphicsImageRenderer(size: CGSize(width: dimension, height: dimension))
    return renderer.image { _ in
        UIColor(hue: CGFloat(hash % 360) / 360, saturation: 0.45, brightness: 0.65, alpha: 1).setFill()
        UIBezierPath(roundedRect: CGRect(x: 0, y: 0, width: dimension, height: dimension), cornerRadius: dimension * 0.225).fill()
        if #available(iOS 13.0, *), let symbol = UIImage(systemName: "puzzlepiece.extension.fill") ?? UIImage(systemName: "square.grid.2x2.fill") {
            let inset = dimension * 0.23
            symbol.withTintColor(.white, renderingMode: .alwaysOriginal).draw(in: CGRect(x: inset, y: inset, width: dimension - inset * 2, height: dimension - inset * 2))
        }
    }
}
