import DGSimpleSettings
import UIKit
import AppBundle
import SwiftSignalKit
import Display
import TelegramCore
import Postbox
import PhotoResources
import AccountContext
import ChatPresentationInterfaceState
import ChatEntityKeyboardInputNode
import ContextUI
import QuickShareScreen
import UndoUI

extension ChatControllerImpl {
    func favoriteVideoMenuItems(message: Message, file: TelegramMediaFile, isSaved: Bool, sourceFrame: CGRect) -> [ContextMenuItem] {
        let messageId = message.id
        let strings = self.presentationData.strings
        let title = isSaved ? strings.Stickers_RemoveFromFavorites : strings.Stickers_AddToFavorites
        return [.action(ContextMenuActionItem(text: title, icon: { theme in
            let iconName = isSaved ? "Chat/Context Menu/Delete" : "Chat/Context Menu/FavoriteVideo"
            return generateTintedImage(image: UIImage(bundleImageName: iconName), color: theme.actionSheet.primaryTextColor)
        }, action: { [weak self] controller, dismiss in
            let save: () -> Void = { [weak self] in
                guard let self else { return }
                let _ = (FavoriteVideoMessages.set(self.context.account.postbox, id: messageId, saved: !isSaved)
                |> deliverOnMainQueue).startStandalone(next: { [weak self] changed in
                    guard let self else { return }
                    if !changed {
                        self.presentFavoriteVideoUnavailable()
                    } else if isSaved {
                        let text = FavoriteVideoMessageText.localized(strings, "Кружок удалён из избранного", "Video Note Removed from Favorites")
                        self.present(UndoOverlayController(presentationData: self.presentationData, content: .info(title: nil, text: text, timeout: 4.0, customUndoText: strings.Undo_Undo), elevatedLayout: false, animateInAsReplacement: false, action: { [weak self] action in
                            guard let self, case .undo = action else { return false }
                            let _ = FavoriteVideoMessages.set(self.context.account.postbox, id: messageId, saved: true).startStandalone()
                            return true
                        }), in: .window(.root))
                    } else {
                        self.presentFavoriteVideoSavedToast(message: message, file: file, sourceFrame: sourceFrame)
                    }
                })
            }
            if let controller {
                controller.dismiss(completion: save)
            } else {
                dismiss(.default)
                save()
            }
        })), .separator]
    }

    private func presentFavoriteVideoSavedToast(message: Message, file: TelegramMediaFile, sourceFrame: CGRect) {
        let text = FavoriteVideoMessageText.localized(self.presentationData.strings, "Кружок добавлен в избранное", "Video Note Added to Favorites")
        let thumbnailSize = CGSize(width: 96.0, height: 96.0)
        let thumbnail = mediaGridMessageVideo(
            postbox: self.context.account.postbox,
            userLocation: .peer(message.id.peerId),
            videoReference: .message(message: MessageReference(message), media: file),
            synchronousLoad: true,
            nilForEmptyResult: true,
            useMiniThumbnailIfAvailable: true
        )
        |> map { transform -> UIImage? in
            let arguments = TransformImageArguments(corners: ImageCorners(), imageSize: (file.dimensions?.cgSize ?? thumbnailSize).aspectFilled(thumbnailSize), boundingSize: thumbnailSize, intrinsicInsets: .zero)
            return transform(arguments)?.generateImage()
        }
        |> filter { $0 != nil }
        |> then(.single(nil))
        |> take(1)
        |> timeout(0.25, queue: .mainQueue(), alternate: .single(nil))

        let _ = (thumbnail |> deliverOnMainQueue).startStandalone(next: { [weak self] thumbnail in
            guard let self else { return }
            self.window?.forEachController { controller in
                if let controller = controller as? QuickShareToastScreen {
                    controller.dismissWithCommitAction()
                }
            }
            self.present(QuickShareToastScreen(
                context: self.context,
                peer: nil,
                sourceFrame: sourceFrame,
                text: text,
                thumbnail: thumbnail,
                anchorAbove: self.chatDisplayNode.inputPanelNode?.view,
                action: { _ in }
            ), in: .window(.root))
        })
    }

    private func presentFavoriteVideoUnavailable() {
        let text = FavoriteVideoMessageText.localized(self.presentationData.strings, "Кружок больше недоступен. Выберите другой.", "This video note is no longer available. Choose another one.")
        self.present(UndoOverlayController(presentationData: self.presentationData, content: .info(title: nil, text: text, timeout: 3.0, customUndoText: nil), elevatedLayout: false, animateInAsReplacement: false, action: { _ in false }), in: .window(.root))
    }

    func sendFavoriteVideoMessage(_ id: EngineMessage.Id, sourceView: UIView, sourceRect: CGRect) {
        let state = self.presentationInterfaceState
        guard DGSimpleSettings.shared.favoriteVideos, canSendMessagesToChat(state), !state.peerIsBlocked, state.subject != .scheduledMessages else { return }
        if state.slowmodeState != nil {
            self.interfaceInteraction?.displaySlowmodeTooltip(sourceView, sourceRect)
            return
        }
        if !canBypassRestrictions(chatPresentationInterfaceState: state) {
            if let peer = state.renderedPeer?.peer as? TelegramChannel, peer.hasBannedPermission(.banSendInstantVideos) != nil {
                self.interfaceInteraction?.openBoostToUnrestrict()
                return
            }
            if let peer = state.renderedPeer?.peer as? TelegramGroup, peer.hasBannedPermission(.banSendInstantVideos) {
                return
            }
        }
        let _ = (self.context.account.postbox.transaction { FavoriteVideoMessages.availableMessage($0, id: id) }
        |> deliverOnMainQueue).startStandalone(next: { [weak self] message in
            guard let self else { return }
            guard let message, let file = FavoriteVideoMessages.file(in: message) else {
                self.presentFavoriteVideoUnavailable()
                return
            }
            let reference = FileMediaReference.message(message: MessageReference(message), media: file)
            self.presentPaidMessageAlertIfNeeded(completion: { [weak self] postpone in
                guard let self else { return }
                let reply = self.presentationInterfaceState.interfaceState.replyMessageSubject?.subjectModel
                let enqueue = EnqueueMessage.message(text: "", attributes: [], inlineStickers: [:], mediaReference: reference.abstract, threadId: self.chatLocation.threadId, replyToMessageId: reply, replyToStoryId: nil, localGroupingKey: nil, correlationId: nil, bubbleUpEmojiOrStickersets: [])
                self.chatDisplayNode.setupSendActionOnViewUpdate({ [weak self] in
                    guard let self else { return }
                    self.chatDisplayNode.collapseInput()
                    self.updateChatPresentationInterfaceState(animated: true, interactive: false, {
                        $0.updatedInterfaceState { $0.withUpdatedReplyMessageSubject(nil).withUpdatedSendMessageEffect(nil).withUpdatedPostSuggestionState(nil) }
                    })
                }, nil)
                self.sendMessages([enqueue], media: true, postpone: postpone)
            })
        })
    }
}
