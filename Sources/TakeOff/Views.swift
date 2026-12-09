import AppKit
import SwiftUI

enum Palette {
    /// Ice: a near-white with no hue cast, used for frost, highlights and the rim.
    static let ice = Color(red: 0.975, green: 0.98, blue: 0.985)
    static let expoOut = Animation.timingCurve(0.16, 1, 0.3, 1, duration: 0.36)
}

/// A fine, static crystalline grain that makes the blur read as frosted ice rather than smoke.
enum FrostGrain {
    static let image: NSImage = {
        let side = 160
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                   bitsPerSample: 8, samplesPerPixel: 2, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceWhite, bytesPerRow: side * 2, bitsPerPixel: 16)!
        let bytes = rep.bitmapData!
        var seed: UInt32 = 0x9E3779B9
        for i in 0..<(side * side) {
            seed ^= seed << 13; seed ^= seed >> 17; seed ^= seed << 5
            bytes[i * 2] = UInt8(truncatingIfNeeded: seed)            // gray
            bytes[i * 2 + 1] = UInt8(truncatingIfNeeded: seed >> 8) % 46 // alpha 0-45
        }
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(rep)
        return image
    }()
}

// MARK: - Liquid rim shape

/// A rounded rectangle whose perimeter is displaced along its normal by slow travelling waves,
/// plus a swell where the selection just landed and a softer one under the pointer.
struct LiquidShape: Shape {
    var time: Double
    var energy: Double
    var focus: CGPoint?
    var pointer: CGPoint?
    var radius: CGFloat = 30
    var samples = 360

    func path(in rect: CGRect) -> Path {
        let r = rect.insetBy(dx: 3, dy: 3)
        let rad = min(radius, r.width / 2, r.height / 2)
        var pts: [CGPoint] = []
        pts.reserveCapacity(samples)
        let tau = Double.pi * 2

        for i in 0..<samples {
            let s = Double(i) / Double(samples)
            let (p, n) = perimeter(r, rad, s)
            var d = 1.0 * sin(s * tau * 5 + time * 1.5)
                + 0.6 * sin(s * tau * 9 - time * 2.2)
                + 0.35 * sin(s * tau * 14 + time * 0.8)
            if let f = focus, energy > 0.001 {
                let dist = hypot(p.x - f.x, p.y - f.y)
                let g = exp(-(dist * dist) / (2 * 110 * 110))
                d += energy * g * (6.5 + 2.5 * sin(dist * 0.08 - time * 10))
            }
            if let q = pointer {
                let dist = hypot(p.x - q.x, p.y - q.y)
                d += 2.6 * exp(-(dist * dist) / (2 * 70 * 70))
            }
            pts.append(CGPoint(x: p.x + n.dx * d, y: p.y + n.dy * d))
        }

        var path = Path()
        func mid(_ a: CGPoint, _ b: CGPoint) -> CGPoint { CGPoint(x: (a.x + b.x) / 2, y: (a.y + b.y) / 2) }
        path.move(to: mid(pts[samples - 1], pts[0]))
        for i in 0..<samples {
            path.addQuadCurve(to: mid(pts[i], pts[(i + 1) % samples]), control: pts[i])
        }
        path.closeSubpath()
        return path
    }

    /// Point and outward normal at fraction `s` along a rounded rect's perimeter (y-down).
    private func perimeter(_ r: CGRect, _ rad: CGFloat, _ s: Double) -> (CGPoint, CGVector) {
        let w = r.width - 2 * rad, h = r.height - 2 * rad, arc = .pi * rad / 2
        var d = CGFloat(s) * (2 * w + 2 * h + 4 * arc)
        func corner(_ cx: CGFloat, _ cy: CGFloat, _ start: CGFloat, _ t: CGFloat) -> (CGPoint, CGVector) {
            let a = start + (t / arc) * (.pi / 2)
            return (CGPoint(x: cx + rad * cos(a), y: cy + rad * sin(a)), CGVector(dx: cos(a), dy: sin(a)))
        }
        if d < w { return (CGPoint(x: r.minX + rad + d, y: r.minY), CGVector(dx: 0, dy: -1)) }; d -= w
        if d < arc { return corner(r.maxX - rad, r.minY + rad, -.pi / 2, d) }; d -= arc
        if d < h { return (CGPoint(x: r.maxX, y: r.minY + rad + d), CGVector(dx: 1, dy: 0)) }; d -= h
        if d < arc { return corner(r.maxX - rad, r.maxY - rad, 0, d) }; d -= arc
        if d < w { return (CGPoint(x: r.maxX - rad - d, y: r.maxY), CGVector(dx: 0, dy: 1)) }; d -= w
        if d < arc { return corner(r.minX + rad, r.maxY - rad, .pi / 2, d) }; d -= arc
        if d < h { return (CGPoint(x: r.minX, y: r.maxY - rad - d), CGVector(dx: -1, dy: 0)) }; d -= h
        return corner(r.minX + rad, r.minY + rad, .pi, min(d, arc))
    }
}

// MARK: - Finish

/// The panel's material, per system appearance.
/// Dark: smoked fluted glass with ember and deep-blue light blooming through the ribs.
/// Light: a thick, milky frosted-acrylic slab whose edges catch a pastel iridescence.
struct Finish {
    let dark: Bool
    /// Two colours sampled from the wallpaper; when present they replace the default light.
    var accents: [NSColor]? = nil

    private func pastel(_ c: NSColor, _ amount: CGFloat) -> Color {
        Color(nsColor: c.blended(withFraction: amount, of: NSColor(srgbRed: 0.98, green: 0.98, blue: 0.985, alpha: 1)) ?? c)
    }

    var material: NSVisualEffectView.Material { dark ? .hudWindow : .fullScreenUI }
    var body: Color {
        dark ? Color(red: 0.04, green: 0.045, blue: 0.05).opacity(0.46) : Palette.ice.opacity(0.26)
    }
    /// Colours of the light caught inside the slab's edge.
    var spectrum: [Color] {
        if let a = accents, a.count == 2 {
            return dark
                ? [Color(nsColor: a[0]), pastel(a[0], 0.3), Color(nsColor: a[1]), pastel(a[1], 0.3), Color(nsColor: a[0])]
                : [pastel(a[0], 0.6), pastel(a[1], 0.6), Palette.ice, pastel(a[0], 0.45), pastel(a[1], 0.7), pastel(a[0], 0.6)]
        }
        return dark
            ? [Color(red: 1.0, green: 0.47, blue: 0.15), Color(red: 0.98, green: 0.63, blue: 0.32),
               Color(red: 0.1, green: 0.34, blue: 0.74), Color(red: 0.2, green: 0.5, blue: 0.92),
               Color(red: 1.0, green: 0.47, blue: 0.15)]
            : [Color(red: 1.0, green: 0.79, blue: 0.92), Color(red: 0.82, green: 0.8, blue: 1.0),
               Color(red: 0.74, green: 0.96, blue: 0.92), Color(red: 1.0, green: 0.97, blue: 0.76),
               Color(red: 1.0, green: 0.83, blue: 0.79), Color(red: 1.0, green: 0.79, blue: 0.92)]
    }
    var edgeGlow: Double { dark ? 0.16 : 0.9 }
    /// Soft light drifting behind the ribs.
    var blooms: [Color] {
        if let a = accents, a.count == 2 {
            return dark ? a.map { Color(nsColor: $0).opacity(0.36) } : a.map { pastel($0, 0.55).opacity(0.3) }
        }
        return dark ? [Color(red: 1.0, green: 0.45, blue: 0.12).opacity(0.36), Color(red: 0.08, green: 0.36, blue: 0.85).opacity(0.36)]
             : [Color(red: 0.74, green: 0.96, blue: 0.9).opacity(0.22), Color(red: 1.0, green: 0.8, blue: 0.92).opacity(0.22)]
    }
    var hairline: Color { dark ? Palette.ice.opacity(0.2) : Palette.ice.opacity(0.95) }
    var ribLight: Color { dark ? Palette.ice.opacity(0.06) : Palette.ice.opacity(0.32) }
    var ribShade: Color { dark ? Color.black.opacity(0.22) : Color(red: 0.35, green: 0.37, blue: 0.4).opacity(0.05) }
    var pocket: Color { dark ? Palette.ice.opacity(0.08) : Color(red: 0.1, green: 0.11, blue: 0.12).opacity(0.055) }
    var shadow: (Color, CGFloat, CGFloat) { dark ? (.black.opacity(0.55), 40, 20) : (.black.opacity(0.16), 28, 16) }
}

// MARK: - Glass

struct VisualEffect: NSViewRepresentable {
    var material: NSVisualEffectView.Material
    var dark: Bool
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.blendingMode = .behindWindow
        v.state = .active
        updateNSView(v, context: context)
        return v
    }
    func updateNSView(_ v: NSVisualEffectView, context: Context) {
        v.material = material
        v.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
    }
}

struct LiquidBackdrop: View {
    @ObservedObject var model: SwitcherModel
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let finish = Finish(dark: scheme == .dark, accents: Prefs.matchWallpaper ? model.accents : nil)
        TimelineView(.animation(minimumInterval: 1.0 / 60.0, paused: !model.visible)) { ctx in
            let t = ctx.date.timeIntervalSinceReferenceDate
            let energy = model.energy(at: ctx.date)
            let liquid = LiquidShape(time: t, energy: energy,
                                     focus: model.layout.center(model.selected), pointer: model.pointer)
            GeometryReader { geo in
            // The edge is sampled once per frame; every layer below reuses this path.
            let shape = liquid.path(in: CGRect(origin: .zero, size: geo.size))
            ZStack {
                // Deep frost, then Liquid Glass refraction where the OS has it.
                ZStack {
                    VisualEffect(material: finish.material, dark: finish.dark).clipShape(shape)
                    if #available(macOS 26.0, *) {
                        Color.clear.glassEffect(.regular, in: shape)
                    }
                }
                .shadow(color: finish.shadow.0, radius: finish.shadow.1, y: finish.shadow.2)

                shape.fill(finish.body)
                blooms(t, finish).clipShape(shape)
                Ribs(light: finish.ribLight, shade: finish.ribShade).clipShape(shape)
                Image(nsImage: FrostGrain.image).resizable(resizingMode: .tile)
                    .blendMode(.overlay).opacity(finish.dark ? 0.6 : 1)
                    .clipShape(shape)

                // Iridescent light trapped in the slab's edge, slowly turning; flares on selection.
                shape.stroke(AngularGradient(colors: finish.spectrum, center: .center, angle: .degrees(t * 14)),
                             lineWidth: 18)
                    .blur(radius: 16)
                    .opacity(finish.edgeGlow * (0.85 + 0.3 * energy))
                    .clipShape(shape)
                    .blendMode(finish.dark ? .plusLighter : .normal)

                // Bevel: bright upper lip, hairline all round.
                shape.stroke(LinearGradient(colors: [finish.hairline, finish.hairline.opacity(0.25)],
                                            startPoint: .top, endPoint: .bottom), lineWidth: 1)
            }
            }
        }
    }

    /// Two soft lights drifting slowly behind the glass.
    private func blooms(_ t: Double, _ f: Finish) -> some View {
        Canvas { ctx, size in
            for (k, color) in f.blooms.enumerated() {
                let fk = Double(k)
                let x = size.width * (0.5 + 0.32 * sin(t * 0.16 + fk * 2.6))
                let y = size.height * (0.55 + 0.25 * cos(t * 0.13 + fk * 1.7))
                let r = max(size.width * 0.34, size.height * 0.7)
                ctx.fill(Path(CGRect(origin: .zero, size: size)),
                         with: .radialGradient(Gradient(colors: [color, .clear]),
                                               center: CGPoint(x: x, y: y), startRadius: 0, endRadius: r))
            }
        }
        .blendMode(f.dark ? .plusLighter : .normal)
        .allowsHitTesting(false)
    }
}

/// Vertical reeded-glass flutes. Static: SwiftUI skips `body` while `light` and `shade` are unchanged,
/// so the Canvas is not redrawn on each animation frame.
private struct Ribs: View {
    let light: Color
    let shade: Color

    var body: some View {
        Canvas { ctx, size in
            let pitch: CGFloat = 11
            var x: CGFloat = 0
            while x < size.width {
                let rect = CGRect(x: x, y: 0, width: pitch, height: size.height)
                ctx.fill(Path(rect), with: .linearGradient(
                    Gradient(stops: [.init(color: light, location: 0), .init(color: .clear, location: 0.45),
                                     .init(color: shade, location: 1)]),
                    startPoint: CGPoint(x: rect.minX, y: 0), endPoint: CGPoint(x: rect.maxX, y: 0)))
                x += pitch
            }
        }
        .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.18),
                                     .init(color: .black, location: 0.82), .init(color: .clear, location: 1)],
                             startPoint: .top, endPoint: .bottom))
        .allowsHitTesting(false)
    }
}

// MARK: - Tiles

struct TileView: View {
    let item: WindowItem
    let thumb: NSImage?
    let selected: Bool
    let layout: GridLayout
    let ns: Namespace.ID
    var usage: AppUsage?
    var badge = 0
    var idle = false
    var asleep = false
    @Environment(\.colorScheme) private var scheme

    /// Fill of the usage bar, or nil while the app is calm (CPU over 50% or memory over 2 GB).
    private var load: Double? {
        guard Prefs.insights, let u = usage else { return nil }
        let cpu = (u.cpu ?? 0) > 50 ? min((u.cpu ?? 0) / 100, 1) : 0
        let mem = u.memory > 2 << 30 ? min(Double(u.memory) / Double(8 << 30), 1) : 0
        return max(cpu, mem) > 0 ? max(cpu, mem, 0.08) : nil
    }

    var body: some View {
        let finish = Finish(dark: scheme == .dark)
        ZStack {
            if selected {
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(finish.pocket)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [finish.hairline, finish.hairline.opacity(0.1)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .matchedGeometryEffect(id: "droplet", in: ns)
            }
            content.padding(layout.thumbs ? 10 : 18)
            if asleep {
                // Frost over a frozen app.
                RoundedRectangle(cornerRadius: 12, style: .continuous)
                    .fill(Palette.ice.opacity(finish.dark ? 0.2 : 0.5))
                    .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .strokeBorder(Palette.ice.opacity(0.55), lineWidth: 0.75))
                    .padding(5)
                    .allowsHitTesting(false)
                if layout.cell.width >= 84 {
                    Text("ASLEEP")
                        .font(.system(size: 8, weight: .semibold)).tracking(1.2)
                        .foregroundStyle(.primary.opacity(0.75))
                        .frame(maxHeight: .infinity, alignment: .bottom)
                        .padding(.bottom, 9)
                }
            }
            if let load {
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.primary.opacity(0.12))
                    Capsule().fill(Color.primary.opacity(0.6)).frame(width: layout.cell.width * 0.4 * load)
                }
                .frame(width: layout.cell.width * 0.4, height: 3)
                .frame(maxHeight: .infinity, alignment: .bottom)
                .padding(.bottom, layout.thumbs ? 4 : 7)
            }
        }
        .overlay(alignment: .topTrailing) {
            if badge > 1 {
                Text("\(badge)")
                    .font(.system(size: 10, weight: .semibold))
                    .padding(.horizontal, 6).padding(.vertical, 2)
                    .background(Capsule().fill(finish.dark ? Color.white.opacity(0.2) : Color.black.opacity(0.1)))
                    .padding(6)
            }
        }
        .frame(width: layout.cell.width, height: layout.cell.height)
        .scaleEffect(selected ? 1 : 0.965)
        .opacity((item.isMinimized || item.isHidden ? 0.55 : (selected ? 1 : 0.88)) * (idle ? 0.7 : 1))
        .contentShape(Rectangle())
    }

    @ViewBuilder private var content: some View {
        if layout.thumbs && thumb == nil {
            // No preview available (app without windows, or capture pending): a single centred icon.
            Image(nsImage: item.icon).resizable().interpolation(.high).frame(width: 64, height: 64)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if layout.thumbs {
            ZStack(alignment: .bottomLeading) {
                Image(nsImage: thumb!).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .strokeBorder(Palette.ice.opacity(0.18), lineWidth: 0.5))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                Image(nsImage: item.icon).resizable().frame(width: 30, height: 30)
                    .shadow(color: .black.opacity(0.3), radius: 4, y: 2)
                    .offset(x: -6, y: 6)
            }
        } else {
            Image(nsImage: item.icon).resizable().interpolation(.high).aspectRatio(contentMode: .fit)
        }
    }
}

/// A compact row for the list tier: icon, title, app, memory, CPU.
struct ListRowView: View {
    let item: WindowItem
    let usage: AppUsage?
    let selected: Bool
    let layout: GridLayout
    let ns: Namespace.ID
    var idle = false
    var asleep = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let finish = Finish(dark: scheme == .dark)
        ZStack {
            if selected {
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(finish.pocket)
                    .overlay(
                        RoundedRectangle(cornerRadius: 9, style: .continuous)
                            .strokeBorder(LinearGradient(colors: [finish.hairline, finish.hairline.opacity(0.1)],
                                                         startPoint: .top, endPoint: .bottom), lineWidth: 1))
                    .matchedGeometryEffect(id: "droplet", in: ns)
            }
            HStack(spacing: 8) {
                Image(nsImage: item.icon).resizable().interpolation(.high).frame(width: 20, height: 20)
                Text(item.displayTitle).lineLimit(1).truncationMode(.tail)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Text(asleep ? "ASLEEP" : item.appName).lineLimit(1).foregroundStyle(.secondary)
                    .frame(width: 78, alignment: .leading)
                Text(usage.map { Usage.memory($0.memory) } ?? "").foregroundStyle(.secondary)
                    .frame(width: 52, alignment: .trailing)
                Text(usage?.cpu.map { "\(Int($0.rounded()))%" } ?? "").foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
            .font(.system(size: 11))
            .padding(.horizontal, 10)
        }
        .frame(width: layout.cell.width, height: layout.cell.height)
        .opacity((item.isMinimized || item.isHidden || asleep ? 0.55 : (selected ? 1 : 0.88)) * (idle ? 0.7 : 1))
        .contentShape(Rectangle())
    }
}

enum Usage {
    static func memory(_ bytes: UInt64) -> String {
        let mb = Double(bytes) / 1_048_576
        return mb >= 1024 ? String(format: "%.1f GB", mb / 1024) : "\(Int(mb.rounded())) MB"
    }

    /// 3H, 12M, 2D. Nil under a minute.
    static func duration(_ seconds: TimeInterval) -> String? {
        let m = Int(seconds / 60)
        if m < 1 { return nil }
        if m < 60 { return "\(m)M" }
        if m < 60 * 48 { return "\(m / 60)H" }
        return "\(m / 1440)D"
    }
}

/// Title in tracked uppercase grotesk; below it a stats row (selected app, hairline, system) and the key hints.
struct CaptionView: View {
    @ObservedObject var model: SwitcherModel

    private var appLine: String {
        guard let item = model.selectedItem, let active = model.activeItem else { return "" }
        var parts = [item.appName.uppercased()]
        if active.axWindow == nil { parts.append("NO WINDOWS") }
        if active.isFullScreen { parts.append("FULL SCREEN") }
        if active.isMinimized { parts.append("MINIMIZED") }
        if active.isHidden { parts.append("HIDDEN") }
        let asleep = model.asleep.contains(item.pid)
        let idleTime = model.idle[item.pid]
        if asleep { parts.append("ASLEEP") }
        if let t = idleTime, let text = Usage.duration(t) { parts.append("IDLE \(text)") }
        if model.grouped, let m = model.members[item.pid], m.count > 1 {
            parts.append("\(min(model.memberIndex, m.count - 1) + 1) / \(m.count)")
        } else if Prefs.insights {
            let n = model.windowCount(item.pid)
            if n > 0 { parts.append("\(n) \(n == 1 ? "WINDOW" : "WINDOWS")") }
        }
        guard Prefs.insights else { return parts.joined(separator: " · ") }
        if let u = model.usage[item.pid] {
            parts.append(Usage.memory(u.memory).uppercased())
            if let cpu = u.cpu { parts.append("\(Int(cpu.rounded()))% CPU") }
        }
        if let up = NSRunningApplication(processIdentifier: item.pid)?.launchDate,
           let text = Usage.duration(Date().timeIntervalSince(up)) { parts.append("UP \(text)") }
        if idleTime == nil, let idle = Insights.shared.idle(item.pid), let text = Usage.duration(idle) {
            parts.append("IDLE \(text)")
        }
        return parts.joined(separator: " · ")
    }

    private var systemLine: String? {
        guard Prefs.insights, let s = model.system else { return nil }
        var parts: [String] = []
        if let cpu = s.cpu { parts.append("CPU \(Int(cpu.rounded()))%") }
        if let gpu = s.gpu { parts.append("GPU \(Int(gpu.rounded()))%") }
        parts.append("MEM \(s.pressure.rawValue)")
        if s.hot { parts.append("HOT") }
        return parts.joined(separator: " · ")
    }

    private var hints: String {
        let windowless = model.activeItem?.axWindow == nil
        var sleep = ""
        if let item = model.activeItem {
            if model.asleep.contains(item.pid) {
                sleep = "⌘S WAKE   "
            } else if let app = NSRunningApplication(processIdentifier: item.pid), Freezer.canSleep(app) {
                sleep = "⌘S SLEEP   "
            }
        }
        let keys = windowless ? "⌘H HIDE   \(sleep)⌘Q QUIT   ESC" : "⌘W CLOSE   ⌘M MIN   \(sleep)⌘Q QUIT   ESC"
        return model.grouped ? "⌘` WINDOW   " + keys : keys
    }

    var body: some View {
        let item = model.activeItem
        VStack(alignment: .leading, spacing: 8) {
            Text((item?.displayTitle ?? " ").uppercased())
                .font(.system(size: 15, weight: .medium))
                .tracking(0.6)
                .lineLimit(1).truncationMode(.middle)
                .id(item?.id)
                .transition(.opacity)
            HStack(spacing: 12) {
                Text(appLine)
                    .lineLimit(1).truncationMode(.tail)
                Rectangle().fill(.primary.opacity(0.18)).frame(height: 0.75)
                    .frame(minWidth: 16)
                if let line = systemLine { Text(line).fixedSize() }
            }
            .font(.system(size: 9, weight: .medium))
            .tracking(0.9)
            .foregroundStyle(.secondary)
            Text(hints)
                .font(.system(size: 9, weight: .medium))
                .tracking(1.3)
                .foregroundStyle(.tertiary)
                .lineLimit(1)
        }
        .animation(.easeOut(duration: 0.16), value: item?.id)
    }
}

// MARK: - Root

struct SwitcherView: View {
    static let outer: CGFloat = 44
    @ObservedObject var model: SwitcherModel
    @Namespace private var ns

    var body: some View {
        let L = model.layout
        VStack(spacing: GridLayout.gap) {
            if L.list {
                ScrollViewReader { proxy in
                    ScrollView(.vertical, showsIndicators: false) { grid(L) }
                        .frame(width: L.gridSize.width, height: L.gridSize.height)
                        .onChange(of: model.selected) { _, i in
                            guard model.items.indices.contains(i) else { return }
                            proxy.scrollTo(model.items[i].id)
                        }
                }
                .frame(width: L.innerWidth)
            } else {
                grid(L)
                    .frame(width: L.gridSize.width, height: L.gridSize.height, alignment: .topLeading)
                    .frame(width: L.innerWidth)
            }

            CaptionView(model: model)
                .frame(width: L.innerWidth, height: GridLayout.captionH)
        }
        .padding(GridLayout.pad)
        .frame(width: L.panelSize.width, height: L.panelSize.height, alignment: .top)
        .background(LiquidBackdrop(model: model))
        .coordinateSpace(name: "glass")
        .onContinuousHover(coordinateSpace: .named("glass")) { model.pointerPhase($0) }
        .scaleEffect(model.visible ? 1 : 0.94)
        .blur(radius: model.visible ? 0 : 12)
        .opacity(model.visible ? 1 : 0)
        .animation(model.visible ? Palette.expoOut : .easeOut(duration: 0.12), value: model.visible)
        .padding(Self.outer)
    }

    private func grid(_ L: GridLayout) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(L.cell.width), spacing: L.spacing), count: L.columns),
                  alignment: .leading, spacing: L.spacing) {
            ForEach(Array(model.items.enumerated()), id: \.element.id) { i, item in
                let usage = model.usage[item.pid]
                let shown = i == model.selected ? (model.activeItem ?? item) : item
                Group {
                    if L.list {
                        ListRowView(item: item, usage: usage, selected: i == model.selected, layout: L, ns: ns,
                                    idle: model.idle[item.pid] != nil, asleep: model.asleep.contains(item.pid))
                    } else {
                        TileView(item: item, thumb: shown.windowID.flatMap { model.thumbs[$0] },
                                 selected: i == model.selected, layout: L, ns: ns, usage: usage,
                                 badge: model.grouped ? model.windowCount(item.pid) : 0,
                                 idle: model.idle[item.pid] != nil, asleep: model.asleep.contains(item.pid))
                    }
                }
                .opacity(model.visible ? 1 : 0)
                .offset(y: model.visible ? 0 : 8)
                .animation(Palette.expoOut.delay(model.visible ? Double(min(i, 14)) * 0.016 : 0),
                           value: model.visible)
                .onHover { if $0 { model.hover(i) } }
                .onTapGesture { model.onActivate?(i) }
            }
        }
    }
}

// MARK: - Onboarding

final class PermissionState: ObservableObject {
    @Published var accessibility = AXIsProcessTrusted()
    @Published var screen = CGPreflightScreenCaptureAccess()
    @Published var tapRunning = false

    func refresh() {
        let ax = AXIsProcessTrusted(), sc = CGPreflightScreenCaptureAccess()
        if ax != accessibility { accessibility = ax }
        if sc != screen { screen = sc }
    }
}

struct OnboardingView: View {
    @ObservedObject var state: PermissionState

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("TakeOff").font(.system(size: 30, weight: .semibold))
                Text("Every window, one ⌘Tab away.")
                    .font(.system(size: 14)).foregroundStyle(.secondary)
            }
            VStack(spacing: 10) {
                row("Accessibility", "Required. Lets TakeOff catch ⌘Tab and raise the exact window you pick.",
                    granted: state.accessibility) {
                    let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
                    _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
                    open("Privacy_Accessibility")
                }
                row("Screen Recording", "Optional. Shows a live preview of each window. Takes effect after relaunch.",
                    granted: state.screen) {
                    _ = CGRequestScreenCaptureAccess()
                    open("Privacy_ScreenCapture")
                }
            }
            Text(state.tapRunning ? "READY  ·  HOLD ⌘ AND PRESS TAB" : "WAITING FOR ACCESSIBILITY")
                .font(.system(size: 10, weight: .medium))
                .tracking(1.4)
                .foregroundStyle(state.tapRunning ? Color.primary : .secondary)
        }
        .padding(30)
        .frame(width: 460)
    }

    private func row(_ title: String, _ detail: String, granted: Bool, action: @escaping () -> Void) -> some View {
        HStack(alignment: .center, spacing: 14) {
            Circle().fill(granted ? Color.primary : Color.secondary.opacity(0.35)).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 14, weight: .medium))
                Text(detail).font(.system(size: 11)).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            if granted {
                Text("GRANTED").font(.system(size: 10, weight: .medium)).foregroundStyle(.secondary)
            } else {
                Button("Grant", action: action).controlSize(.regular)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(.primary.opacity(0.04)))
    }

    private func open(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
            NSWorkspace.shared.open(url)
        }
    }
}
