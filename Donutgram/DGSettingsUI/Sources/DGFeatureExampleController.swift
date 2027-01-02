import UIKit
import Display
import AsyncDisplayKit
import AccountContext
import TelegramCore
import TelegramPresentationData
import TelegramUniversalVideoContent
import UniversalMediaPlayer
import SwiftSignalKit
import DGSimpleSettings

enum DGFeatureExample: String {
    case mediaPinch, favoriteVideos, convertPrices, scheduleDial, unreadSwipe, readerAvatars

    private var details: (post: Int, description: String) {
        switch self {
        case .mediaPinch:
            return (301, "Сведите или разведите два пальца на панели стикеров, эмодзи или GIF, чтобы изменить размер сетки.")
        case .favoriteVideos:
            return (310, "Зажмите кружок и добавьте его в избранное. Откройте вкладку с кружками на панели стикеров, чтобы отправить его в другой чат.")
        case .convertPrices:
            return (298, "Выберите валюту в настройках. Нажмите на цену в сообщении, чтобы пересчитать её, или зажмите сообщение, чтобы увидеть все цены сразу.")
        case .scheduleDial:
            return (319, "Зажмите кнопку отправки и проведите пальцем к отложенной отправке. Выберите время на шкале и отпустите палец.")
        case .unreadSwipe:
            return (282, "В конце чата потяните вверх. Листайте превью непрочитанных чатов или проведите по аватаркам, затем нажмите на нужный чат.")
        case .readerAvatars:
            return (326, "В группах рядом с вашими сообщениями появляются аватарки тех, кто их прочитал. Нажмите на аватарки, чтобы увидеть список.")
        }
    }

    var url: String { "https://t.me/designers/\(details.post)" }
    var explanation: String { details.description }
}

final class DGFeatureExampleController: UIViewController {
    private let context: AccountContext
    private let feature: DGFeatureExample
    private let openPost: () -> Void
    private let scroll = UIScrollView()
    private let preview = UIView()
    private let heading = UILabel()
    private let explanation = UILabel()
    private let done = UIButton(type: .system)
    private let link = UIButton(type: .system)
    private let close = UIButton(type: .close)
    private let retry = UIButton(type: .system)
    private let spinner = UIActivityIndicatorView(style: .medium)
    private let request = MetaDisposable()
    private let ready = MetaDisposable()
    private var video: UniversalVideoNode?

    init(context: AccountContext, feature: DGFeatureExample, title: String, openPost: @escaping () -> Void) {
        self.context = context
        self.feature = feature
        self.openPost = openPost
        super.init(nibName: nil, bundle: nil)
        self.title = title
        self.modalPresentationStyle = .pageSheet
        if #available(iOS 16.0, *) {
            self.sheetPresentationController?.detents = [.custom { min($0.maximumDetentValue, 710.0) }]
            self.sheetPresentationController?.preferredCornerRadius = 36
        }
    }

    required init?(coder: NSCoder) { fatalError() }

    deinit {
        request.dispose()
        ready.dispose()
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let data = context.sharedContext.currentPresentationData.with { $0 }
        let colors = data.theme.list
        func tr(_ value: String) -> String {
            return dgLocalized(value, languageCode: data.strings.primaryComponent.languageCode)
        }
        view.backgroundColor = colors.itemBlocksBackgroundColor
        view.tintColor = colors.itemAccentColor
        overrideUserInterfaceStyle = data.theme.overallDarkAppearance ? .dark : .light
        view.addSubview(scroll)
        scroll.contentInsetAdjustmentBehavior = .never
        scroll.showsVerticalScrollIndicator = false
        preview.clipsToBounds = true
        preview.backgroundColor = colors.blocksBackgroundColor
        scroll.addSubview(preview)
        preview.addSubview(spinner)
        preview.addSubview(retry)
        retry.setTitle(tr("Загрузить видео ещё раз"), for: .normal)
        retry.addTarget(self, action: #selector(loadVideo), for: .touchUpInside)
        for label in [heading, explanation] {
            label.numberOfLines = 0
            label.textAlignment = .center
            label.adjustsFontForContentSizeCategory = true
            scroll.addSubview(label)
        }
        heading.font = UIFontMetrics(forTextStyle: .title2).scaledFont(for: .boldSystemFont(ofSize: 23))
        heading.textColor = colors.itemPrimaryTextColor
        heading.text = title
        heading.accessibilityTraits = .header
        explanation.font = UIFontMetrics(forTextStyle: .body).scaledFont(for: .systemFont(ofSize: 16))
        explanation.textColor = colors.itemSecondaryTextColor
        explanation.text = tr(feature.explanation)
        done.backgroundColor = colors.itemCheckColors.fillColor
        done.setTitleColor(colors.itemCheckColors.foregroundColor, for: .normal)
        done.titleLabel?.font = .boldSystemFont(ofSize: 17)
        done.layer.cornerRadius = 26
        done.setTitle(tr("Понятно"), for: .normal)
        done.addTarget(self, action: #selector(hideSheet), for: .touchUpInside)
        scroll.addSubview(done)
        link.setTitle(tr("Открыть пост в канале"), for: .normal)
        link.addTarget(self, action: #selector(showPost), for: .touchUpInside)
        scroll.addSubview(link)
        close.addTarget(self, action: #selector(hideSheet), for: .touchUpInside)
        view.addSubview(close)
        loadVideo()
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        scroll.frame = view.bounds
        let width = view.bounds.width
        let inset = max(28, (width - 440) / 2)
        let textWidth = max(1, width - inset * 2)
        let constraint = CGSize(width: textWidth, height: .greatestFiniteMagnitude)
        let titleHeight = ceil(heading.sizeThatFits(constraint).height)
        let textHeight = ceil(explanation.sizeThatFits(constraint).height)
        let height = view.bounds.height - view.safeAreaInsets.bottom
        let side = min(width, max(240, height - titleHeight - textHeight - 174))
        preview.frame = CGRect(x: (width - side) / 2, y: 0, width: side, height: side)
        spinner.center = CGPoint(x: side / 2, y: side / 2)
        retry.frame = CGRect(x: 0, y: side / 2 - 24, width: side, height: 48)
        video?.view.frame = preview.bounds
        video?.updateLayout(size: preview.bounds.size, transition: .immediate)
        close.frame = CGRect(x: 12, y: 12, width: 44, height: 44)
        heading.frame = CGRect(x: inset, y: side + 24, width: textWidth, height: titleHeight)
        explanation.frame = CGRect(x: inset, y: heading.frame.maxY + 10, width: textWidth, height: textHeight)
        done.frame = CGRect(x: inset, y: explanation.frame.maxY + 24, width: textWidth, height: 52)
        link.frame = CGRect(x: inset, y: done.frame.maxY + 6, width: textWidth, height: 44)
        scroll.contentSize = CGSize(width: width, height: link.frame.maxY + 12 + view.safeAreaInsets.bottom)
    }

    @objc private func hideSheet() { dismiss(animated: true) }
    @objc private func showPost() { dismiss(animated: true, completion: openPost) }

    @objc private func loadVideo() {
        retry.isHidden = true
        spinner.startAnimating()
        let context = self.context
        let signal = context.sharedContext.resolveUrl(context: context, peerId: nil, url: feature.url, skipUrlAuth: true)
        |> take(1)
        |> mapToSignal { resolved -> Signal<EngineMessage?, NoError> in
            guard case let .channelMessage(_, id, _) = resolved else { return .single(nil) }
            return context.engine.messages.getMessagesLoadIfNecessary([id])
            |> filter { result in
                if case .result = result { return true }
                return false
            }
            |> map { result -> EngineMessage? in
                guard case let .result(messages) = result else { return nil }
                return messages.first.map(EngineMessage.init)
            }
            |> `catch` { _ -> Signal<EngineMessage?, NoError> in .single(nil) }
        }
        |> then(.single(nil))
        |> take(1)
        |> timeout(20, queue: .mainQueue(), alternate: .single(nil))
        |> deliverOnMainQueue
        request.set(signal.start(next: { [weak self] message in
            guard let self else { return }
            guard let message, let file = message.media.compactMap({ $0 as? TelegramMediaFile }).first(where: { $0.isVideo }) else {
                self.failed()
                return
            }
            self.play(message, file)
        }))
    }

    private func play(_ message: EngineMessage, _ file: TelegramMediaFile) {
        let content = NativeVideoContent(
            id: .message(message.stableId, file.fileId),
            userLocation: .peer(message.id.peerId),
            fileReference: .message(message: MessageReference(message._asMessage()), media: file),
            streamVideo: .conservative, loopVideo: true, enableSound: false, soundMuted: true,
            fetchAutomatically: true, placeholderColor: preview.backgroundColor ?? .black, storeAfterDownload: nil
        )
        let decoration = ChatBubbleVideoDecoration(corners: ImageCorners(), nativeSize: CGSize(width: 1, height: 1), contentMode: .aspectFit, backgroundColor: .black)
        let manager = context.sharedContext.mediaManager
        let node = UniversalVideoNode(context: context, postbox: context.account.postbox, audioSession: manager.audioSession, manager: manager.universalVideoManager, decoration: decoration, content: content, priority: .embedded)
        video = node
        preview.insertSubview(node.view, at: 0)
        node.canAttachContent = true
        view.setNeedsLayout()
        node.play()
        ready.set((node.ready
        |> take(1)
        |> map { true }
        |> timeout(30, queue: .mainQueue(), alternate: .single(false))
        |> deliverOnMainQueue).start(next: { [weak self] loaded in
            if loaded { self?.spinner.stopAnimating() } else { self?.failed() }
        }))
    }

    private func failed() {
        video?.canAttachContent = false
        video?.view.removeFromSuperview()
        video = nil
        spinner.stopAnimating()
        retry.isHidden = false
    }

    override func viewDidDisappear(_ animated: Bool) {
        super.viewDidDisappear(animated)
        request.set(nil)
        ready.set(nil)
        video?.pause()
        video?.canAttachContent = false
    }
}
