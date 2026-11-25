import AppKit
import AVFoundation
import Combine
import CoreLocation
import SwiftUI

private enum Paths {
    static let home = FileManager.default.homeDirectoryForCurrentUser
    static let label = "com.local.tahoe-time-wallpaper"
    static let domain = "gui/\(getuid())"
    static let runtime = home.appendingPathComponent("Library/Application Support/wallpaper-rotator/tahoe-time-wallpaper.zsh")
    static let agent = home.appendingPathComponent("Library/LaunchAgents/\(label).plist")
    static let state = home.appendingPathComponent(".local/state/wallpaper-rotator")
    static let schedule = state.appendingPathComponent("tahoe-schedule.env")
    static let location = state.appendingPathComponent("location.env")
    static let store = home.appendingPathComponent("Library/Application Support/com.apple.wallpaper/Store/Index.plist")
    static let thumbnails = home.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/thumbnails")
    static let videos = home.appendingPathComponent("Library/Application Support/com.apple.wallpaper/aerials/videos")
}

// Keep in sync with the TAHOE_* asset IDs in tahoe-time-wallpaper.zsh.
private struct Period: Identifiable, Equatable {
    static func == (lhs: Period, rhs: Period) -> Bool { lhs.id == rhs.id }

    let id: String
    let title: String
    let symbol: String
    let tint: Color
    let scheduleKey: String
    let asset: String
    static let all = [
        Period(id: "morning", title: "清晨", symbol: "sunrise.fill", tint: .orange, scheduleKey: "MORNING_START", asset: "B2FC91ED-6891-4DEB-85A1-268B2B4160B6"),
        Period(id: "day", title: "白天", symbol: "sun.max.fill", tint: .yellow, scheduleKey: "DAY_START", asset: "4C108785-A7BA-422E-9C79-B0129F1D5550"),
        Period(id: "evening", title: "黄昏", symbol: "sunset.fill", tint: .pink, scheduleKey: "EVENING_START", asset: "52ACB9B8-75FC-4516-BC60-4550CFF3B661"),
        Period(id: "night", title: "夜晚", symbol: "moon.stars.fill", tint: .indigo, scheduleKey: "NIGHT_START", asset: "CF6347E2-4F81-4410-8892-4830991B6C5A")
    ]
}

private enum Format {
    static let day: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.calendar = Calendar(identifier: .gregorian)
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter
    }()
    static let clock: DateFormatter = {
        let formatter = DateFormatter()
        formatter.dateFormat = "HH:mm:ss"
        return formatter
    }()

    static func duration(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int(seconds / 60))
        if minutes < 60 { return "\(minutes) 分钟" }
        return minutes % 60 == 0 ? "\(minutes / 60) 小时" : "\(minutes / 60) 小时 \(minutes % 60) 分"
    }
}

private struct Schedule {
    var values: [String: String] = [:]

    init(values: [String: String] = [:]) { self.values = values }

    subscript(key: String) -> String? { values[key] }

    var isFresh: Bool { values["SCHEDULE_DATE"] == Format.day.string(from: Date()) }
    var isSunBased: Bool { values["SCHEDULE_SOURCE"] == "sun" }

    private var timeline: ScheduleTimeline? {
        ScheduleTimeline(startTimes: Period.all.map { values[$0.scheduleKey] ?? "" })
    }

    // Mirrors the period selection in tahoe-time-wallpaper.zsh.
    func active(at date: Date) -> Period? {
        timeline.map { Period.all[$0.activeIndex(at: date)] }
    }

    func next(after date: Date) -> (period: Period, date: Date)? {
        timeline?.next(after: date).map { (period: Period.all[$0.index], date: $0.date) }
    }
}

private struct CommandResult: Sendable {
    let code: Int32
    let output: String
}

private enum Commands {
    // No shell interpolation: paths and arguments are passed separately.
    static func run(_ executable: String, _ arguments: [String], environment: [String: String]? = nil) -> CommandResult {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.environment = environment
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        do {
            try process.run()
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return CommandResult(code: process.terminationStatus, output: String(decoding: data, as: UTF8.self))
        } catch {
            return CommandResult(code: -1, output: error.localizedDescription)
        }
    }

    static func enabled() -> Bool {
        run("/bin/launchctl", ["print", "\(Paths.domain)/\(Paths.label)"]).code == 0
    }

    static func check(applyWallpaper: Bool = true) -> CommandResult {
        var environment = ProcessInfo.processInfo.environment
        // The UI has already attempted Core Location before this command.
        environment["LAKELIGHT_SKIP_LOCATION_REFRESH"] = "1"
        let arguments = [Paths.runtime.path] + (applyWallpaper ? [] : ["--schedule-only"])
        return run("/bin/zsh", arguments, environment: environment)
    }

    static func toggle(_ enabled: Bool) -> CommandResult {
        let target = "\(Paths.domain)/\(Paths.label)"
        if enabled {
            let enable = run("/bin/launchctl", ["enable", target])
            guard enable.code == 0 else { return enable }
            if !self.enabled() {
                let load = run("/bin/launchctl", ["bootstrap", Paths.domain, Paths.agent.path])
                guard load.code == 0 else { return load }
            }
            return run("/bin/launchctl", ["kickstart", target])
        }
        let disable = run("/bin/launchctl", ["disable", target])
        guard disable.code == 0 else { return disable }
        if self.enabled() {
            return run("/bin/launchctl", ["bootout", target])
        }
        return disable
    }
}

private func readEnv(_ url: URL) -> [String: String] {
    guard let content = try? String(contentsOf: url, encoding: .utf8) else { return [:] }
    var values: [String: String] = [:]
    for line in content.split(separator: "\n") {
        let pair = line.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        if pair.count == 2 { values[String(pair[0])] = String(pair[1]) }
    }
    return values
}

private enum Status: Equatable {
    case working(String)
    case success(String)
    case failure(String)
}

@MainActor
private final class WallpaperModel: ObservableObject {
    @Published var enabled = false
    @Published var busy = false
    @Published var schedule = Schedule()
    @Published var savedLocation: [String: String] = [:]
    @Published var appliedAssets: Set<String> = []
    @Published var interval = 600
    @Published var status: Status?
    @Published var heroImages: [String: NSImage] = [:]

    @Published var thumbnails: [String: NSImage] = [:]
    @Published var missingVideos: Set<String> = []
    private let thumbnailDirectory: URL
    private let videoDirectory: URL
    private let heroImageLoader: @Sendable (URL) async -> CGImage?
    private var heroLoadTokens: [String: UUID] = [:]
    private let locationStore = LocationStore(url: Paths.location)
    private lazy var locationService = LocationService(store: locationStore)
    private var lastLocationAttempt = Date.distantPast
    private var clearStatus: Task<Void, Never>?

    init(
        thumbnailDirectory: URL = Paths.thumbnails,
        videoDirectory: URL = Paths.videos,
        heroImageLoader: @escaping @Sendable (URL) async -> CGImage? = { url in
            await WallpaperModel.extractHeroImage(from: url)
        }
    ) {
        self.thumbnailDirectory = thumbnailDirectory
        self.videoDirectory = videoDirectory
        self.heroImageLoader = heroImageLoader
        refreshResources()
    }

    private func refreshResources() {
        var thumbnails: [String: NSImage] = [:]
        var missing: Set<String> = []
        for period in Period.all {
            thumbnails[period.asset] = NSImage(contentsOf: thumbnailDirectory.appendingPathComponent(period.asset + ".png"))
            if !FileManager.default.fileExists(atPath: videoDirectory.appendingPathComponent(period.asset + ".mov").path) {
                missing.insert(period.asset)
                heroImages.removeValue(forKey: period.asset)
                // An extraction started before removal must not restore a stale preview.
                heroLoadTokens.removeValue(forKey: period.asset)
            }
        }
        self.thumbnails = thumbnails
        self.missingVideos = missing
        if let active = schedule.active(at: Date()) {
            loadHeroImage(for: active.asset)
        }
    }

    // A failed read can be retried after an in-progress system download finishes.
    func loadHeroImage(for asset: String) {
        guard heroImages[asset] == nil,
              !missingVideos.contains(asset),
              heroLoadTokens[asset] == nil else { return }
        let token = UUID()
        heroLoadTokens[asset] = token
        let url = videoDirectory.appendingPathComponent(asset + ".mov")
        Task {
            let frame = await heroImageLoader(url)
            guard heroLoadTokens[asset] == token else { return }
            heroLoadTokens.removeValue(forKey: asset)
            guard let frame, !missingVideos.contains(asset),
                  FileManager.default.fileExists(atPath: url.path) else { return }
            heroImages[asset] = NSImage(cgImage: frame, size: .zero)
        }
    }

    nonisolated private static func extractHeroImage(from url: URL) async -> CGImage? {
        await Task.detached(priority: .utility) { () -> CGImage? in
            let generator = AVAssetImageGenerator(asset: AVURLAsset(url: url))
            generator.maximumSize = CGSize(width: 1600, height: 1600)
            generator.appliesPreferredTrackTransform = true
            return try? generator.copyCGImage(at: CMTime(seconds: 2, preferredTimescale: 600), actualTime: nil)
        }.value
    }

    func refresh() async {
        enabled = await Task.detached { Commands.enabled() }.value
        schedule = Schedule(values: readEnv(Paths.schedule))
        savedLocation = readEnv(Paths.location)
        if let data = try? Data(contentsOf: Paths.agent),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any] {
            interval = plist["StartInterval"] as? Int ?? 600
        }
        var assets: Set<String> = []
        if let data = try? Data(contentsOf: Paths.store),
           let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) {
            Self.collectDesktopAssets(plist, into: &assets)
        }
        appliedAssets = assets
        refreshResources()
    }

    // Same rule as current_aerial_asset in the script: the first aerial choice of Desktop/Linked nodes.
    private static func collectDesktopAssets(_ value: Any, nodeName: String = "", into assets: inout Set<String>) {
        if let dict = value as? [String: Any] {
            if ["Desktop", "Linked"].contains(nodeName),
               let content = dict["Content"] as? [String: Any],
               let choice = (content["Choices"] as? [[String: Any]])?.first,
               choice["Provider"] as? String == "com.apple.wallpaper.choice.aerials",
               let data = choice["Configuration"] as? Data,
               let config = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
               let asset = config["assetID"] as? String {
                assets.insert(asset)
            }
            for (key, child) in dict { collectDesktopAssets(child, nodeName: key, into: &assets) }
        } else if let array = value as? [Any] {
            for child in array { collectDesktopAssets(child, into: &assets) }
        }
    }

    func setEnabled(_ value: Bool) {
        perform(value ? "已开启自动切换" : "已关闭自动切换，当前壁纸保持不变") {
            Commands.toggle(value)
        }
    }

    func checkNow() {
        guard !busy else { return }
        Task { await updateLocationAndWallpaper(allowPrompt: true, applyWallpaper: true) }
    }

    // Opening the app asks for initial permission. Subsequent background checks never prompt.
    func start() async {
        await refresh()
        guard !busy else { return }
        await updateLocationAndWallpaper(allowPrompt: true, applyWallpaper: enabled)
    }

    func refreshLocationIfNeeded() async {
        guard !busy, locationStore.read().needsRefresh(),
              Date().timeIntervalSince(lastLocationAttempt) >= 600 else { return }
        await updateLocationAndWallpaper(allowPrompt: false, applyWallpaper: enabled)
    }

    private func updateLocationAndWallpaper(allowPrompt: Bool, applyWallpaper: Bool, force: Bool = false) async {
        guard !busy else { return }
        busy = true
        lastLocationAttempt = Date()
        show(.working("正在检查位置和时间表…"))
        let outcome = await locationService.refresh(allowPrompt: allowPrompt, force: force)
        let result = await Task.detached { Commands.check(applyWallpaper: applyWallpaper) }.value
        await refresh()
        busy = false
        if result.code != 0 {
            show(.failure("操作失败：\(result.output.trimmingCharacters(in: .whitespacesAndNewlines).prefix(240))"))
        } else if case .failed(let message) = outcome {
            let fallback = locationStore.read().coordinate == nil ? "使用固定备用时间" : "沿用已保存位置"
            show(.failure("\(message)；\(fallback)"))
        } else {
            show(.success(applyWallpaper ? "已按当前时段应用壁纸" : "已更新位置"))
        }
    }

    func useCurrentLocation() {
        guard !busy else { return }
        do { try locationStore.setMode(.system) }
        catch { show(.failure("无法保存定位方式：\(error.localizedDescription)")); return }
        Task { await updateLocationAndWallpaper(allowPrompt: true, applyWallpaper: enabled, force: true) }
    }

    func saveLocation(latitude: Double, longitude: Double) {
        guard !busy else { return }
        do {
            try locationStore.save(CLLocationCoordinate2D(latitude: latitude, longitude: longitude), mode: .manual)
        } catch {
            show(.failure("无法保存位置：\(error.localizedDescription)"))
            return
        }
        recalculate("已更新位置并重新计算时间表")
    }

    func useIPLocation() {
        guard !busy else { return }
        do { try locationStore.setMode(.ip) }
        catch { show(.failure("无法保存定位方式：\(error.localizedDescription)")); return }
        recalculate("已改为 IP 定位，VPN 可能影响结果")
    }

    private func recalculate(_ success: String) {
        try? FileManager.default.removeItem(at: Paths.schedule)
        let applyWallpaper = enabled
        perform(success) { Commands.check(applyWallpaper: applyWallpaper) }
    }

    private func perform(_ success: String, action: @escaping @Sendable () -> CommandResult) {
        guard !busy else { return }
        busy = true
        show(.working("正在处理…"))
        Task {
            let result = await Task.detached { action() }.value
            await refresh()
            busy = false
            if result.code == 0 {
                show(.success(success))
            } else {
                let output = result.output.trimmingCharacters(in: .whitespacesAndNewlines)
                show(.failure("操作失败：\(output.prefix(240))"))
            }
        }
    }

    private func show(_ status: Status) {
        clearStatus?.cancel()
        self.status = status
        guard case .success = status else { return }
        clearStatus = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled { self.status = nil }
        }
    }

    var locationSummary: (title: String, detail: String?) {
        let settings = LocationSettings(values: savedLocation)
        let title: String
        let detail: String?
        let coordinate: CLLocationCoordinate2D?
        switch settings.mode {
        case .system:
            coordinate = settings.coordinate
            title = coordinate == nil ? "系统定位未就绪" : "系统定位"
            if coordinate == nil { detail = "允许定位后自动更新；当前使用固定备用时间" }
            else if settings.needsRefresh() { detail = "暂用已保存位置，等待系统定位更新" }
            else { detail = schedule.isSunBased ? nil : "日出日落暂不可用，使用固定备用时间" }
        case .manual:
            coordinate = settings.coordinate
            title = "手动设置"
            detail = schedule.isSunBased ? nil : "当前使用固定备用时间"
        case .ip:
            if let lat = schedule["LATITUDE"].flatMap(Double.init),
               let lon = schedule["LONGITUDE"].flatMap(Double.init) {
                coordinate = CLLocationCoordinate2D(latitude: lat, longitude: lon)
            } else { coordinate = nil }
            title = "IP 定位"
            detail = "使用 VPN 时可能不准"
        }
        let coordinates = coordinate.map { String(format: "%.2f°, %.2f°", $0.latitude, $0.longitude) }
        return (coordinates.map { "\(title) · \($0)" } ?? title, detail)
    }

}

// MARK: - Views

private struct ControlView: View {
    @StateObject private var model = WallpaperModel()
    @State private var editingLocation = false
    private let timer = Timer.publish(every: 15, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            header
            TimelineView(.periodic(from: .now, by: 1)) { context in
                HeroCard(model: model, now: context.date)
            }
            scheduleSection
            locationRow
            footer
        }
        .padding(.horizontal, 24)
        .padding(.top, 14)
        .padding(.bottom, 20)
        .frame(width: 640)
        .fixedSize(horizontal: false, vertical: true)
        .background(Color(nsColor: .windowBackgroundColor))
        .background(FixedWindow())
        .task { await model.start() }
        .onReceive(timer) { _ in if !model.busy { Task { await model.refresh(); await model.refreshLocationIfNeeded() } } }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if !model.busy { Task { await model.refresh(); await model.refreshLocationIfNeeded() } }
        }
        .sheet(isPresented: $editingLocation) {
            LocationSheet(initial: model.savedLocation) { latitude, longitude in
                model.saveLocation(latitude: latitude, longitude: longitude)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .center) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lakelight").font(.title2.weight(.semibold))
                Text("太浩湖边的一日")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Toggle("自动切换", isOn: Binding(get: { model.enabled }, set: model.setEnabled))
                .toggleStyle(.switch)
                .disabled(model.busy)
        }
    }

    private var scheduleSection: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text("今日计划").font(.headline)
                Spacer()
                if model.schedule["SCHEDULE_DATE"] == nil {
                    Label("时间表尚未生成", systemImage: "exclamationmark.triangle.fill")
                        .foregroundStyle(.orange)
                } else if !model.schedule.isFresh {
                    Label("显示的是 \(model.schedule["SCHEDULE_DATE"] ?? "") 的时间表", systemImage: "clock.badge.exclamationmark")
                        .foregroundStyle(.orange)
                } else {
                    Text(model.schedule.isSunBased ? "按日出日落计算" : "固定备用时间")
                        .foregroundStyle(.secondary)
                }
            }
            .font(.caption)

            let active = model.schedule.active(at: Date())
            HStack(spacing: 10) {
                ForEach(Period.all) { period in
                    PeriodCard(
                        period: period,
                        time: model.schedule[period.scheduleKey] ?? "--:--",
                        image: model.thumbnails[period.asset],
                        isActive: period == active,
                        isApplied: model.appliedAssets.contains(period.asset),
                        isMissing: model.missingVideos.contains(period.asset)
                    )
                }
            }
        }
    }

    private var locationRow: some View {
        let summary = model.locationSummary
        return HStack(spacing: 12) {
            Image(systemName: "location.fill")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 26, height: 26)
                .background(Color.accentColor.gradient, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(summary.title).font(.callout)
                if let detail = summary.detail {
                    Text(detail).font(.caption).foregroundStyle(.secondary)
                }
            }
            Spacer()
            Menu("更改位置") {
                Button("系统定位（推荐）", action: model.useCurrentLocation)
                Button("手动输入坐标…") { editingLocation = true }
                Divider()
                Button("IP 定位（受 VPN 影响）", action: model.useIPLocation)
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .disabled(model.busy)
        }
        .padding(12)
        .background(Card())
    }

    private var footer: some View {
        HStack(spacing: 10) {
            StatusText(status: model.status)
            Spacer()
            Button("系统壁纸设置…") {
                if let url = URL(string: "x-apple.systempreferences:com.apple.Wallpaper-Settings.extension") {
                    NSWorkspace.shared.open(url)
                }
            }
            Button("立即检查", action: model.checkNow)
                .buttonStyle(.borderedProminent)
                .keyboardShortcut("r", modifiers: .command)
                .disabled(model.busy)
        }
        .controlSize(.large)
    }
}

private struct Card: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 12, style: .continuous)
            .fill(Color(nsColor: .controlBackgroundColor))
            .overlay(
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .strokeBorder(Color(nsColor: .separatorColor).opacity(0.6), lineWidth: 0.5)
            )
    }
}

private struct HeroCard: View {
    @ObservedObject var model: WallpaperModel
    let now: Date

    var body: some View {
        let active = model.schedule.active(at: now)
        let next = model.schedule.next(after: now)
        ZStack(alignment: .bottomLeading) {
            Group {
                if let active, let image = model.heroImages[active.asset] ?? model.thumbnails[active.asset] {
                    Image(nsImage: image).resizable().scaledToFill()
                } else {
                    LinearGradient(colors: [.blue.opacity(0.6), .indigo.opacity(0.8)], startPoint: .top, endPoint: .bottom)
                }
            }
            .frame(maxWidth: .infinity)
            .frame(height: 210)
            .clipped()

            LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom)

            VStack(alignment: .leading, spacing: 4) {
                Text("现在").font(.caption.weight(.semibold)).opacity(0.8)
                Label(active.map { "太浩湖\($0.title)" } ?? "等待时间表", systemImage: active?.symbol ?? "clock")
                    .font(.title.weight(.semibold))
                if let next {
                    Text(model.enabled
                         ? "\(next.date.formatted(date: .omitted, time: .shortened)) 切换到\(next.period.title) · 还有 \(Format.duration(next.date.timeIntervalSince(now)))"
                         : "自动切换已暂停")
                        .font(.callout)
                        .opacity(0.9)
                }
            }
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.35), radius: 6, y: 1)
            .padding(18)
        }
        .frame(height: 210)
        .overlay(alignment: .topTrailing) {
            HStack(spacing: 6) {
                Image(systemName: "clock")
                Text(Format.clock.string(from: now)).monospacedDigit()
                Text(TimeZone.current.localizedName(for: .shortGeneric, locale: .current) ?? TimeZone.current.identifier)
                    .foregroundStyle(.secondary)
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 5)
            .background(.regularMaterial, in: Capsule())
            .padding(12)
            .help("\(TimeZone.current.identifier)。后台每 \(model.interval / 60) 分钟检查一次，实际切换最多延后约 \(model.interval / 60) 分钟；休眠期间暂停。")
        }
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .onAppear { if let active { model.loadHeroImage(for: active.asset) } }
        .onChange(of: active?.asset) { asset in if let asset { model.loadHeroImage(for: asset) } }
        .overlay(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(Color.primary.opacity(0.08), lineWidth: 0.5)
        )
    }
}

private struct PeriodCard: View {
    let period: Period
    let time: String
    let image: NSImage?
    let isActive: Bool
    let isApplied: Bool
    let isMissing: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ZStack(alignment: .topTrailing) {
                Group {
                    if let image {
                        Image(nsImage: image).resizable().scaledToFill()
                    } else {
                        Rectangle().fill(.quaternary)
                    }
                }
                .frame(height: 74)
                .frame(maxWidth: .infinity)
                .clipped()
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))

                if isApplied {
                    Image(systemName: "checkmark.circle.fill")
                        .symbolRenderingMode(.palette)
                        .foregroundStyle(.white, .green)
                        .font(.system(size: 16))
                        .shadow(radius: 2)
                        .padding(5)
                        .help("系统壁纸当前设置为此场景")
                }
            }
            HStack(alignment: .firstTextBaseline, spacing: 5) {
                Image(systemName: period.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .foregroundStyle(period.tint)
                    .font(.callout)
                Text(period.title).font(.callout.weight(.medium))
                Spacer(minLength: 0)
                Text(time).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
            }
            if isMissing {
                Label("资源未下载", systemImage: "icloud.and.arrow.down")
                    .font(.caption2).foregroundStyle(.orange)
            } else if isActive {
                Text("进行中").font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor)
            } else {
                Text(" ").font(.caption2)
            }
        }
        .padding(8)
        .background(Card())
        .overlay(
            RoundedRectangle(cornerRadius: 12, style: .continuous)
                .strokeBorder(Color.accentColor, lineWidth: isActive ? 2 : 0)
        )
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(period.title) \(time)\(isActive ? "，进行中" : "")\(isApplied ? "，已应用" : "")")
    }
}

private struct StatusText: View {
    let status: Status?

    var body: some View {
        switch status {
        case .working(let message):
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(message).foregroundStyle(.secondary)
            }
            .font(.caption)
        case .success(let message):
            Label(message, systemImage: "checkmark.circle.fill")
                .font(.caption).foregroundStyle(.green)
        case .failure(let message):
            Label(message, systemImage: "exclamationmark.triangle.fill")
                .font(.caption).foregroundStyle(.red).lineLimit(3)
                .textSelection(.enabled)
        case nil:
            EmptyView()
        }
    }
}

private struct LocationSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var latitude: String
    @State private var longitude: String
    let onSave: (Double, Double) -> Void

    init(initial: [String: String], onSave: @escaping (Double, Double) -> Void) {
        _latitude = State(initialValue: initial["LATITUDE"] ?? "")
        _longitude = State(initialValue: initial["LONGITUDE"] ?? "")
        self.onSave = onSave
    }

    private var parsed: (Double, Double)? {
        guard let lat = Double(latitude.trimmingCharacters(in: .whitespaces)),
              let lon = Double(longitude.trimmingCharacters(in: .whitespaces)),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        return (lat, lon)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("手动设置位置").font(.headline)
            Text("用于计算日出日落时间。可在“地图”中右键位置复制坐标。")
                .font(.caption).foregroundStyle(.secondary)
            Form {
                TextField("纬度", text: $latitude, prompt: Text("例如 31.23"))
                TextField("经度", text: $longitude, prompt: Text("例如 121.47"))
            }
            HStack {
                Spacer()
                Button("取消", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("保存") {
                    if let parsed { onSave(parsed.0, parsed.1) }
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsed == nil)
            }
        }
        .padding(20)
        .frame(width: 340)
    }
}

struct WallpaperControlApp: App {
    @AppStorage("appearanceMode") private var appearanceMode = "system"

    // NSApp.appearance also covers sheets and menus, and can return to "system" cleanly.
    private func applyAppearance(_ mode: String) {
        switch mode {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: NSApp.appearance = nil
        }
    }

    var body: some Scene {
        WindowGroup("Lakelight") {
            ControlView()
                .onAppear { applyAppearance(appearanceMode) }
                .onChange(of: appearanceMode, perform: applyAppearance)
        }
        .windowStyle(.hiddenTitleBar)
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {}
            CommandMenu("外观") {
                Picker("外观", selection: $appearanceMode) {
                    Text("跟随系统").tag("system")
                    Text("浅色").tag("light")
                    Text("深色").tag("dark")
                }
                .pickerStyle(.inline)
            }
        }
    }
}

// launchd uses the same signed app executable for Core Location without opening a window.
// First-time permission is requested only by the foreground app.
@main
private enum LakelightEntry {
    @MainActor
    static func main() {
        if CommandLine.arguments.contains("--refresh-location") {
            NSApplication.shared.setActivationPolicy(.prohibited)
            Task { @MainActor in
                let service = LocationService(store: LocationStore(url: Paths.location))
                let outcome = await service.refresh(allowPrompt: false)
                if case .failed(let message) = outcome {
                    print("System location unavailable: \(message)")
                    exit(1)
                }
                exit(0)
            }
            NSApplication.shared.run()
        } else if let flag = CommandLine.arguments.firstIndex(of: "--crossfade"),
                  CommandLine.arguments.indices.contains(flag + 1) {
            Crossfade.run(assetID: CommandLine.arguments[flag + 1])
        } else if CommandLine.arguments.contains("--watch-wake") {
            watchWake()
        } else {
            WallpaperControlApp.main()
        }
    }

    /// Kept alive by its own LaunchAgent: after each wake, kick the rotator job once so the
    /// wallpaper catches up right away instead of waiting for the next interval.
    /// kickstart (without -k) does nothing while the job is already running, and fails harmlessly
    /// when the rotator is switched off, so runs never overlap and the off switch is respected.
    @MainActor
    private static func watchWake() {
        _ = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { _ in
            // Let the clock, network and wallpaper agent settle after waking.
            DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
                _ = Commands.run("/bin/launchctl", ["kickstart", "\(Paths.domain)/\(Paths.label)"])
            }
        }
        RunLoop.main.run()
    }
}
