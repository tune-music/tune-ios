import CoreImage
import CoreImage.CIFilterBuiltins
import SwiftUI
import UIKit
import Vision

enum CustomIconStyle: String, CaseIterable, Identifiable {
    case smart
    case cutout
    case gloss
    case emblem

    var id: String { rawValue }

    var title: String {
        switch self {
        case .smart: return "Умная"
        case .cutout: return "Вырезка"
        case .gloss: return "Стекло"
        case .emblem: return "Эмблема"
        }
    }
}

enum CustomIconBackdrop: String, CaseIterable, Identifiable {
    case auto
    case dark
    case light
    case tune

    var id: String { rawValue }

    var title: String {
        switch self {
        case .auto: return "Авто"
        case .dark: return "Тёмный"
        case .light: return "Светлый"
        case .tune: return "Tune"
        }
    }
}

struct CustomIconOptions: Equatable {
    var style: CustomIconStyle = .smart
    var backdrop: CustomIconBackdrop = .auto
    var enhance: Bool = true
    var contentScale: CGFloat = 0.84
}

enum CustomIconProcessor {
    private static let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private struct PaletteColors {
        var primary: UIColor
        var secondary: UIColor
        var accent: UIColor
        var isLightImage: Bool
    }

    static func render(source: UIImage, options: CustomIconOptions, sizePx: Int = 512) -> UIImage {
        let side = CGFloat(min(max(sizePx, 64), 1024))
        let base = redrawSquare(source, side: side)
        let enhanced = options.enhance ? enhanceForIcon(base) : base
        let palette = extractPalette(enhanced)
        let scale = min(max(options.contentScale, 0.62), 1.0)

        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)

        return renderer.image { ctx in
            let cg = ctx.cgContext
            switch options.style {
            case .smart:
                let border = analyzeBorder(enhanced)
                if border.isUniform {
                    drawBackdrop(in: cg, side: side, mode: options.backdrop, palette: palette)
                    let cutout = extractForegroundSubject(enhanced, borderColor: border.color)
                    drawFramedSubject(cutout ?? enhanced, in: cg, side: side, scale: scale * 0.88, medallion: cutout == nil)
                } else {
                    drawBackdrop(in: cg, side: side, mode: options.backdrop, palette: palette)
                    drawFullBleedArtwork(enhanced, in: cg, side: side, scale: scale, gloss: false)
                }
            case .cutout:
                drawBackdrop(in: cg, side: side, mode: options.backdrop, palette: palette)
                let border = analyzeBorder(enhanced)
                let cutout = extractForegroundSubject(enhanced, borderColor: border.isUniform ? border.color : nil)
                drawFramedSubject(cutout ?? enhanced, in: cg, side: side, scale: scale * 0.88, medallion: cutout == nil)
            case .gloss:
                drawBackdrop(in: cg, side: side, mode: options.backdrop, palette: palette)
                drawFullBleedArtwork(enhanced, in: cg, side: side, scale: scale, gloss: true)
            case .emblem:
                let backdropMode: CustomIconBackdrop = options.backdrop == .auto
                    ? (palette.isLightImage ? .light : .dark)
                    : options.backdrop
                drawBackdrop(in: cg, side: side, mode: backdropMode, palette: palette)
                let duotone = buildEmblemImage(enhanced, backdrop: backdropMode, palette: palette)
                drawFramedSubject(duotone, in: cg, side: side, scale: scale * 0.82, medallion: true)
                drawEmblemFrame(in: cg, side: side, backdrop: backdropMode, palette: palette)
            }
        }
    }

    private static func redrawSquare(_ image: UIImage, side: CGFloat) -> UIImage {
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format).image { _ in
            image.draw(in: CGRect(x: 0, y: 0, width: side, height: side))
        }
    }

    private static func enhanceForIcon(_ image: UIImage) -> UIImage {
        guard let input = CIImage(image: image) else { return image }
        let color = CIFilter.colorControls()
        color.inputImage = input
        color.saturation = 1.16
        color.contrast = 1.07
        color.brightness = 0.01

        let sharp = CIFilter.unsharpMask()
        sharp.inputImage = color.outputImage ?? input
        sharp.radius = 1.4
        sharp.intensity = 0.42

        guard let output = sharp.outputImage,
              let cg = ciContext.createCGImage(output, from: input.extent) else {
            return image
        }
        return UIImage(cgImage: cg)
    }

    private static func extractPalette(_ image: UIImage) -> PaletteColors {
        guard let cg = image.cgImage else {
            return PaletteColors(
                primary: UIColor(red: 0.12, green: 0.12, blue: 0.14, alpha: 1),
                secondary: UIColor(red: 0.06, green: 0.06, blue: 0.08, alpha: 1),
                accent: UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 1),
                isLightImage: false
            )
        }
        let side = 32
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return PaletteColors(primary: .darkGray, secondary: .black, accent: .systemYellow, isLightImage: false)
        }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var buckets: [Int: Int] = [:]
        var lumSum = 0.0
        var count = 0
        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = pixels[i + 3]
            if a < 40 { continue }
            let r = Int(pixels[i])
            let g = Int(pixels[i + 1])
            let b = Int(pixels[i + 2])
            lumSum += 0.299 * Double(r) + 0.587 * Double(g) + 0.114 * Double(b)
            count += 1
            let key = ((r >> 4) << 8) | ((g >> 4) << 4) | (b >> 4)
            buckets[key, default: 0] += 1
        }
        guard count > 0 else {
            return PaletteColors(primary: .darkGray, secondary: .black, accent: .systemYellow, isLightImage: false)
        }
        let ranked = buckets.sorted { $0.value > $1.value }.map { entry -> UIColor in
            let r = CGFloat(((entry.key >> 8) & 0xF) * 16 + 8) / 255.0
            let g = CGFloat(((entry.key >> 4) & 0xF) * 16 + 8) / 255.0
            let b = CGFloat((entry.key & 0xF) * 16 + 8) / 255.0
            return UIColor(red: r, green: g, blue: b, alpha: 1)
        }
        let chosen = ranked.first { color in
            var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
            color.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
            return s >= 0.22 && v >= 0.2 && v <= 0.88
        } ?? ranked[0]

        var h: CGFloat = 0, s: CGFloat = 0, v: CGFloat = 0, a: CGFloat = 0
        chosen.getHue(&h, saturation: &s, brightness: &v, alpha: &a)
        let primary = UIColor(hue: h, saturation: min(max(s * 0.85, 0.15), 0.72), brightness: min(max(v * 0.45, 0.14), 0.34), alpha: 1)
        let secondary = UIColor(hue: (h + 0.05).truncatingRemainder(dividingBy: 1), saturation: min(max(s * 0.9, 0.12), 0.65), brightness: min(max(v * 0.24, 0.06), 0.22), alpha: 1)
        let accent = UIColor(hue: h, saturation: min(max(s, 0.55), 0.92), brightness: min(max(v, 0.55), 0.75), alpha: 1)
        return PaletteColors(primary: primary, secondary: secondary, accent: accent, isLightImage: lumSum / Double(count) > 165.0)
    }

    private static func drawBackdrop(in cg: CGContext, side: CGFloat, mode: CustomIconBackdrop, palette: PaletteColors) {
        let top: UIColor
        let bottom: UIColor
        let glow: UIColor
        switch mode {
        case .dark:
            top = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
            bottom = UIColor(red: 0.035, green: 0.035, blue: 0.045, alpha: 1)
            glow = palette.accent.withAlphaComponent(0.22)
        case .light:
            top = UIColor(red: 0.97, green: 0.98, blue: 0.99, alpha: 1)
            bottom = UIColor(red: 0.89, green: 0.91, blue: 0.94, alpha: 1)
            glow = palette.accent.withAlphaComponent(0.18)
        case .tune:
            top = UIColor(red: 0.13, green: 0.125, blue: 0.105, alpha: 1)
            bottom = UIColor(red: 0.06, green: 0.06, blue: 0.07, alpha: 1)
            glow = UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 0.28)
        case .auto:
            top = palette.primary
            bottom = palette.secondary
            glow = palette.accent.withAlphaComponent(0.28)
        }
        let colors = [top.cgColor, bottom.cgColor] as CFArray
        if let gradient = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
            cg.drawLinearGradient(
                gradient,
                start: .zero,
                end: CGPoint(x: side * 0.4, y: side),
                options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
            )
        }
        let glowColors = [glow.cgColor, UIColor.clear.cgColor] as CFArray
        if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: glowColors, locations: [0, 1]) {
            cg.drawRadialGradient(
                radial,
                startCenter: CGPoint(x: side * 0.5, y: side * 0.44),
                startRadius: 0,
                endCenter: CGPoint(x: side * 0.5, y: side * 0.44),
                endRadius: side * 0.56,
                options: []
            )
        }
    }

    private static func drawFullBleedArtwork(_ art: UIImage, in cg: CGContext, side: CGFloat, scale: CGFloat, gloss: Bool) {
        let zoom = 1 + (1 - scale) * 0.35
        let dst = side * zoom
        let offset = (side - dst) * 0.5
        art.draw(in: CGRect(x: offset, y: offset, width: dst, height: dst))

        let vigColors = [UIColor.clear.cgColor, UIColor.clear.cgColor, UIColor.black.withAlphaComponent(0.22).cgColor] as CFArray
        if let radial = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: vigColors, locations: [0, 0.68, 1]) {
            cg.drawRadialGradient(
                radial,
                startCenter: CGPoint(x: side * 0.5, y: side * 0.5),
                startRadius: 0,
                endCenter: CGPoint(x: side * 0.5, y: side * 0.5),
                endRadius: side * 0.76,
                options: []
            )
        }
        if gloss {
            cg.saveGState()
            let path = UIBezierPath()
            path.move(to: .zero)
            path.addLine(to: CGPoint(x: side, y: 0))
            path.addLine(to: CGPoint(x: side, y: side * 0.34))
            path.addQuadCurve(to: CGPoint(x: 0, y: side * 0.34), controlPoint: CGPoint(x: side * 0.5, y: side * 0.48))
            path.close()
            cg.addPath(path.cgPath)
            cg.clip()
            let gColors = [UIColor.white.withAlphaComponent(0.28).cgColor, UIColor.white.withAlphaComponent(0.03).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: gColors, locations: [0, 1]) {
                cg.drawLinearGradient(
                    g,
                    start: .zero,
                    end: CGPoint(x: 0, y: side * 0.46),
                    options: [.drawsBeforeStartLocation, .drawsAfterEndLocation]
                )
            }
            cg.restoreGState()
        }
        cg.setStrokeColor(UIColor.white.withAlphaComponent(0.16).cgColor)
        cg.setLineWidth(max(2, side * 0.008))
        cg.stroke(CGRect(x: 0, y: 0, width: side, height: side))
    }

    private static func drawFramedSubject(_ subject: UIImage, in cg: CGContext, side: CGFloat, scale: CGFloat, medallion: Bool) {
        let targetSide = side * scale
        let inset = (side - targetSide) * 0.5
        let rect = CGRect(x: inset, y: inset, width: targetSide, height: targetSide)
        cg.saveGState()
        cg.setShadow(offset: CGSize(width: 0, height: side * 0.02), blur: side * 0.045, color: UIColor.black.withAlphaComponent(0.45).cgColor)
        if medallion {
            let path = UIBezierPath(roundedRect: rect, cornerRadius: targetSide * 0.24)
            cg.saveGState()
            cg.addPath(path.cgPath)
            cg.clip()
            subject.draw(in: rect)
            cg.restoreGState()
            cg.setShadow(offset: .zero, blur: 0)
            cg.setStrokeColor(UIColor.white.withAlphaComponent(0.2).cgColor)
            cg.setLineWidth(max(2, side * 0.008))
            cg.addPath(path.cgPath)
            cg.strokePath()
        } else {
            subject.draw(in: rect)
        }
        cg.restoreGState()
    }

    private static func drawEmblemFrame(in cg: CGContext, side: CGFloat, backdrop: CustomIconBackdrop, palette: PaletteColors) {
        let inset = side * 0.07
        let rect = CGRect(x: inset, y: inset, width: side - inset * 2, height: side - inset * 2)
        let color: UIColor = switch backdrop {
        case .tune: UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 0.6)
        case .light: UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 0.2)
        default: palette.accent.withAlphaComponent(0.42)
        }
        cg.setStrokeColor(color.cgColor)
        cg.setLineWidth(max(2, side * 0.01))
        let path = UIBezierPath(roundedRect: rect, cornerRadius: rect.width * 0.24)
        cg.addPath(path.cgPath)
        cg.strokePath()
    }

    private static func buildEmblemImage(_ src: UIImage, backdrop: CustomIconBackdrop, palette: PaletteColors) -> UIImage {
        guard let cg = src.cgImage else { return src }
        let w = cg.width
        let h = cg.height
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let space = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: &pixels,
            width: w,
            height: h,
            bitsPerComponent: 8,
            bytesPerRow: w * 4,
            space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return src }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))

        let ink: UIColor
        let mid: UIColor
        switch backdrop {
        case .light:
            ink = UIColor(red: 0.09, green: 0.09, blue: 0.11, alpha: 1)
            mid = UIColor(red: 0.79, green: 0.54, blue: 0.02, alpha: 1)
        case .tune:
            ink = UIColor(red: 0.98, green: 0.80, blue: 0.08, alpha: 1)
            mid = UIColor(red: 0.90, green: 0.66, blue: 0.0, alpha: 1)
        default:
            ink = UIColor(white: 0.98, alpha: 1)
            mid = palette.accent
        }
        var ir: CGFloat = 1, ig: CGFloat = 1, ib: CGFloat = 1, ia: CGFloat = 1
        var mr: CGFloat = 1, mg: CGFloat = 1, mb: CGFloat = 1, ma: CGFloat = 1
        ink.getRed(&ir, green: &ig, blue: &ib, alpha: &ia)
        mid.getRed(&mr, green: &mg, blue: &mb, alpha: &ma)

        for i in stride(from: 0, to: pixels.count, by: 4) {
            let a = Double(pixels[i + 3]) / 255.0
            if a < 0.1 {
                pixels[i] = 0; pixels[i + 1] = 0; pixels[i + 2] = 0; pixels[i + 3] = 0
                continue
            }
            let r = Double(pixels[i]) / (255.0 * a)
            let g = Double(pixels[i + 1]) / (255.0 * a)
            let b = Double(pixels[i + 2]) / (255.0 * a)
            let lum = 0.299 * r + 0.587 * g + 0.114 * b
            let tone = backdrop == .light ? 1.0 - lum : lum
            let t = min(max((tone - 0.18) / 0.68, 0.0), 1.0)
            let outA = a * (0.25 + 0.75 * t)
            let outR = (Double(mr) + (Double(ir) - Double(mr)) * t) * outA
            let outG = (Double(mg) + (Double(ig) - Double(mg)) * t) * outA
            let outB = (Double(mb) + (Double(ib) - Double(mb)) * t) * outA
            pixels[i] = UInt8(min(max(outR * 255.0, 0), 255))
            pixels[i + 1] = UInt8(min(max(outG * 255.0, 0), 255))
            pixels[i + 2] = UInt8(min(max(outB * 255.0, 0), 255))
            pixels[i + 3] = UInt8(min(max(outA * 255.0, 0), 255))
        }
        guard let outCG = ctx.makeImage() else { return src }
        return UIImage(cgImage: outCG)
    }

    private struct BorderInfo {
        var color: UIColor
        var isUniform: Bool
    }

    private static func analyzeBorder(_ image: UIImage) -> BorderInfo {
        guard let cg = image.cgImage else { return BorderInfo(color: .clear, isUniform: false) }
        let side = 48
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return BorderInfo(color: .clear, isUniform: false) }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var samples: [(Int, Int, Int, Int)] = []
        func push(_ x: Int, _ y: Int) {
            let idx = (y * side + x) * 4
            samples.append((Int(pixels[idx]), Int(pixels[idx + 1]), Int(pixels[idx + 2]), Int(pixels[idx + 3])))
        }
        for x in 0..<side { push(x, 0); push(x, side - 1) }
        for y in 1..<(side - 1) { push(0, y); push(side - 1, y) }

        let transparent = samples.filter { $0.3 < 40 }.count
        if Double(transparent) > Double(samples.count) * 0.45 {
            return BorderInfo(color: .clear, isUniform: true)
        }
        let n = max(samples.count, 1)
        let mr = samples.reduce(0) { $0 + $1.0 } / n
        let mg = samples.reduce(0) { $0 + $1.1 } / n
        let mb = samples.reduce(0) { $0 + $1.2 } / n
        let avgDist = samples.reduce(0.0) { acc, px in
            let dr = Double(px.0 - mr), dg = Double(px.1 - mg), db = Double(px.2 - mb)
            return acc + sqrt(dr * dr + dg * dg + db * db)
        } / Double(n)
        return BorderInfo(
            color: UIColor(red: CGFloat(mr) / 255, green: CGFloat(mg) / 255, blue: CGFloat(mb) / 255, alpha: 1),
            isUniform: avgDist < 34.0
        )
    }

    private static func extractForegroundSubject(_ image: UIImage, borderColor: UIColor?) -> UIImage? {
        if #available(iOS 17.0, *), let cg = image.cgImage {
            let request = VNGenerateForegroundInstanceMaskRequest()
            let handler = VNImageRequestHandler(cgImage: cg)
            try? handler.perform([request])
            if let obs = request.results?.first, !obs.allInstances.isEmpty,
               let maskBuffer = try? obs.generateScaledMaskForImage(forInstances: obs.allInstances, from: handler) {
                let inputCI = CIImage(cgImage: cg)
                let maskCI = CIImage(cvPixelBuffer: maskBuffer)
                let blend = CIFilter.blendWithMask()
                blend.inputImage = inputCI
                blend.backgroundImage = CIImage(color: .clear).cropped(to: inputCI.extent)
                blend.maskImage = maskCI
                if let output = blend.outputImage,
                   let maskedCG = ciContext.createCGImage(output, from: inputCI.extent) {
                    return UIImage(cgImage: maskedCG)
                }
            }
        }
        guard let borderColor else { return nil }
        return borderFloodMatte(image, bgColor: borderColor)
    }

    private static func borderFloodMatte(_ src: UIImage, bgColor: UIColor) -> UIImage? {
        guard let cg = src.cgImage else { return nil }
        let side = 128
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let ctx = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))

        var br: CGFloat = 0, bg: CGFloat = 0, bb: CGFloat = 0, ba: CGFloat = 0
        bgColor.getRed(&br, green: &bg, blue: &bb, alpha: &ba)
        let bgR = Int(br * 255), bgG = Int(bg * 255), bgB = Int(bb * 255)
        let clearBg = ba < 0.2

        var isBg = [Bool](repeating: false, count: side * side)
        var queue = [Int](repeating: 0, count: side * side)
        var head = 0
        var tail = 0

        func matches(_ idx: Int) -> Bool {
            let p = idx * 4
            if pixels[p + 3] < 40 { return true }
            if clearBg { return false }
            let dr = Int(pixels[p]) - bgR
            let dg = Int(pixels[p + 1]) - bgG
            let db = Int(pixels[p + 2]) - bgB
            return dr * dr + dg * dg + db * db < 48 * 48
        }

        func seed(_ x: Int, _ y: Int) {
            let idx = y * side + x
            if !isBg[idx] && matches(idx) {
                isBg[idx] = true
                queue[tail] = idx
                tail += 1
            }
        }

        for x in 0..<side { seed(x, 0); seed(x, side - 1) }
        for y in 1..<(side - 1) { seed(0, y); seed(side - 1, y) }

        while head < tail {
            let curr = queue[head]
            head += 1
            let x = curr % side
            let y = curr / side
            if x > 0 { seed(x - 1, y) }
            if x < side - 1 { seed(x + 1, y) }
            if y > 0 { seed(x, y - 1) }
            if y < side - 1 { seed(x, y + 1) }
        }

        let opaqueCount = isBg.filter { !$0 }.count
        let coverage = Double(opaqueCount) / Double(side * side)
        if coverage < 0.08 || coverage > 0.94 { return nil }

        for i in 0..<(side * side) where isBg[i] {
            let p = i * 4
            pixels[p] = 0; pixels[p + 1] = 0; pixels[p + 2] = 0; pixels[p + 3] = 0
        }
        guard let maskCG = ctx.makeImage() else { return nil }
        let targetSize = CGSize(width: cg.width, height: cg.height)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = false
        return UIGraphicsImageRenderer(size: targetSize, format: format).image { _ in
            UIImage(cgImage: maskCG).draw(in: CGRect(origin: .zero, size: targetSize))
        }
    }
}
