import SwiftUI

/// Liquid-glass look: soft gradient backdrop with blurred colour blobs,
/// frosted translucent cards with a highlight stroke and gentle shadow.
struct GlassBackground: View {
    var body: some View {
        ZStack {
            LinearGradient(colors: [Color(red: 0.93, green: 0.96, blue: 1.0),
                                    Color(red: 0.97, green: 0.95, blue: 1.0),
                                    Color(red: 0.92, green: 0.98, blue: 0.97)],
                           startPoint: .topLeading, endPoint: .bottomTrailing)
            Circle().fill(Color.blue.opacity(0.22))
                .frame(width: 320, height: 320).blur(radius: 70)
                .offset(x: -130, y: -260)
            Circle().fill(Color.purple.opacity(0.18))
                .frame(width: 300, height: 300).blur(radius: 80)
                .offset(x: 150, y: -120)
            Circle().fill(Color.teal.opacity(0.20))
                .frame(width: 340, height: 340).blur(radius: 90)
                .offset(x: 90, y: 300)
        }
        .ignoresSafeArea()
    }
}

struct GlassCard<Content: View>: View {
    var cornerRadius: CGFloat = 28
    @ViewBuilder var content: Content
    var body: some View {
        content
            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                    .stroke(LinearGradient(colors: [.white.opacity(0.9), .white.opacity(0.25)],
                                           startPoint: .topLeading, endPoint: .bottomTrailing),
                            lineWidth: 1)
            )
            .shadow(color: Color.blue.opacity(0.12), radius: 20, x: 0, y: 10)
    }
}

/// A small round liquid-glass button used in the bottom bar.
struct GlassBarButton: View {
    var title: String
    var systemImage: String
    var active: Bool = false
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            VStack(spacing: 3) {
                Image(systemName: systemImage)
                    .font(.system(size: 20, weight: .semibold))
                Text(title)
                    .font(.caption2.weight(.medium))
            }
            .foregroundStyle(active ? Color.white : Color.primary)
            .frame(width: 74, height: 54)
            .background {
                if active {
                    Capsule().fill(LinearGradient(colors: [.blue, .cyan],
                                                  startPoint: .leading, endPoint: .trailing))
                } else {
                    Capsule().fill(.ultraThinMaterial)
                }
            }
            .overlay(Capsule().stroke(Color.white.opacity(0.7), lineWidth: 1))
            .shadow(color: Color.blue.opacity(active ? 0.30 : 0.10), radius: 10, x: 0, y: 5)
        }
        .buttonStyle(.plain)
    }
}
