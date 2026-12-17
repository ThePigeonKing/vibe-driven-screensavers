import AppKit
import ImageIO

final class ConvoyArtworkView: NSView {
    var model = ConvoySceneModel()
    var assetURLOverride: URL? {
        didSet {
            assets = nil
            background = nil
        }
    }

    private var assets: ConvoyAssets?
    private var background: CGImage?
    private var surface: CGContext?
    override var isOpaque: Bool { true }

    func advanceFrame() {
        model.advance(to: ProcessInfo.processInfo.systemUptime)
        needsDisplay = true
    }

    override func draw(_ dirtyRect: NSRect) {
        guard let destination = NSGraphicsContext.current?.cgContext,
              bounds.width > 0, bounds.height > 0 else { return }
        let physical = convertToBacking(bounds)
        // Integer magnification avoids an expensive interpolation pass at 4K.
        let reduction = max(1, ceil(sqrt(physical.width * physical.height / 2_250_000)))
        let width = max(1, Int((physical.width / reduction).rounded()))
        let height = max(1, Int((physical.height / reduction).rounded()))
        if surface?.width != width || surface?.height != height {
            background = nil
            surface = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: ConvoyLight.space,
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
        }
        if assets == nil {
            assets = ConvoyAssets(bundle: Bundle(for: ConvoyArtworkView.self), directory: assetURLOverride)
        }
        guard let surface, let assets else {
            destination.setFillColor(ConvoyLight.color(0x051321))
            destination.fill(bounds)
            return
        }

        let frame = CGRect(x: 0, y: 0, width: width, height: height)
        let scene = ConvoyPainting(c: surface, assets: assets, model: model,
                                   viewport: ConvoyViewport(frame: frame))
        if let background {
            surface.saveGState()
            surface.setBlendMode(.copy)
            surface.draw(background, in: frame)
            surface.restoreGState()
        } else {
            surface.interpolationQuality = .high
            surface.draw(assets.orbit, in: scene.viewport.backdrop)
            background = surface.makeImage()
        }
        surface.saveGState()
        surface.translateBy(x: 0, y: frame.height)
        let unit = frame.width / 1600
        surface.scaleBy(x: unit, y: -unit)
        surface.interpolationQuality = .low
        surface.setLineCap(.round)
        scene.draw()
        surface.restoreGState()
        guard let result = surface.makeImage() else { return }
        destination.saveGState()
        destination.interpolationQuality = .none
        destination.draw(result, in: bounds)
        destination.restoreGState()
    }
}

private struct ConvoyAssets {
    let orbit: CGImage
    let ark: CGImage
    let cruiser: CGImage
    let frigate: CGImage

    init?(bundle: Bundle, directory: URL?) {
        func read(_ name: String, limit: Int) -> CGImage? {
            let url = directory?.appendingPathComponent(name + ".png")
                ?? bundle.url(forResource: name, withExtension: "png")
            guard let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceThumbnailMaxPixelSize: limit, kCGImageSourceShouldCacheImmediately: true]
            return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        }
        guard let orbit = read("convoy-orbit", limit: 1800),
              let ark = read("convoy-ark", limit: 560),
              let cruiser = read("convoy-cruiser", limit: 1100),
              let frigate = read("convoy-frigate", limit: 680) else { return nil }
        self.orbit = orbit
        self.ark = ark
        self.cruiser = cruiser
        self.frigate = frigate
    }
}

private struct ConvoyViewport {
    let frame: CGRect
    let backdrop: CGRect
    let height: Double
    let hullScale: Double

    init(frame: CGRect) {
        self.frame = frame
        height = 1600 * frame.height / frame.width
        hullScale = min(1, height / 835)
        // Keep the broken tip just right of centre on a vertical monitor.
        let w = max(frame.width, frame.height * 1.48)
        let h = max(frame.height, min(w / 1.6, frame.height * 1.14))
        backdrop = CGRect(x: (frame.width - w) * 0.596, y: (frame.height - h) / 2, width: w, height: h)
    }

    func project(_ p: CGPoint) -> CGPoint {
        CGPoint(x: p.x, y: p.y * height / 1000)
    }

    func mount(_ ship: ConvoyShip, _ x: Double, _ y: Double) -> CGPoint {
        let offset = ship.mount(x, y)
        let base = project(ship.center)
        return CGPoint(x: base.x + (offset.x - ship.center.x) * hullScale,
                       y: base.y + (offset.y - ship.center.y) * hullScale)
    }

    func onBackdrop(_ x: Double, _ y: Double) -> CGPoint {
        let factor = 1600 / frame.width
        return CGPoint(x: (backdrop.minX + x * backdrop.width) * factor,
                       y: (backdrop.minY + y * backdrop.height) * factor)
    }
}

/// Cached gradients are shared by lights, engine plumes and interception debris.
private enum ConvoyLight {
    static let space = CGColorSpace(name: CGColorSpace.sRGB)!

    static func color(_ rgb: UInt32, _ alpha: Double = 1) -> CGColor {
        CGColor(red: Double(rgb >> 16 & 255) / 255, green: Double(rgb >> 8 & 255) / 255,
                blue: Double(rgb & 255) / 255, alpha: convoyUnit(alpha))
    }

    static func glow(_ core: UInt32, _ tint: UInt32) -> CGGradient {
        let colors = [color(core), color(tint, 0.67), color(tint, 0.19), color(tint, 0)]
        return CGGradient(colorsSpace: space, colors: colors as CFArray,
                          locations: [0, 0.12, 0.42, 1])!
    }

    static let ion = glow(0xecffff, 0x37c9ff)
    static let copper = glow(0xfff0cc, 0xff762e)
    static let red = glow(0xffceb0, 0xff3e1f)
    static let ice = glow(0xecffff, 0x9ababf)
}

private struct ConvoyPainting {
    let c: CGContext
    let assets: ConvoyAssets
    let model: ConvoySceneModel
    let viewport: ConvoyViewport
    var t: Double { model.time }
    var now: Double { model.elapsed }
    var event: ConvoyEncounter { model.encounter }
    var scale: Double { viewport.hullScale }
    var pixel: Double { 1600 / viewport.frame.width }

    func draw() {
        drawOrbitalLights()
        drawDebris()
        let fleet = model.arks
        drawEvacuation(fleet)
        for ship in fleet where ship.length < 135 { drawShip(ship) }
        if event.reinforcement { drawShip(event.flank(at: t)) }
        drawShip(event.cruiser(at: t))
        drawShip(event.escort(at: t))
        drawPatrol()
        for wing in event.wings where t >= wing.launch && t < wing.launch + wing.duration {
            drawWing(wing)
        }
        for salvo in event.volleys where t > salvo.launch - 0.45 && t < salvo.impact + 4 {
            drawVolley(salvo)
        }
        for ship in fleet where ship.length >= 135 { drawShip(ship) }
    }

    private func glow(_ gradient: CGGradient, at p: CGPoint, _ radius: Double,
                      height: Double? = nil, alpha: Double) {
        guard alpha > 0.002, radius > 0 else { return }
        c.saveGState()
        c.setAlpha(convoyUnit(alpha))
        c.translateBy(x: p.x, y: p.y)
        if let height { c.scaleBy(x: 1, y: height / radius) }
        c.drawRadialGradient(gradient, startCenter: .zero, startRadius: 0,
                             endCenter: .zero, endRadius: radius, options: [])
        c.restoreGState()
    }

    private func dot(_ p: CGPoint, _ radius: Double, _ color: UInt32, _ alpha: Double) {
        guard alpha > 0 else { return }
        c.setFillColor(ConvoyLight.color(color, alpha))
        c.fillEllipse(in: CGRect(x: p.x - radius, y: p.y - radius, width: radius * 2, height: radius * 2))
    }

    private func stroke(_ points: [CGPoint], _ color: UInt32, _ width: Double, _ alpha: Double) {
        guard alpha > 0, points.count > 1 else { return }
        c.beginPath()
        c.addLines(between: points)
        c.setStrokeColor(ConvoyLight.color(color, alpha))
        c.setLineWidth(width)
        c.strokePath()
    }

    private func drawOrbitalLights() {
        let sun = viewport.onBackdrop(0.836, 0.705)
        let phase = sin(now / 11)
        glow(ConvoyLight.copper, at: sun, 168 + phase * 25, height: 35, alpha: 0.24 + phase * 0.11)
        glow(ConvoyLight.copper, at: sun, 490, height: 2, alpha: 0.21 + phase * 0.09)
        let beacons = [(0.091, 0.128), (0.312, 0.081), (0.418, 0.071), (0.619, 0.171),
                       (0.102, 0.446), (0.657, 0.340), (0.935, 0.414)]
        for (i, beacon) in beacons.enumerated() {
            let p = viewport.onBackdrop(beacon.0, beacon.1)
            let power = 0.5 + 0.48 * cos(now * 1.25 + Double(i) * 1.4)
            dot(p, max(1.4, pixel * 0.44), 0xffd0a6, power)
            glow(ConvoyLight.red, at: p, 10, alpha: power * 0.76)
        }

        // Tiny shuttle lights trace the lower edge of the stationary ring.
        let route = [(0.09, 0.393), (0.147, 0.316), (0.227, 0.258), (0.296, 0.221),
                     (0.368, 0.209), (0.426, 0.203), (0.484, 0.219), (0.548, 0.233),
                     (0.605, 0.266), (0.639, 0.307)]
        for i in 0..<5 {
            let pathPhase = (now / 59 + 0.2 * Double(i)).truncatingRemainder(dividingBy: 1)
            let section = pathPhase * Double(route.count - 1)
            let index = min(route.count - 2, Int(section))
            let a = route[index], b = route[index + 1]
            let point = convoyMix(viewport.onBackdrop(a.0, a.1), viewport.onBackdrop(b.0, b.1),
                                  section - Double(index))
            let power = sin(pathPhase * .pi)
            glow(ConvoyLight.ion, at: point, 11, alpha: power * 0.7)
            dot(point, 1.5, 0xd2fbff, power)
        }
    }

    private func drawDebris() {
        for i in 0..<58 {
            let k = Double(i)
            let life = (now / (68 + 7 * Double(i % 11)) + k * 0.61803).truncatingRemainder(dividingBy: 1)
            let fromRight = i % 4 == 0
            let x = fromRight ? 0.94 - life * 0.22 : 0.656 + life * (0.14 + 0.09 * cos(k * 35))
            let y = (fromRight ? 0.42 : 0.313) + life * (sin(k * 7.3) * 0.21 + 0.048)
            let p = viewport.onBackdrop(x, y)
            guard p.x > -15, p.x < 1615 else { continue }
            let r = (0.55 + Double(i % 6) * 0.46) * (i % 9 == 0 ? 2.4 : 1)
            let angle = k * 3.84 + now / (4 + Double(i % 7))
            let opacity = sin(life * .pi)
            let tail = CGPoint(x: p.x + cos(angle) * r * 2.2, y: p.y + sin(angle) * r * 2.2)
            stroke([p, tail], 0x030f19, r, 0.95 * opacity)
            stroke([p, convoyMix(p, tail, 0.62)], i % 3 == 0 ? 0xdea67f : 0x81b3c9,
                   max(0.58, r * 0.26), opacity * (0.54 + 0.4 * cos(angle)))
        }
    }

    /// Two bays in the arc send short flights to passing arks. Deriving flight
    /// progress from the receiving hull avoids drift during emergency acceleration.
    private func drawEvacuation(_ fleet: [ConvoyShip]) {
        let bays = [viewport.onBackdrop(0.344, 0.229), viewport.onBackdrop(0.482, 0.228)]
        for bay in bays {
            glow(ConvoyLight.ion, at: bay, 30, height: 12, alpha: 0.65)
            stroke([CGPoint(x: bay.x - 8, y: bay.y), CGPoint(x: bay.x + 8, y: bay.y)],
                   0xabedff, 2.4, 0.95)
        }
        for (index, ark) in fleet.enumerated() {
            let bay = bays[index % 2]
            let startX = 180.0 + Double(index % 3) * 117
            let distance = 565.0 + 48 * Double(index)
            for shuttle in 0..<2 {
                let progress = (ark.center.x - startX - Double(shuttle) * 74) / distance
                guard progress > 0, progress < 1 else { continue }
                let dock = viewport.mount(ark, -0.10 + 0.17 * Double(shuttle), -0.052)
                let exit = CGPoint(x: bay.x + 4, y: bay.y + 0.21 * viewport.height)
                let approach = CGPoint(x: dock.x - 155 * scale, y: dock.y - 36 * scale)
                func path(_ u: Double) -> CGPoint {
                    let a = convoyMix(bay, exit, u)
                    let b = convoyMix(exit, approach, u)
                    let d = convoyMix(approach, dock, u)
                    return convoyMix(convoyMix(a, b, u), convoyMix(b, d, u), u)
                }
                let p = path(progress)
                let next = path(progress + 0.002)
                let angle = atan2(next.y - p.y, next.x - p.x)
                let alpha = convoyEase(progress / 0.07) * convoyEase((1 - progress) / 0.08)
                let size = (19 + 0.052 * ark.length) * scale
                let trail = (0...6).map { path(max(0, progress - Double($0) * 0.014)) }
                stroke(trail, 0x9beaff, max(1.0, pixel * 0.5), 0.32 * alpha)
                c.saveGState()
                c.translateBy(x: p.x, y: p.y)
                c.rotate(by: angle)
                c.scaleBy(x: size, y: size)
                glow(ConvoyLight.ion, at: CGPoint(x: -0.56, y: 0), 0.62, height: 0.24, alpha: 0.9 * alpha)
                c.setAlpha(alpha)
                c.setFillColor(ConvoyLight.color(0x677a89))
                c.fill(CGRect(x: -0.38, y: -0.21, width: 0.57, height: 0.42))
                c.setFillColor(ConvoyLight.color(0xffdfae))
                c.fillEllipse(in: CGRect(x: -0.13, y: -0.16, width: 0.6, height: 0.32))
                c.fill(CGRect(x: -0.42, y: -0.12, width: 0.52, height: 0.19))
                c.setFillColor(ConvoyLight.color(0x263e50))
                c.fill(CGRect(x: 0.17, y: -0.08, width: 0.2, height: 0.14))
                c.restoreGState()
            }
        }
    }

    private func drawShip(_ ship: ConvoyShip) {
        let p = viewport.project(ship.center)
        let size = ship.length * scale
        guard ship.opacity > 0.001, p.x + size > 0, p.x - size < 1600,
              p.y - size / 2 < viewport.height else { return }
        let image: CGImage
        let engines: [Double]
        let beacon: CGPoint
        switch ship.hull {
        case .ark:
            image = assets.ark
            engines = [-0.047, 0.034]
            beacon = CGPoint(x: 0.298, y: -0.07)
        case .frigate:
            image = assets.frigate
            engines = [-0.016, 0.072]
            beacon = CGPoint(x: -0.143, y: -0.148)
        case .cruiser:
            image = assets.cruiser
            engines = [-0.056, -0.018, 0.02, 0.057]
            beacon = CGPoint(x: 0.341, y: -0.158)
        }
        let enemy = ship.hull == .cruiser
        let sign = enemy ? 1.0 : -1.0
        let tint = enemy ? ConvoyLight.red : ConvoyLight.ion
        let exhaustColor: UInt32 = enemy ? 0xff9167 : 0x7ceeff
        let power = ship.opacity * ship.throttle * (0.95 + 0.05 * sin(now * 2.4 + size))
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: ship.angle)
        for engine in engines {
            let at = CGPoint(x: sign * size * 0.491, y: size * engine)
            let reach = size * (enemy ? 0.21 : 0.40)
            let end = CGPoint(x: at.x + sign * reach * (0.5 + ship.throttle), y: at.y)
            let middle = convoyMix(at, end, 0.33)
            glow(tint, at: middle, reach, height: size * 0.058, alpha: power * 0.67)
            stroke([at, end], exhaustColor, max(0.9, size * 0.009), 0.11 * power)
            stroke([at, middle], exhaustColor, max(1.0, size * 0.015), 0.44 * power)
            glow(tint, at: at, reach * 0.61, height: size * 0.08, alpha: 0.84 * power)
        }
        c.saveGState()
        c.scaleBy(x: 1, y: -1)
        c.setAlpha(ship.opacity)
        let h = size * Double(image.height) / Double(image.width)
        c.draw(image, in: CGRect(x: -size / 2, y: -h / 2, width: size, height: h))
        c.restoreGState()
        for engine in engines {
            let at = CGPoint(x: sign * size * 0.494, y: size * engine)
            glow(tint, at: at, size * 0.09, height: size * 0.058, alpha: power)
            stroke([CGPoint(x: at.x, y: at.y - size * 0.013),
                    CGPoint(x: at.x, y: at.y + size * 0.013)],
                   enemy ? 0xffe6c6 : 0xd7fcff, max(1.1, size * 0.009), power)
        }

        let lamp = CGPoint(x: beacon.x * size, y: beacon.y * size)
        let pulse = ship.opacity * (0.45 + 0.42 * cos(now * 1.72 + size))
        glow(tint, at: lamp, max(5, size * 0.032), alpha: pulse)
        dot(lamp, max(0.7, size * 0.003), 0xffefe2, pulse)
        if ship.damage > 0 {
            let breach = CGPoint(x: -0.18 * size, y: 0)
            let power = ship.damage * ship.opacity
            glow(ConvoyLight.copper, at: breach, 0.23 * size, alpha: 0.42 * power)
            for i in 0..<18 {
                let k = Double(i)
                let age = (now / (2.5 + 0.2 * (k.truncatingRemainder(dividingBy: 6)))
                           + k * 0.618).truncatingRemainder(dividingBy: 1)
                let p = CGPoint(x: breach.x + size * age * (cos(k * 13.1) * 0.19 - 0.1),
                                y: size * age * (sin(k * 17) * 0.15 - 0.15))
                glow(ConvoyLight.copper, at: p, size * (0.018 + age * 0.082),
                     alpha: (1 - age) * power * 0.8)
            }
        }
        c.restoreGState()
    }

    /// The small patrol is visible even during the first, quiet approach.
    private func drawPatrol() {
        for i in 0..<2 {
            let age = (now / 29 + Double(i) * 0.5 + 0.25).truncatingRemainder(dividingBy: 1)
            let x = -175 + age * 1980
            let y = (i == 0 ? 609.0 : 785.0) + 35 * sin(age * 5 + Double(i))
            let angle = atan2(175 * cos(age * 5 + Double(i)), 1980)
            for offset in [CGPoint.zero, CGPoint(x: -39, y: -16), CGPoint(x: -46, y: 16)] {
                let p = viewport.project(CGPoint(x: x + offset.x, y: y + offset.y))
                fighter(at: p, angle: angle, hostile: false, size: 15 + Double(i) * 5, opacity: 0.92)
            }
        }
    }

    private func fighter(at p: CGPoint, angle: Double, hostile: Bool, size: Double, opacity: Double) {
        guard p.x > -70, p.x < 1670, opacity > 0.003 else { return }
        let w = size * scale
        let tint = hostile ? ConvoyLight.red : ConvoyLight.ion
        c.saveGState()
        c.translateBy(x: p.x, y: p.y)
        c.rotate(by: angle)
        c.scaleBy(x: w, y: w)
        let tail = CGPoint(x: -0.4, y: 0)
        glow(tint, at: CGPoint(x: -0.95, y: 0), 1.5, height: 0.17, alpha: opacity * 0.75)
        stroke([tail, CGPoint(x: -1.65, y: 0)], hostile ? 0xf68b62 : 0x72d7ff, 0.05, opacity * 0.45)
        let wing = hostile ? 0.42 : 0.33
        c.beginPath()
        c.move(to: CGPoint(x: 0.62, y: 0))
        c.addLine(to: CGPoint(x: 0.06, y: -0.12))
        c.addLine(to: CGPoint(x: -0.29, y: -wing))
        c.addLine(to: CGPoint(x: -0.51, y: -wing))
        c.addLine(to: CGPoint(x: -0.4, y: -0.11))
        c.addLine(to: CGPoint(x: -0.29, y: 0))
        c.addLine(to: CGPoint(x: -0.4, y: 0.11))
        c.addLine(to: CGPoint(x: -0.51, y: wing))
        c.addLine(to: CGPoint(x: -0.29, y: wing))
        c.addLine(to: CGPoint(x: 0.06, y: 0.12))
        c.closePath()
        c.setFillColor(ConvoyLight.color(hostile ? 0x9d6459 : 0x6a8290, opacity))
        c.fillPath()
        stroke([CGPoint(x: -0.33, y: -wing), CGPoint(x: 0.06, y: -0.12), CGPoint(x: 0.55, y: 0), tail],
               hostile ? 0xffccb3 : 0xc3e6ee, 0.073, opacity)
        stroke([CGPoint(x: -0.19, y: 0.07), CGPoint(x: 0.25, y: 0.05)], 0x09131f, 0.114, opacity)
        glow(tint, at: tail, 0.31, alpha: opacity)
        c.restoreGState()
    }

    private func drawWing(_ wing: ConvoyWing) {
        let progress = (t - wing.launch) / wing.duration
        let power = convoyEase(progress / 0.09) * convoyEase((1 - progress) / 0.14)
        let tint: UInt32 = wing.hostile ? 0xff733b : 0x41cfff
        for index in 0..<wing.count {
            let i = Double(index)
            let spread = i - Double(wing.count - 1) / 2
            let delay = 0.009 * abs(spread) + 0.004 * i
            func point(_ phase: Double) -> CGPoint {
                let pos = event.flight(wing, progress: phase - delay)
                let formation = sin(convoyUnit(phase) * .pi)
                return viewport.project(CGPoint(x: pos.x - abs(spread) * 12 * formation,
                                                y: pos.y + spread * 16 * formation))
            }
            let p = point(progress)
            let before = point(progress - 0.003)
            let angle = atan2(p.y - before.y, p.x - before.x)
            for segment in 0..<4 {
                let u = Double(segment)
                let path = (0...4).map { point(progress - 0.016 * (u + Double($0) / 4)) }
                stroke(path, tint, max(pixel * 0.65, 1.5 - u * 0.21), power * (0.42 - u * 0.10))
            }
            fighter(at: p, angle: angle, hostile: wing.hostile, size: 19 + 6 * sin(progress * .pi),
                    opacity: power)
        }
    }

    private func drawVolley(_ shot: ConvoyVolley) {
        let age = t - shot.launch
        let travel = age / shot.duration
        let path = event.trajectory(shot, mount: viewport.mount, verticalScale: viewport.height / 1000)
        let origin = path.start
        let target = path.end
        let tint = shot.hostile ? ConvoyLight.red : ConvoyLight.ion
        let color: UInt32 = shot.hostile ? 0xff6138 : 0x41c8ff
        let core: UInt32 = shot.hostile ? 0xffdca9 : 0xddffff
        let strength = shot.decisive ? 1.0 : 0.78
        if age < 0.58 {
            let hot = strength * convoyEase((age + 0.45) / 0.55) * convoyEase((0.58 - age) / 0.48)
            glow(tint, at: origin, 57, alpha: hot)
            glow(tint, at: origin, 104, height: 3.5, alpha: hot * 0.64)
        }
        guard age >= 0 else { return }
        if travel < 1.38 {
            let opacity = strength * convoyEase((1.38 - travel) / 0.38)
            let head = path.point(travel)
            if shot.missile {
                for j in 0..<7 {
                    let points = (0...3).map { k in
                        path.point(travel - 0.045 * (Double(j) + Double(k) / 3))
                    }
                    stroke(points, color, 3.4 - 0.4 * Double(j), opacity * (0.62 - 0.085 * Double(j)))
                }
                if travel < 1 {
                    glow(tint, at: head, 23, alpha: opacity)
                    dot(head, 2.7, core, opacity)
                }
            } else {
                // Three short projectiles, each travelling the full distance.
                for k in 0..<3 {
                    let phase = travel - Double(k) * 0.095
                    guard phase > 0, phase < 1.15 else { continue }
                    let front = path.point(phase)
                    let back = path.point(phase - 0.14)
                    let offset = Double(k) * 5 - 5
                    let a = CGPoint(x: back.x, y: back.y + offset)
                    let b = CGPoint(x: front.x, y: front.y + offset)
                    stroke([a,b], color, 7.0, opacity * 0.21)
                    stroke([a,b], color, 3.1, opacity)
                    stroke([convoyMix(a, b, 0.20), b], core, 1.4, opacity)
                    glow(tint, at: b, 11, alpha: opacity * 0.83)
                }
            }
            if shot.intercepted, travel > 0.51 {
                let ship = shot.hostile ? event.escort(at: t) : event.cruiser(at: t)
                let mount = viewport.mount(ship, shot.hostile ? 0.24 : -0.3, -0.02)
                let counterColor: UInt32 = shot.hostile ? 0x92eaff : 0xff956b
                for index in 0..<4 {
                    let u = (travel - 0.51) * 2.65 - Double(index) * 0.106
                    guard u > 0, u < 1.1 else { continue }
                    let start = convoyMix(mount, target, convoyUnit(u - 0.075))
                    let end = convoyMix(mount, target, convoyUnit(u))
                    stroke([start,end], counterColor, max(1.25, pixel * 0.7), opacity)
                }
            }
        }
        if travel >= 1 { drawImpact(shot, at: target, age: t - shot.impact) }
    }

    private func drawImpact(_ shot: ConvoyVolley, at p: CGPoint, age: Double) {
        let size = (shot.decisive ? 156.0 : shot.missile ? 95.0 : 64.0) * scale
        let life = age / (shot.decisive ? 3.9 : 2.15)
        guard life < 1 else { return }
        let light = convoyEase(age / 0.18) * pow(1 - life, 2)
        let tint = shot.intercepted ? ConvoyLight.ion : ConvoyLight.copper
        let power = shot.decisive ? 1.0 : 0.76
        let radius = size * (0.36 + sqrt(life))
        glow(tint, at: p, radius * 2.3, alpha: light * power * 0.46)
        glow(tint, at: p, radius, alpha: light * power)
        glow(tint, at: p, radius * 2, height: size * 0.047, alpha: light * power * 0.77)
        let reflection = viewport.onBackdrop(0.34 + 0.28 * convoyUnit(p.x / 1600), 0.213)
        glow(tint, at: reflection, size * 2.4, height: size * 1.3, alpha: light * 0.25)
        if shot.intercepted {
            c.setStrokeColor(ConvoyLight.color(0x9bd8f2, light * 0.52))
            c.setLineWidth(1.4)
            c.strokeEllipse(in: CGRect(x: p.x - radius, y: p.y - radius * 0.48,
                                       width: radius * 2, height: radius * 0.96))
        }
        for i in 0..<(shot.decisive ? 30 : 13) {
            let k = Double(i)
            let angle = k * 2.4 + shot.launch
            let speed = 0.52 + 0.46 * sin(k * 13.79 + shot.bend)
            let dx = cos(angle) * size * 1.8 * speed
            let dy = sin(angle) * size * 1.25 * speed
            let head = CGPoint(x: p.x + dx * life, y: p.y + dy * life)
            let tail = convoyMix(p, head, 0.77 + 0.22 * life)
            stroke([tail, head], shot.intercepted ? 0xc3eeff : 0xffcd85,
                   max(1, pixel * 0.6), light)
            if i % 4 == 0 { glow(tint, at: head, size * 0.12, alpha: light * 0.66) }
        }
    }
}
