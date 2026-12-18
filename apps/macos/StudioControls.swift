import SwiftUI
import struct SwiftUIX.ActivityIndicator
import struct SwiftUIX.HoverReader
import struct SwiftUIX.SearchBar

struct StudioButtonStyle: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled

    func makeBody(configuration: Configuration) -> some View {
        HoverReader { hover in
            configuration.label
                .font(.system(size: 13, weight: .medium))
                .padding(.horizontal, 12)
                .frame(minHeight: primary ? 39 : 31)
                .foregroundStyle(primary ? Color.white : Color.studioInk)
                .background(primary ? Color.studioInk : Color.studioPanel)
                .overlay((primary ? Color.white : Color.studioOlive)
                    .opacity(configuration.isPressed ? 0.18 : hover.isHovering ? 0.075 : 0))
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.studioBorder))
                .contentShape(Rectangle())
                .opacity(enabled ? 1 : 0.46)
        }
    }
}

extension View {
    func studioSurface(radius: CGFloat = 18) -> some View {
        background(Color.studioPanel, in: RoundedRectangle(cornerRadius: radius))
            .overlay { RoundedRectangle(cornerRadius: radius).strokeBorder(Color.studioBorder).allowsHitTesting(false) }
            .shadow(color: Color.studioInk.opacity(0.035), radius: 7, y: 3)
    }
}

struct StudioProgress: View {
    var body: some View {
        ActivityIndicator().frame(width: 18, height: 18).accessibilityLabel("Loading")
    }
}

struct HistorySearch: View {
    @Binding var query: String

    var body: some View {
        SearchBar("Search prompts", text: $query)
            .frame(maxWidth: 210).frame(height: 28)
            .accessibilityLabel("Search loaded prompts")
    }
}

struct WorkspaceLink: View {
    let tab: Workspace
    let compact: Bool
    let shortcut: String
    @Binding var selection: Workspace

    private var selected: Bool { selection == tab }

    var body: some View {
        HoverReader { hover in
            Button { selection = tab } label: {
                row.background(selected ? Color.studioPanel : Color.white.opacity(hover.isHovering ? 0.53 : 0),
                               in: RoundedRectangle(cornerRadius: 11))
            }.buttonStyle(.plain).help(tab.rawValue + " (⌘" + shortcut + ")")
                .keyboardShortcut(KeyEquivalent(Character(shortcut)), modifiers: .command)
                .accessibilityLabel(tab.rawValue).accessibilityAddTraits(selected ? .isSelected : [])
        }
    }

    private var row: some View {
        HStack(spacing: 11) {
            Image(systemName: tab.symbol)
                .symbolVariant(selected ? .fill : .none)
                .font(.system(size: 16, weight: .medium))
                .frame(width: 20)
                .foregroundStyle(selected ? Color.studioOlive : Color.secondary)
            if !compact {
                Text(tab.rawValue).font(.system(size: 14, weight: selected ? .semibold : .medium))
                Spacer()
                Text("⌘" + shortcut).font(.system(size: 11)).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, compact ? 0 : 13)
        .frame(maxWidth: .infinity, minHeight: 41)
        .contentShape(Rectangle())
    }
}
