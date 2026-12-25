import SwiftUI

/// A page's main button (Watch, Resume): solid, in the text color, so it stands out in every room.
/// `.quiet` is for the buttons beside it.
struct RoomButtonStyle: ButtonStyle {
    var quiet = false

    func makeBody(configuration: Configuration) -> some View {
        Pill(configuration: configuration, quiet: quiet)
    }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let quiet: Bool
        @State private var hovering = false
        @Environment(\.isEnabled) private var isEnabled

        var body: some View {
            configuration.label
                .font(.body.weight(quiet ? .medium : .semibold))
                .lineLimit(1)
                .padding(.horizontal, quiet ? 14 : 20)
                .frame(height: 34)
                .foregroundStyle(quiet ? AnyShapeStyle(.primary) : AnyShapeStyle(Color(nsColor: .windowBackgroundColor)))
                .background(.primary.opacity(strength), in: Capsule())
                .outlined(Capsule())
                .contentShape(Capsule())
                .contentShape(.focusEffect, Capsule())
                .opacity(isEnabled ? 1 : 0.4)
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }

        private var strength: Double {
            if quiet { return configuration.isPressed ? 0.26 : (hovering ? 0.2 : 0.13) }
            return configuration.isPressed ? 0.75 : (hovering ? 0.88 : 1)
        }
    }
}

extension ButtonStyle where Self == RoomButtonStyle {
    static var room: RoomButtonStyle { RoomButtonStyle() }
    static var roomQuiet: RoomButtonStyle { RoomButtonStyle(quiet: true) }
}

/// Soft rounded tile that brightens on hover (category chips).
struct TileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        TileBody(configuration: configuration)
    }

    private struct TileBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.quaternary.opacity(configuration.isPressed ? 1 : (hovering ? 0.8 : 0.5)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .outlined(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}

/// Full-width list row with a hover highlight (channel rows in Favorites and Search).
struct RowButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        RowBody(configuration: configuration)
    }

    private struct RowBody: View {
        let configuration: ButtonStyleConfiguration
        @State private var hovering = false

        var body: some View {
            configuration.label
                .padding(.horizontal, 6)
                .padding(.vertical, 3)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color.primary.opacity(configuration.isPressed ? 0.1 : (hovering ? 0.05 : 0)),
                            in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
                .onHover { hovering = $0 }
                .animation(.easeOut(duration: 0.12), value: hovering)
        }
    }
}
