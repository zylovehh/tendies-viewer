import SwiftUI

// App 入口：整个界面就是一个全屏 WKWebView，见 WebView.swift。
// 之前用 GeometryReader + .frame(geo) 会在启动时按竖屏尺寸定住，导致横屏后右侧留黑条。
// 现在直接让 WebView 铺满窗口并忽略安全区，尺寸由系统窗口决定，不再用启动时的 UIScreen 尺寸。

// 分享进来的 zip / .tendies / .tendiesx / .tendiex 文件：用户在“文件”或别处分享壁纸包到查看器时，
// 系统经 onOpenURL 把文件 URL 交给 App；这里读出数据交给 WebView，
// 由 WebView 转给网页里的 __nativeImportZip 导入成项目。
// zip 里装满 .tendies / .tendiesx / .tendiex，单个 .tendies / .tendiesx / .tendiex 也能直接分享进来。
final class IncomingFileStore: ObservableObject {
    struct PendingImport {
        let data: Data
        let filename: String
    }
    @Published var pending: PendingImport?

    func handleIncomingURL(_ url: URL) {
        let ext = url.pathExtension.lowercased()
        guard ext == "zip" || ext == "tendies" || ext == "tendiesx" || ext == "tendiex" else { return }
        guard url.startAccessingSecurityScopedResource() else { return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return }
        let filename = url.lastPathComponent.isEmpty ? "wallpapers.zip" : url.lastPathComponent
        // 主线程改 @Published，避免后台线程改 UI 状态。
        DispatchQueue.main.async { [weak self] in
            self?.pending = PendingImport(data: data, filename: filename)
        }
    }
}

@main
struct TendiesViewerApp: App {
    @StateObject private var incomingFile = IncomingFileStore()
    // 检查更新用的远端版本号：打开 App 就拉 version.json 比一次，有新版弹提示框。
    @State private var remoteVersion: RemoteVersion?

    var body: some Scene {
        WindowGroup {
            ZStack(alignment: .bottomLeading) {
                WebView(incomingFile: incomingFile)
                    .ignoresSafeArea(.all, edges: .all)
                // 原生版本牌：不依赖网页，装的是哪一版一眼确认。
                // 网页被旧缓存端出来时，这个牌子能证明原生壳已替换。
                Text("V1.7 build 23")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .foregroundStyle(.white.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.45), in: Capsule())
                    .padding(.leading, 10)
                    .padding(.bottom, 10)
                    .allowsHitTesting(false)
            }
                // 小屏开大字体时界面不被撑爆：字号封顶，和壁纸匣/令牌助手一致。
                .dynamicTypeSize(.small ... .large)
                .onOpenURL { url in
                    incomingFile.handleIncomingURL(url)
                }
                .task {
                    remoteVersion = await UpdateChecker.checkForUpdate()
                }
                .updateAlert(remote: $remoteVersion)
        }
    }
}

// ---- 检查更新（原 UpdateChecker.swift 并进来：新文件不进工程会编不到） ----
/// 远端 version.json 的结构（放在下载页 docs/version.json 里）。
/// 顶层是壁纸匣那份，各 App 的号分节放：viewer / installer / editor。
/// 提示框要的就三个值：版本号、数字、下载页地址。
struct RemoteVersion: Decodable {
    let tag: String
    let number: Double
    let url: String
}

/// version.json 整份的结构，只取 viewer 这一节和顶层的 url。
private struct VersionFile: Decodable {
    struct Section: Decodable {
        let tag: String
        let number: Double
    }
    let viewer: Section?
    let url: String?
}

enum UpdateChecker {
    /// 本版的对外版本号（下载页/version.json 里 viewer 那节的号）。
    /// 发新版时这里和 version.json 一起 +0.1，不然新版装上还会弹“有新版本”。
    static let localTag = "V1.7"
    static let localNumber = 1.7

    /// 下载页上的 version.json 地址。
    static let versionURL = URL(string: "https://zylovehh.github.io/win97/version.json")!
    /// 点“去下载”跳去的下载页。
    static let downloadPageURL = URL(string: "https://zylovehh.github.io/win97/")!

    /// 拉 version.json，比版本号。有新版就回传远端信息，没有新版回传 nil。
    /// 拉不到（没网、文件没了）就当没新版，不报错、不打扰。
    static func checkForUpdate() async -> RemoteVersion? {
        do {
            // 不走缓存直接拉最新：GitHub Pages 给 version.json 设了 10 分钟缓存，
            // 用默认策略推完新版 10 分钟内还读到旧号、旧版不弹更新。每次都直接拉最新的。
            var request = URLRequest(url: versionURL)
            request.cachePolicy = .reloadIgnoringLocalCacheData
            let (data, _) = try await URLSession.shared.data(for: request)
            let file = try JSONDecoder().decode(VersionFile.self, from: data)
            guard let section = file.viewer else { return nil }
            if section.number > localNumber {
                return RemoteVersion(tag: section.tag, number: section.number, url: file.url ?? downloadPageURL.absoluteString)
            }
            return nil
        } catch {
            return nil
        }
    }
}

/// 更新提示框：有新版时弹出来，点“去下载”跳下载页，点“以后再说”关掉。
struct UpdateAlertModifier: ViewModifier {
    @Binding var remote: RemoteVersion?
    @Environment(\.openURL) private var openURL

    func body(content: Content) -> some View {
        content
            .alert("有新版本", isPresented: Binding(
                get: { remote != nil },
                set: { if !$0 { remote = nil } }
            )) {
                Button("去下载") {
                    if let url = URL(string: remote?.url ?? UpdateChecker.downloadPageURL.absoluteString) {
                        openURL(url)
                    }
                    remote = nil
                }
                Button("以后再说", role: .cancel) {
                    remote = nil
                }
            } message: {
                Text("新版本 \(remote?.tag ?? "") 已发布，点“去下载”到下载页拿新包，再用 AltStore / SideStore 装一次。")
            }
    }
}

extension View {
    func updateAlert(remote: Binding<RemoteVersion?>) -> some View {
        modifier(UpdateAlertModifier(remote: remote))
    }
}
