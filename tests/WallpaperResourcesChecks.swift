// Appended to WallpaperControl.swift without its App entry point by the test runner.
// All resource paths and frame extraction are supplied by this fixture.
private actor ControlledHeroLoader {
    private var continuations: [CheckedContinuation<CGImage?, Never>] = []
    private(set) var requestCount = 0

    func load(_ url: URL) async -> CGImage? {
        requestCount += 1
        return await withCheckedContinuation { continuations.append($0) }
    }

    func finishNext(with image: CGImage?) {
        precondition(!continuations.isEmpty)
        continuations.removeFirst().resume(returning: image)
    }
}

private extension WallpaperModel {
    func refreshResourceFixture() { refreshResources() }
    var resourceLoadsInFlight: Int { heroLoadTokens.count }
}

@main
private struct WallpaperResourcesChecks {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let thumbnailDirectory = root.appendingPathComponent("thumbnails")
        let videoDirectory = root.appendingPathComponent("videos")
        try FileManager.default.createDirectory(at: thumbnailDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: videoDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let loader = ControlledHeroLoader()
        let model = WallpaperModel(
            thumbnailDirectory: thumbnailDirectory,
            videoDirectory: videoDirectory,
            heroImageLoader: { await loader.load($0) }
        )
        check(model.missingVideos.count == Period.all.count, "Missing resources detected at launch")
        check(model.thumbnails.isEmpty, "Missing thumbnails produce no cached image")
        model.schedule = Schedule(values: Dictionary(uniqueKeysWithValues:
            zip(Period.all.map(\.scheduleKey), ["06:00", "10:00", "17:00", "20:00"])
        ))
        let asset = model.schedule.active(at: Date())!.asset
        let thumbnail = thumbnailDirectory.appendingPathComponent(asset + ".png")
        let video = videoDirectory.appendingPathComponent(asset + ".mov")
        let context = CGContext(
            data: nil, width: 2, height: 2, bitsPerComponent: 8, bytesPerRow: 8,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        let frame = context.makeImage()!
        let png = NSBitmapImageRep(cgImage: frame).representation(using: .png, properties: [:])!
        try png.write(to: thumbnail)
        try Data([0]).write(to: video)

        model.refreshResourceFixture()
        check(!model.missingVideos.contains(asset), "Download updates missing state")
        check(model.thumbnails[asset] != nil, "Downloaded thumbnail appears")
        await settle { await loader.requestCount == 1 }
        model.loadHeroImage(for: asset)
        model.refreshResourceFixture()
        check(model.resourceLoadsInFlight == 1, "Repeated refresh shares an in-flight extraction")
        check(await loader.requestCount == 1, "Repeated refresh does not start duplicate work")

        await loader.finishNext(with: nil)
        await settle { model.resourceLoadsInFlight == 0 }
        check(model.heroImages[asset] == nil, "Incomplete download can fail without caching a preview")
        model.refreshResourceFixture()
        await settle { await loader.requestCount == 2 }
        await loader.finishNext(with: frame)
        await settle { model.heroImages[asset] != nil }
        check(model.resourceLoadsInFlight == 0, "Successful extraction releases its token")
        model.refreshResourceFixture()
        check(await loader.requestCount == 2, "Successful preview is reused")

        try FileManager.default.removeItem(at: thumbnail)
        try FileManager.default.removeItem(at: video)
        model.refreshResourceFixture()
        check(model.missingVideos.contains(asset), "Removed video becomes missing")
        check(model.heroImages[asset] == nil, "Removed video clears its cached hero")
        check(model.thumbnails[asset] == nil, "Removed thumbnail clears its cached image")

        try Data([0]).write(to: video)
        model.refreshResourceFixture()
        await settle { await loader.requestCount == 3 }
        try FileManager.default.removeItem(at: video)
        model.refreshResourceFixture()
        check(model.resourceLoadsInFlight == 0, "Removal invalidates an old extraction")
        try Data([0]).write(to: video)
        model.refreshResourceFixture()
        await settle { await loader.requestCount == 4 }
        await loader.finishNext(with: frame)
        await Task.yield()
        check(model.heroImages[asset] == nil, "Old extraction cannot restore a removed preview")
        check(model.resourceLoadsInFlight == 1, "Old extraction cannot clear the replacement token")
        await loader.finishNext(with: frame)
        await settle { model.heroImages[asset] != nil }
        check(model.resourceLoadsInFlight == 0, "Replacement extraction completes normally")
        print("PASS: resource discovery, unchanged active asset, retry, deduplication, removal, stale completion")
    }

    private static func check(_ condition: Bool, _ message: String) {
        precondition(condition, message)
    }

    @MainActor
    private static func settle(_ condition: @MainActor () async -> Bool) async {
        for _ in 0..<1000 {
            if await condition() { return }
            try? await Task.sleep(nanoseconds: 1_000_000)
        }
        preconditionFailure("Asynchronous resource operation did not settle")
    }
}
