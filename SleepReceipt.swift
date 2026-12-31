import SwiftUI

private let night = Color(red: 0.09, green: 0.15, blue: 0.24)
private let cream = Color(red: 0.98, green: 0.95, blue: 0.87)
private let mint = Color(red: 0.65, green: 0.85, blue: 0.81)

/// The moon from Resources/make-icon.swift, cropped to the moon-and-star artwork.
private struct Moon: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 540, y: 752))
            path.addCurve(to: CGPoint(x: 700, y: 440), control1: CGPoint(x: 442, y: 581), control2: CGPoint(x: 538, y: 417))
            path.addCurve(to: CGPoint(x: 748, y: 452), control1: CGPoint(x: 717, y: 442), control2: CGPoint(x: 733, y: 446))
            path.addCurve(to: CGPoint(x: 512, y: 267), control1: CGPoint(x: 716, y: 341), control2: CGPoint(x: 630, y: 267))
            path.addCurve(to: CGPoint(x: 267, y: 512), control1: CGPoint(x: 377, y: 267), control2: CGPoint(x: 267, y: 377))
            path.addCurve(to: CGPoint(x: 540, y: 752), control1: CGPoint(x: 267, y: 659), control2: CGPoint(x: 395, y: 772))
            path.closeSubpath()
        }
        .applying(artwork(in: rect))
    }
}

private struct Star: Shape {
    func path(in rect: CGRect) -> Path {
        Path { path in
            path.move(to: CGPoint(x: 688, y: 749))
            path.addQuadCurve(to: CGPoint(x: 771, y: 666), control: CGPoint(x: 697, y: 675))
            path.addQuadCurve(to: CGPoint(x: 688, y: 583), control: CGPoint(x: 697, y: 657))
            path.addQuadCurve(to: CGPoint(x: 605, y: 666), control: CGPoint(x: 679, y: 657))
            path.addQuadCurve(to: CGPoint(x: 688, y: 749), control: CGPoint(x: 679, y: 675))
            path.closeSubpath()
        }
        .applying(artwork(in: rect))
    }
}

private func artwork(in rect: CGRect) -> CGAffineTransform {
    let scale = min(rect.width, rect.height) / 512
    return CGAffineTransform(translationX: rect.midX, y: rect.midY)
        .scaledBy(x: scale, y: -scale)
        .translatedBy(x: -519, y: -510)
}

/// A ticket stub: a rounded card with a notch bitten out of each edge at the tear line.
private struct Ticket: Shape {
    let tear: CGFloat

    func path(in rect: CGRect) -> Path {
        let notch: CGFloat = 4
        let bites = Path { path in
            for y in [rect.minY, rect.maxY] {
                path.addEllipse(in: CGRect(x: tear - notch, y: y - notch, width: notch * 2, height: notch * 2))
            }
        }
        return Path(roundedRect: rect, cornerRadius: 8).subtracting(bites)
    }
}

/// Proof of the latest sleep that Bedtime requested and macOS confirmed.
struct SleepReceipt: View {
    /// Already formatted, so SwiftUI redraws when “Today” becomes “Yesterday”.
    let time: String
    @Environment(\.colorSchemeContrast) private var contrast

    private let stub: CGFloat = 48

    var body: some View {
        let strong = contrast == .increased
        HStack(spacing: 0) {
            ZStack {
                Moon().fill(cream)
                Star().fill(mint)
            }
            .frame(width: 26, height: 26)
            .frame(width: stub)
            VStack(alignment: .leading, spacing: 1) {
                Text("Last sleep")
                    .font(.caption)
                    .foregroundStyle(strong ? cream : mint)
                Text(time)
                    .font(.callout.weight(.semibold))
                    .foregroundStyle(cream)
            }
            .padding(.leading, 12)
            .padding(.trailing, 16)
        }
        .padding(.vertical, 9)
        .background(night, in: Ticket(tear: stub))
        .overlay {
            Ticket(tear: stub).stroke(cream.opacity(strong ? 1 : 0.2), lineWidth: 1)
            GeometryReader { proxy in
                Path { path in
                    path.move(to: CGPoint(x: stub, y: 9))
                    path.addLine(to: CGPoint(x: stub, y: proxy.size.height - 8))
                }
                .stroke(cream.opacity(strong ? 1 : 0.4), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
            }
        }
        .help("Bedtime asked for this sleep and macOS confirmed it")
        .accessibilityElement(children: .ignore)
        .accessibilityAddTraits(.isStaticText)
        .accessibilityLabel("Last sleep requested by Bedtime: \(time)")
    }
}
