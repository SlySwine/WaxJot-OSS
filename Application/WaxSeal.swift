import SwiftUI

/// The seal and its two quotation marks share one scalable outline.
/// Even-odd fill lets the surface behind it show through at every size.
struct WaxSeal: Shape {
    func path(in rect: CGRect) -> Path {
        let side = min(rect.width, rect.height)
        let scale = side / 828
        let transform = CGAffineTransform(translationX: rect.midX - 615 * scale, y: rect.midY - 609 * scale)
            .scaledBy(x: scale, y: scale)
        var mark = Path()
        mark.move(to: CGPoint(x: 655, y: 195))
        func curve(_ x: CGFloat, _ y: CGFloat, _ a: CGFloat, _ b: CGFloat, _ c: CGFloat, _ d: CGFloat) {
            mark.addCurve(to: .init(x: x, y: y), control1: .init(x: a, y: b), control2: .init(x: c, y: d))
        }
        curve(913, 354, 797, 195, 768, 311)
        curve(997, 535, 983, 381, 1010, 449)
        curve(1022, 693, 987, 602, 1022, 632)
        curve(887, 888, 1022, 799, 932, 804)
        curve(744, 1000, 851, 969, 814, 988)
        curve(532, 994, 665, 1016, 621, 1042)
        curve(371, 931, 458, 931, 432, 956)
        curve(274, 797, 314, 909, 286, 873)
        curve(207, 607, 266, 718, 203, 705)
        curve(303, 412, 207, 523, 288, 502)
        curve(446, 271, 326, 304, 378, 276)
        curve(655, 195, 547, 267, 551, 195)
        mark.closeSubpath()
        for x: CGFloat in [0, 246] {
            mark.move(to: .init(x: 512 + x, y: 641))
            curve(413 + x, 550, 455 + x, 641, 413 + x, 605)
            curve(516 + x, 445, 413 + x, 490, 461 + x, 445)
            curve(621 + x, 560, 583 + x, 445, 621 + x, 497)
            curve(447 + x, 794, 621 + x, 675, 536 + x, 763)
            curve(423 + x, 755, 417 + x, 804, 402 + x, 768)
            curve(512 + x, 641, 478 + x, 724, 508 + x, 690)
            mark.closeSubpath()
        }
        return mark.applying(transform)
    }
}

#if os(iOS) || os(watchOS)
struct WaxMark: View {
    @Environment(\.waxAccent) private var accent
    let size: CGFloat

    var body: some View {
        WaxSeal()
            .fill(accent, style: FillStyle(eoFill: true))
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}
#endif
