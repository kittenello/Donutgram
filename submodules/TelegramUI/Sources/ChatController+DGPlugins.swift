import Foundation
import UIKit
import Display
import AccountContext
import ChatPresentationInterfaceState
import TelegramCore
import ContextUI
import SwiftSignalKit
import PresentationDataUtils
import UndoUI
import DGPluginModel
import DGPluginHost
import DGPluginsUI
import DGPluginViewAdapters

private let dgPluginNoticeTag = "donutgram.plugin.notice"

extension ChatTextInputState {
    func dgPluginReplacing(_ range: NSRange, with text: String) -> ChatTextInputState? {
        let original = self.content.plainText as NSString
        guard range.location >= 0, range.location <= original.length, range.length >= 0, range.length <= original.length - range.location else { return nil }
        let expected = original.replacingCharacters(in: range, with: text)
        let base = self.content.blocks.isEmpty ? ChatTextInputState(content: ChatInputContent(blocks: [.paragraph(ChatInputParagraph())]), selectionRange: 0 ..< 0) : self
        let result = base.replacingFlatRange(range, with: text)
        guard result.content.plainText.utf16.elementsEqual(expected.utf16) else { return nil }
        return result
    }
}

struct DGPluginDraftSnapshot {
    let owner: String
    let runtimeScope: String
    let revision: String
    let state: ChatTextInputState
    let expires: TimeInterval
}

final class DGPluginChatState {
    let lifetime = DGPluginChatLifetime()
    let adapterOwner = UUID()
    var drafts: [String: DGPluginDraftSnapshot] = [:]
    var selectedMessages: [String: EngineMessage] = [:]
    var activeCommands = Set<String>()
    var renderedPages: [String: DGPluginChatRenderedPage] = [:]
    var announcedOpen = false
    var outgoingSendPending = false
    /// The alert of the last failed page callback. While it is on screen, further failures are not stacked on it.
    weak var callbackErrorAlert: ViewController?
}

final class DGPluginChatRenderedPage {
    weak var controller: ViewController?
    let token: UUID
    init(controller: ViewController, token: UUID) { self.controller = controller; self.token = token }
}

extension ChatControllerImpl {
    private func dgMatchesOutgoingContext(_ original: ChatPresentationInterfaceState) -> Bool {
        let current = self.presentationInterfaceState
        let before = original.interfaceState
        let after = current.interfaceState
        return current.currentSendAsPeerId == original.currentSendAsPeerId
            && current.sendPaidMessageStars == original.sendPaidMessageStars
            && after.replyMessageSubject == before.replyMessageSubject
            && after.forwardMessageIds == before.forwardMessageIds
            && after.forwardOptionsState == before.forwardOptionsState
            && after.postSuggestionState == before.postSuggestionState
            && after.sendMessageEffect == before.sendMessageEffect
            && after.silentPosting == before.silentPosting
    }

    /// Runs the outgoing-text interceptors and calls `resume` only when the draft may be sent, unchanged or
    /// replaced. When a plugin cancels or fails, or the draft changes meanwhile, nothing is sent and the draft
    /// stays. The caller's own completion must not run then: after a scheduled send it clears the composer and
    /// opens the scheduled messages.
    func dgPluginInterceptOutgoingSend(resume: @escaping (ChatTextInputState) -> Void) -> Bool {
        let manager = DGPluginManager.shared(accountKey: String(self.context.account.id.int64))
        guard manager.interceptsOutgoingMessages, self.dgPluginSafeComposer(), let peerId = self.chatLocation.peerId else { return false }
        let tokens = manager.outgoingTokens
        if self.dgPluginChatState.outgoingSendPending { return true }
        let draft = self.chatDisplayNode.textInputPanelNode?.inputTextState ?? self.presentationInterfaceState.interfaceState.effectiveInputState
        let text = draft.content.plainText
        guard !text.isEmpty else { return false }
        let original = self.presentationInterfaceState
        let threadId = self.chatLocation.threadId
        let chatCurrent = self.dgPluginChatState.lifetime.snapshot()
        self.dgPluginChatState.outgoingSendPending = true
        guard text.utf16.count <= 4096, draft.content.isEntityExpressible(options: []) else {
            let release = { [weak self] in
                if chatCurrent() { self?.dgPluginChatState.outgoingSendPending = false }
            }
            self.present(textAlertController(context: self.context, title: self.dgPluginText("Отправить без плагинов?", "Send without plugins?"), text: self.dgPluginText("Плагины не смогут проверить этот текст из-за длины или форматирования.", "Plugins cannot check this draft because of its length or formatting."), actions: [
                TextAlertAction(type: .genericAction, title: self.presentationData.strings.Common_Cancel, action: release),
                TextAlertAction(type: .defaultAction, title: self.dgPluginText("Отправить без обработки", "Send without processing"), action: { [weak self] in
                    release()
                    guard let self, chatCurrent(), self.dgPluginSafeComposer(), self.chatLocation.peerId == peerId,
                          self.chatLocation.threadId == threadId, self.dgMatchesOutgoingContext(original),
                          self.chatDisplayNode.textInputPanelNode?.inputTextState == draft,
                          self.presentationInterfaceState.interfaceState.effectiveInputState == draft else { return }
                    resume(draft)
                })
            ], dismissOnOutsideTap: false), in: .window(.root))
            return true
        }
        self.dgBindChatPlugins()
        manager.interceptOutgoingText(text, namingPlugin: { [weak self] result, pluginName in
            guard let self, chatCurrent() else { return }
            self.dgPluginChatState.outgoingSendPending = false
            guard self.dgPluginSafeComposer(), self.chatLocation.peerId == peerId, self.chatLocation.threadId == threadId,
                  self.dgMatchesOutgoingContext(original),
                  self.presentationInterfaceState.interfaceState.effectiveInputState == draft,
                  self.chatDisplayNode.textInputPanelNode?.inputTextState == draft else { return }
            switch result {
            case let .failure(error):
                let text = self.dgPluginText("Сообщение не отправлено, текст остался в поле ввода.", "The message was not sent; its text stays in the input field.") + "\n" + dgPluginErrorDescription(error, russian: self.dgPluginRussian)
                self.present(textAlertController(context: self.context, title: pluginName ?? self.dgPluginText("Плагин", "Plugin"), text: text, actions: [TextAlertAction(type: .defaultAction, title: self.presentationData.strings.Common_OK, action: {})]), in: .window(.root))
            case .success(nil):
                break
            case let .success(replacement?):
                guard manager.outgoingTokens == tokens else { return }
                let edit = DGPluginOutgoingMessage.replacementEdit(original: text, replacement: replacement)
                let changed = DGPluginOutgoingMessage.textChanged(original: text, replacement: replacement)
                let expected = changed ? draft.replacingFlatRange(edit.range, with: edit.text) : draft
                guard expected.content.plainText.utf16.elementsEqual(replacement.utf16), !changed || DGPluginOutgoingMessage.replacementPreservesAttributes(draft.inputText, range: edit.range) else {
                    self.dgPresentPluginNotice(title: pluginName ?? self.dgPluginText("Плагин", "Plugin"), text: self.dgPluginText("Сообщение не отправлено: замену невозможно применить к форматированию.", "The message was not sent: the replacement cannot be applied to this formatting."))
                    return
                }
                resume(expected)
            }
        })
        return true
    }

    func dgBindChatPlugins() {
        dgBindPluginAccount(context: self.context)
        let manager = DGPluginManager.shared(accountKey: String(self.context.account.id.int64))
        manager.updateEnvironment(locale: self.presentationData.strings.primaryComponent.languageCode, appearance: self.presentationData.theme.overallDarkAppearance ? "dark" : "light")
        let reportError: (String, String, DGPluginError) -> Void = { [weak self, weak manager] installationId, pageId, error in
            guard let self else { return }
            // One alert at a time: a page whose handler fails on every keystroke would stack them.
            if let shown = self.dgPluginChatState.callbackErrorAlert, shown.isNodeLoaded, shown.view.window != nil { return }
            let page = self.dgPluginChatState.renderedPages[installationId + ":" + pageId]?.controller
            let presenter: ViewController = page.flatMap { $0.isNodeLoaded && $0.view.window != nil ? $0 : nil } ?? self
            guard presenter.isNodeLoaded, presenter.view.window != nil else { return }
            let name = manager?.installations.first(where: { $0.id == installationId })?.manifest.name ?? self.dgPluginText("Плагин", "Plugin")
            let alert = textAlertController(context: self.context, title: name, text: dgPluginErrorDescription(error, russian: self.dgPluginRussian), actions: [TextAlertAction(type: .defaultAction, title: self.presentationData.strings.Common_OK, action: {})])
            self.dgPluginChatState.callbackErrorAlert = alert
            presenter.present(alert, in: .window(.root))
        }
        let render: DGPluginNativeRenderer = { [weak self] installationId, page, pluginName, validity, assets, callback, onClose in
            guard let self, self.isNodeLoaded, self.view.window != nil, validity() else { return .failure(DGPluginError(code: "cancelled", message: "chat is not visible")) }
            do {
                guard let pageId = page.objectValue?["id"]?.stringValue else { throw DGPluginError(code: "invalid_argument", message: "page id is missing") }
                let key = installationId + ":" + pageId
                let token = UUID()
                let closed = { [weak self] in
                    if self?.dgPluginChatState.renderedPages[key]?.token == token { self?.dgPluginChatState.renderedPages.removeValue(forKey: key) }
                    onClose()
                }
                let controller: ViewController
                if let existing = self.dgPluginChatState.renderedPages[key]?.controller,
                   try dgUpdatePluginRenderedController(existing, page: page, pluginName: pluginName, validity: validity, onCallback: callback, assetProvider: assets, onClose: closed) {
                    controller = existing
                } else {
                    controller = try dgPluginRenderedController(context: self.context, page: page, pluginName: pluginName, validity: validity, onCallback: callback, assetProvider: assets, onClose: closed)
                    guard validity() else { return .failure(DGPluginError(code: "cancelled", message: "plugin page cancelled")) }
                    self.present(controller, in: .window(.root))
                }
                guard validity() else { return .failure(DGPluginError(code: "cancelled", message: "plugin page cancelled")) }
                self.dgPluginChatState.renderedPages[key] = DGPluginChatRenderedPage(controller: controller, token: token)
                return .success({ [weak self, weak controller] in
                    if let self {
                        guard self.dgPluginChatState.renderedPages[key]?.token == token else { return }
                        self.dgPluginChatState.renderedPages.removeValue(forKey: key)
                    }
                    controller?.dismiss()
                })
            } catch let error as DGPluginError { return .failure(error) }
            catch { return .failure(DGPluginError(code: "invalid_argument", message: "invalid plugin page")) }
        }
        manager.bindNativeRequest(owner: self.dgPluginChatState.adapterOwner, render: render, callbackError: reportError, request: self.dgPluginRequestAdapter())
    }

    var dgPluginRussian: Bool {
        return self.presentationData.strings.primaryComponent.languageCode.hasPrefix("ru")
    }

    func dgPluginText(_ ru: String, _ en: String) -> String {
        return self.dgPluginRussian ? ru : en
    }

    /// A plugin notice is a toast, never a modal alert: it does not block the chat, and a newer one replaces it.
    func dgPresentPluginNotice(title: String, text: String, installationId: String? = nil) {
        let page = installationId.flatMap { id in
            self.dgPluginChatState.renderedPages.first(where: { $0.key.hasPrefix(id + ":") })?.value.controller
        }
        let presenter: ViewController = page.flatMap { $0.isNodeLoaded && $0.view.window != nil ? $0 : nil } ?? self
        presenter.forEachController { controller in
            if let controller = controller as? UndoOverlayController, controller.tag as? String == dgPluginNoticeTag { controller.dismiss() }
            return true
        }
        let controller = UndoOverlayController(presentationData: self.presentationData, content: .info(title: String(title.prefix(64)), text: text, timeout: nil, customUndoText: nil), elevatedLayout: false, action: { _ in return false })
        controller.tag = dgPluginNoticeTag
        presenter.present(controller, in: .current)
    }

    func dgPluginSafeComposer() -> Bool {
        return self.dgPluginSafeChat() && self.presentationInterfaceState.interfaceState.editMessage == nil
    }

    func dgPluginSafeChat() -> Bool {
        guard self.isNodeLoaded, self.view.window != nil,
              self.chatLocation.peerId?.namespace != Namespaces.Peer.SecretChat,
              let peer = self.presentationInterfaceState.renderedPeer?.chatMainPeer, !EnginePeer(peer).isService else { return false }
        return true
    }

    func dgPluginSafeMessage(_ message: EngineMessage) -> Bool {
        guard !self.presentationInterfaceState.copyProtectionEnabled, !self.presentationInterfaceState.myCopyProtectionEnabled,
              message.id.peerId.namespace != Namespaces.Peer.SecretChat,
              !message._asMessage().isCopyProtectedIgnoringDonutgramSetting(), message.text.utf16.count <= 16384,
              message.author?.isService != true, let peer = message.peers[message.id.peerId], !EnginePeer(peer).isService,
              !message.media.contains(where: { $0 is TelegramMediaAction }) else { return false }
        return true
    }

    private func dgPluginRequestAdapter(recipient: DGPluginCommandRecipient? = nil) -> DGPluginNativeRequest {
        let chatCurrent = self.dgPluginChatState.lifetime.snapshot()
        return { [weak self] installationId, method, params, validity, completion in
            guard let self else { completion(.failure(DGPluginError(code: "cancelled", message: "chat is no longer available"))); return }
            self.dgHandlePluginRequest(installationId: installationId, method: method, params: params, commandRecipient: recipient, validity: { chatCurrent() && validity() }, completion: completion)
        }
    }

    private func dgHandlePluginRequest(installationId: String, method: String, params: DGPluginJSON, commandRecipient: DGPluginCommandRecipient?, validity: @escaping () -> Bool, completion: @escaping (Result<DGPluginJSON, DGPluginError>) -> Void) {
        guard Thread.isMainThread, self.isNodeLoaded, self.view.window != nil, validity() else { completion(.failure(DGPluginError(code: "cancelled", message: "native context is no longer active"))); return }
        let arguments = params.objectValue ?? [:]
        do {
            switch method {
            case "composer.getActiveDraft":
                guard self.dgPluginSafeComposer() else { throw DGPluginError(code: "scope_denied", message: "this composer is unavailable to plugins") }
                let state = self.presentationInterfaceState.interfaceState.effectiveInputState
                let text = state.content.plainText
                guard text.utf16.count <= 16384 else { throw DGPluginError(code: "quota_exceeded", message: "draft exceeds the plugin snapshot limit") }
                let now = ProcessInfo.processInfo.systemUptime
                self.dgPluginChatState.drafts = self.dgPluginChatState.drafts.filter { $0.value.expires > now && $0.value.owner != installationId }
                guard self.dgPluginChatState.drafts.count < 16 else { throw DGPluginError(code: "quota_exceeded", message: "too many draft snapshots") }
                let handle = UUID().uuidString.lowercased()
                let revision = UUID().uuidString.lowercased()
                guard let scope = DGPluginManager.shared(accountKey: String(self.context.account.id.int64)).nativeScope(installationId: installationId) else { throw DGPluginError(code: "cancelled", message: "plugin runtime stopped") }
                self.dgPluginChatState.drafts[handle] = DGPluginDraftSnapshot(owner: installationId, runtimeScope: scope, revision: revision, state: state, expires: now + 30)
                completion(.success(.object(["handle": .string(handle), "revision": .string(revision), "text": .string(text), "selection": .object(["start": .number(Double(state.selectionRange.lowerBound)), "end": .number(Double(state.selectionRange.upperBound))]), "entities": .array([]), "entitiesComplete": .bool(false), "plainTextComplete": .bool(false)])))
            case "composer.replaceSelection":
                guard let text = arguments["text"]?.stringValue else { throw DGPluginError(code: "invalid_argument", message: "expected replacement text") }
                guard text.utf16.count <= 4096 else { throw DGPluginError(code: "quota_exceeded", message: "replacement text exceeds the composer limit") }
                guard Set(arguments.keys).isSubset(of: ["composer", "handle", "expectedRevision", "text", "range"]), self.dgPluginSafeComposer(), let handle = arguments["composer"]?.stringValue ?? arguments["handle"]?.stringValue,
                      (arguments["composer"] == nil || arguments["handle"] == nil || arguments["composer"] == arguments["handle"]),
                      let revision = arguments["expectedRevision"]?.stringValue,
                      let snapshot = self.dgPluginChatState.drafts[handle], snapshot.owner == installationId, snapshot.revision == revision,
                      DGPluginManager.shared(accountKey: String(self.context.account.id.int64)).nativeScope(installationId: installationId) == snapshot.runtimeScope,
                      snapshot.expires >= ProcessInfo.processInfo.systemUptime else { throw DGPluginError(code: "stale_handle", message: "draft handle expired or does not match this plugin") }
                self.dgPluginChatState.drafts.removeValue(forKey: handle)
                let originalText = snapshot.state.content.plainText as NSString
                var range = NSRange(location: snapshot.state.selectionRange.lowerBound, length: snapshot.state.selectionRange.count)
                if let requested = arguments["range"] {
                    guard let object = requested.objectValue, Set(object.keys) == ["start", "end"], case let .number(start)? = object["start"], case let .number(end)? = object["end"], start.isFinite, end.isFinite, start.rounded() == start, end.rounded() == end, start >= 0, end >= start, end <= Double(originalText.length) else { throw DGPluginError(code: "invalid_argument", message: "invalid draft range") }
                    range = NSRange(location: Int(start), length: Int(end - start))
                }
                guard range.location >= 0, range.length >= 0, range.location <= originalText.length, range.length <= originalText.length - range.location,
                      self.dgPluginUTF16Boundary(originalText, range.location), self.dgPluginUTF16Boundary(originalText, range.location + range.length),
                      let interaction = self.interfaceInteraction else { throw DGPluginError(code: "invalid_argument", message: "draft range crosses an invalid text boundary") }
                guard validity(), self.presentationInterfaceState.interfaceState.effectiveInputState == snapshot.state else { throw DGPluginError(code: "revision_conflict", message: "draft changed after the snapshot") }
                var applied = false
                interaction.updateTextInputStateAndMode { current, mode in
                    guard validity(), current == snapshot.state, self.presentationInterfaceState.interfaceState.editMessage == nil else { return (current, mode) }
                    guard let updated = current.dgPluginReplacing(range, with: text) else { return (current, mode) }
                    applied = true
                    return (updated, mode)
                }
                guard applied else { throw DGPluginError(code: "revision_conflict", message: "draft changed or the selection cannot be replaced") }
                completion(.success(.null))
            case "selection.get":
                let text: String
                let source: String
                if let message = self.dgPluginChatState.selectedMessages[installationId] {
                    guard self.dgPluginSafeMessage(message) else { throw DGPluginError(code: "scope_denied", message: "this message cannot be shared with plugins") }
                    text = message.text
                    source = "message"
                } else {
                    guard self.dgPluginSafeComposer() else { throw DGPluginError(code: "scope_denied", message: "no eligible text selection") }
                    let state = self.presentationInterfaceState.interfaceState.effectiveInputState
                    let input = state.content.plainText as NSString
                    let selected = state.selectionRange
                    guard selected.lowerBound >= 0, selected.upperBound <= input.length, !selected.isEmpty else { throw DGPluginError(code: "scope_denied", message: "select text before running this command") }
                    text = input.substring(with: NSRange(location: selected.lowerBound, length: selected.count))
                    source = "composer"
                }
                guard text.utf16.count <= 16384, validity() else { throw DGPluginError(code: "quota_exceeded", message: "selection exceeds the plugin limit") }
                completion(.success(.object(["text": .string(text), "source": .string(source), "entities": .array([]), "entitiesComplete": .bool(false)])))
            case "ui.toast":
                guard Set(arguments.keys) == ["text"], let text = arguments["text"]?.stringValue, !text.isEmpty, text.utf16.count <= 512, validity() else { throw DGPluginError(code: "invalid_argument", message: "invalid plugin notice") }
                let name = DGPluginManager.shared(accountKey: String(self.context.account.id.int64)).installations.first(where: { $0.id == installationId })?.manifest.name
                self.dgPresentPluginNotice(title: dgPluginNoticeTitle(pluginName: name, russian: self.dgPluginRussian), text: text, installationId: installationId)
                completion(.success(.null))
            default:
                if self.dgHandleAdditionalPluginRequest(installationId: installationId, method: method, params: params, commandRecipient: commandRecipient, validity: validity, completion: completion) { return }
                throw DGPluginError(code: "feature_unavailable", message: "this native adapter is unavailable")
            }
        } catch let error as DGPluginError { completion(.failure(error)) }
        catch { completion(.failure(DGPluginError(code: "invalid_argument", message: "invalid native request"))) }
    }

    private func dgPluginUTF16Boundary(_ text: NSString, _ index: Int) -> Bool {
        guard index > 0, index < text.length else { return index >= 0 && index <= text.length }
        return !(0xd800 ... 0xdbff).contains(text.character(at: index - 1)) || !(0xdc00 ... 0xdfff).contains(text.character(at: index))
    }

    func dgPluginMenuItems(placements: Set<String>, message: EngineMessage? = nil) -> [ContextMenuItem] {
        guard self.dgPluginSafeComposer() else { return [] }
        let manager = DGPluginManager.shared(accountKey: String(self.context.account.id.int64))
        let chatCurrent = self.dgPluginChatState.lifetime.snapshot()
        let registered = manager.commands
        guard !registered.isEmpty else { return [] }
        let installations = manager.installations
        let plugins = Dictionary(installations.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let restricted = message.map { !self.dgPluginSafeMessage($0) } ?? false
        let commands = registered.filter { command in
            guard placements.contains(command.placement) else { return false }
            if restricted {
                return plugins[command.installationId]?.grants.contains(where: { $0.capability == "messages.edit" || $0.capability == "messages.delete" }) == true
            }
            return true
        }
        let fallback = self.dgPluginText("Плагин", "Plugin")
        func item(_ command: DGPluginCommandDescriptor) -> ContextMenuItem {
            let pluginName = plugins[command.installationId]?.manifest.name ?? fallback
            return .action(ContextMenuActionItem(text: command.title + " · " + pluginName, icon: { _ in nil }, action: { [weak self] _, dismiss in
                dismiss(.default)
                guard let self, chatCurrent(), self.dgPluginSafeComposer(),
                      self.dgPluginChatState.activeCommands.insert(command.installationId).inserted else { return }
                self.dgBindChatPlugins()
                let recipient = self.chatLocation.peerId.map { peerId in
                    DGPluginCommandRecipient(peerId: peerId, threadId: self.chatLocation.threadId, threadReply: self.dgPluginThreadReply(), sendAsPeerId: self.presentationInterfaceState.currentSendAsPeerId)
                }
                if let message { self.dgPluginChatState.selectedMessages[command.installationId] = message }
                else { self.dgPluginChatState.selectedMessages.removeValue(forKey: command.installationId) }
                manager.runCommand(installationId: command.installationId, commandId: command.id, registrationId: command.registrationId, chatRequest: self.dgPluginRequestAdapter(recipient: recipient), commandCurrent: chatCurrent) { [weak self] result in
                    guard let self, chatCurrent() else { return }
                    self.dgPluginChatState.activeCommands.remove(command.installationId)
                    self.dgPluginChatState.selectedMessages.removeValue(forKey: command.installationId)
                    self.dgPluginChatState.drafts = self.dgPluginChatState.drafts.filter { $0.value.owner != command.installationId }
                    if case let .failure(error) = result, error.code != "cancelled" {
                        self.present(textAlertController(context: self.context, title: pluginName, text: dgPluginErrorDescription(error, russian: self.dgPluginRussian), actions: [TextAlertAction(type: .defaultAction, title: self.presentationData.strings.Common_OK, action: {})]), in: .window(.root))
                    }
                }
            }))
        }
        if commands.count <= 32 { return commands.map(item) }
        let groups = Dictionary(grouping: commands, by: { $0.installationId })
        let back = self.presentationData.strings.Common_Back
        return installations.compactMap { plugin -> ContextMenuItem? in
            guard let group = groups[plugin.id] else { return nil }
            return .action(ContextMenuActionItem(text: plugin.manifest.name, icon: { _ in nil }, action: { controller, _ in
                let items = group.map(item)
                let previous = ContextMenuItem.action(ContextMenuActionItem(text: back, icon: { _ in nil }, action: { current, _ in current?.popItems() }))
                controller?.pushItems(items: .single(ContextController.Items(content: .list([previous, .separator] + items))))
            }))
        }
    }
}
