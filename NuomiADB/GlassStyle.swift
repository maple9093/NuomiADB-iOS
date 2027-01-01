import SwiftUI

/// Apple-style light liquid-glass look: soft gradient backdrop, frosted
/// translucent cards with highlight stroke and gentle shadow.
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
    var cornerRadius: CGFloat = 26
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
            .shadow(color: Color.blue.opacity(0.10), radius: 18, x: 0, y: 8)
    }
}

struct EntryCard: View {
    var title: String
    var subtitle: String
    var systemImage: String
    var colors: [Color]
    var enabled: Bool

    var body: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 12) {
                ZStack {
                    Circle()
                        .fill(LinearGradient(colors: colors, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .frame(width: 52, height: 52)
                        .shadow(color: colors.first?.opacity(0.35) ?? .clear, radius: 10, x: 0, y: 5)
                    Image(systemName: systemImage)
                        .font(.system(size: 23, weight: .semibold))
                        .foregroundStyle(.white)
                }
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.title3.weight(.semibold)).foregroundStyle(.primary)
                    Text(subtitle).font(.subheadline).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(18)
        }
        .opacity(enabled ? 1 : 0.45)
    }
}

struct PrimaryButtonStyle: ButtonStyle {
    var colors: [Color] = [Color.blue, Color.cyan]
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.headline)
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 14)
            .background(LinearGradient(colors: colors, startPoint: .leading, endPoint: .trailing),
                        in: RoundedRectangle(cornerRadius: 18, style: .continuous))
            .shadow(color: colors.first?.opacity(0.35) ?? .clear, radius: 12, x: 0, y: 6)
            .scaleEffect(configuration.isPressed ? 0.98 : 1)
            .opacity(configuration.isPressed ? 0.9 : 1)
    }
}

struct TransferProgressView: View {
    @ObservedObject var client: ADBClient
    var body: some View {
        if client.transferring || client.transferProgress > 0 {
            GlassCard(cornerRadius: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    Text(client.transferLabel).font(.subheadline).foregroundStyle(.secondary)
                    ProgressView(value: client.transferProgress)
                        .tint(.blue)
                    Text("\(Int(client.transferProgress * 100))%")
                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                }
                .padding(14)
            }
        }
    }
}
