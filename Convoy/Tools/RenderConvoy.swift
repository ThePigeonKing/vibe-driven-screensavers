import AppKit
import Foundation

private struct RenderError: Error, CustomStringConvertible {
    let description: String
    init(_ message: String) { description = message }
}

private struct Options {
    enum Mode: String { case snapshots, animation, benchmark }

    static let usage = """
    Run from the repository root:
      render snapshots [--seed N] [--start SECONDS] [--output DIRECTORY]
      render animation [--seed N] [--start SECONDS] [--duration SECONDS] [--output DIRECTORY]
      render benchmark [--seed N] [--start SECONDS]
    The seed defaults to 2026. Animation defaults to 40 seconds at 12 fps,
    beginning 12 seconds before the attack. Snapshot and benchmark sizes
    default to the middle of the battle. Named phase snapshots use their own times.
    """

    let mode: Mode
    var seed: UInt64 = 2026
    var start: Double?
    var duration = 40.0
    var output: URL?

    init(arguments: [String]) throws {
        var args = arguments.makeIterator()
        guard let name = args.next(), let mode = Mode(rawValue: name) else {
            throw RenderError(Self.usage)
        }
        self.mode = mode
        while let option = args.next() {
            guard let value = args.next() else { throw RenderError("Missing value for \(option)") }
            switch option {
            case "--seed":
                guard let seed = UInt64(value) else { throw RenderError("Invalid seed: \(value)") }
                self.seed = seed
            case "--start":
                guard let time = Double(value), time.isFinite, time >= 0 else {
                    throw RenderError("Invalid start time: \(value)")
                }
                start = time
            case "--duration" where mode == .animation:
                guard let seconds = Double(value), seconds > 0, seconds <= Double(Int32.max) / 12 else {
                    throw RenderError("Invalid duration: \(value)")
                }
                duration = seconds
            case "--output" where mode != .benchmark:
                output = URL(fileURLWithPath: value, isDirectory: true)
            default:
                throw RenderError("Unexpected option: \(option)\n\(Self.usage)")
            }
        }
    }

    func directory(_ defaultPath: String) throws -> URL {
        let url = output ?? URL(fileURLWithPath: defaultPath, isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

@MainActor
private struct Canvas {
    let bitmap: NSBitmapImageRep
    let context: NSGraphicsContext

    init(view: ConvoyArtworkView) throws {
        guard let image = NSBitmapImageRep(bitmapDataPlanes: nil,
                  pixelsWide: Int(view.bounds.width), pixelsHigh: Int(view.bounds.height),
                  bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                  colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let graphics = NSGraphicsContext(bitmapImageRep: image) else {
            throw RenderError("Cannot create the offscreen canvas")
        }
        bitmap = image
        context = graphics
    }

    func draw(_ view: ConvoyArtworkView) {
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        view.draw(view.bounds)
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
    }

    static func save(_ view: ConvoyArtworkView, at time: Double, to url: URL) throws {
        view.model.seek(to: time)
        // NSBitmapImageRep can reuse the previous encoded image across updates.
        let canvas = try Canvas(view: view)
        canvas.draw(view)
        guard let data = canvas.bitmap.representation(using: .png, properties: [:]) else {
            throw RenderError("Could not encode \(url.lastPathComponent)")
        }
        try data.write(to: url, options: .atomic)
    }
}

@main
@MainActor
private enum RenderConvoy {
    static func main() {
        if CommandLine.arguments.dropFirst().first == "--help" {
            print(Options.usage)
            return
        }
        do {
            let options = try Options(arguments: Array(CommandLine.arguments.dropFirst()))
            let model = ConvoySceneModel(seed: options.seed)
            let midpoint = (model.battleStart + model.battleEnd) / 2
            print("Seed \(options.seed), battle \(model.battleStart)…\(model.battleEnd) s")
            switch options.mode {
            case .snapshots:
                try snapshots(options, model: model, midpoint: midpoint)
            case .animation:
                try animation(options, model: model)
            case .benchmark:
                try benchmark(model: model, start: options.start ?? midpoint)
            }
        } catch {
            FileHandle.standardError.write(Data("\(error)\n".utf8))
            exit(EXIT_FAILURE)
        }
    }

    static func view(width: Int, height: Int, model: ConvoySceneModel) throws -> ConvoyArtworkView {
        let assets = URL(fileURLWithPath: "Convoy/Resources", isDirectory: true)
        for name in ["convoy-orbit.png", "convoy-cruiser.png", "convoy-ark.png", "convoy-frigate.png"] {
            guard FileManager.default.fileExists(atPath: assets.appendingPathComponent(name).path) else {
                throw RenderError("Missing Convoy/Resources/\(name). Run from the repository root.")
            }
        }
        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        guard let saver = LastConvoySaverView(frame: frame, isPreview: width == 420) else {
            throw RenderError("Could not initialize LastConvoySaverView")
        }
        saver.artwork.assetURLOverride = assets
        saver.artwork.model = model
        return saver.artwork
    }

    static func snapshots(_ options: Options, model: ConvoySceneModel, midpoint: Double) throws {
        let folder = try options.directory("build/convoy-snapshots")
        let sizes = [
            ("compact", 420, 263), ("laptop", 1440, 900), ("wide", 1920, 1080),
            ("ultrawide", 2560, 1080), ("portrait", 900, 1440),
            ("retina", 3024, 1890), ("4k", 3840, 2160)
        ]
        for (name, width, height) in sizes {
            try autoreleasepool {
                let artwork = try view(width: width, height: height, model: model)
                try Canvas.save(artwork, at: options.start ?? midpoint,
                                to: folder.appendingPathComponent(name + ".png"))
            }
        }
        let artwork = try view(width: 1440, height: 900, model: model)
        for (name, time) in [("calm", model.battleStart * 0.5), ("battle", midpoint),
                             ("departure", model.battleEnd + 5)] {
            try Canvas.save(artwork, at: time, to: folder.appendingPathComponent(name + ".png"))
        }
        let alternate = ConvoySceneModel(seed: options.seed &+ 1)
        artwork.model = alternate
        try Canvas.save(artwork, at: (alternate.battleStart + alternate.battleEnd) / 2,
                        to: folder.appendingPathComponent("alternate.png"))
        print("Rendered seven sizes and four story frames in \(folder.path)")
    }

    static func animation(_ options: Options, model: ConvoySceneModel) throws {
        let folder = try options.directory("build/convoy-animation-frames")
        let artwork = try view(width: 960, height: 600, model: model)
        let start = options.start ?? max(0, model.battleStart - 12)
        let count = Int(ceil(options.duration * 12))
        for index in 0..<count {
            try autoreleasepool {
                let file = folder.appendingPathComponent(String(format: "frame-%03d.png", index))
                try Canvas.save(artwork, at: start + Double(index) / 12, to: file)
            }
        }
        print("Rendered \(count) frames at 12 fps from \(start) s in \(folder.path)")
    }

    static func benchmark(model: ConvoySceneModel, start: Double) throws {
        for (width, height) in [(1440, 900), (3840, 2160), (420, 263)] {
            try autoreleasepool {
                let artwork = try view(width: width, height: height, model: model)
                let canvas = try Canvas(view: artwork)
                artwork.model.seek(to: start)
                let epoch = ProcessInfo.processInfo.systemUptime
                var samples: [Double] = []
                for index in 0..<50 {
                    let before = ProcessInfo.processInfo.systemUptime
                    autoreleasepool {
                        artwork.model.advance(to: epoch + Double(index) / 30)
                        canvas.draw(artwork)
                    }
                    if index >= 5 {
                        samples.append((ProcessInfo.processInfo.systemUptime - before) * 1000)
                    }
                }
                samples.sort()
                let p95 = Int(ceil(Double(samples.count) * 0.95)) - 1
                print(String(format: "%dx%d, 45 warmed 1x frames: median %.3f ms / p95 %.3f ms",
                             width, height, samples[samples.count / 2], samples[p95]))
            }
        }
    }
}
