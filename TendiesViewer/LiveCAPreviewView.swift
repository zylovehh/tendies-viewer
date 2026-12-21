//
//  LiveCAPreviewView.swift
//  Camlo · 开幕
//
//  100% Camlo-native 120Hz Core Animation player powered by CAPackage +
//  CAStateController + CADisplayLink + CoreMotion. Renders LayeredAnimation,
//  ParameterizedCA (3D gyroscope parallax), appearanceAware Day/Night variants,
//  and Home Screen soft-focus pairing directly inside the app.
//

import SwiftUI
import UIKit
import QuartzCore
//
//  查看器适配说明（2026-12-21）：本文件主体直接搬自上游开源项目
//  （GPLv3，见仓库根目录 LICENSE 与 README 致谢），保留原署名与标识符，
//  以便对照上游更新。搬入时改了几处，逐处有注释：
//  1. 判定入口换成解压目录；2. 状态名候选表修正；
//  3. 时钟显示真实日期时间并按分钟刷新；4. 语言管理器依赖去掉，
//  陀螺仪倾斜已接回（MotionTiltManager.swift 整文件搬入，保留署名）；
//  5. 质检修复：KVC 白名单、横屏/iPad 整张适配、中/顶画布失败警告、
//  逐画布尺寸对齐、属性组跟手插值。
//  上游的图库预览卡片界面（LiveCAPreviewView 本体）没有搬，
//  查看器自己的全屏预览界面在 NativePreview.swift。
//

// 查看器只显示中文：上游双语函数在这里直接取中文那份。
func Bi(_ chinese: String, _ english: String) -> String {
    chinese
}

// MARK: - 必要依赖类型（搬自上游，保留原名）

enum LockScreenStage: String, CaseIterable, Identifiable {
    case sleep = "Sleep"
    case locked = "Locked"
    case unlock = "Unlock"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .sleep: return Bi("熄屏", "Sleep")
        case .locked: return Bi("锁屏", "Locked")
        case .unlock: return Bi("解锁", "Unlock")
        }
    }

    var symbol: String {
        switch self {
        case .sleep: return "moon.zzz.fill"
        case .locked: return "lock.fill"
        case .unlock: return "sparkles"
        }
    }
}

enum DuoScreenSurface: String, CaseIterable, Identifiable, Hashable {
    case outerCover
    case innerUnfolded

    var id: String { rawValue }

    var localizedTitle: String {
        switch self {
        case .outerCover:
            return Bi("外屏 · 6.7\"", "Outer Cover")
        case .innerUnfolded:
            return Bi("内展开 · 书本横屏", "Inner Unfolded")
        }
    }

    /// Logical point dimensions verified against Xcode 27.2 iPhone19,4 (V68) profile.
    var logicalSize: CGSize {
        switch self {
        case .outerCover:
            return CGSize(width: 466, height: 678)
        case .innerUnfolded:
            return CGSize(width: 951, height: 669)
        }
    }

    var aspectRatio: CGFloat {
        logicalSize.width / max(logicalSize.height, 1)
    }

    var morphPixelSize: CGSize {
        switch self {
        case .outerCover:
            return CGSize(width: 1398, height: 2034)
        case .innerUnfolded:
            return CGSize(width: 2282, height: 1606)
        }
    }

    var videoPixelSize: CGSize {
        switch self {
        case .outerCover:
            return CGSize(width: 520, height: 758)
        case .innerUnfolded:
            return CGSize(width: 860, height: 604)
        }
    }
}

enum ClockFontStyle: String, CaseIterable, Identifiable, Codable, Sendable {
    case soft
    case classic
    case rounded
    case serif
    case stencil
    case rail

    var id: String { rawValue }

    var posterKitIdentifier: String {
        switch self {
        case .soft:    return "PRTimeFontIdentifierSoft"
        case .classic: return "PRTimeFontIdentifierDefault"
        case .rounded: return "PRTimeFontIdentifierRounded"
        case .serif:   return "PRTimeFontIdentifierNewYork"
        case .stencil: return "PRTimeFontIdentifierStencil"
        case .rail:    return "PRTimeFontIdentifierRail"
        }
    }

    var title: String {
        switch self {
        case .soft:    return Bi("圆润柔光", "Soft")
        case .classic: return Bi("经典无衬", "Classic")
        case .rounded: return Bi("现代几何", "Rounded")
        case .serif:   return Bi("文艺衬线", "Serif")
        case .stencil: return Bi("先锋镂空", "Stencil")
        case .rail:    return Bi("修长轨道", "Rail")
        }
    }

    static func from(posterKitIdentifier: String?) -> ClockFontStyle {
        guard let raw = posterKitIdentifier?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return .soft
        }
        for candidate in Self.allCases where candidate.posterKitIdentifier == raw {
            return candidate
        }
        let lower = raw.lowercased()
        if lower.contains("serif") || lower.contains("newyork") { return .serif }
        if lower.contains("rounded") { return .rounded }
        if lower.contains("stencil") { return .stencil }
        if lower.contains("rail") { return .rail }
        if lower.contains("default") || lower.contains("system") { return .classic }
        return .soft
    }

    func swiftUIFont(size: CGFloat) -> Font {
        switch self {
        case .soft:
            return .system(size: size, weight: .semibold, design: .rounded)
        case .classic:
            return .system(size: size, weight: .bold, design: .default)
        case .rounded:
            return .system(size: size, weight: .heavy, design: .rounded)
        case .serif:
            return .system(size: size, weight: .semibold, design: .serif)
        case .stencil:
            return .system(size: size, weight: .black, design: .default)
        case .rail:
            return .system(size: size, weight: .light, design: .default)
        }
    }

    var letterSpacing: CGFloat {
        switch self {
        case .stencil: return 1.0
        case .rail:    return 0.6
        case .serif:   return 0.0
        default:       return -0.8
        }
    }

    func uiFont(size: CGFloat) -> UIFont {
        let baseWeight: UIFont.Weight
        let design: UIFontDescriptor.SystemDesign
        let widthTrait: CGFloat

        switch self {
        case .soft:
            baseWeight = .semibold
            design = .rounded
            widthTrait = 0.0
        case .classic:
            baseWeight = .bold
            design = .default
            widthTrait = 0.0
        case .rounded:
            baseWeight = .heavy
            design = .rounded
            widthTrait = 0.0
        case .serif:
            baseWeight = .semibold
            design = .serif
            widthTrait = 0.0
        case .stencil:
            baseWeight = .black
            design = .default
            widthTrait = 0.25
        case .rail:
            baseWeight = .light
            design = .default
            widthTrait = -0.30
        }

        let sysFont = UIFont.systemFont(ofSize: size, weight: baseWeight)
        var descriptor = sysFont.fontDescriptor.withDesign(design) ?? sysFont.fontDescriptor
        if widthTrait != 0.0 {
            descriptor = descriptor.addingAttributes([
                .traits: [UIFontDescriptor.TraitKey.width: widthTrait]
            ])
        }
        return UIFont(descriptor: descriptor, size: size)
    }
}

enum HomeScreenPairingMode: String, CaseIterable, Identifiable, Codable, Sendable {
    case legibilityBlur
    case clearMatch
    case matchedGradient
    case matchedSolid

    var id: String { rawValue }

    var title: String {
        switch self {
        case .legibilityBlur:  return Bi("原生柔焦虚化", "Soft-Focus Blur")
        case .clearMatch:      return Bi("清晰同图直通", "Clear Lock Match")
        case .matchedGradient: return Bi("智能同色渐变", "Matched Gradient")
        case .matchedSolid:    return Bi("同色暗调纯色", "Matched Solid")
        }
    }

    var subtitle: String {
        switch self {
        case .legibilityBlur:
            return Bi("开启 iOS 原生主屏毛玻璃景深虚化，图标清晰不杂乱", "Enables native PosterKit Home Screen legibility blur")
        case .clearMatch:
            return Bi("主屏与锁屏保持同一清晰动态壁纸", "Keeps crisp Lock Screen wallpaper on Home Screen")
        case .matchedGradient:
            return Bi("自动提取壁纸主色生成原生主屏氛围渐变", "Generates a native PosterKit Home Screen color gradient")
        case .matchedSolid:
            return Bi("提取壁纸暗调主色作为极简主屏纯色背板", "Pairs Lock Screen with a harmonious deep solid backdrop")
        }
    }
}

struct RGBAColor: Equatable, Codable, Sendable {
    var r: Double
    var g: Double
    var b: Double
    var a: Double

    init(r: Double, g: Double, b: Double, a: Double = 1.0) {
        self.r = max(0, min(1, r))
        self.g = max(0, min(1, g))
        self.b = max(0, min(1, b))
        self.a = max(0, min(1, a))
    }

    var uiColor: UIColor {
        UIColor(red: r, green: g, blue: b, alpha: a)
    }

    var swiftUIColor: Color {
        Color(.sRGB, red: r, green: g, blue: b, opacity: a)
    }

    var hexRGBString: String {
        String(
            format: "#%02X%02X%02X",
            Int((r * 255.0).rounded()),
            Int((g * 255.0).rounded()),
            Int((b * 255.0).rounded())
        )
    }

    var hexRGBAString: String {
        String(
            format: "#%02X%02X%02X%02X",
            Int((r * 255.0).rounded()),
            Int((g * 255.0).rounded()),
            Int((b * 255.0).rounded()),
            Int((a * 255.0).rounded())
        )
    }

    var hsbComponents: (h: Double, s: Double, b: Double) {
        let maxV = max(r, max(g, b))
        let minV = min(r, min(g, b))
        let delta = maxV - minV
        var h: Double = 0
        if delta > 1e-6 {
            if maxV == r {
                h = ((g - b) / delta).truncatingRemainder(dividingBy: 6.0)
            } else if maxV == g {
                h = ((b - r) / delta) + 2.0
            } else {
                h = ((r - g) / delta) + 4.0
            }
            h /= 6.0
            if h < 0 { h += 1.0 }
        }
        let s = maxV > 1e-6 ? (delta / maxV) : 0.0
        return (h, s, maxV)
    }

    static func fromHSB(h: Double, s: Double, b: Double, a: Double = 1.0) -> RGBAColor {
        let hue = ((h.truncatingRemainder(dividingBy: 1.0)) + 1.0).truncatingRemainder(dividingBy: 1.0)
        let sat = max(0, min(1, s))
        let bri = max(0, min(1, b))
        let c = bri * sat
        let x = c * (1.0 - abs((hue * 6.0).truncatingRemainder(dividingBy: 2.0) - 1.0))
        let m = bri - c
        let rp, gp, bp: Double
        switch hue * 6.0 {
        case ..<1: (rp, gp, bp) = (c, x, 0)
        case ..<2: (rp, gp, bp) = (x, c, 0)
        case ..<3: (rp, gp, bp) = (0, c, x)
        case ..<4: (rp, gp, bp) = (0, x, c)
        case ..<5: (rp, gp, bp) = (x, 0, c)
        default:   (rp, gp, bp) = (c, 0, x)
        }
        return RGBAColor(r: rp + m, g: gp + m, b: bp + m, a: a)
    }

    var posterColorIdentifier: String {
        let (h, s, bri) = hsbComponents
        return String(format: "default-%.5f:%.5f:%.5f:%.2f", h, s, bri, a)
    }

    func uiColorArchiveDict(classUID: Any) -> [String: Any] {
        let nsrgbString = String(format: "%.3f %.3f %.3f", r, g, b)
        return [
            "$class": classUID,
            "UIColorComponentCount": 4,
            "UIRed": r,
            "UIGreen": g,
            "UIBlue": b,
            "UIAlpha": a,
            "UIRed-Double": r,
            "UIGreen-Double": g,
            "UIBlue-Double": b,
            "NSRGB": Data(nsrgbString.utf8),
            "NSColorSpace": 2
        ]
    }

    func bsColorArchiveDict(classUID: Any) -> [String: Any] {
        [
            "$class": classUID,
            "r": r,
            "g": g,
            "b": b,
            "a": a
        ]
    }

    static func fromUIColorDict(_ dict: [String: Any]) -> RGBAColor? {
        if let r = dict["UIRed-Double"] as? Double,
           let g = dict["UIGreen-Double"] as? Double,
           let b = dict["UIBlue-Double"] as? Double {
            let a = (dict["UIAlpha"] as? Double) ?? 1.0
            return RGBAColor(r: r, g: g, b: b, a: a)
        }
        if let r = dict["UIRed"] as? Double,
           let g = dict["UIGreen"] as? Double,
           let b = dict["UIBlue"] as? Double {
            let a = (dict["UIAlpha"] as? Double) ?? 1.0
            return RGBAColor(r: r, g: g, b: b, a: a)
        }
        if let nsrgb = dict["NSRGB"] as? Data,
           let str = String(data: nsrgb, encoding: .utf8) {
            let nums = str
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\0")))
                .split(separator: " ")
                .compactMap { Double($0) }
            if nums.count >= 3 {
                return RGBAColor(r: nums[0], g: nums[1], b: nums[2], a: nums.count >= 4 ? nums[3] : 1.0)
            }
        }
        return nil
    }
}

struct ParsedPosterStyleSummary: Sendable {
    var clockFontIdentifier: String?
    var clockFontStyle: ClockFontStyle
    var clockColor: RGBAColor?
    var contentsLuminance: Double?
    var homeAppearanceType: Int
    var hasLegibilityBlur: Bool
    var homeTintColor: RGBAColor?

    var homeModeSummary: HomeScreenPairingMode {
        switch homeAppearanceType {
        case 1:  return .matchedSolid
        case 2:  return .matchedGradient
        default: return hasLegibilityBlur ? .legibilityBlur : .clearMatch
        }
    }
}

extension ParsedPosterStyleSummary {
    /// 查看器适配（新写）：不解析包里的时钟样式元数据，用默认样式
    /// （圆润字体、白字），和网页时钟默认样子接近。
    static var defaultForPreview: ParsedPosterStyleSummary {
        ParsedPosterStyleSummary(
            clockFontIdentifier: nil,
            clockFontStyle: .soft,
            clockColor: nil,
            contentsLuminance: nil,
            homeAppearanceType: 0,
            hasLegibilityBlur: false,
            homeTintColor: nil
        )
    }
}

// MARK: - Resolved Descriptor Package Model

struct CAParallaxRule: Sendable {
    let layerName: String
    let keyPath: String
    let axis: String
    let mapMin: Double
    let mapMax: Double
}

enum ResolvedCARenderingMode: Sendable {
    case layered(backgroundURL: URL?, floatingURL: URL?, foregroundURL: URL?)
    case parameterized(caURL: URL)
    case still(imageURL: URL)

    var caBundleURL: URL? {
        if case .parameterized(let url) = self { return url }
        return nil
    }
}

struct ResolvedCAPackageVariant: Sendable {
    let renderMode: ResolvedCARenderingMode
    /// 包里写了名字但文件缺失的中/顶层（"中层"/"顶层"），
    /// 加载时转成非致命警告条，不静默吞掉。
    var missingLayerNames: [String] = []

    var isLayered: Bool {
        if case .layered = renderMode { return true }
        return false
    }
}

struct ResolvedCAPackageDescriptor: Identifiable, Sendable {
    let id: String
    let title: String
    let wantsDeviceMotion: Bool
    let appearanceAware: Bool
    let hasDuoInnerVariant: Bool
    let defaultVariant: ResolvedCAPackageVariant
    let darkVariant: ResolvedCAPackageVariant?
    let styleSummary: ParsedPosterStyleSummary

    func variant(nightMode: Bool) -> ResolvedCAPackageVariant {
        if nightMode, let darkVariant {
            return darkVariant
        }
        return defaultVariant
    }
}


enum TendiesRuntimeResolver {
    /// 查看器适配入口（新写）：输入是壁纸包解压后的目录，
    /// 在整棵目录里找 Wallpaper.plist 逐个判定，找不到就按文件名兜底。
    /// 整棵 .wallpaper 目录原地保留加载（../assets 相对路径不能断）。
    static func resolveDescriptors(
        in extractedRoot: URL,
        fallbackTitle: String
    ) -> [ResolvedCAPackageDescriptor] {
        let fm = FileManager.default
        let styleSummary = ParsedPosterStyleSummary.defaultForPreview
        var wpPlistURLs: [URL] = []
        if let enumerator = fm.enumerator(
            at: extractedRoot,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) {
            for case let url as URL in enumerator
            where url.lastPathComponent == "Wallpaper.plist" {
                wpPlistURLs.append(url)
            }
        }
        wpPlistURLs.sort { $0.path < $1.path }

        var results: [ResolvedCAPackageDescriptor] = []
        for (index, plistURL) in wpPlistURLs.enumerated() {
            if let resolved = parseWallpaperPlist(
                at: plistURL,
                fallbackTitle: fallbackTitle,
                index: index,
                styleSummary: styleSummary
            ) {
                results.append(resolved)
            }
        }
        if results.isEmpty,
           let fallback = fallbackResolveDirectory(
               extractedRoot,
               title: fallbackTitle,
               index: 0,
               styleSummary: styleSummary
           ) {
            results.append(fallback)
        }
        return results
    }

    private static func parseWallpaperPlist(
        at plistURL: URL,
        fallbackTitle: String,
        index: Int,
        styleSummary: ParsedPosterStyleSummary
    ) -> ResolvedCAPackageDescriptor? {
        guard let data = try? Data(contentsOf: plistURL),
              let dict = (try? PropertyListSerialization.propertyList(from: data, options: [], format: nil)) as? [String: Any] else {
            return nil
        }

        let wpDir = plistURL.deletingLastPathComponent()
        let wantsMotion = (dict["wantsDeviceMotion"] as? Bool) ?? false
        let appearanceAware = (dict["appearanceAware"] as? Bool) ?? false
        let rawName = (dict["name"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let title = (!rawName.isEmpty && rawName != "WWDC 2022" && rawName != "Lavender")
            ? rawName
            : (index == 0 ? fallbackTitle : "\(fallbackTitle) #\(index + 1)")

        let assetsDict = dict["assets"] as? [String: Any]
        let lockAndHome = assetsDict?["lockAndHome"] as? [String: Any]

        let defaultVariant: ResolvedCAPackageVariant
        if let defEntry = lockAndHome?["default"] as? [String: Any],
           let parsed = parseVariantEntry(defEntry, in: wpDir) {
            defaultVariant = parsed
        } else if let direct = fallbackResolveDirectory(wpDir, title: title, index: index, styleSummary: styleSummary)?.defaultVariant {
            defaultVariant = direct
        } else {
            return nil
        }

        let darkVariant: ResolvedCAPackageVariant?
        if let darkEntry = lockAndHome?["dark"] as? [String: Any] {
            darkVariant = parseVariantEntry(darkEntry, in: wpDir)
        } else {
            darkVariant = nil
        }

        let isParam = {
            if case .parameterized = defaultVariant.renderMode { return true }
            return false
        }()
        let hasDuoInner: Bool = {
            guard let caURL = defaultVariant.renderMode.caBundleURL else { return false }
            let camlURL = caURL.appendingPathComponent("main.caml")
            guard let xml = try? String(contentsOf: camlURL, encoding: .utf8) else { return false }
            return xml.contains("<wallpapers") && xml.contains("BACKGROUND_INNER")
        }()

        return ResolvedCAPackageDescriptor(
            id: wpDir.path + "#\(index)",
            title: title,
            wantsDeviceMotion: wantsMotion || isParam,
            appearanceAware: appearanceAware || darkVariant != nil,
            hasDuoInnerVariant: hasDuoInner,
            defaultVariant: defaultVariant,
            darkVariant: darkVariant,
            styleSummary: styleSummary
        )
    }

    private static func parseVariantEntry(_ entry: [String: Any], in wpDir: URL) -> ResolvedCAPackageVariant? {
        let fm = FileManager.default
        let type = (entry["type"] as? String) ?? ""

        if type == "ParameterizedCA" || entry["assetFileName"] != nil {
            if let assetName = entry["assetFileName"] as? String {
                let caURL = wpDir.appendingPathComponent(assetName, isDirectory: true)
                if fm.fileExists(atPath: caURL.path) {
                    return ResolvedCAPackageVariant(renderMode: .parameterized(caURL: caURL))
                }
            }
        }

        let bgName = entry["backgroundAnimationFileName"] as? String
        let flName = (entry["floatingAnimationFileNameKey"] as? String) ?? (entry["floatingAnimationFileName"] as? String)
        let fgName = entry["foregroundAnimationFileName"] as? String

        if bgName != nil || flName != nil || fgName != nil {
            // 底图必须真实存在才判定为分层包：文件全缺还返回 layered
            // 只会黑屏无提示。底图缺失就返回 nil，让上层走兜底判定/报错。
            guard let bgName else { return nil }
            let bgURL = wpDir.appendingPathComponent(bgName, isDirectory: true)
            guard fm.fileExists(atPath: bgURL.path) else { return nil }
            var missing: [String] = []
            func existingLayer(_ name: String?, label: String) -> URL? {
                guard let name else { return nil }
                let url = wpDir.appendingPathComponent(name, isDirectory: true)
                if fm.fileExists(atPath: url.path) { return url }
                missing.append(label)
                return nil
            }
            let flURL = existingLayer(flName, label: "中层")
            let fgURL = existingLayer(fgName, label: "顶层")
            return ResolvedCAPackageVariant(
                renderMode: .layered(
                    backgroundURL: bgURL,
                    floatingURL: flURL,
                    foregroundURL: fgURL
                ),
                missingLayerNames: missing
            )
        }

        for imgKey in ["stillImageFileName", "backgroundImageFileName", "imageFileName"] {
            if let imgName = entry[imgKey] as? String {
                let imgURL = wpDir.appendingPathComponent(imgName)
                if fm.fileExists(atPath: imgURL.path) {
                    return ResolvedCAPackageVariant(renderMode: .still(imageURL: imgURL))
                }
            }
        }
        return nil
    }

    private static func fallbackResolveDirectory(
        _ dir: URL,
        title: String,
        index: Int,
        styleSummary: ParsedPosterStyleSummary
    ) -> ResolvedCAPackageDescriptor? {
        let fm = FileManager.default
        var caBundles: [URL] = []
        var imageCandidate: URL?

        if let en = fm.enumerator(at: dir, includingPropertiesForKeys: [.isDirectoryKey, .isRegularFileKey], options: [.skipsHiddenFiles]) {
            for case let url as URL in en {
                if url.pathExtension.lowercased() == "ca" {
                    caBundles.append(url)
                    en.skipDescendants()
                } else if imageCandidate == nil {
                    let ext = url.pathExtension.lowercased()
                    if (ext == "jpg" || ext == "jpeg" || ext == "png" || ext == "heic") &&
                       !url.lastPathComponent.lowercased().hasPrefix("particle_") {
                        imageCandidate = url
                    }
                }
            }
        }

        if let bgCA = caBundles.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("background") }) {
            let flCA = caBundles.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("floating") })
            let fgCA = caBundles.first(where: { $0.lastPathComponent.localizedCaseInsensitiveContains("foreground") })
            return ResolvedCAPackageDescriptor(
                id: dir.path + "#fallback_\(index)",
                title: title,
                wantsDeviceMotion: false,
                appearanceAware: false,
                hasDuoInnerVariant: false,
                defaultVariant: ResolvedCAPackageVariant(
                    renderMode: .layered(backgroundURL: bgCA, floatingURL: flCA, foregroundURL: fgCA)
                ),
                darkVariant: nil,
                styleSummary: styleSummary
            )
        }

        if let singleCA = caBundles.first {
            let camlURL = singleCA.appendingPathComponent("main.caml")
            let hasDuo = (try? String(contentsOf: camlURL, encoding: .utf8)).map {
                $0.contains("<wallpapers") && $0.contains("BACKGROUND_INNER")
            } ?? false
            return ResolvedCAPackageDescriptor(
                id: dir.path + "#singleca_\(index)",
                title: title,
                wantsDeviceMotion: singleCA.lastPathComponent.lowercased().contains("wallpaper"),
                appearanceAware: false,
                hasDuoInnerVariant: hasDuo,
                defaultVariant: ResolvedCAPackageVariant(renderMode: .parameterized(caURL: singleCA)),
                darkVariant: nil,
                styleSummary: styleSummary
            )
        }

        if let imageCandidate {
            return ResolvedCAPackageDescriptor(
                id: dir.path + "#still_\(index)",
                title: title,
                wantsDeviceMotion: false,
                appearanceAware: false,
                hasDuoInnerVariant: false,
                defaultVariant: ResolvedCAPackageVariant(renderMode: .still(imageURL: imageCandidate)),
                darkVariant: nil,
                styleSummary: styleSummary
            )
        }

        return nil
    }
}

// MARK: - UIViewRepresentable Host for CAPackage

struct CAPackageCanvasHostView: UIViewRepresentable {
    let descriptor: ResolvedCAPackageDescriptor
    let stage: LockScreenStage
    let nightMode: Bool
    let duoSurface: DuoScreenSurface
    let showClock: Bool
    let gyroEnabled: Bool
    let sessionToken: UUID
    /// 跟手插值：scrubProgress < 0 表示没在拖；>= 0 是从 scrubFrom
    /// 到 scrubTo 的进度（0...1），属性组包真插值，其余包至少时钟跟手。
    var scrubFrom: LockScreenStage = .locked
    var scrubTo: LockScreenStage = .locked
    var scrubProgress: CGFloat = -1
    /// 切态倍速（甩得越快越大），只在 stage 变化那次生效。
    var transitionSpeed: Double = 1.0
    /// 回前台/重新出现时 +1：重申当前态，防切后台回来动画停在半路。
    var resumeToken: Int = 0
    let onParallaxDetected: (Bool) -> Void
    /// 致命错误（一点画面都出不来）才走这里，界面换静态封面。
    let onLoadError: (String?) -> Void
    /// 非致命警告（中/顶层缺失或加载失败），画面保留、顶部出警告条。
    var onLoadWarnings: ([String]) -> Void = { _ in }
    /// 大包同步加载前先报加载态，界面先画出加载提示再真加载。
    var onCanvasLoading: (Bool) -> Void = { _ in }
    var onCanvasProgress: (String) -> Void = { _ in }
    var coverURL: URL? = nil
    /// 包里有没有可跟手插值的属性组。
    var onScrubDetected: (Bool) -> Void = { _ in }
    /// 准备阶段后台预加载好的画布控制器（按路径索引），
    /// 有就直接用，不在主线程同步加载大画布冻界面。
    var preloadedControllers: [String: CamloCAStageController] = [:]

    func makeCoordinator() -> Coordinator {
        Coordinator(sessionToken: sessionToken)
    }

    func makeUIView(context: Context) -> CamloLiveStageUIView {
        PreviewLog.write("画布宿主创建")
        let view = CamloLiveStageUIView()
        context.coordinator.bind(to: view)
        return view
    }

    func updateUIView(_ uiView: CamloLiveStageUIView, context: Context) {
        let coordinator = context.coordinator
        if coordinator.loadedKey == nil {
            PreviewLog.write("画布宿主首次更新")
        }
        coordinator.latestStage = stage
        coordinator.latestGyroEnabled = gyroEnabled
        coordinator.latestShowClock = showClock
        let surfaceKey = descriptor.hasDuoInnerVariant ? duoSurface.rawValue : "std"
        let key = "\(descriptor.id)|night=\(nightMode)|surface=\(surfaceKey)"
        if coordinator.loadedKey != key {
            coordinator.loadedKey = key
            // 先报加载态，画布后台逐层打开（见下 build26）。
            let variant = descriptor.variant(nightMode: nightMode)
            let styleSummary = descriptor.styleSummary
            // 状态变更一律异步投递：updateUIView 里同步改 SwiftUI 状态
            // 会被吞/警告，封面和进度帧画不出来，同步加载一开始主线程
            // 就冻住，界面只剩黑屏转圈（build23 看石穿海实证）。
            DispatchQueue.main.async {
                onCanvasProgress("正在打开画布…")
                onCanvasLoading(true)
            }
            // 画布清单：底图/中层/顶层逐层后台打开。
            var canvasURLs: [(String, URL)] = []
            switch variant.renderMode {
            case .layered(let bg, let fl, let fg):
                if let bg { canvasURLs.append(("底图", bg)) }
                if let fl { canvasURLs.append(("中层", fl)) }
                if let fg { canvasURLs.append(("顶层", fg)) }
            case .parameterized(let caURL):
                canvasURLs.append(("画布", caURL))
            case .still:
                break
            }
            PreviewLog.write("画布上屏开始：\(canvasURLs.count) 层")
            var loaded: [String: CamloCAStageController] = preloadedControllers
            var failedPaths: Set<String> = []
            // build26：画布改后台逐层打开。build25 日志实证卡在
            // 「正在打开画布…」后无下文：主线程同步打开大画布
            // （看石穿海底图 scene 2.5MB 密集关键帧）把界面冻死，
            // 计时/取消/看门狗全跑不了。后台打开界面保持活着，
            // 每层 45 秒超时隔离：超时跳过该层继续组装，
            // 晚到的结果丢弃并拆掉，不许无限转圈。
            func loadNext(_ index: Int) {
                guard !coordinator.cancelled, coordinator.loadedKey == key else {
                    onCanvasLoading(false)
                    return
                }
                if index < canvasURLs.count {
                    let (label, url) = canvasURLs[index]
                    DispatchQueue.main.async {
                        onCanvasProgress("正在打开\(label)画布…（\(index + 1)/\(canvasURLs.count)）")
                    }
                    if loaded[url.path] != nil {
                        PreviewLog.write("\(label)画布用预加载")
                        loadNext(index + 1)
                        return
                    }
                    let size = (try? FileManager.default.attributesOfItem(
                        atPath: url.appendingPathComponent("scene.caml").path
                    )[.size] as? NSNumber)?.int64Value ?? 0
                    PreviewLog.write("开始打开\(label)画布（\(index + 1)/\(canvasURLs.count)）：\(url.lastPathComponent)，scene \(size) 字节")
                    let started = Date()
                    var settled = false
                    // 超时隔离：45 秒没打开就跳过这层，界面报进度继续。
                    DispatchQueue.main.asyncAfter(deadline: .now() + 45) {
                        guard !settled, !coordinator.cancelled,
                              coordinator.loadedKey == key else { return }
                        settled = true
                        failedPaths.insert(url.path)
                        PreviewLog.write("[失败] \(label)画布打开超时（45 秒未返回），跳过该层继续组装")
                        loadNext(index + 1)
                    }
                    DispatchQueue.global(qos: .userInitiated).async {
                        var controller: CamloCAStageController?
                        var loadError: Error?
                        do {
                            controller = try CamloCAStageController(packageURL: url)
                        } catch {
                            loadError = error
                        }
                        let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
                        DispatchQueue.main.async {
                            if settled {
                                // 已超时跳过，晚到结果丢弃拆掉。
                                controller?.teardown()
                                PreviewLog.write("\(label)画布晚到（\(elapsed) 秒），已丢弃")
                                return
                            }
                            settled = true
                            guard !coordinator.cancelled, coordinator.loadedKey == key else {
                                controller?.teardown()
                                onCanvasLoading(false)
                                return
                            }
                            if let controller {
                                loaded[url.path] = controller
                                PreviewLog.write("[完成] \(label)画布打开成功，耗时 \(elapsed) 秒")
                            } else {
                                failedPaths.insert(url.path)
                                PreviewLog.write("[失败] \(label)画布打开失败，耗时 \(elapsed) 秒，原因：\(loadError?.localizedDescription ?? "未知")（\(String(describing: loadError))）")
                            }
                            loadNext(index + 1)
                        }
                    }
                    return
                }
                DispatchQueue.main.async { onCanvasProgress("正在组装画面…") }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak uiView, weak coordinator] in
                guard let uiView, let coordinator,
                      !coordinator.cancelled,
                      coordinator.loadedKey == key else {
                    return
                }
                let assembleStart = Date()
                PreviewLog.write("[开始] 组装画面：预加载 \(loaded.count) 层，失败/超时 \(failedPaths.count) 层")
                let result = uiView.loadVariant(
                    variant,
                    styleSummary: styleSummary,
                    duoSurface: duoSurface,
                    preloadedControllers: loaded,
                    failedCanvasPaths: failedPaths
                )
                let detectedParallax = !uiView.parallaxTargets.isEmpty
                let scrubAvailable = uiView.hasPropertyTargets
                uiView.setGyroEnabled(coordinator.latestGyroEnabled)
                uiView.setClockVisible(coordinator.latestShowClock)
                if uiView.currentStage != coordinator.latestStage {
                    uiView.transition(to: coordinator.latestStage, speed: 1.0, force: true)
                }
                coordinator.lastResumeToken = resumeToken
                onParallaxDetected(detectedParallax)
                onScrubDetected(scrubAvailable)
                onLoadWarnings(result.warnings)
                onLoadError(result.fatal)
                PreviewLog.write("[完成] 组装画面：耗时 \(PreviewLog.elapsed(assembleStart))，致命错误=\(result.fatal ?? "无")，警告=\(result.warnings.isEmpty ? "无" : result.warnings.joined(separator: "；"))")
                onCanvasLoading(false)
                }
            }
            loadNext(0)
            return
        }
        uiView.setGyroEnabled(gyroEnabled)
        uiView.setClockVisible(showClock)
        if coordinator.lastResumeToken != resumeToken {
            coordinator.lastResumeToken = resumeToken
            if scrubProgress < 0 {
                uiView.reapplyCurrentStage()
            }
        }
        if scrubProgress >= 0 {
            coordinator.wasScrubbing = true
            uiView.scrub(from: scrubFrom, to: scrubTo, progress: scrubProgress)
        } else if coordinator.wasScrubbing {
            // 跟手结束：强制把最终态值写回去（拖回反悔也要落回原态）。
            coordinator.wasScrubbing = false
            uiView.transition(to: stage, speed: transitionSpeed, force: true)
        } else {
            uiView.transition(to: stage, speed: transitionSpeed)
        }
    }

    static func dismantleUIView(_ uiView: CamloLiveStageUIView, coordinator: Coordinator) {
        coordinator.unbind()
        uiView.teardown()
    }

    final class Coordinator {
        let observerToken = UUID()
        var loadedKey: String?
        var cancelled = false
        var wasScrubbing = false
        var latestStage: LockScreenStage = .locked
        var latestGyroEnabled = false
        var latestShowClock = true
        var lastResumeToken = 0
        weak var stageView: CamloLiveStageUIView?

        init(sessionToken _: UUID) {}

        // 上游原写法：注册帧观察者，倾斜量逐帧喂给舞台做视差。
        @MainActor
        func bind(to view: CamloLiveStageUIView) {
            stageView = view
            MotionTiltManager.shared.registerFrameObserver(token: observerToken) { [weak view] tx, ty in
                view?.applyParallaxTilt(x: tx, y: ty)
            }
        }

        @MainActor
        func unbind() {
            cancelled = true
            MotionTiltManager.shared.unregisterFrameObserver(token: observerToken)
            stageView = nil
        }
    }
}


// MARK: - UIKit 直接挂载的画布宿主（build31）
//
// build24-30 真机日志实证：SwiftUI ready 分支/UIViewRepresentable
// 宿主创建这条路走不通——阶段切到上屏、界面切换已投递，组装
// 一条没出。build31 换路：画布宿主由 UIKit 呈现层直接创建、
// 直接 addSubview 挂载、直接启动逐层打开和组装，不靠 SwiftUI
// 分支重建。逐层打开/超时隔离/组装逻辑与 representable 版一致，
// 日志每步保留。

@MainActor
final class UIKitCanvasStageHost {
    let stageView = CamloLiveStageUIView()
    private let observerToken = UUID()
    private var loadedKey: String?
    private var cancelled = false
    private var latestStage: LockScreenStage = .locked
    private var latestGyroEnabled = false
    private var latestShowClock = true

    init() {
        PreviewLog.write("UIKit画布宿主创建")
        MotionTiltManager.shared.registerFrameObserver(token: observerToken) { [weak stageView] tx, ty in
            stageView?.applyParallaxTilt(x: tx, y: ty)
        }
    }

    func load(
        descriptor: ResolvedCAPackageDescriptor,
        preloadedControllers: [String: CamloCAStageController] = [:],
        onProgress: @escaping (String) -> Void,
        onLoading: @escaping (Bool) -> Void,
        onError: @escaping (String?) -> Void,
        onWarnings: @escaping ([String]) -> Void,
        onParallaxDetected: @escaping (Bool) -> Void,
        onScrubDetected: @escaping (Bool) -> Void
    ) {
        let key = "\(descriptor.id)|night=false|surface=std"
        guard loadedKey != key else {
            PreviewLog.write("UIKit画布宿主忽略重复加载")
            return
        }
        loadedKey = key
        cancelled = false
        let variant = descriptor.variant(nightMode: false)
        let styleSummary = descriptor.styleSummary
        onProgress("正在打开画布…")
        onLoading(true)
        var canvasURLs: [(String, URL)] = []
        switch variant.renderMode {
        case .layered(let bg, let fl, let fg):
            if let bg { canvasURLs.append(("底图", bg)) }
            if let fl { canvasURLs.append(("中层", fl)) }
            if let fg { canvasURLs.append(("顶层", fg)) }
        case .parameterized(let caURL):
            canvasURLs.append(("画布", caURL))
        case .still:
            break
        }
        PreviewLog.write("UIKit画布上屏开始：\(canvasURLs.count) 层")
        var loaded: [String: CamloCAStageController] = preloadedControllers
        var failedPaths: Set<String> = []
        func loadNext(_ index: Int) {
            guard !cancelled, loadedKey == key else {
                onLoading(false)
                return
            }
            if index < canvasURLs.count {
                let (label, url) = canvasURLs[index]
                DispatchQueue.main.async {
                    onProgress("正在打开\(label)画布…（\(index + 1)/\(canvasURLs.count)）")
                }
                if loaded[url.path] != nil {
                    PreviewLog.write("\(label)画布用预加载")
                    loadNext(index + 1)
                    return
                }
                let size = (try? FileManager.default.attributesOfItem(
                    atPath: url.appendingPathComponent("scene.caml").path
                )[.size] as? NSNumber)?.int64Value ?? 0
                PreviewLog.write("开始打开\(label)画布（\(index + 1)/\(canvasURLs.count)）：\(url.lastPathComponent)，scene \(size) 字节")
                let started = Date()
                var settled = false
                DispatchQueue.main.asyncAfter(deadline: .now() + 45) { [weak self] in
                    guard let self, !settled, !self.cancelled,
                          self.loadedKey == key else { return }
                    settled = true
                    failedPaths.insert(url.path)
                    PreviewLog.write("[失败] \(label)画布打开超时（45 秒未返回），跳过该层继续组装")
                    loadNext(index + 1)
                }
                DispatchQueue.global(qos: .userInitiated).async {
                    var controller: CamloCAStageController?
                    var loadError: Error?
                    do {
                        controller = try CamloCAStageController(packageURL: url)
                    } catch {
                        loadError = error
                    }
                    let elapsed = String(format: "%.1f", Date().timeIntervalSince(started))
                    DispatchQueue.main.async { [weak self] in
                        if settled {
                            controller?.teardown()
                            PreviewLog.write("\(label)画布晚到（\(elapsed) 秒），已丢弃")
                            return
                        }
                        settled = true
                        guard let self, !self.cancelled, self.loadedKey == key else {
                            controller?.teardown()
                            onLoading(false)
                            return
                        }
                        if let controller {
                            loaded[url.path] = controller
                            PreviewLog.write("[完成] \(label)画布打开成功，耗时 \(elapsed) 秒")
                        } else {
                            failedPaths.insert(url.path)
                            PreviewLog.write("[失败] \(label)画布打开失败，耗时 \(elapsed) 秒，原因：\(loadError?.localizedDescription ?? "未知")（\(String(describing: loadError))）")
                        }
                        loadNext(index + 1)
                    }
                }
                return
            }
            DispatchQueue.main.async { onProgress("正在组装画面…") }
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.05) { [weak self] in
                guard let self, !self.cancelled, self.loadedKey == key else { return }
                let assembleStart = Date()
                PreviewLog.write("[开始] 组装画面：预加载 \(loaded.count) 层，失败/超时 \(failedPaths.count) 层")
                let result = self.stageView.loadVariant(
                    variant,
                    styleSummary: styleSummary,
                    duoSurface: .outerCover,
                    preloadedControllers: loaded,
                    failedCanvasPaths: failedPaths
                )
                onParallaxDetected(!self.stageView.parallaxTargets.isEmpty)
                onScrubDetected(self.stageView.hasPropertyTargets)
                self.stageView.setGyroEnabled(self.latestGyroEnabled)
                self.stageView.setClockVisible(self.latestShowClock)
                if self.stageView.currentStage != self.latestStage {
                    self.stageView.transition(to: self.latestStage, speed: 1.0, force: true)
                }
                onWarnings(result.warnings)
                onError(result.fatal)
                PreviewLog.write("[完成] 组装画面：耗时 \(PreviewLog.elapsed(assembleStart))，致命错误=\(result.fatal ?? "无")，警告=\(result.warnings.isEmpty ? "无" : result.warnings.joined(separator: "；"))")
                onLoading(false)
            }
        }
        loadNext(0)
    }

    func drive(stage: LockScreenStage, scrubFrom: LockScreenStage,
               scrubTo: LockScreenStage, scrubProgress: CGFloat,
               transitionSpeed: Double) {
        latestStage = stage
        if scrubProgress >= 0 {
            stageView.scrub(from: scrubFrom, to: scrubTo, progress: scrubProgress)
            // build32 解锁动画：状态控制器包 scrub 只插值属性组，
            // 画面本体的状态过渡之前被拖到松手（scrubProgress=-1）
            // 才触发，锁屏卡已经滑走，看着就是没动画直接跳桌面。
            // 手势已提前切态（stage 已是目标态）时，跟手期间就把
            // 状态过渡播起来，推进动画和手指一起走。
            // build34：跟手期间不触发整段过渡，scrub 本身 1:1 驱动。
        } else if stageView.currentStage != stage {
            // 只在真切态时播过渡；之前 force:true 每次松手都重播，
            // 过渡播到一半被打回重来，动画感全没了。
            stageView.transition(to: stage, speed: transitionSpeed)
        }
    }

    func setGyroEnabled(_ enabled: Bool) {
        latestGyroEnabled = enabled
        stageView.setGyroEnabled(enabled)
    }

    func setClockVisible(_ visible: Bool) {
        latestShowClock = visible
        stageView.setClockVisible(visible)
    }

    /// 失败/重试前复位：清加载键和旧舞台，下次 ready 能重新组装，
    /// 倾斜观察者保留（不像 teardown 那样注销）。
    func resetForReload() {
        cancelled = true
        loadedKey = nil
        stageView.teardown()
        PreviewLog.write("UIKit画布宿主已复位待重装")
    }

    func teardown() {
        cancelled = true
        loadedKey = nil
        MotionTiltManager.shared.unregisterFrameObserver(token: observerToken)
        stageView.teardown()
        PreviewLog.write("UIKit画布宿主拆掉")
    }
}

// MARK: - Native CALayer Stage View

final class CamloLiveStageUIView: UIView {
    struct ParallaxTarget {
        let layer: CALayer
        let keyPath: String
        let baseValue: Double
        let minOffset: Double
        let maxOffset: Double
        let axis: String
    }

    struct PropertyTarget {
        let layer: CALayer
        let keyPath: String
        let sleepValue: Double
        let lockValue: Double
        let homeValue: Double
    }

    private(set) var currentStage: LockScreenStage = .locked
    private var activeDuoSurface: DuoScreenSurface = .outerCover
    private var gyroActive = false
    private var showClock = true

    private var stageControllers: [CamloCAStageController] = []
    private var docSize: CGSize = CGSize(width: 390, height: 844)
    private var isFlipped = false
    /// 当前是整张适配（横屏/iPad）还是铺满裁切（宽高比接近时）。
    private var isAspectFit = false
    /// 双屏变体包保持上游的画布尺寸处理，不做逐画布缩放。
    private var duoVariantActive = false
    /// 逐画布基准缩放：各画布自己的尺寸对齐到底图尺寸的比例。
    private var rootBaseScales: [ObjectIdentifier: CGSize] = [:]
    private var lastTiltX: CGFloat = 0
    private var lastTiltY: CGFloat = 0
    /// 时钟烘焙样式存下来，跨分钟用同一套参数重画。
    private var clockFontStyle: ClockFontStyle = .soft
    private var clockColor: RGBAColor = RGBAColor(r: 0.97, g: 0.98, b: 1.0, a: 0.92)
    private var clockTimer: Timer?

    var hasPropertyTargets: Bool { !propertyTargets.isEmpty }

    private let stageContainerLayer = CALayer()
    private var stillImageLayer: CALayer?
    private var clockLayer: CALayer?

    private var layeredBgLayer: CALayer?
    private var layeredFlLayer: CALayer?
    private var layeredFgLayer: CALayer?

    private(set) var parallaxTargets: [ParallaxTarget] = []
    private var propertyTargets: [PropertyTarget] = []
    // build34 状态机真 scrub：过渡动画挂上后暂停容器时钟，
    // 手指进度直接映射容器 timeOffset。
    private var scrubTransitionTarget: LockScreenStage?
    private var scrubBeginLocalTime: CFTimeInterval = 0
    private var scrubDuration: CFTimeInterval = 1.6

    override init(frame: CGRect) {
        super.init(frame: frame)
        backgroundColor = .black
        layer.masksToBounds = true
        stageContainerLayer.masksToBounds = true
        layer.addSublayer(stageContainerLayer)
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        layoutStageLayers()
        CATransaction.commit()
    }

    /// 返回 (致命错误, 非致命警告)。一点画面都出不来才算致命；
    /// 中/顶层缺失或加载失败只出警告条，能看的画面保留。
    func loadVariant(
        _ variant: ResolvedCAPackageVariant,
        styleSummary: ParsedPosterStyleSummary,
        duoSurface: DuoScreenSurface = .outerCover,
        preloadedControllers: [String: CamloCAStageController] = [:],
        failedCanvasPaths: Set<String> = []
    ) -> (fatal: String?, warnings: [String]) {
        // 后台打开成功才进 preloadedControllers；失败/超时的层
        // 在 failedCanvasPaths 里，组装时直接跳过，绝不在主线程
        // 同步重试打开大画布冻界面（build26）。
        func makeController(_ url: URL) throws -> CamloCAStageController {
            if let preloaded = preloadedControllers[url.path] {
                return preloaded
            }
            throw NSError(domain: "com.tendies.viewer.preview", code: 1006,
                          userInfo: [NSLocalizedDescriptionKey: "画布打开失败或超时"])
        }
        PreviewLog.write("组装小步：清理旧舞台")
        teardown()
        PreviewLog.write("组装小步：清理完成")
        activeDuoSurface = duoSurface
        duoVariantActive = false
        var warnings: [String] = variant.missingLayerNames.map {
            "\($0)画布文件缺失，已跳过，其余画面照常显示"
        }
        var viewableCount = 0
        var fatalMessage: String?

        switch variant.renderMode {
        case .parameterized(let caURL):
            if !CamloCAStageController.hostAvailable() {
                fatalMessage = "这个系统版本不支持原生画布预览，先看静态封面。"
                break
            }
            do {
                let stage = try makeController(caURL)
                stageControllers.append(stage)
                isFlipped = stage.isGeometryFlipped
                docSize = sanitizedSize(stage.documentSize)
                let root = stage.rootLayer
                root.masksToBounds = false
                stageContainerLayer.addSublayer(root)

                let selectedVariantDict = configureDuoDisplayVariantIfNeeded(in: stage, surface: duoSurface, fallbackSize: stage.documentSize)
                insertClockBetweenParameterizedPlanes(in: root, summary: styleSummary, surface: duoSurface)
                collectParallaxTargets(from: stage, variantDict: selectedVariantDict)
                collectPropertyTargets(from: stage, variantDict: selectedVariantDict, surface: duoSurface)
                viewableCount = 1
            } catch {
                fatalMessage = "画布加载失败，包可能和这个系统版本不合。先看静态封面。"
            }

        case .layered(let bgURL, let flURL, let fgURL):
            var primaryDocSize: CGSize?
            var primaryFlipped = false

            if !CamloCAStageController.hostAvailable() {
                fatalMessage = "这个系统版本不支持原生画布预览，先看静态封面。"
                break
            }
            if let bgURL {
                do {
                    let bg = try makeController(bgURL)
                    stageControllers.append(bg)
                    primaryDocSize = bg.documentSize
                    primaryFlipped = bg.isGeometryFlipped
                    bg.rootLayer.zPosition = 0
                    PreviewLog.write("组装小步：底图根层挂载前")
                    stageContainerLayer.addSublayer(bg.rootLayer)
                    layeredBgLayer = bg.rootLayer
                    viewableCount += 1
                } catch {
                    warnings.append("底图画布加载失败，其余画面照常显示")
                }
            } else {
                warnings.append("底图画布缺失，其余画面照常显示")
            }

            docSize = sanitizedSize(primaryDocSize ?? CGSize(width: 390, height: 844))
            isFlipped = primaryFlipped

            let cLayer = makeClockLayer(
                fontStyle: styleSummary.clockFontStyle,
                color: styleSummary.clockColor ?? defaultClockColor(for: styleSummary),
                flipped: false
            )
            cLayer.zPosition = 10
            stageContainerLayer.addSublayer(cLayer)
            clockLayer = cLayer

            if let flURL {
                do {
                    let fl = try makeController(flURL)
                    stageControllers.append(fl)
                    fl.rootLayer.zPosition = 20
                    PreviewLog.write("组装小步：中层根层挂载前")
                    stageContainerLayer.addSublayer(fl.rootLayer)
                    layeredFlLayer = fl.rootLayer
                    viewableCount += 1
                } catch {
                    warnings.append("中层画布加载失败，已跳过，其余画面照常显示")
                }
            }
            if let fgURL {
                do {
                    let fg = try makeController(fgURL)
                    stageControllers.append(fg)
                    fg.rootLayer.zPosition = 30
                    PreviewLog.write("组装小步：顶层根层挂载前")
                    stageContainerLayer.addSublayer(fg.rootLayer)
                    layeredFgLayer = fg.rootLayer
                    viewableCount += 1
                } catch {
                    warnings.append("顶层画布加载失败，已跳过，其余画面照常显示")
                }
            }
            if viewableCount == 0 {
                fatalMessage = "画布加载失败，包可能和这个系统版本不合。先看静态封面。"
            }

        case .still(let imageURL):
            isFlipped = false
            if let data = try? Data(contentsOf: imageURL), let img = UIImage(data: data) {
                // 静态图按图片自己的宽高比定画布，横屏整张适配时不先裁一刀。
                let imgSize = img.size
                let ratio = imgSize.height > 1 ? imgSize.width / imgSize.height : 0
                docSize = (ratio > 0.25 && ratio < 4.0)
                    ? sanitizedSize(CGSize(width: 390, height: 390 / ratio))
                    : CGSize(width: 390, height: 844)
                let sLayer = CALayer()
                sLayer.contents = img.cgImage
                sLayer.contentsGravity = .resizeAspectFill
                sLayer.bounds = CGRect(origin: .zero, size: docSize)
                sLayer.position = CGPoint(x: docSize.width * 0.5, y: docSize.height * 0.5)
                sLayer.zPosition = 0
                stageContainerLayer.addSublayer(sLayer)
                stillImageLayer = sLayer
                layeredBgLayer = sLayer
                viewableCount = 1
            } else {
                docSize = CGSize(width: 390, height: 844)
                fatalMessage = "静态图加载失败，先看封面。"
            }
            let cLayer = makeClockLayer(
                fontStyle: styleSummary.clockFontStyle,
                color: styleSummary.clockColor ?? defaultClockColor(for: styleSummary),
                flipped: false
            )
            cLayer.zPosition = 10
            stageContainerLayer.addSublayer(cLayer)
            clockLayer = cLayer
        }

        PreviewLog.write("组装小步：布局前")
        layoutStageLayers()
        PreviewLog.write("组装小步：切初始态前")
        transition(to: currentStage, immediate: true)
        PreviewLog.write("组装小步：切初始态完成")
        return (fatal: fatalMessage, warnings: warnings)
    }

    func transition(
        to newStage: LockScreenStage,
        immediate: Bool = false,
        speed: Double = 1.0,
        force: Bool = false
    ) {
        resumeScrubClock()
        let stageChanged = (newStage != currentStage) || immediate || force
        currentStage = newStage
        guard stageChanged else { return }

        // 查看器修正（状态名候选表）：上游只认裸名 Sleep/Locked/Unlock，
        // 但实测考题包有四种命名——裸名、带 Light 后缀、
        // Lock/Home + PortraitUp + Light、无状态走属性组。
        // 只认裸名的话 7 张包三态切换全部失效、停在初始息屏态。
        // 这里逐画布按候选表探测（固定浅色一套，Dark 兜底），命中哪个切哪个；
        // 同包内命名不一致（如底/中六态、顶裸名）也逐画布处理。
        // 打开时按真机点亮的速度播息屏->锁屏过渡（倍速 1）：
        // scene.caml 类（s5/s6/s7）没有环境循环动画，星星/标志的动
        // 全在状态过渡里（1.3-2.5 秒），之前首次落位用 60 倍把过渡
        // 压成几十毫秒，打开就是静止画面，和真机点亮完全不一样
        // （2026-12-21 Nô en 实证）。immediate 只表示属性组/静态图
        // 直接落位，状态过渡照常播。
        let stateCandidates: [String]
        switch newStage {
        case .sleep:
            stateCandidates = ["Sleep", "Sleep Light", "Sleep PortraitUp Light",
                               "Sleep Dark", "Sleep PortraitUp Dark"]
        case .locked:
            stateCandidates = ["Locked", "Locked Light", "Lock PortraitUp Light",
                               "Locked Dark", "Lock PortraitUp Dark"]
        case .unlock:
            stateCandidates = ["Unlock", "Unlock Light", "Home PortraitUp Light",
                               "Unlock Dark", "Home PortraitUp Dark"]
        }

        var handledByStateController = false
        for controller in stageControllers {
            var matched = false
            for candidate in stateCandidates where controller.hasStateNamed(candidate) {
                let stateSpeed = immediate ? 1.0 : Float(max(0.5, min(3.0, speed)))
                if controller.transition(toStateNamed: candidate, speed: stateSpeed) {
                    handledByStateController = true
                    matched = true
                }
                break
            }
            // 没命中状态名的画布只在打开时落一次初始态，之后切态不要
            // 反复重申初始态——初始多为息屏态，环境动画的 speed 覆盖
            // 会被打回息屏的 0，锁屏就静止了。
            if !matched && propertyTargets.isEmpty && immediate {
                controller.applyInitialStates()
            }
        }

        if !handledByStateController && !propertyTargets.isEmpty {
            CATransaction.begin()
            CATransaction.setDisableActions(immediate)
            CATransaction.setAnimationDuration(0.55 / max(0.5, min(3.0, speed)))
            CATransaction.setAnimationTimingFunction(CAMediaTimingFunction(name: .easeInEaseOut))
            for target in propertyTargets {
                let value: Double
                switch newStage {
                case .sleep:  value = target.sleepValue
                case .locked: value = target.lockValue
                case .unlock: value = target.homeValue
                }
                // keyPath 来自包数据，走宿主白名单 + @try，非法路径跳过不崩。
                _ = CamloCAStageController.safeSetNumberValue(
                    value, forKeyPath: target.keyPath, on: target.layer
                )
            }
            CATransaction.commit()
        }

        if let stillImageLayer {
            CATransaction.begin()
            CATransaction.setDisableActions(immediate)
            stillImageLayer.opacity = (newStage == .sleep) ? 0.52 : 1.0
            CATransaction.commit()
        }

        updateClockVisibilityOpacity(animated: !immediate)
    }

    /// 回前台/重新出现时重申当前态：切后台、弹分享单回来后，
    /// 状态过渡可能停在半路、环境动画可能被系统暂停。
    /// 只恢复容器/根层速度并重切一次当前态，不碰子层 speed——
    /// 开花/一滑就透明那类 scrub 时间轴层 speed 本来就是 0，
    /// 靠 timeOffset 驱动，强行改 1 会让它自己播起来。
    func reapplyCurrentStage() {
        guard !stageControllers.isEmpty || stillImageLayer != nil else { return }
        if stageContainerLayer.speed == 0 {
            stageContainerLayer.speed = 1
        }
        for controller in stageControllers where controller.rootLayer.speed == 0 {
            controller.rootLayer.speed = 1
        }
        transition(to: currentStage, speed: 1.0, force: true)
    }

    /// 跟手插值：属性组包把每个属性在两态之间按进度插值（真 scrub）；
    /// 时钟透明度所有包都跟手。状态控制器包没有属性组，画面本体
    /// 没法 scrub（状态机只有整段过渡），靠提前触发 + 倍速贴近跟手。
    func scrub(from: LockScreenStage, to: LockScreenStage, progress: CGFloat) {
        let p = Double(max(0, min(1, progress)))
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for target in propertyTargets {
            func value(for stage: LockScreenStage) -> Double {
                switch stage {
                case .sleep: return target.sleepValue
                case .locked: return target.lockValue
                case .unlock: return target.homeValue
                }
            }
            let interpolated = value(for: from) + (value(for: to) - value(for: from)) * p
            _ = CamloCAStageController.safeSetNumberValue(
                interpolated, forKeyPath: target.keyPath, on: target.layer
            )
        }
        if let clockLayer {
            func clockOpacity(for stage: LockScreenStage) -> Double {
                if !showClock || stage == .unlock { return 0 }
                return stage == .sleep ? 0.58 : 1.0
            }
            clockLayer.opacity = Float(
                clockOpacity(for: from) + (clockOpacity(for: to) - clockOpacity(for: from)) * p
            )
        }
        if let stillImageLayer {
            func stillOpacity(for stage: LockScreenStage) -> Double {
                stage == .sleep ? 0.52 : 1.0
            }
            stillImageLayer.opacity = Float(
                stillOpacity(for: from) + (stillOpacity(for: to) - stillOpacity(for: from)) * p
            )
        }
        CATransaction.commit()
        scrubStateTransition(from: from, to: to, progress: p)
    }

    /// 状态控制器包真跟手（build34）：先把目标态过渡挂上，
    /// 立刻暂停容器时钟，之后手指进度 1:1 映射 timeOffset——
    /// 滑多少动多少、停住不动、回滑倒退。松手 transition()
    /// 恢复时钟，剩余动画自然播完或切回。
    private func scrubStateTransition(from: LockScreenStage, to: LockScreenStage, progress: Double) {
        guard propertyTargets.isEmpty, !stageControllers.isEmpty, from != to else { return }
        if scrubTransitionTarget != to {
            resumeScrubClock()
            // 挂目标态过渡（currentStage 同步到目标，松手落位一致）
            transition(to: to, speed: 1.0, force: true)
            scrubTransitionTarget = to
            scrubDuration = maxTransitionDuration()
            scrubBeginLocalTime = stageContainerLayer.convertTime(CACurrentMediaTime(), from: nil)
            stageContainerLayer.speed = 0
            stageContainerLayer.timeOffset = scrubBeginLocalTime
            PreviewLog.write("真跟手 scrub 开始：\(from)->\(to)，过渡时长 \(String(format: "%.2f", scrubDuration)) 秒")
        }
        stageContainerLayer.timeOffset = scrubBeginLocalTime + progress * scrubDuration
    }

    private func resumeScrubClock() {
        guard scrubTransitionTarget != nil else { return }
        scrubTransitionTarget = nil
        let paused = stageContainerLayer.timeOffset
        stageContainerLayer.speed = 1
        stageContainerLayer.timeOffset = 0
        stageContainerLayer.beginTime = 0
        let localNow = stageContainerLayer.convertTime(CACurrentMediaTime(), from: nil)
        stageContainerLayer.beginTime = localNow - paused
    }

    /// 过渡动画最长时长：递归收集各画布根层动画 duration。
    private func maxTransitionDuration() -> CFTimeInterval {
        var best: CFTimeInterval = 0
        func walk(_ layer: CALayer, depth: Int) {
            guard depth < 8 else { return }
            for key in layer.animationKeys() ?? [] {
                if let anim = layer.animation(forKey: key), anim.duration > best,
                   anim.duration < 10 {
                    best = anim.duration
                }
            }
            for sub in layer.sublayers ?? [] { walk(sub, depth: depth + 1) }
        }
        for controller in stageControllers { walk(controller.rootLayer, depth: 0) }
        return best > 0.2 ? best : 1.6
    }

    func setClockVisible(_ visible: Bool) {
        guard visible != showClock else { return }
        showClock = visible
        updateClockVisibilityOpacity(animated: true)
    }

    func setGyroEnabled(_ enabled: Bool) {
        gyroActive = enabled
        if !enabled {
            applyParallaxTilt(x: 0, y: 0)
        }
    }

    func applyParallaxTilt(x: CGFloat, y: CGFloat) {
        lastTiltX = x
        lastTiltY = y
        CATransaction.begin()
        CATransaction.setDisableActions(true)

        if !parallaxTargets.isEmpty {
            let normX = gyroActive ? Double(max(-1.0, min(1.0, x))) : 0.0
            let normY = gyroActive ? Double(max(-1.0, min(1.0, y))) : 0.0
            for target in parallaxTargets {
                let norm = (target.axis.lowercased() == "y") ? normY : normX
                let span = (target.maxOffset - target.minOffset) * 0.5
                let delta = span * norm
                _ = CamloCAStageController.safeSetNumberValue(
                    target.baseValue + delta,
                    forKeyPath: target.keyPath,
                    on: target.layer
                )
            }
        } else if layeredBgLayer != nil || layeredFlLayer != nil || layeredFgLayer != nil {
            let nx = gyroActive ? x : 0
            let ny = gyroActive ? y : 0
            // 整张适配（横屏/iPad）时画布边缘就贴着适配框，1.06 放大
            // 会把顶/底裁掉、平移会露边：fit 下不放大、平移收敛到三成。
            let scale = (gyroActive && !isAspectFit) ? CGFloat(1.06) : CGFloat(1.0)
            let travel: CGFloat = isAspectFit ? 0.3 : 1.0
            let dxBase = nx * (docSize.width / 390.0) * travel
            let dyBase = ny * (docSize.height / 844.0) * travel

            func layerTransform(_ layer: CALayer, dx: CGFloat, dy: CGFloat, extraScale: CGFloat) {
                let base = rootBaseScales[ObjectIdentifier(layer)] ?? CGSize(width: 1, height: 1)
                var t = CATransform3DMakeTranslation(dx, dy, 0)
                t = CATransform3DScale(t, base.width * extraScale, base.height * extraScale, 1)
                layer.transform = t
            }
            if let bg = layeredBgLayer {
                layerTransform(bg, dx: dxBase * 7.5, dy: dyBase * 9.5, extraScale: scale)
            }
            if let fl = layeredFlLayer {
                layerTransform(fl, dx: -dxBase * 12.0, dy: -dyBase * 15.0, extraScale: scale)
            }
            if let fg = layeredFgLayer {
                layerTransform(fg, dx: -dxBase * 16.0, dy: -dyBase * 20.0, extraScale: 1)
            }
        }

        CATransaction.commit()
    }

    func teardown() {
        clockTimer?.invalidate()
        clockTimer = nil
        rootBaseScales.removeAll()
        for controller in stageControllers {
            controller.teardown()
            controller.rootLayer.removeFromSuperlayer()
        }
        stageControllers.removeAll()
        stillImageLayer?.removeFromSuperlayer()
        stillImageLayer = nil
        clockLayer?.removeFromSuperlayer()
        clockLayer = nil
        layeredBgLayer = nil
        layeredFlLayer = nil
        layeredFgLayer = nil
        parallaxTargets.removeAll()
        propertyTargets.removeAll()
    }

    // MARK: - Private Geometry & Clock Helpers

    private func sanitizedSize(_ raw: CGSize) -> CGSize {
        let w = (raw.width > 1 && raw.width < 10000) ? raw.width : 390
        let h = (raw.height > 1 && raw.height < 10000) ? raw.height : 844
        return CGSize(width: w, height: h)
    }

    private func layoutStageLayers() {
        let viewW = max(bounds.width, 1)
        let viewH = max(bounds.height, 1)
        stageContainerLayer.bounds = CGRect(origin: .zero, size: bounds.size)
        stageContainerLayer.position = CGPoint(x: viewW * 0.5, y: viewH * 0.5)

        let sx = viewW / max(docSize.width, 1)
        let sy = viewH / max(docSize.height, 1)
        // 视图与画布宽高比接近才铺满裁切；横屏/iPad 宽高比差得多，
        // 改整张适配居中（黑边），时钟和画面全貌都在，不只剩中间带。
        let viewRatio = viewW / viewH
        let docRatio = max(docSize.width, 1) / max(docSize.height, 1)
        isAspectFit = abs(viewRatio / docRatio - 1) > 0.18
        let aspectScale = isAspectFit ? min(sx, sy) : max(sx, sy)
        // build34 过渡横缝：画布微放大 1.5% 吃掉边缘缝
        stageContainerLayer.sublayerTransform = CATransform3DMakeScale(aspectScale * 1.015, aspectScale * 1.015, 1)

        let center = CGPoint(x: viewW * 0.5, y: viewH * 0.5)
        let docCenter = CGPoint(x: docSize.width * 0.5, y: docSize.height * 0.5)
        let duoPlaneNames: Set<String> = ["BACKGROUND", "FLOATING", "BACKGROUND_INNER", "FLOATING_INNER"]
        for controller in stageControllers {
            let root = controller.rootLayer
            // 逐画布尺寸：根层用它自己的 documentSize，再缩放对齐到底图
            // 尺寸。尺寸不一致的包（如顶层 390x844、底图 440x956）
            // 以前强改 bounds 内容会偏移；现在居中缩放对齐，边缘齐平。
            // 双屏变体包保持上游处理（平面位置按 docSize 摆的）。
            let ownSize = sanitizedSize(controller.documentSize)
            if duoVariantActive {
                root.bounds = CGRect(origin: .zero, size: docSize)
                root.transform = CATransform3DIdentity
                rootBaseScales[ObjectIdentifier(root)] = CGSize(width: 1, height: 1)
            } else {
                root.bounds = CGRect(origin: .zero, size: ownSize)
                let baseScale = CGSize(
                    width: docSize.width / max(ownSize.width, 1),
                    height: docSize.height / max(ownSize.height, 1)
                )
                rootBaseScales[ObjectIdentifier(root)] = baseScale
                root.transform = CATransform3DMakeScale(baseScale.width, baseScale.height, 1)
            }
            root.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            root.position = center
            if let sublayers = root.sublayers {
                for sub in sublayers where sub !== clockLayer {
                    if let name = sub.name?.uppercased(), duoPlaneNames.contains(name) {
                        sub.anchorPoint = CGPoint(x: 0.5, y: 0.5)
                        sub.position = duoVariantActive
                            ? docCenter
                            : CGPoint(x: ownSize.width * 0.5, y: ownSize.height * 0.5)
                    }
                }
            }
        }
        if let stillImageLayer {
            stillImageLayer.bounds = CGRect(origin: .zero, size: docSize)
            stillImageLayer.position = center
        }
        if let clockLayer {
            if clockLayer.superlayer === stageContainerLayer {
                clockLayer.bounds = CGRect(origin: .zero, size: docSize)
                clockLayer.position = center
            } else if let host = clockLayer.superlayer {
                // 时钟夹在参数化包根层里：按根层自己的尺寸居中，
                // 根层缩放对齐后时钟正好铺满底图范围。
                let hostSize = host.bounds.size
                clockLayer.bounds = CGRect(origin: .zero, size: hostSize)
                clockLayer.position = CGPoint(x: hostSize.width * 0.5, y: hostSize.height * 0.5)
            }
        }
        // 布局重写了根层 transform，倾斜视差立刻按最近倾斜量补回去。
        if gyroActive {
            applyParallaxTilt(x: lastTiltX, y: lastTiltY)
        }
    }

    private func updateClockVisibilityOpacity(animated: Bool) {
        guard let clockLayer else { return }
        let targetOpacity: Float
        if !showClock || currentStage == .unlock {
            targetOpacity = 0.0
        } else if currentStage == .sleep {
            targetOpacity = 0.58
        } else {
            targetOpacity = 1.0
        }
        CATransaction.begin()
        CATransaction.setDisableActions(!animated)
        CATransaction.setAnimationDuration(0.28)
        clockLayer.opacity = targetOpacity
        CATransaction.commit()
    }

    private func defaultClockColor(for summary: ParsedPosterStyleSummary) -> RGBAColor {
        if let lum = summary.contentsLuminance, lum > 0.66 {
            return RGBAColor(r: 0.14, g: 0.16, b: 0.20, a: 0.90)
        }
        return RGBAColor(r: 0.97, g: 0.98, b: 1.0, a: 0.92)
    }

    private func makeClockLayer(fontStyle: ClockFontStyle, color: RGBAColor, flipped: Bool) -> CALayer {
        clockFontStyle = fontStyle
        clockColor = color
        let renderW = max(docSize.width, 120)
        let renderH = max(docSize.height, 120)
        let isLandscape = renderW > renderH
        let refDim = min(renderW, renderH)
        let scaleFactor: CGFloat = renderW < 600 ? 3.0 : 1.0

        let format = UIGraphicsImageRendererFormat()
        format.scale = scaleFactor
        format.opaque = false

        let renderer = UIGraphicsImageRenderer(size: CGSize(width: renderW, height: renderH), format: format)
        let uiColor = color.uiColor
        let dateFont = UIFont.systemFont(ofSize: refDim * 0.048, weight: .semibold)
        let timeFont = fontStyle.uiFont(size: refDim * (isLandscape ? 0.195 : 0.255))

        var r: CGFloat = 0
        var g: CGFloat = 0
        var b: CGFloat = 0
        var a: CGFloat = 0
        let luminance: CGFloat
        if uiColor.getRed(&r, green: &g, blue: &b, alpha: &a) {
            luminance = 0.2126 * r + 0.7152 * g + 0.0722 * b
        } else {
            luminance = 0.2126 * CGFloat(color.r) + 0.7152 * CGFloat(color.g) + 0.0722 * CGFloat(color.b)
        }

        let shadow = NSShadow()
        shadow.shadowColor = luminance < 0.35
            ? UIColor.white.withAlphaComponent(0.45)
            : UIColor.black.withAlphaComponent(0.24)
        shadow.shadowBlurRadius = refDim * 0.025
        shadow.shadowOffset = CGSize(width: 0, height: refDim * 0.008)

        let img = renderer.image { _ in
            let datePara = NSMutableParagraphStyle()
            datePara.alignment = .center
            // 查看器适配：日期显示真实日期（含农历），时间显示真实时间，
            // 上游写死 09:41。文字生成在 NativePreview.swift。
            let dateText = NativePreviewClockText.dateString()
            let dateAttr = NSAttributedString(
                string: dateText,
                attributes: [
                    .font: dateFont,
                    .foregroundColor: uiColor.withAlphaComponent(0.90),
                    .paragraphStyle: datePara,
                    .shadow: shadow
                ]
            )
            dateAttr.draw(in: CGRect(x: 0, y: renderH * (isLandscape ? 0.08 : 0.095), width: renderW, height: renderH * 0.06))

            let timePara = NSMutableParagraphStyle()
            timePara.alignment = .center
            let timeAttr = NSAttributedString(
                string: NativePreviewClockText.timeString(),
                attributes: [
                    .font: timeFont,
                    .foregroundColor: uiColor,
                    .paragraphStyle: timePara,
                    .kern: fontStyle.letterSpacing * (refDim / 390.0) * 1.6,
                    .shadow: shadow
                ]
            )
            timeAttr.draw(in: CGRect(x: 0, y: renderH * (isLandscape ? 0.13 : 0.125), width: renderW, height: refDim * 0.32))
        }

        let layer = CALayer()
        layer.contents = img.cgImage
        layer.contentsGravity = .resizeAspect
        layer.bounds = CGRect(origin: .zero, size: docSize)
        if flipped {
            layer.transform = CATransform3DMakeScale(1, -1, 1)
        }
        scheduleClockRefresh()
        return layer
    }

    /// 时钟是烘焙图片，跨分钟必须重画：对齐到下一分钟边界触发，
    /// 用存下的样式参数重走 makeClockLayer 只换 contents。
    /// teardown 时停表；重画后重新对齐下一分钟。
    private func scheduleClockRefresh() {
        clockTimer?.invalidate()
        let now = Date()
        let calendar = Calendar.current
        guard let nextMinute = calendar.nextDate(
            after: now,
            matching: DateComponents(second: 0),
            matchingPolicy: .nextTime
        ) else { return }
        let interval = max(0.05, nextMinute.timeIntervalSince(now) + 0.05)
        let timer = Timer(timeInterval: interval, repeats: false) { [weak self] _ in
            guard let self, let clockLayer = self.clockLayer else { return }
            let flipped = clockLayer.transform.m22 < 0
            let fresh = self.makeClockLayer(
                fontStyle: self.clockFontStyle,
                color: self.clockColor,
                flipped: flipped
            )
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            clockLayer.contents = fresh.contents
            CATransaction.commit()
        }
        RunLoop.main.add(timer, forMode: .common)
        clockTimer = timer
    }

    private func configureDuoDisplayVariantIfNeeded(
        in stage: CamloCAStageController,
        surface: DuoScreenSurface,
        fallbackSize: CGSize
    ) -> [String: Any]? {
        let rootSublayers = stage.rootLayer.sublayers ?? []
        let bgOuter = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare("BACKGROUND") == .orderedSame })
        let flOuter = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare("FLOATING") == .orderedSame })
        let bgInner = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare("BACKGROUND_INNER") == .orderedSame })
        let flInner = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare("FLOATING_INNER") == .orderedSame })

        let variants = stage.rootLayer.style?["wallpapers"] as? [[String: Any]]
        duoVariantActive = variants != nil || bgInner != nil || flInner != nil
        let targetScreenName = (surface == .innerUnfolded) ? "Inner" : "Outer"
        let selected = variants?.first(where: {
            ($0["screenName"] as? String)?.caseInsensitiveCompare(targetScreenName) == .orderedSame
        })

        let showInner = (surface == .innerUnfolded) && (bgInner != nil || selected != nil)
        if showInner {
            bgOuter?.isHidden = true
            flOuter?.isHidden = true
            bgInner?.isHidden = false
            flInner?.isHidden = false
            bgInner?.zPosition = 0
            flInner?.zPosition = 10
            if let iw = numericValue(selected?["idealWidth"]),
               let ih = numericValue(selected?["idealHeight"]), iw > 1, ih > 1 {
                docSize = CGSize(width: iw, height: ih)
            } else {
                docSize = DuoScreenSurface.innerUnfolded.logicalSize
            }
        } else {
            bgOuter?.isHidden = false
            flOuter?.isHidden = false
            bgInner?.isHidden = true
            flInner?.isHidden = true
            if let ow = numericValue(selected?["idealWidth"]),
               let oh = numericValue(selected?["idealHeight"]), ow > 1, oh > 1 {
                docSize = CGSize(width: ow, height: oh)
            } else {
                docSize = sanitizedSize(fallbackSize)
            }
        }

        let targetCenter = CGPoint(x: docSize.width * 0.5, y: docSize.height * 0.5)
        for plane in [bgOuter, flOuter, bgInner, flInner].compactMap({ $0 }) {
            plane.anchorPoint = CGPoint(x: 0.5, y: 0.5)
            plane.position = targetCenter
        }
        return selected
    }

    private func insertClockBetweenParameterizedPlanes(
        in root: CALayer,
        summary: ParsedPosterStyleSummary,
        surface: DuoScreenSurface
    ) {
        let sublayers = root.sublayers ?? []
        let preferInner = (surface == .innerUnfolded) && sublayers.contains(where: { $0.name?.caseInsensitiveCompare("BACKGROUND_INNER") == .orderedSame })
        let bgLayer = preferInner
            ? sublayers.first(where: { $0.name?.caseInsensitiveCompare("BACKGROUND_INNER") == .orderedSame })
            : sublayers.first(where: { $0.name?.caseInsensitiveCompare("BACKGROUND") == .orderedSame })
        let flLayer = preferInner
            ? sublayers.first(where: { $0.name?.caseInsensitiveCompare("FLOATING_INNER") == .orderedSame })
            : sublayers.first(where: { $0.name?.caseInsensitiveCompare("FLOATING") == .orderedSame })

        let cLayer = makeClockLayer(
            fontStyle: summary.clockFontStyle,
            color: summary.clockColor ?? defaultClockColor(for: summary),
            flipped: root.isGeometryFlipped
        )
        clockLayer = cLayer

        if let flLayer {
            let bgZ = bgLayer?.zPosition ?? 0
            if flLayer.zPosition <= bgZ + 1 {
                flLayer.zPosition = bgZ + 10
            }
            cLayer.zPosition = bgZ + (flLayer.zPosition - bgZ) * 0.5
            root.insertSublayer(cLayer, below: flLayer)
        } else {
            cLayer.zPosition = 5
            root.addSublayer(cLayer)
        }
    }

    private func collectParallaxTargets(from stage: CamloCAStageController, variantDict: [String: Any]?) {
        let groups: [[String: Any]]
        if let variantDict {
            let bg = (variantDict["backgroundParallaxGroups"] as? [[String: Any]]) ?? []
            let fg = (variantDict["floatingParallaxGroups"] as? [[String: Any]]) ?? []
            groups = bg + fg
        } else if let top = stage.rootLayer.style?["wallpaperParallaxGroups"] as? [[String: Any]] {
            groups = top
        } else {
            return
        }

        var targets: [ParallaxTarget] = []
        for group in groups {
            guard let layerName = group["layerName"] as? String,
                  let keyPath = group["keyPath"] as? String else { continue }
            let axis = (group["axis"] as? String) ?? (keyPath.lowercased().hasSuffix(".y") ? "y" : "x")
            let rawMin = numericValue(group["mapMinTo"]) ?? -20.0
            let rawMax = numericValue(group["mapMaxTo"]) ?? 20.0
            let axisDim = (axis.lowercased() == "y") ? Double(docSize.height) : Double(docSize.width)
            let maxAllowedSpan = max(12.0, axisDim * 0.115)

            let halfSpan = (rawMax - rawMin) * 0.5
            let clampedSpan: Double
            if abs(halfSpan) > maxAllowedSpan {
                clampedSpan = (halfSpan >= 0 ? 1.0 : -1.0) * maxAllowedSpan
            } else {
                clampedSpan = halfSpan
            }

            let matchedLayers = findLayers(named: layerName, under: stage.rootLayer)
            for layer in matchedLayers {
                // 白名单外/读不到的 keyPath 整条跳过，不进 KVC 崩溃。
                guard let currentVal = CamloCAStageController
                    .safeNumberValue(forKeyPath: keyPath, on: layer)?.doubleValue
                else { continue }
                targets.append(
                    ParallaxTarget(
                        layer: layer,
                        keyPath: keyPath,
                        baseValue: currentVal,
                        minOffset: -clampedSpan,
                        maxOffset: clampedSpan,
                        axis: axis
                    )
                )
            }
        }
        parallaxTargets = targets
    }

    private func collectPropertyTargets(
        from stage: CamloCAStageController,
        variantDict: [String: Any]?,
        surface: DuoScreenSurface
    ) {
        let groups: [[String: Any]]
        if let variantDict {
            let bg = (variantDict["backgroundPropertyGroups"] as? [[String: Any]]) ?? []
            let fg = (variantDict["floatingPropertyGroups"] as? [[String: Any]]) ?? []
            groups = bg + fg
        } else if let top = stage.rootLayer.style?["wallpaperPropertyGroups"] as? [[String: Any]], !top.isEmpty {
            groups = top
        } else {
            return
        }
        let rootSublayers = stage.rootLayer.sublayers ?? []
        let useInner = (surface == .innerUnfolded) && rootSublayers.contains(where: { $0.name?.caseInsensitiveCompare("BACKGROUND_INNER") == .orderedSame })
        let bgPlane = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare(useInner ? "BACKGROUND_INNER" : "BACKGROUND") == .orderedSame })
        let flPlane = rootSublayers.first(where: { $0.name?.caseInsensitiveCompare(useInner ? "FLOATING_INNER" : "FLOATING") == .orderedSame })

        var targets: [PropertyTarget] = []
        for group in groups {
            guard let layerName = group["layerName"] as? String,
                  let keyPath = group["keyPath"] as? String,
                  let lockVal = numericValue(group["v_lock"]) else { continue }
            let homeVal = numericValue(group["v_home"]) ?? lockVal
            let sleepVal = numericValue(group["v_sleep"]) ?? lockVal
            let viewName = (group["view"] as? String) ?? ""

            let searchRoot: CALayer
            if viewName.caseInsensitiveCompare("Floating") == .orderedSame, let flPlane {
                searchRoot = flPlane
            } else if viewName.caseInsensitiveCompare("Background") == .orderedSame, let bgPlane {
                searchRoot = bgPlane
            } else {
                searchRoot = stage.rootLayer
            }

            let matches = findLayers(named: layerName, under: searchRoot).filter { layer in
                layer !== bgPlane && layer !== flPlane && layer !== stage.rootLayer
            }
            for layer in matches {
                targets.append(
                    PropertyTarget(
                        layer: layer,
                        keyPath: keyPath,
                        sleepValue: sleepVal,
                        lockValue: lockVal,
                        homeValue: homeVal
                    )
                )
            }
        }
        propertyTargets = targets
    }

    private func findLayers(named targetName: String, under root: CALayer) -> [CALayer] {
        var found: [CALayer] = []
        if root.name?.caseInsensitiveCompare(targetName) == .orderedSame {
            found.append(root)
        }
        for sub in root.sublayers ?? [] {
            found.append(contentsOf: findLayers(named: targetName, under: sub))
        }
        return found
    }

    private func numericValue(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        if let n = any as? NSNumber { return n.doubleValue }
        if let s = any as? String { return Double(s.trimmingCharacters(in: .whitespacesAndNewlines)) }
        return nil
    }
}
