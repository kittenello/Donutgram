import Foundation
#if canImport(CoreGraphics)
import CoreGraphics
#endif

struct DGPluginConfirmationLayout {
    let panel: CGRect
    let scroll: CGRect
    let cancel: CGRect
    let confirm: CGRect

    init(bounds: CGRect, width: CGFloat, textHeight: CGFloat) {
        let height = min(textHeight, max(1, bounds.height - 108))
        self.panel = CGRect(x: bounds.midX - width / 2, y: bounds.midY - (height + 84) / 2, width: width, height: height + 84)
        self.scroll = CGRect(x: 20, y: 20, width: width - 40, height: height)
        self.cancel = CGRect(x: 8, y: height + 28, width: width / 2 - 12, height: 48)
        self.confirm = self.cancel.offsetBy(dx: width / 2 - 4, dy: 0)
    }
}

struct DGPluginCardLayout {
    let icon: CGRect
    let title: CGRect
    let subtitle: CGRect
    let headingButton: CGRect
    let toggle: CGRect
    let description: CGRect
    let separator: CGRect
    let actions: [CGRect]
    let height: CGFloat

    init(width: CGFloat, titleHeight: CGFloat, subtitleHeight: CGFloat, descriptionHeight: CGFloat, actionLabelHeight: CGFloat, toggleSize: CGSize) {
        let headingHeight = max(44, max(toggleSize.height, titleHeight + 3 + subtitleHeight))
        self.icon = CGRect(x: 16, y: 14, width: 44, height: 44)
        let textWidth = max(1, width - 100 - toggleSize.width)
        self.title = CGRect(x: 72, y: 14, width: textWidth, height: titleHeight)
        self.subtitle = CGRect(x: 72, y: self.title.maxY + 3, width: textWidth, height: subtitleHeight)
        self.headingButton = CGRect(x: 0, y: 0, width: max(1, width - 24 - toggleSize.width), height: headingHeight + 23)
        self.toggle = CGRect(x: width - 16 - toggleSize.width, y: 14 + max(0, (headingHeight - toggleSize.height) / 2), width: toggleSize.width, height: toggleSize.height)
        self.description = CGRect(x: 16, y: 14 + headingHeight + 9, width: max(1, width - 32), height: descriptionHeight)
        self.separator = CGRect(x: 16, y: self.description.maxY + 9, width: max(1, width - 32), height: 1)
        let actionWidth = max(1, (width - 32) / 3)
        let actionHeight = max(48, 18 + 4 + actionLabelHeight + 10)
        let actionY = self.separator.minY
        self.actions = (0 ..< 3).map { CGRect(x: 16 + CGFloat($0) * actionWidth, y: actionY, width: actionWidth, height: actionHeight) }
        self.height = actionY + actionHeight + 4
    }
}

public func dgIsPluginDocument(fileName: String) -> Bool {
    let name = fileName.lowercased()
    return name.hasSuffix(".dgplugin") || name.hasSuffix(".donut.js")
}
