//
//  RailViews.swift
//  Wired 3
//
//  The pieces of the main window: the rail of servers, the lens of a server,
//  the column of sections and the ground they float on.
//

#if os(macOS)
import SwiftUI
import AppKit

// MARK: - Glass

extension View {
    /// Liquid Glass where the system has it, a translucent material elsewhere.
    @ViewBuilder
    func wiredGlass<S: InsettableShape>(in shape: S) -> some View {
        if #available(macOS 26.0, *) {
            self.glassEffect(.regular, in: shape)
        } else {
            self
                .background(.ultraThinMaterial, in: shape)
                .overlay(shape.strokeBorder(Color.white.opacity(0.35), lineWidth: 1))
                .shadow(color: .black.opacity(0.18), radius: 8, y: 2)
        }
    }
}

// MARK: - Banner

/// How a banner reads on the ground of the window.
struct BannerInk: Equatable {
    /// Some of it is see-through: what is behind shows between its letters.
    var isTransparent: Bool
    /// The mean lightness of what is drawn, from 0 to 1.
    var lightness: Double

    private static var cache: [Data: BannerInk] = [:]

    @MainActor
    static func of(_ data: Data) -> BannerInk {
        if let cached = cache[data] { return cached }
        let ink = read(data) ?? BannerInk(isTransparent: false, lightness: 0.5)
        if cache.count > 64 { cache.removeAll() }
        cache[data] = ink
        return ink
    }

    /// The ground to give the banner, when its letters would be lost on that of the window.
    func plaque(on colorScheme: ColorScheme) -> Color? {
        guard isTransparent else { return nil }
        if colorScheme == .dark { return lightness < 0.45 ? Color(white: 0.92) : nil }
        return lightness > 0.8 ? Color(white: 0.2) : nil
    }

    private static func read(_ data: Data) -> BannerInk? {
        guard let image = NSImage(data: data),
              let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }

        let width = 100, height = 16
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        guard let context = CGContext(
            data: &pixels, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        var light = 0.0, coverage = 0.0
        for offset in stride(from: 0, to: pixels.count, by: 4) {
            // Premultiplied: what is see-through already counts for less.
            light += 0.2126 * Double(pixels[offset]) + 0.7152 * Double(pixels[offset + 1]) + 0.0722 * Double(pixels[offset + 2])
            coverage += Double(pixels[offset + 3])
        }
        guard coverage > 0 else { return nil }
        // Rounded corners alone do not make a banner transparent.
        return BannerInk(isTransparent: coverage / Double(width * height * 255) < 0.95, lightness: light / coverage)
    }
}

/// The last banner seen for a server, so that its lens keeps its colours while disconnected.
enum BannerCache {
    private static func key(_ id: UUID) -> String { "RailBanner.\(id.uuidString)" }

    static func banner(for id: UUID) -> Data? {
        UserDefaults.standard.data(forKey: key(id))
    }

    static func remember(_ data: Data?, for id: UUID) {
        guard let data, !data.isEmpty, data.count < 256 * 1024 else { return }
        guard UserDefaults.standard.data(forKey: key(id)) != data else { return }
        UserDefaults.standard.set(data, forKey: key(id))
    }

    static func forget(_ id: UUID) {
        UserDefaults.standard.removeObject(forKey: key(id))
    }
}

// MARK: - Ground

/// The ground of the window: what is behind it, seen through the material of system sidebars.
/// The system makes it opaque when the user reduces transparency, and dims it when the window
/// is not the active one.
struct WindowGround: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.material = .sidebar
        view.blendingMode = .behindWindow
        view.state = .followsWindowActiveState
        return view
    }

    func updateNSView(_ view: NSVisualEffectView, context: Context) {}
}

// MARK: - Lens

enum LensStatus {
    case connected, busy, issue, idle

    var color: Color? {
        switch self {
        case .connected: return .green
        case .busy: return .orange
        case .issue: return .red
        case .idle: return nil
        }
    }
}

/// A server in the rail: a round lens in the colours of its banner.
struct ServerLens: View {
    @Environment(\.colorScheme) private var colorScheme

    let name: String
    let banner: Data?
    let isSelected: Bool
    let status: LensStatus
    let unread: Int
    /// Unread messages that name the user.
    var mentions = 0
    /// Shared by the lenses of a rail: the mark of the selected one glides from lens to lens.
    var selectionNamespace: Namespace.ID?

    private var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap { $0.first }
        if letters.count == 1, let word = words.first { return String(word.prefix(2)).uppercased() }
        return String(letters).uppercased()
    }

    var body: some View {
        ZStack {
            if isSelected {
                if let selectionNamespace {
                    selectionMark.matchedGeometryEffect(id: "rail-selection", in: selectionNamespace)
                } else {
                    selectionMark
                }
            }

            ZStack {
                fill
                Color(red: 0.08, green: 0.09, blue: 0.14).opacity(banner == nil ? 0 : 0.34)
                Text(initials)
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 40, height: 40)
            .clipShape(Circle())
            .opacity(status == .idle || status == .issue ? 0.72 : 1)
            // The lens chosen comes forward a little.
            .scaleEffect(isSelected ? 1 : 0.92)
        }
        .frame(width: 52, height: 52)
        .animation(.spring(response: 0.32, dampingFraction: 0.72), value: isSelected)
        .overlay(alignment: .bottomTrailing) {
            // One mark for both: the state of the connection, which grows into
            // the count of what is unread.
            if unread > 0 {
                Text(unread > 99 ? "99+" : "\(unread)")
                    .font(.system(size: 11, weight: .bold).monospacedDigit())
                    .foregroundStyle(.white)
                    .padding(.horizontal, 5)
                    .frame(minWidth: 19, minHeight: 19)
                    .background(Capsule().fill(.red))
                    .overlay(Capsule().strokeBorder(.white, lineWidth: 2))
                    .offset(x: 6, y: 2)
                    .transition(.scale.combined(with: .opacity))
            } else if let color = status.color {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .offset(x: -4, y: -4)
            }
        }
        .overlay(alignment: .topTrailing) {
            // With a count in place of the mark, trouble on the connection must still show.
            if unread > 0, status == .busy || status == .issue, let color = status.color {
                Circle()
                    .fill(color)
                    .frame(width: 10, height: 10)
                    .overlay(Circle().strokeBorder(.white, lineWidth: 2))
                    .offset(x: -4, y: 4)
            }
        }
        .overlay(alignment: .topLeading) {
            if mentions > 0 {
                Text(verbatim: "@")
                    .font(.system(size: 11, weight: .heavy))
                    .foregroundStyle(Color.mention)
                    .frame(width: 18, height: 18)
                    .background(Circle().fill(Color(nsColor: .windowBackgroundColor)))
                    .offset(x: -3, y: 1)
                    .transition(.scale.combined(with: .opacity))
            }
        }
        .animation(.snappy(duration: 0.2), value: unread)
        .animation(.snappy(duration: 0.2), value: mentions)
        .contentShape(Circle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(name)
        .accessibilityValue(unread == 0 ? Text("") : mentions > 0 ? Text("\(unread) unread, \(mentions) mentions") : Text("\(unread) unread"))
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var selectionMark: some View {
        Circle()
            .fill(colorScheme == .dark ? Color.white.opacity(0.28) : Color.white.opacity(0.92))
            .shadow(color: .black.opacity(0.28), radius: 5, y: 3)
    }

    @ViewBuilder
    private var fill: some View {
        if let banner, let image = NSImage(data: banner) {
            Image(nsImage: image)
                .resizable()
                .scaledToFill()
                .frame(width: 56, height: 56)
                .blur(radius: 5)
                .saturation(1.3)
        } else {
            LinearGradient(
                colors: [Color(white: 0.54), Color(white: 0.33)],
                startPoint: .top,
                endPoint: .bottom
            )
        }
    }
}

/// A round button of the rail that is not a server.
struct RailButton: View {
    let systemImage: String
    let help: LocalizedStringKey
    var badge: Int = 0
    var isOn: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 40, height: 40)
                .background(Circle().fill(Color.primary.opacity(isOn ? 0.14 : 0.0001)))
                .overlay(alignment: .topTrailing) {
                    if badge > 0 {
                        Text(badge > 99 ? "99" : "\(badge)")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1.5)
                            .background(Capsule().fill(.red))
                    }
                }
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(help)
        .accessibilityLabel(Text(help))
    }
}

// MARK: - A server that is not connected

/// What a window shows for a server it cannot show yet: who it is, where things stand,
/// and the one thing to do about it.
struct ServerStandbyView: View {
    enum State: Equatable {
        case connecting
        case disconnected
        case waitingToReconnect(at: Date?, attempt: Int)
    }

    let name: String
    let address: String?
    let banner: Data?
    let state: State
    var connect: (() -> Void)?
    /// A connection that is not a favorite can be corrected here, after a refused password.
    var edit: (() -> Void)?

    private var initials: String {
        let words = name.split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        let letters = words.prefix(2).compactMap { $0.first }
        if letters.count == 1, let word = words.first { return String(word.prefix(2)).uppercased() }
        return String(letters).uppercased()
    }

    var body: some View {
        VStack(spacing: 0) {
            ZStack {
                if let banner, let image = NSImage(data: banner) {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFill()
                        .frame(width: 130, height: 130)
                        .blur(radius: 10)
                        .saturation(1.3)
                    Color(red: 0.08, green: 0.09, blue: 0.14).opacity(0.34)
                } else {
                    LinearGradient(colors: [Color(white: 0.54), Color(white: 0.33)], startPoint: .top, endPoint: .bottom)
                }
                Text(initials)
                    .font(.system(size: 30, weight: .bold))
                    .foregroundStyle(.white)
            }
            .frame(width: 92, height: 92)
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.primary.opacity(0.12), lineWidth: 1))
            .shadow(color: .black.opacity(0.22), radius: 12, y: 6)
            .opacity(state == .connecting ? 1 : 0.8)
            .padding(.bottom, 18)

            Text(name)
                .font(.title2.weight(.semibold))
                .lineLimit(1)

            if let address, !address.isEmpty, address != name {
                Text(address)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .textSelection(.enabled)
                    .padding(.top, 2)
            }

            Group {
                switch state {
                case .connecting:
                    HStack(spacing: 8) {
                        ProgressView().controlSize(.small)
                        Text("Connecting…")
                    }
                case .disconnected:
                    Text("Disconnected")
                case .waitingToReconnect(let date, let attempt):
                    TimelineView(.periodic(from: .now, by: 1)) { timeline in
                        Text(Self.reconnectLabel(at: date, attempt: attempt, now: timeline.date))
                            .monospacedDigit()
                    }
                }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            .padding(.top, 14)

            if state != .connecting, let connect {
                HStack(spacing: 10) {
                    if state == .disconnected, let edit {
                        Button("Edit", action: edit)
                            .controlSize(.large)
                    }
                    Button(state == .disconnected ? "Connect" : "Connect Now", action: connect)
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.top, 16)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private static func reconnectLabel(at date: Date?, attempt: Int, now: Date) -> String {
        let remaining = max(0, Int((date?.timeIntervalSince(now) ?? 0).rounded(.up)))
        guard remaining > 0 else { return NSLocalizedString("Reconnecting…", comment: "") }
        return String(format: NSLocalizedString("Reconnecting in %lld s (attempt %lld)", comment: ""), remaining, attempt)
    }
}

// MARK: - Toolbar

/// An action of the window toolbar: an icon in the bar, its name in the tooltip, for
/// VoiceOver, and in the overflow menu of a narrow window.
struct ToolbarAction: View {
    let title: LocalizedStringKey
    let systemImage: String
    let action: () -> Void

    init(_ title: LocalizedStringKey, systemImage: String, action: @escaping () -> Void) {
        self.title = title
        self.systemImage = systemImage
        self.action = action
    }

    var body: some View {
        Button(action: action) {
            Label(title, systemImage: systemImage)
        }
        .help(title)
    }
}

// MARK: - Section column

/// A row of the section column.
struct SectionRow: View {
    @Environment(\.colorScheme) private var colorScheme

    let title: LocalizedStringKey
    let systemImage: String
    var badge: Int = 0
    var mentions: Int = 0
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: systemImage)
                    .frame(width: 18)
                Text(title)
                    .lineLimit(1)
                Spacer(minLength: 4)
                MentionBadge(count: mentions, isMarkOnly: true)
                UnreadCountBadge(count: badge)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 7)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(isSelected
                          ? (colorScheme == .dark ? Color.white.opacity(0.16) : Color.white.opacity(0.78))
                          : Color.clear)
                    .shadow(color: .black.opacity(isSelected ? 0.10 : 0), radius: 2, y: 1)
            )
            .contentShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
        }
        .buttonStyle(.plain)
        .fontWeight(isSelected ? .semibold : .regular)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

/// The banner of the server, whole and at its real size, laid straight on the window.
struct BannerPlaque: View {
    @Environment(\.colorScheme) private var colorScheme
    let banner: Data

    var body: some View {
        if let image = NSImage(data: banner) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .frame(width: 200, height: 32)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .padding(5)
                .background {
                    if let plaque = BannerInk.of(banner).plaque(on: colorScheme) {
                        RoundedRectangle(cornerRadius: 11, style: .continuous).fill(plaque)
                    }
                }
                .accessibilityLabel(Text("Server banner"))
        }
    }
}
#endif
