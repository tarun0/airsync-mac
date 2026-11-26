// MULTI-DEVICE: with 2+ phones the main content splits into one section per phone (its own phone, notifications, apps).
// 2 -> side by side (stacked when narrow), 3 -> 3 across (2+1 when narrow), 4 -> 2x2. Sections scroll internally.
import SwiftUI

struct SidebarOpenKey: EnvironmentKey { static let defaultValue = false }
extension EnvironmentValues { var sidebarOpen: Bool { get { self[SidebarOpenKey.self] } set { self[SidebarOpenKey.self] = newValue } } }

// MARK: - Layout

struct DeviceSectionsGrid<Content: View>: View {
    let entries: [ConnectedDevices.Entry]
    let content: (ConnectedDevices.Entry) -> Content

    private let minW: CGFloat = 300, minH: CGFloat = 380, gap: CGFloat = 10

    var body: some View {
        GeometryReader { geo in
            let list = Array(entries.prefix(4))
            let fitD = ((geo.size.width - gap) / (minW + gap)).rounded(.down) // MULTI-DEVICE: Int(NaN/inf) and cols==0 (no entries) trapped
            let fit = max(1, fitD.isFinite ? Int(min(fitD, 8)) : 1)
            let cols = max(1, min(fit, list.count == 4 ? 2 : list.count)) // MULTI-DEVICE: never 0 (division by zero when entries is empty mid-update)
            let rows = (list.count + cols - 1) / cols
            let w = (geo.size.width - gap * CGFloat(cols + 1)) / CGFloat(cols)
            let hRaw = (geo.size.height - gap * CGFloat(rows + 1)) / CGFloat(rows)
            let h = max(minH, hRaw.isFinite ? hRaw : minH)
            let wOK = max(0, w.isFinite ? w : minW)
            ScrollView(.vertical) {
                VStack(spacing: gap) {
                    ForEach(0..<rows, id: \.self) { r in
                        HStack(alignment: .top, spacing: gap) {
                            ForEach(list[(r * cols)..<min(list.count, (r + 1) * cols)]) { e in
                                content(e).frame(width: wOK, height: h)
                            }
                        }
                    }
                }
                .padding(gap)
            }
        }
        .onAppear { MultiDeviceADB.refresh() }
    }
}

// MARK: - Shared pieces

private func startMirror(_ e: ConnectedDevices.Entry) {
    guard let ip = WebSocketServer.shared.ipAddress(forDevice: e.id) else { return }
    let port = e.adbAddress.flatMap { UInt16($0.split(separator: ":").last ?? "") } ?? AppState.shared.adbPort
    ADBConnector.startScrcpy(ip: ip, port: port, deviceName: e.name, serial: e.adbAddress) // MULTI-DEVICE
}

private struct MiniPhone: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var data: DeviceData
    @State private var showing = false
    var body: some View {
        phone
            .contentShape(Rectangle())
            .onTapGesture { showing.toggle() }
            .popover(isPresented: $showing, arrowEdge: .bottom) {
                // primary: the original single-device connection popover; secondary: same info from the device store
                if entry.isPrimary { ConnectionPillPopover().padding() } else { SecondaryDevicePopover(entry: entry, data: data) }
            }
    }
    private var phone: some View {
        ZStack(alignment: .bottom) {
            if let b = data.wallpaper, let d = Data(base64Encoded: b.stripBase64Prefix()), let img = NSImage(data: d) {
                Image(nsImage: img).resizable().scaledToFill()
            } else {
                Color.secondary.opacity(0.2)
            }
            LinearGradient(colors: [.black.opacity(0.05), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
            if let s = data.status {
                VStack(spacing: 2) {
                    Image(systemName: s.battery.isCharging ? "battery.100.bolt" : "battery.50")
                    Text("\(s.battery.level)%").font(.caption2.bold())
                    if let m = s.music, m.isPlaying { Image(systemName: "music.note").font(.caption2) }
                }
                .foregroundStyle(.white).padding(.bottom, 6)
            }
        }
        .frame(width: 54, height: 112)
        .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).stroke(Color.white.opacity(0.15), lineWidth: 1.5))
    }
}

private struct SecondaryDevicePopover: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var data: DeviceData
    @ObservedObject var quickShare = QuickShareManager.shared
    var body: some View {
        let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id)
        VStack(alignment: .leading, spacing: 12) {
            ConnectionInfoText(label: "Device", icon: "iphone.gen3", text: entry.model.map { "\(entry.name) (\($0))" } ?? entry.name)
            ConnectionInfoText(label: "IP Address", icon: "wifi", text: ip ?? "N/A")
            if let s = data.status {
                ConnectionInfoText(label: "Battery", icon: s.battery.isCharging ? "battery.100.bolt" : "battery.50",
                                   text: "\(s.battery.level)%" + (s.battery.isCharging ? " (charging)" : ""))
                if let m = s.music, m.isPlaying { ConnectionInfoText(label: "Playing", icon: "music.note", text: m.title) }
            }
            ConnectionInfoText(label: "ADB", icon: "cable.connector", text: entry.adbConnected ? (entry.adbAddress ?? "connected") : "off")
            Toggle("Clipboard sync", isOn: Binding(get: { entry.clipboardEnabled }, set: { ConnectedDevices.shared.setClipboard(entry.id, enabled: $0) }))
                .toggleStyle(.switch).controlSize(.small)
            Toggle("QuickShare (this Mac)", isOn: $quickShare.isEnabled).toggleStyle(.switch).controlSize(.small) // MULTI-DEVICE: Mac-global receiver
            HStack {
                if entry.adbConnected { Button("Mirror") { startMirror(entry) } }
                else if let ip { Button("Connect ADB") { MultiDeviceADB.connect(id: entry.id, name: entry.name, ip: ip, isPrimary: false) } }
                Button("Make primary") { WebSocketServer.shared.makePrimary(deviceId: entry.id) }
                Button("Disconnect", role: .destructive) { WebSocketServer.shared.disconnectSecondary(deviceId: entry.id) }
            }.buttonStyle(.link)
        }
        .padding().frame(width: 300)
    }
}

/// Same Mirror / Desktop split-menu pills as the sidebar bottom bar, per device.
private struct DeviceMirrorPills: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var appState = AppState.shared
    @State private var showingPlus = false

    private var native: Bool { true } // native mirror: one independent session (own port/scid) per phone
    private var inlineHere: Bool { appState.inlineMirrorDevices.contains(entry.id) }

    /// Start a native session for this phone only (other phones' sessions keep running).
    private func startNative(_ set: @escaping () -> Void) {
        appState.mirrorSerials[entry.id] = entry.adbAddress // MULTI-DEVICE: primary too; nil would fall back to the global adb target (whichever phone that points at)
        NSLog("[MultiDevice] mirror start key=%@ name=%@ primary=%d adbAddress=%@", entry.id, entry.name, entry.isPrimary ? 1 : 0, entry.adbAddress ?? "nil") // MULTI-DEVICE
        if let a = entry.adbAddress { ConnectedDevices.shared.setADB(entry.id, address: a, connected: true) } // mirror started => adb works
        set()
    }
    private func scrcpy(desktop: Bool = false) {
        guard let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id) else { return }
        let port = entry.adbAddress.flatMap { UInt16($0.split(separator: ":").last ?? "") } ?? appState.adbPort
        ADBConnector.startScrcpy(ip: ip, port: port, deviceName: entry.name, desktop: desktop, serial: entry.adbAddress) // MULTI-DEVICE
    }
    private func desktop(native useNative: Bool) {
        guard appState.isPlus && appState.licenseCheck else { showingPlus = true; return }
        if useNative { // desktop mode is still one global session
            appState.nativeMirrorDeviceId = entry.id; appState.nativeMirrorSerial = entry.isPrimary ? nil : entry.adbAddress
            appState.isNativeDesktopMirroring = true } else { scrcpy(desktop: true) }
    }

    var body: some View {
        HStack(spacing: 8) {
            Menu {
                Button("scrcpy Mirror") { scrcpy() }
                if native { Button("Android Mirror") { startNative { appState.setNativeWindow(entry.id, true) } } }
                Button(inlineHere ? "Stop Mirroring Here" : "Mirror Here") {
                    if inlineHere { appState.setInline(entry.id, false) } else { startNative { appState.setInline(entry.id, true) } }
                }
            } label: {
                if inlineHere { Label("Close", systemImage: "xmark.circle") } else { Label("Mirror", systemImage: "apps.iphone") }
            } primaryAction: {
                if inlineHere { appState.setInline(entry.id, false) }
                else if native && appState.useNativeMirroringByDefault { startNative { appState.setNativeWindow(entry.id, true) } } else { scrcpy() }
            }
            .menuStyle(.button).glassButtonIfAvailable()

            Menu {
                Button("scrcpy Desktop") { desktop(native: false) }
                Button("Native Desktop") { desktop(native: true) }
            } label: { Label("Desktop", systemImage: "desktopcomputer") } primaryAction: {
                desktop(native: native && appState.useNativeDesktopMirroringByDefault)
            }
            .menuStyle(.button).glassButtonIfAvailable()
            .popover(isPresented: $showingPlus, arrowEdge: .top) { PlusFeaturePopover(message: "Desktop Mode is an AirSync+ feature") }
        }
        .controlSize(.regular)
    }
}

private struct SectionHeader: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var data: DeviceData
    var trailing: AnyView = AnyView(EmptyView())
    @Environment(\.sidebarOpen) private var sidebarOpen

    var body: some View {
        if sidebarOpen { // sidebar cards already show phone/badges/ADB/pills: title only
            HStack { Text(entry.name).font(.headline).lineLimit(1); Spacer(minLength: 0); trailing }
        } else { full }
    }

    private var full: some View {
        HStack(spacing: 10) {
            MiniPhone(entry: entry, data: data)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.name).font(.headline).lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.isPrimary ? "Primary" : "Secondary")
                        .font(.caption2).padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(entry.isPrimary ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.2)))
                    Text(entry.adbConnected ? "ADB: connected" : "ADB: off")
                        .font(.caption2).foregroundStyle(entry.adbConnected ? .green : .secondary)
                }
                HStack(spacing: 8) {
                    if !entry.adbConnected, let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id) {
                        Button("Connect ADB") { MultiDeviceADB.connect(id: entry.id, name: entry.name, ip: ip, isPrimary: entry.isPrimary) }
                    }
                    if !entry.isPrimary { Button("Make primary") { WebSocketServer.shared.makePrimary(deviceId: entry.id) } }
                }
                .font(.caption).buttonStyle(.link)
                if entry.adbConnected { DeviceMirrorPills(entry: entry) }
            }
            Spacer(minLength: 0)
            trailing
        }
    }
}

private struct SectionFrame<Content: View>: View {
    @ViewBuilder let content: Content
    var body: some View {
        VStack(spacing: 6) { content }
            .padding(10)
            .glassBoxIfAvailable(radius: 18)
    }
}

// MARK: - Notifications

struct DeviceNotificationSections: View {
    @ObservedObject var connected = ConnectedDevices.shared
    var body: some View {
        DeviceSectionsGrid(entries: connected.list) { NotificationSection(entry: $0) }
    }
}

private struct NotificationSection: View {
    let entry: ConnectedDevices.Entry
    var body: some View { NotificationSectionBody(entry: entry, data: DeviceStore.shared.data(for: entry.id)) }
}

private struct NotificationSectionBody: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var data: DeviceData
    @ObservedObject var appState = AppState.shared
    private var inlineHere: Bool { appState.inlineMirrorDevices.contains(entry.id) }

    var body: some View {
        SectionFrame {
            SectionHeader(entry: entry, data: data, trailing: AnyView(
                Button { clear() } label: { Label("Clear", systemImage: "wind") }
                    .buttonStyle(.borderless).labelStyle(.iconOnly).help("Clear this device's notifications")
                    .disabled(data.notifications.isEmpty)
            ))
            Divider()
            if inlineHere {
                SidebarMirrorView(deviceKey: entry.id).clipShape(RoundedRectangle(cornerRadius: 12))
            } else if data.notifications.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "bell.slash").font(.title2).foregroundStyle(.secondary)
                    Text("No notifications").foregroundStyle(.secondary)
                }.frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                List(Array(data.notifications.prefix(30))) { n in
                    NotificationCardView(notification: n, deleteNotification: { delete(n) }, hideNotification: { hide(n) })
                        .environment(\.deviceTarget, entry.isPrimary ? nil : entry.id)
                        .applyGlassViewIfAvailable()
                        .onTapGesture { tap(n) }
                }
                .scrollContentBackground(.hidden).background(.clear).listStyle(.sidebar)
            }
        }
    }

    private func delete(_ n: Notification) {
        if entry.isPrimary { AppState.shared.removeNotification(n); return }
        DeviceStore.shared.removeNotification(nid: n.nid, from: entry.id)
        if AppState.shared.dismissNotif { WebSocketServer.shared.dismissNotification(id: n.nid, device: entry.id) }
    }
    private func hide(_ n: Notification) {
        if entry.isPrimary { AppState.shared.hideNotification(n) } else { DeviceStore.shared.removeNotification(nid: n.nid, from: entry.id) }
    }
    private func clear() {
        if entry.isPrimary { AppState.shared.clearNotifications() } else { withAnimation { data.notifications.removeAll() } }
    }
    private func tap(_ n: Notification) {
        if entry.isPrimary { AppState.shared.handleNotificationTap(n); return }
        if !MacAppLaunchManager.open(package: n.package), entry.adbConnected, !n.package.isEmpty,
           let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id),
           let port = entry.adbAddress.flatMap({ UInt16($0.split(separator: ":").last ?? "") }) {
            ADBConnector.startScrcpy(ip: ip, port: port, deviceName: entry.name, package: n.package, serial: entry.adbAddress) // MULTI-DEVICE
        }
    }
}

// MARK: - Apps

struct DeviceAppSections: View {
    @ObservedObject var connected = ConnectedDevices.shared
    @State private var search = ""
    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundColor(.secondary)
                TextField("Search Apps", text: $search).textFieldStyle(.plain)
                if !search.isEmpty { Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }.buttonStyle(.plain) }
            }
            .padding(.horizontal, 12).padding(.vertical, 8).glassBoxIfAvailable(radius: 16)
            .padding([.horizontal, .top], 10)
            DeviceSectionsGrid(entries: connected.list) { AppSection(entry: $0, search: search) }
        }
    }
}

private struct AppSection: View {
    let entry: ConnectedDevices.Entry
    let search: String
    var body: some View { AppSectionBody(entry: entry, search: search, data: DeviceStore.shared.data(for: entry.id)) }
}

private struct AppSectionBody: View {
    let entry: ConnectedDevices.Entry
    let search: String
    @ObservedObject var data: DeviceData
    @State private var launching: String?

    private var apps: [AndroidApp] {
        let q = search.trimmingCharacters(in: .whitespacesAndNewlines)
        return data.apps.values.filter { q.isEmpty || $0.name.localizedCaseInsensitiveContains(q) }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    var body: some View {
        SectionFrame {
            SectionHeader(entry: entry, data: data)
            Divider()
            if data.apps.isEmpty {
                Text("No apps synced yet").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 64), spacing: 8)], spacing: 8) {
                        ForEach(apps, id: \.packageName) { app in
                            VStack(spacing: 4) {
                                if let p = app.iconUrl, let img = Image(filePath: p) {
                                    img.resizable().aspectRatio(contentMode: .fit).frame(width: 40, height: 40).cornerRadius(8)
                                } else {
                                    Image(systemName: "app.badge").resizable().aspectRatio(contentMode: .fit)
                                        .frame(width: 40, height: 40).foregroundColor(.gray)
                                }
                                Text(app.name).font(.caption2).lineLimit(1)
                            }
                            .padding(6).frame(maxWidth: .infinity)
                            .opacity(launching == app.packageName ? 0.4 : 1)
                            .overlay(alignment: .topTrailing) { if !app.listening { Image(systemName: "bell.slash").font(.system(size: 9)) } }
                            .contentShape(Rectangle())
                            .onTapGesture { launch(app) }
                            .contextMenu {
                                Button {
                                    WebSocketServer.shared.toggleNotification(for: app.packageName, to: !app.listening, device: entry.id)
                                } label: {
                                    Label(app.listening ? "Mute app" : "Unmute app", systemImage: app.listening ? "bell.slash" : "bell.and.waves.left.and.right")
                                }
                            }
                        }
                    }
                    .padding(4)
                }
            }
        }
    }

    private func launch(_ app: AndroidApp) {
        guard entry.adbConnected, let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id) else { return }
        let port = entry.adbAddress.flatMap { UInt16($0.split(separator: ":").last ?? "") } ?? AppState.shared.adbPort
        launching = app.packageName
        if entry.isPrimary { AppState.shared.trackAppUse(app) }
        ADBConnector.startScrcpy(ip: ip, port: port, deviceName: entry.name, package: app.packageName, serial: entry.adbAddress) // MULTI-DEVICE
        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { if launching == app.packageName { launching = nil } }
    }
}

// MARK: - Sidebar switcher (replaces the single phone pane when 2+ phones are connected)

struct DeviceSwitcherList: View {
    @ObservedObject var connected = ConnectedDevices.shared
    var body: some View {
        ScrollView {
            VStack(spacing: 8) {
                ForEach(connected.list) { e in
                    DeviceSwitcherRow(entry: e, data: DeviceStore.shared.data(for: e.id))
                }
            }.padding(.horizontal, 10)
        }
    }
}

private struct DeviceSwitcherRow: View {
    let entry: ConnectedDevices.Entry
    @ObservedObject var data: DeviceData
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
        HStack(spacing: 10) {
            MiniPhone(entry: entry, data: data).scaleEffect(0.7).frame(width: 40, height: 80)
            VStack(alignment: .leading, spacing: 3) {
                Text(entry.name).font(.subheadline).lineLimit(1)
                HStack(spacing: 6) {
                    Text(entry.isPrimary ? "Primary" : "Secondary").font(.caption2).foregroundStyle(.secondary)
                    Text(entry.adbConnected ? "ADB: connected" : "ADB: off")
                        .font(.caption2).foregroundStyle(entry.adbConnected ? .green : .secondary)
                }
                HStack(spacing: 8) {
                    if !entry.adbConnected, let ip = WebSocketServer.shared.ipAddress(forDevice: entry.id) {
                        Button("Connect ADB") { MultiDeviceADB.connect(id: entry.id, name: entry.name, ip: ip, isPrimary: entry.isPrimary) }
                    }
                    if !entry.isPrimary { Button("Make primary") { WebSocketServer.shared.makePrimary(deviceId: entry.id) } }
                }.buttonStyle(.link).font(.caption)
            }
            Spacer(minLength: 0)
        }
        if entry.adbConnected { DeviceMirrorPills(entry: entry).controlSize(.small) }
        }
        .padding(8).glassBoxIfAvailable(radius: 14)
    }
}

// MARK: - Settings: one place for per-device options

struct DevicesSettingsSection: View {
    @ObservedObject var connected = ConnectedDevices.shared
    @ObservedObject var appState = AppState.shared
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(connected.list) { d in
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Label(d.name, systemImage: "iphone")
                        Text(d.isPrimary ? "Primary" : "Secondary")
                            .font(.caption2).padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Capsule().fill(d.isPrimary ? Color.accentColor.opacity(0.25) : Color.secondary.opacity(0.2)))
                        Spacer()
                        Text(d.adbConnected ? "ADB: connected" : "ADB: off")
                            .font(.caption2).foregroundStyle(d.adbConnected ? .green : .secondary)
                    }
                    HStack {
                        Toggle("Clipboard sync", isOn: Binding(get: { d.clipboardEnabled }, set: { connected.setClipboard(d.id, enabled: $0) }))
                            .toggleStyle(.switch).controlSize(.small)
                        Spacer()
                        if !d.adbConnected, let ip = WebSocketServer.shared.ipAddress(forDevice: d.id) {
                            Button("Connect ADB") { MultiDeviceADB.connect(id: d.id, name: d.name, ip: ip, isPrimary: d.isPrimary) }
                        }
                        if !d.isPrimary {
                            Button("Make primary") { WebSocketServer.shared.makePrimary(deviceId: d.id) }
                            Button("Disconnect", role: .destructive) { WebSocketServer.shared.disconnectSecondary(deviceId: d.id) }
                        }
                    }
                    .buttonStyle(.link)
                }
                if d.id != connected.list.last?.id { Divider() }
            }
        }
        .padding().glassBoxIfAvailable(radius: 18)
        .onAppear { MultiDeviceADB.refresh() }
    }
}
