import SwiftUI

@main
struct NuomiADBApp: App {
    @StateObject private var client = ADBClient()
    var body: some Scene {
        WindowGroup {
            HomeView()
                .environmentObject(client)
        }
    }
}

struct HomeView: View {
    @EnvironmentObject var client: ADBClient
    @FocusState private var focusedField: String?

    var body: some View {
        NavigationStack {
            ZStack {
                GlassBackground()
                ScrollView {
                    VStack(alignment: .leading, spacing: 20) {
                        header
                        connectionCard
                        entries
                        Text("不用输 IP：车机开 ADB、和手机连同一个 Wi-Fi（或手机热点），点「自动搜索车机」。首次连接时在车机上点「允许」。")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 4)
                    }
                    .padding(20)
                }
            }
            .navigationBarHidden(true)
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("ADB 调试助手")
                .font(.largeTitle.weight(.bold))
            Text("连接车机，装应用、传图片、传文件")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .padding(.top, 12)
    }

    private var connectionCard: some View {
        GlassCard {
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 10) {
                    Circle()
                        .fill(client.connected ? Color.green : Color.gray.opacity(0.5))
                        .frame(width: 11, height: 11)
                        .shadow(color: client.connected ? .green.opacity(0.6) : .clear, radius: 5)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(client.connected
                             ? (client.deviceName.isEmpty ? "已连接车机" : client.deviceName)
                             : "未连接")
                            .font(.headline)
                        Text(client.connected ? client.addressText : client.statusText)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer()
                    if client.connecting { ProgressView() }
                }

                if !client.connected {
                    HStack(spacing: 10) {
                        TextField("车机 IP，如 192.168.43.1", text: $client.host)
                            .keyboardType(.decimalPad)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focusedField, equals: "host")
                            .padding(12)
                            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                        TextField("端口", text: $client.portText)
                            .keyboardType(.numberPad)
                            .focused($focusedField, equals: "port")
                            .frame(width: 76)
                            .padding(12)
                            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    }
                    if !client.recentHosts.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(client.recentHosts, id: \.self) { ip in
                                    Button(ip) { client.host = ip }
                                        .font(.caption)
                                        .padding(.horizontal, 10).padding(.vertical, 6)
                                        .background(.white.opacity(0.6), in: Capsule())
                                        .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
                    Button {
                        focusedField = nil
                        if client.scanning {
                            client.cancelScan()
                        } else {
                            Task { await client.scanLAN() }
                        }
                    } label: {
                        HStack(spacing: 8) {
                            if client.scanning {
                                ProgressView()
                            } else {
                                Image(systemName: "magnifyingglass")
                            }
                            Text(client.scanning
                                 ? "停止搜索（已搜 \(client.scanDone)/\(client.scanTotal)）"
                                 : "自动搜索车机")
                                .font(.headline)
                        }
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                        .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                        .foregroundStyle(.primary)
                    }
                    .disabled(client.connecting)

                    if client.scanning && client.scanTotal > 0 {
                        ProgressView(value: Double(client.scanDone),
                                     total: Double(max(client.scanTotal, 1)))
                    }

                    ForEach(client.scanResults, id: \.self) { ip in
                        Button {
                            focusedField = nil
                            client.host = ip
                            Task { await client.connect() }
                        } label: {
                            HStack(spacing: 10) {
                                Image(systemName: "wifi")
                                    .foregroundStyle(.green)
                                Text("\(ip):\(client.portText)")
                                    .font(.headline)
                                Spacer()
                                Text("点这里连接")
                                    .font(.subheadline)
                                    .foregroundStyle(.blue)
                            }
                            .padding(12)
                            .background(.white.opacity(0.65), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                            .foregroundStyle(.primary)
                        }
                        .disabled(client.connecting)
                    }

                    if !client.scanMessage.isEmpty {
                        Text(client.scanMessage)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    Button {
                        focusedField = nil
                        Task { await client.connect() }
                    } label: {
                        Text(client.connecting ? "连接中…" : "连接车机")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .disabled(client.connecting)
                } else {
                    if !client.deviceInfo.isEmpty {
                        VStack(spacing: 6) {
                            ForEach(client.deviceInfo, id: \.0) { item in
                                HStack {
                                    Text(item.0).foregroundStyle(.secondary)
                                    Spacer()
                                    Text(item.1).fontWeight(.medium)
                                }
                                .font(.subheadline)
                            }
                        }
                    }
                    Button(role: .destructive) {
                        client.disconnect()
                    } label: {
                        Text("断开连接")
                            .font(.headline)
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(.white.opacity(0.55), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    }
                }
            }
            .padding(18)
        }
    }

    private var entries: some View {
        LazyVGrid(columns: [GridItem(.flexible(), spacing: 14), GridItem(.flexible(), spacing: 14)],
                  spacing: 14) {
            NavigationLink {
                InstallView()
            } label: {
                EntryCard(title: "装 App", subtitle: "选 APK 一键装到车机",
                          systemImage: "arrow.down.app.fill",
                          colors: [.blue, .cyan], enabled: client.connected)
            }
            .disabled(!client.connected)

            NavigationLink {
                PhotosUploadView()
            } label: {
                EntryCard(title: "传图片", subtitle: "相册多选传到车机相册",
                          systemImage: "photo.on.rectangle.angled",
                          colors: [.purple, .pink], enabled: client.connected)
            }
            .disabled(!client.connected)

            NavigationLink {
                FilesView()
            } label: {
                EntryCard(title: "文件传输", subtitle: "上传、下载车机文件",
                          systemImage: "folder.fill",
                          colors: [.orange, .yellow], enabled: client.connected)
            }
            .disabled(!client.connected)

            NavigationLink {
                ShellView()
            } label: {
                EntryCard(title: "Shell", subtitle: "命令、截图、日志",
                          systemImage: "terminal.fill",
                          colors: [.teal, .green], enabled: client.connected)
            }
            .disabled(!client.connected)
        }
        .buttonStyle(.plain)
    }
}
