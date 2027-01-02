import UIKit
import DGSimpleSettings
import TelegramCore

public enum DGAvatarShape: Int, CaseIterable {
    case circle, square, rounded, squircle, cat, ghost, chat, ticket
    case crown, shield, bear, television, toast, rocket, planet, cookie
    case flame, apple, butterfly, puzzle, tulip, bat, camera, heart

    public static func category(for peer: EnginePeer) -> DGSimpleSettings.AvatarCategory {
        switch peer {
        case let .user(user):
            return user.botInfo == nil ? .people : .bots
        case .secretChat:
            return .people
        case .legacyGroup, .community:
            return .groups
        case let .channel(channel):
            if channel.isForumOrMonoForum { return .forums }
            if case .broadcast = channel.info { return .channels }
            return .groups
        }
    }

    public static func selected(for category: DGSimpleSettings.AvatarCategory) -> DGAvatarShape {
        DGAvatarShape(rawValue: DGSimpleSettings.shared.avatarShape(for: category)) ?? .circle
    }

    public static func selected(for peer: EnginePeer?) -> DGAvatarShape {
        guard let peer else { return .circle }
        return self.selected(for: self.category(for: peer))
    }

    private static let paths = allCases.map { $0.unitPath() }

    private static let circleScales: [CGFloat] = allCases.map { shape in
        if shape == .circle { return 1.0 }
        let path = shape.path(in: CGRect(x: -1, y: -1, width: 2, height: 2))
        let step = CGFloat.pi / 16.0
        var extent: CGFloat = 1.0
        for index in 0 ..< 8 {
            var rotation = CGAffineTransform(rotationAngle: CGFloat(index) * step)
            guard let bounds = path.copy(using: &rotation)?.boundingBoxOfPath else { return 1.0 / sqrt(2.0) }
            extent = max(extent, abs(bounds.minX), abs(bounds.maxX), abs(bounds.minY), abs(bounds.maxY))
        }
        return cos(step * 0.5) / extent
    }

    public var inscribedScale: CGFloat {
        Self.circleScales[self.rawValue]
    }

    public func path(in rect: CGRect) -> CGPath {
        var transform = CGAffineTransform(a: rect.width, b: 0, c: 0, d: rect.height, tx: rect.minX, ty: rect.minY)
        let path = Self.paths[self.rawValue]
        return path.copy(using: &transform) ?? path
    }

    private func unitPath() -> CGPath {
        let box = CGRect(x: 0, y: 0, width: 1, height: 1)
        func normalized(_ path: UIBezierPath) -> CGPath {
            let b = path.cgPath.boundingBoxOfPath
            path.apply(CGAffineTransform(translationX: -b.minX, y: -b.minY))
            path.apply(CGAffineTransform(scaleX: 1 / b.width, y: 1 / b.height))
            return path.cgPath
        }
        let path = UIBezierPath()
        switch self {
        case .circle: return UIBezierPath(ovalIn: box).cgPath
        case .square: return UIBezierPath(rect: box).cgPath
        case .rounded: return UIBezierPath(roundedRect: box, cornerRadius: 0.21).cgPath
        case .squircle:
            path.move(to: CGPoint(x: 0.5, y: 0))
            for (corner, end) in [(CGPoint(x: 1, y: 0), CGPoint(x: 1, y: 0.5)), (CGPoint(x: 1, y: 1), CGPoint(x: 0.5, y: 1)), (CGPoint(x: 0, y: 1), CGPoint(x: 0, y: 0.5)), (CGPoint.zero, CGPoint(x: 0.5, y: 0))] {
                path.addCurve(to: end, controlPoint1: corner, controlPoint2: corner)
            }
            path.close()
            return path.cgPath
        case .cat:
            path.move(to: CGPoint(x: 5, y: 45))
            path.addQuadCurve(to: CGPoint(x: 6, y: 4), controlPoint: CGPoint(x: 2, y: 25))
            path.addQuadCurve(to: CGPoint(x: 12, y: 2), controlPoint: CGPoint(x: 7, y: -1))
            path.addLine(to: CGPoint(x: 34, y: 16))
            path.addQuadCurve(to: CGPoint(x: 66, y: 16), controlPoint: CGPoint(x: 50, y: 12))
            path.addLine(to: CGPoint(x: 88, y: 2))
            path.addQuadCurve(to: CGPoint(x: 94, y: 4), controlPoint: CGPoint(x: 93, y: -1))
            path.addQuadCurve(to: CGPoint(x: 95, y: 45), controlPoint: CGPoint(x: 98, y: 25))
            path.addCurve(to: CGPoint(x: 5, y: 45), controlPoint1: CGPoint(x: 112, y: 119), controlPoint2: CGPoint(x: -12, y: 119))
        case .ghost:
            path.move(to: CGPoint(x: 3, y: 49))
            path.addCurve(to: CGPoint(x: 97, y: 49), controlPoint1: CGPoint(x: 3, y: -16), controlPoint2: CGPoint(x: 97, y: -16))
            path.addLine(to: CGPoint(x: 97, y: 92))
            path.addQuadCurve(to: CGPoint(x: 87, y: 97), controlPoint: CGPoint(x: 97, y: 104))
            path.addLine(to: CGPoint(x: 76, y: 89))
            path.addQuadCurve(to: CGPoint(x: 69, y: 89), controlPoint: CGPoint(x: 73, y: 87))
            path.addLine(to: CGPoint(x: 55, y: 98))
            path.addQuadCurve(to: CGPoint(x: 45, y: 98), controlPoint: CGPoint(x: 50, y: 102))
            path.addLine(to: CGPoint(x: 31, y: 89))
            path.addQuadCurve(to: CGPoint(x: 24, y: 89), controlPoint: CGPoint(x: 27, y: 87))
            path.addLine(to: CGPoint(x: 13, y: 97))
            path.addQuadCurve(to: CGPoint(x: 3, y: 92), controlPoint: CGPoint(x: 3, y: 104))
        case .chat:
            path.move(to: CGPoint(x: 34, y: 1))
            path.addLine(to: CGPoint(x: 66, y: 1))
            path.addQuadCurve(to: CGPoint(x: 99, y: 34), controlPoint: CGPoint(x: 99, y: 1))
            path.addLine(to: CGPoint(x: 99, y: 52))
            path.addQuadCurve(to: CGPoint(x: 66, y: 84), controlPoint: CGPoint(x: 99, y: 84))
            path.addLine(to: CGPoint(x: 46, y: 84))
            path.addLine(to: CGPoint(x: 17, y: 99))
            path.addQuadCurve(to: CGPoint(x: 13, y: 95), controlPoint: CGPoint(x: 11, y: 102))
            path.addLine(to: CGPoint(x: 17, y: 80))
            path.addQuadCurve(to: CGPoint(x: 1, y: 52), controlPoint: CGPoint(x: 1, y: 73))
            path.addLine(to: CGPoint(x: 1, y: 34))
            path.addQuadCurve(to: CGPoint(x: 34, y: 1), controlPoint: CGPoint(x: 1, y: 1))
        case .ticket:
            path.move(to: CGPoint(x: 12, y: 3))
            path.addLine(to: CGPoint(x: 88, y: 3))
            path.addQuadCurve(to: CGPoint(x: 100, y: 15), controlPoint: CGPoint(x: 100, y: 3))
            path.addLine(to: CGPoint(x: 100, y: 37))
            path.addCurve(to: CGPoint(x: 100, y: 63), controlPoint1: CGPoint(x: 83, y: 37), controlPoint2: CGPoint(x: 83, y: 63))
            path.addLine(to: CGPoint(x: 100, y: 85))
            path.addQuadCurve(to: CGPoint(x: 88, y: 97), controlPoint: CGPoint(x: 100, y: 97))
            path.addLine(to: CGPoint(x: 12, y: 97))
            path.addQuadCurve(to: CGPoint(x: 0, y: 85), controlPoint: CGPoint(x: 0, y: 97))
            path.addLine(to: CGPoint(x: 0, y: 63))
            path.addCurve(to: CGPoint(x: 0, y: 37), controlPoint1: CGPoint(x: 17, y: 63), controlPoint2: CGPoint(x: 17, y: 37))
            path.addLine(to: CGPoint(x: 0, y: 15))
            path.addQuadCurve(to: CGPoint(x: 12, y: 3), controlPoint: CGPoint(x: 0, y: 3))
        case .crown:
            path.move(to: CGPoint(x: 1, y: 22))
            path.addQuadCurve(to: CGPoint(x: 7, y: 19), controlPoint: CGPoint(x: 0, y: 14))
            path.addLine(to: CGPoint(x: 27, y: 33))
            path.addLine(to: CGPoint(x: 46, y: 4))
            path.addQuadCurve(to: CGPoint(x: 54, y: 4), controlPoint: CGPoint(x: 50, y: -2))
            path.addLine(to: CGPoint(x: 73, y: 33))
            path.addLine(to: CGPoint(x: 93, y: 19))
            path.addQuadCurve(to: CGPoint(x: 99, y: 22), controlPoint: CGPoint(x: 100, y: 14))
            path.addLine(to: CGPoint(x: 90, y: 88))
            path.addQuadCurve(to: CGPoint(x: 78, y: 98), controlPoint: CGPoint(x: 89, y: 98))
            path.addLine(to: CGPoint(x: 22, y: 98))
            path.addQuadCurve(to: CGPoint(x: 10, y: 88), controlPoint: CGPoint(x: 11, y: 98))
        case .shield:
            path.move(to: CGPoint(x: 50, y: 0))
            path.addQuadCurve(to: CGPoint(x: 97, y: 12), controlPoint: CGPoint(x: 74, y: 12))
            path.addLine(to: CGPoint(x: 97, y: 43))
            path.addQuadCurve(to: CGPoint(x: 50, y: 100), controlPoint: CGPoint(x: 96, y: 80))
            path.addQuadCurve(to: CGPoint(x: 3, y: 43), controlPoint: CGPoint(x: 4, y: 80))
            path.addLine(to: CGPoint(x: 3, y: 12))
            path.addQuadCurve(to: CGPoint(x: 50, y: 0), controlPoint: CGPoint(x: 26, y: 12))
        case .bear:
            path.move(to: CGPoint(x: 4, y: 57))
            path.addQuadCurve(to: CGPoint(x: 10, y: 34), controlPoint: CGPoint(x: 4, y: 46))
            path.addCurve(to: CGPoint(x: 33, y: 12), controlPoint1: CGPoint(x: -16, y: 11), controlPoint2: CGPoint(x: 18, y: -13))
            path.addQuadCurve(to: CGPoint(x: 67, y: 12), controlPoint: CGPoint(x: 50, y: 7))
            path.addCurve(to: CGPoint(x: 90, y: 34), controlPoint1: CGPoint(x: 82, y: -13), controlPoint2: CGPoint(x: 116, y: 11))
            path.addQuadCurve(to: CGPoint(x: 96, y: 57), controlPoint: CGPoint(x: 96, y: 46))
            path.addCurve(to: CGPoint(x: 4, y: 57), controlPoint1: CGPoint(x: 96, y: 114), controlPoint2: CGPoint(x: 4, y: 114))
        case .television:
            path.move(to: CGPoint(x: 19, y: 18))
            path.addLine(to: CGPoint(x: 43, y: 18))
            path.addLine(to: CGPoint(x: 30, y: 5))
            path.addQuadCurve(to: CGPoint(x: 34, y: 1), controlPoint: CGPoint(x: 28, y: 0))
            path.addLine(to: CGPoint(x: 50, y: 15))
            path.addLine(to: CGPoint(x: 66, y: 1))
            path.addQuadCurve(to: CGPoint(x: 70, y: 5), controlPoint: CGPoint(x: 72, y: 0))
            path.addLine(to: CGPoint(x: 57, y: 18))
            path.addLine(to: CGPoint(x: 81, y: 18))
            path.addQuadCurve(to: CGPoint(x: 99, y: 36), controlPoint: CGPoint(x: 99, y: 18))
            path.addLine(to: CGPoint(x: 99, y: 77))
            path.addQuadCurve(to: CGPoint(x: 85, y: 94), controlPoint: CGPoint(x: 99, y: 94))
            path.addLine(to: CGPoint(x: 85, y: 100))
            path.addLine(to: CGPoint(x: 70, y: 100))
            path.addLine(to: CGPoint(x: 70, y: 94))
            path.addLine(to: CGPoint(x: 30, y: 94))
            path.addLine(to: CGPoint(x: 30, y: 100))
            path.addLine(to: CGPoint(x: 15, y: 100))
            path.addLine(to: CGPoint(x: 15, y: 94))
            path.addQuadCurve(to: CGPoint(x: 1, y: 77), controlPoint: CGPoint(x: 1, y: 94))
            path.addLine(to: CGPoint(x: 1, y: 36))
            path.addQuadCurve(to: CGPoint(x: 19, y: 18), controlPoint: CGPoint(x: 1, y: 18))
        case .toast:
            path.move(to: CGPoint(x: 10, y: 44))
            path.addCurve(to: CGPoint(x: 90, y: 44), controlPoint1: CGPoint(x: -32, y: -14), controlPoint2: CGPoint(x: 132, y: -14))
            path.addLine(to: CGPoint(x: 90, y: 87))
            path.addQuadCurve(to: CGPoint(x: 78, y: 99), controlPoint: CGPoint(x: 90, y: 99))
            path.addLine(to: CGPoint(x: 22, y: 99))
            path.addQuadCurve(to: CGPoint(x: 10, y: 87), controlPoint: CGPoint(x: 10, y: 99))
        case .rocket:
            path.move(to: CGPoint(x: 50, y: 0))
            path.addQuadCurve(to: CGPoint(x: 85, y: 59), controlPoint: CGPoint(x: 85, y: 18))
            path.addLine(to: CGPoint(x: 99, y: 82))
            path.addLine(to: CGPoint(x: 99, y: 96))
            path.addLine(to: CGPoint(x: 77, y: 86))
            path.addLine(to: CGPoint(x: 70, y: 99))
            path.addLine(to: CGPoint(x: 30, y: 99))
            path.addLine(to: CGPoint(x: 23, y: 86))
            path.addLine(to: CGPoint(x: 1, y: 96))
            path.addLine(to: CGPoint(x: 1, y: 82))
            path.addLine(to: CGPoint(x: 15, y: 59))
            path.addQuadCurve(to: CGPoint(x: 50, y: 0), controlPoint: CGPoint(x: 15, y: 18))
        case .planet:
            path.move(to: CGPoint(x: 10, y: 49))
            path.addCurve(to: CGPoint(x: 81, y: 22), controlPoint1: CGPoint(x: 9, y: 10), controlPoint2: CGPoint(x: 54, y: -11))
            path.addCurve(to: CGPoint(x: 90, y: 51), controlPoint1: CGPoint(x: 105, y: 13), controlPoint2: CGPoint(x: 106, y: 29))
            path.addCurve(to: CGPoint(x: 19, y: 78), controlPoint1: CGPoint(x: 91, y: 90), controlPoint2: CGPoint(x: 46, y: 111))
            path.addCurve(to: CGPoint(x: 10, y: 49), controlPoint1: CGPoint(x: -5, y: 87), controlPoint2: CGPoint(x: -6, y: 71))
        case .flame:
            path.move(to: CGPoint(x: 47, y: 0))
            path.addQuadCurve(to: CGPoint(x: 74, y: 34), controlPoint: CGPoint(x: 70, y: 9))
            path.addQuadCurve(to: CGPoint(x: 85, y: 19), controlPoint: CGPoint(x: 83, y: 28))
            path.addCurve(to: CGPoint(x: 50, y: 100), controlPoint1: CGPoint(x: 122, y: 86), controlPoint2: CGPoint(x: 79, y: 100))
            path.addCurve(to: CGPoint(x: 15, y: 30), controlPoint1: CGPoint(x: 10, y: 100), controlPoint2: CGPoint(x: -13, y: 65))
            path.addLine(to: CGPoint(x: 22, y: 44))
            path.addQuadCurve(to: CGPoint(x: 47, y: 0), controlPoint: CGPoint(x: 48, y: 26))
        case .apple:
            path.move(to: CGPoint(x: 46, y: 20))
            path.addQuadCurve(to: CGPoint(x: 73, y: 1), controlPoint: CGPoint(x: 48, y: -1))
            path.addQuadCurve(to: CGPoint(x: 52, y: 21), controlPoint: CGPoint(x: 70, y: 19))
            path.addCurve(to: CGPoint(x: 86, y: 88), controlPoint1: CGPoint(x: 106, y: -6), controlPoint2: CGPoint(x: 109, y: 57))
            path.addQuadCurve(to: CGPoint(x: 50, y: 96), controlPoint: CGPoint(x: 74, y: 106))
            path.addQuadCurve(to: CGPoint(x: 14, y: 88), controlPoint: CGPoint(x: 26, y: 106))
            path.addCurve(to: CGPoint(x: 46, y: 20), controlPoint1: CGPoint(x: -9, y: 57), controlPoint2: CGPoint(x: -6, y: -6))
        case .butterfly:
            path.move(to: CGPoint(x: 50, y: 24))
            path.addCurve(to: CGPoint(x: 10, y: 49), controlPoint1: CGPoint(x: 12, y: -19), controlPoint2: CGPoint(x: -13, y: 4))
            path.addCurve(to: CGPoint(x: 50, y: 84), controlPoint1: CGPoint(x: -11, y: 82), controlPoint2: CGPoint(x: 13, y: 121))
            path.addCurve(to: CGPoint(x: 90, y: 49), controlPoint1: CGPoint(x: 87, y: 121), controlPoint2: CGPoint(x: 111, y: 82))
            path.addCurve(to: CGPoint(x: 50, y: 24), controlPoint1: CGPoint(x: 113, y: 4), controlPoint2: CGPoint(x: 88, y: -19))
        case .puzzle:
            path.move(to: CGPoint(x: 7, y: 15))
            path.addLine(to: CGPoint(x: 33, y: 15))
            path.addCurve(to: CGPoint(x: 53, y: 15), controlPoint1: CGPoint(x: 25, y: -5), controlPoint2: CGPoint(x: 61, y: -5))
            path.addLine(to: CGPoint(x: 78, y: 15))
            path.addQuadCurve(to: CGPoint(x: 85, y: 22), controlPoint: CGPoint(x: 85, y: 15))
            path.addLine(to: CGPoint(x: 85, y: 44))
            path.addCurve(to: CGPoint(x: 85, y: 64), controlPoint1: CGPoint(x: 105, y: 36), controlPoint2: CGPoint(x: 105, y: 72))
            path.addLine(to: CGPoint(x: 85, y: 92))
            path.addQuadCurve(to: CGPoint(x: 78, y: 99), controlPoint: CGPoint(x: 85, y: 99))
            path.addLine(to: CGPoint(x: 7, y: 99))
            path.addQuadCurve(to: CGPoint(x: 0, y: 92), controlPoint: CGPoint(x: 0, y: 99))
            path.addLine(to: CGPoint(x: 0, y: 64))
            path.addCurve(to: CGPoint(x: 0, y: 44), controlPoint1: CGPoint(x: 20, y: 72), controlPoint2: CGPoint(x: 20, y: 36))
            path.addLine(to: CGPoint(x: 0, y: 22))
            path.addQuadCurve(to: CGPoint(x: 7, y: 15), controlPoint: CGPoint(x: 0, y: 15))
        case .tulip:
            path.move(to: CGPoint(x: 1, y: 9))
            path.addQuadCurve(to: CGPoint(x: 30, y: 25), controlPoint: CGPoint(x: 17, y: 11))
            path.addQuadCurve(to: CGPoint(x: 50, y: 0), controlPoint: CGPoint(x: 39, y: 9))
            path.addQuadCurve(to: CGPoint(x: 70, y: 25), controlPoint: CGPoint(x: 61, y: 9))
            path.addQuadCurve(to: CGPoint(x: 99, y: 9), controlPoint: CGPoint(x: 83, y: 11))
            path.addLine(to: CGPoint(x: 99, y: 49))
            path.addCurve(to: CGPoint(x: 1, y: 49), controlPoint1: CGPoint(x: 99, y: 116), controlPoint2: CGPoint(x: 1, y: 116))
        case .bat:
            path.move(to: CGPoint(x: 0, y: 10))
            path.addQuadCurve(to: CGPoint(x: 32, y: 23), controlPoint: CGPoint(x: 16, y: 29))
            path.addLine(to: CGPoint(x: 36, y: 2))
            path.addLine(to: CGPoint(x: 46, y: 16))
            path.addLine(to: CGPoint(x: 54, y: 16))
            path.addLine(to: CGPoint(x: 64, y: 2))
            path.addLine(to: CGPoint(x: 68, y: 23))
            path.addQuadCurve(to: CGPoint(x: 100, y: 10), controlPoint: CGPoint(x: 84, y: 29))
            path.addQuadCurve(to: CGPoint(x: 89, y: 40), controlPoint: CGPoint(x: 98, y: 26))
            path.addQuadCurve(to: CGPoint(x: 100, y: 66), controlPoint: CGPoint(x: 100, y: 48))
            path.addQuadCurve(to: CGPoint(x: 73, y: 83), controlPoint: CGPoint(x: 81, y: 57))
            path.addQuadCurve(to: CGPoint(x: 50, y: 100), controlPoint: CGPoint(x: 58, y: 77))
            path.addQuadCurve(to: CGPoint(x: 27, y: 83), controlPoint: CGPoint(x: 42, y: 77))
            path.addQuadCurve(to: CGPoint(x: 0, y: 66), controlPoint: CGPoint(x: 19, y: 57))
            path.addQuadCurve(to: CGPoint(x: 11, y: 40), controlPoint: CGPoint(x: 0, y: 48))
            path.addQuadCurve(to: CGPoint(x: 0, y: 10), controlPoint: CGPoint(x: 2, y: 26))
        case .camera:
            path.move(to: CGPoint(x: 14, y: 18))
            path.addLine(to: CGPoint(x: 26, y: 18))
            path.addLine(to: CGPoint(x: 33, y: 6))
            path.addQuadCurve(to: CGPoint(x: 41, y: 2), controlPoint: CGPoint(x: 35, y: 2))
            path.addLine(to: CGPoint(x: 59, y: 2))
            path.addQuadCurve(to: CGPoint(x: 67, y: 6), controlPoint: CGPoint(x: 65, y: 2))
            path.addLine(to: CGPoint(x: 74, y: 18))
            path.addLine(to: CGPoint(x: 86, y: 18))
            path.addQuadCurve(to: CGPoint(x: 100, y: 32), controlPoint: CGPoint(x: 100, y: 18))
            path.addLine(to: CGPoint(x: 100, y: 84))
            path.addQuadCurve(to: CGPoint(x: 86, y: 98), controlPoint: CGPoint(x: 100, y: 98))
            path.addLine(to: CGPoint(x: 14, y: 98))
            path.addQuadCurve(to: CGPoint(x: 0, y: 84), controlPoint: CGPoint(x: 0, y: 98))
            path.addLine(to: CGPoint(x: 0, y: 32))
            path.addQuadCurve(to: CGPoint(x: 14, y: 18), controlPoint: CGPoint(x: 0, y: 18))
        case .cookie:
            for i in 0 ..< 240 {
                let t = CGFloat(i) * CGFloat.pi / 120
                let r = 1 + 0.055 * cos(8 * t)
                let point = CGPoint(x: r * sin(t), y: -r * cos(t))
                if i == 0 { path.move(to: point) } else { path.addLine(to: point) }
            }
        case .heart:
            path.move(to: CGPoint(x: 0.5, y: 1))
            path.addCurve(to: CGPoint(x: 0.5, y: 0.14), controlPoint1: CGPoint(x: -0.57, y: 0.22), controlPoint2: CGPoint(x: 0.2, y: -0.24))
            path.addCurve(to: CGPoint(x: 0.5, y: 1), controlPoint1: CGPoint(x: 0.8, y: -0.24), controlPoint2: CGPoint(x: 1.57, y: 0.22))
        }
        path.close()
        return normalized(path)
    }
}
