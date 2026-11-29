import SwiftUI

enum Theme {
    static let window = Color(hex: 0x121212)
    static let panel = Color(hex: 0x232323)
    static let panel2 = Color(hex: 0x2A2A2A)
    static let field = Color(hex: 0x1A1A1A)
    static let line = Color(hex: 0x121212)
    static let lineSoft = Color(hex: 0x333333)
    static let text = Color(hex: 0xD6D6D6)
    static let dim = Color(hex: 0x8D8D8D)
    static let faint = Color(hex: 0x5F5F5F)
    static let blue = Color(hex: 0x2D8CEB)
    static let clip = Color(hex: 0x4A6FA5)
    static let clipEdge = Color(hex: 0x7AA3E0)
    static let audio = Color(hex: 0x234D33)
    static let wave = Color(hex: 0x3FBF6A)
    static let red = Color(hex: 0xE05252)
    static let log = Color(hex: 0xF0C26B)
}

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(.sRGB, red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255,
                  blue: Double(hex & 0xFF) / 255, opacity: alpha)
    }
}

/// Premiere-style panel with a tab header.
struct Panel<Content: View, Accessory: View>: View {
    let title: String
    var subtitle: String = ""
    @ViewBuilder var accessory: () -> Accessory
    @ViewBuilder var content: () -> Content

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                Text(title)
                    .foregroundStyle(Theme.text)
                    .frame(maxHeight: .infinity)
                    .overlay(alignment: .bottom) { Rectangle().fill(Theme.blue).frame(height: 2) }
                if !subtitle.isEmpty {
                    Text(subtitle).foregroundStyle(Theme.dim).lineLimit(1).truncationMode(.middle)
                }
                Spacer(minLength: 0)
                accessory()
            }
            .font(.system(size: 12))
            .padding(.horizontal, 10)
            .frame(height: 28)
            .overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
            content()
        }
        .background(Theme.panel)
        .clipShape(RoundedRectangle(cornerRadius: 4))
    }
}

extension Panel where Accessory == EmptyView {
    init(title: String, subtitle: String = "", @ViewBuilder content: @escaping () -> Content) {
        self.title = title; self.subtitle = subtitle; self.accessory = { EmptyView() }; self.content = content
    }
}

struct IconButton: View {
    let symbol: String
    var active = false
    var help: String = ""
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(active ? Theme.blue : (hover ? Color.white : Color(hex: 0xBDBDBD)))
                .frame(width: 30, height: 26)
                .background(RoundedRectangle(cornerRadius: 3).fill(hover ? Color(hex: 0x333333) : .clear))
        }
        .buttonStyle(.plain)
        .onHover { hover = $0 }
        .help(help)
    }
}

struct Segmented<T: Hashable>: View {
    let options: [(T, String)]
    @Binding var value: T

    var body: some View {
        HStack(spacing: 0) {
            ForEach(options, id: \.0) { opt in
                Button { value = opt.0 } label: {
                    Text(opt.1)
                        .font(.system(size: 11))
                        .foregroundStyle(value == opt.0 ? Theme.text : Theme.dim)
                        .frame(maxWidth: .infinity, minHeight: 22)
                        .background(RoundedRectangle(cornerRadius: 2).fill(value == opt.0 ? Color(hex: 0x3A3A3A) : .clear))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .padding(2)
        .background(RoundedRectangle(cornerRadius: 3).fill(Theme.field))
    }
}

/// Thin Lumetri-style slider with a scrubbable blue value.
struct LumetriSlider: View {
    let label: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    var gradient: [Color]? = nil
    let format: (Double) -> String

    var body: some View {
        HStack(spacing: 8) {
            Text(label).foregroundStyle(Theme.dim).frame(width: 78, alignment: .leading)
            GeometryReader { geo in
                let w = geo.size.width
                let f = (value - range.lowerBound) / (range.upperBound - range.lowerBound)
                ZStack(alignment: .leading) {
                    if let gradient {
                        Capsule().fill(LinearGradient(colors: gradient, startPoint: .leading, endPoint: .trailing)).frame(height: 2)
                    } else {
                        Capsule().fill(Color(hex: 0x444444)).frame(height: 2)
                        Capsule().fill(Color(hex: 0x8A8A8A)).frame(width: max(0, w * f), height: 2)
                    }
                    Circle().fill(Color(hex: 0xE6E6E6)).frame(width: 10, height: 10).offset(x: w * f - 5)
                }
                .frame(maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance: 0).onChanged { g in
                    let nf = min(1, max(0, g.location.x / max(1, w)))
                    value = range.lowerBound + nf * (range.upperBound - range.lowerBound)
                })
                .onTapGesture(count: 2) { value = defaultValue }
            }
            .frame(height: 16)
            ScrubValue(text: format(value), value: $value, range: range, defaultValue: defaultValue)
                .frame(width: 46, alignment: .trailing)
        }
        .font(.system(size: 12))
    }
}

struct ScrubValue: View {
    let text: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    let defaultValue: Double
    @State private var start: Double?

    var body: some View {
        Text(text)
            .monospacedDigit()
            .foregroundStyle(Theme.blue)
            .gesture(DragGesture(minimumDistance: 1).onChanged { g in
                if start == nil { start = value }
                let span = range.upperBound - range.lowerBound
                value = min(range.upperBound, max(range.lowerBound, (start ?? value) + g.translation.width / 300 * span))
            }.onEnded { _ in start = nil })
            .onTapGesture(count: 2) { value = defaultValue }
            .onHover { inside in if inside { NSCursor.resizeLeftRight.push() } else { NSCursor.pop() } }
    }
}
