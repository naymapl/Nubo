import SwiftUI

enum Theme {
    /// Brand accent (matches the app icon's cloud gradient).
    static let accent = Color(red: 0.42, green: 0.45, blue: 0.98)
    static let accentGradient = LinearGradient(colors: [Color(red: 0.22, green: 0.74, blue: 0.97), Color(red: 0.66, green: 0.33, blue: 0.97)],
                                               startPoint: .topLeading, endPoint: .bottomTrailing)

    /// Avatar gradients for servers.
    static let palette: [(Color, Color)] = [
        (Color(red: 0.38, green: 0.65, blue: 0.98), Color(red: 0.31, green: 0.27, blue: 0.90)),  // blue
        (Color(red: 0.66, green: 0.55, blue: 0.98), Color(red: 0.49, green: 0.23, blue: 0.93)),  // violet
        (Color(red: 0.96, green: 0.45, blue: 0.71), Color(red: 0.86, green: 0.15, blue: 0.47)),  // pink
        (Color(red: 0.99, green: 0.57, blue: 0.24), Color(red: 0.92, green: 0.35, blue: 0.05)),  // orange
        (Color(red: 0.98, green: 0.80, blue: 0.08), Color(red: 0.85, green: 0.47, blue: 0.02)),  // amber
        (Color(red: 0.20, green: 0.83, blue: 0.60), Color(red: 0.02, green: 0.59, blue: 0.41)),  // green
        (Color(red: 0.13, green: 0.83, blue: 0.93), Color(red: 0.03, green: 0.57, blue: 0.70)),  // cyan
        (Color(red: 0.58, green: 0.64, blue: 0.72), Color(red: 0.28, green: 0.33, blue: 0.41)),  // slate
        // Added later; appended so existing servers keep their colors.
        (Color(red: 0.98, green: 0.45, blue: 0.45), Color(red: 0.84, green: 0.16, blue: 0.20)),  // red
        (Color(red: 0.72, green: 0.90, blue: 0.30), Color(red: 0.38, green: 0.64, blue: 0.08)),  // lime
        (Color(red: 0.18, green: 0.80, blue: 0.75), Color(red: 0.05, green: 0.52, blue: 0.52)),  // teal
        (Color(red: 0.51, green: 0.55, blue: 0.98), Color(red: 0.26, green: 0.22, blue: 0.70)),  // indigo
        (Color(red: 0.91, green: 0.47, blue: 0.95), Color(red: 0.66, green: 0.13, blue: 0.70)),  // fuchsia
        (Color(red: 0.84, green: 0.66, blue: 0.48), Color(red: 0.55, green: 0.37, blue: 0.20)),  // brown
        (Color(red: 0.45, green: 0.45, blue: 0.47), Color(red: 0.17, green: 0.17, blue: 0.19)),  // graphite
    ]

    static func gradient(_ index: Int) -> LinearGradient {
        let p = palette[((index % palette.count) + palette.count) % palette.count]
        return LinearGradient(colors: [p.0, p.1], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// Rounded-square avatar with initials and a small protocol badge.
struct ServerAvatar: View {
    let server: Server
    var size: CGFloat = 40
    var showBadge = true
    /// System Settings–style icon: one solid hue with a soft top highlight.
    var settingsStyle = false

    var body: some View {
        if settingsStyle { settingsIcon } else { classic }
    }

    private var settingsIcon: some View {
        let base = Theme.palette[server.colorIndex].1
        let shape = RoundedRectangle(cornerRadius: size * 0.235, style: .continuous)
        return shape
            .fill(base)
            .overlay(shape.fill(LinearGradient(colors: [.white.opacity(0.24), .white.opacity(0.0)],
                                               startPoint: .top, endPoint: .bottom)))
            .overlay(shape.strokeBorder(.black.opacity(0.08), lineWidth: 0.5))
            .overlay(
                Group {
                    if server.fromSSHConfig {
                        Image(systemName: "terminal.fill").font(.system(size: size * 0.44, weight: .semibold))
                    } else {
                        Text(server.initials.isEmpty ? "?" : server.initials)
                            .font(.system(size: size * 0.36, weight: .semibold))
                            .tracking(-0.2)
                    }
                }
                .foregroundStyle(.white)
                .shadow(color: .black.opacity(0.12), radius: 0.5, y: 0.5)
            )
            .frame(width: size, height: size)
            .shadow(color: .black.opacity(0.10), radius: 1, y: 0.5)
    }

    private var classic: some View {
        ZStack(alignment: .bottomTrailing) {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(Theme.gradient(server.colorIndex))
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .strokeBorder(.white.opacity(0.18), lineWidth: 1)
                )
                .overlay(
                    Group {
                        if server.fromSSHConfig {
                            Image(systemName: "terminal.fill").font(.system(size: size * 0.4, weight: .semibold))
                        } else {
                            Text(server.initials.isEmpty ? "?" : server.initials)
                                .font(.system(size: size * 0.38, weight: .bold, design: .rounded))
                        }
                    }
                    .foregroundStyle(.white)
                )
                .frame(width: size, height: size)
                .shadow(color: .black.opacity(0.15), radius: size * 0.06, y: size * 0.03)
            if showBadge && size >= 28 {
                Text(server.proto.shortTitle)
                    .font(.system(size: max(7, size * 0.17), weight: .heavy, design: .rounded))
                    .padding(.horizontal, size * 0.06)
                    .padding(.vertical, size * 0.02)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .foregroundStyle(.white)
                    .offset(x: size * 0.12, y: size * 0.08)
            }
        }
    }
}

/// Borderless icon button with a hover highlight.
struct IconButton: View {
    let systemImage: String
    let help: String
    var disabled = false
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            Image(systemName: systemImage)
                .font(.system(size: 12, weight: .semibold))
                .frame(width: 24, height: 22)
                .background(RoundedRectangle(cornerRadius: 6).fill(hover && !disabled ? Color.primary.opacity(0.08) : .clear))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(disabled ? Color.secondary.opacity(0.4) : Color.secondary)
        .disabled(disabled)
        .help(help)
        .onHover { hover = $0 }
    }
}
