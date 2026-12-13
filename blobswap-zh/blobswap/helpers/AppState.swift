//
//  AppState.swift
//  blobswap
//
//  Created by ruter on 12.12.26.
//

import SwiftUI
import Combine

enum AppPaths {
    static var backups: String {
        let url = backups_url
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url.path
    }

    private static var backups_url: URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return baseURL.appendingPathComponent("backups", isDirectory: true)
    }

    static var tendies: String {
        let url = tendies_url
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
        return url.path
    }

    private static var tendies_url: URL {
        let baseURL = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        return baseURL.appendingPathComponent("tendies", isDirectory: true)
    }
}

final class AppState: ObservableObject {
    static let shared = AppState()

    @Published var token: String {
        didSet { UserDefaults.standard.set(token, forKey: "token") }
    }

    @Published var path = "/private/var/mobile/Containers/"

    @Published var hide_token: Bool {
        didSet { UserDefaults.standard.set(hide_token, forKey: "hide_token") }
    }

    @Published var auto_token: Bool {
        didSet { UserDefaults.standard.set(auto_token, forKey: "auto_token") }
    }

    @Published var carrier_path: String?

    @Published var show_respring = false
    @Published var poster_files: [URL] = []

    var valid: Bool {
        (sandbox_extension_consume(token) ?? -1) >= 0
    }

    private init() {
        token = UserDefaults.standard.string(forKey: "token") ?? ""
        hide_token = UserDefaults.standard.bool(forKey: "hide_token")
        auto_token = UserDefaults.standard.object(forKey: "auto_token") as? Bool ?? true

        carrier_path = nil
        if let encoded = UserDefaults.standard.data(forKey: "carrier_bm") {
            var stale = false
            if let url = try? URL(
                resolvingBookmarkData: encoded,
                options: [],
                relativeTo: nil,
                bookmarkDataIsStale: &stale
            ), !stale {
                _ = url.startAccessingSecurityScopedResource()
                carrier_path = url.path
                bs_set_carrier(encoded)
            }
        }
        if carrier_path == nil {
            try_auto_carrier()
        }
    }

    /// 自动找载体，不用选文件夹：先试 App 自己的 Documents
    /// （开了文件共享后它在「我的 iPhone」下面，书签带 FileProvider 标识），
    /// 再试 iCloud 云盘目录。哪个书签带 fp: 标识就用哪个。
    func try_auto_carrier() {
        let fm = FileManager.default
        var candidates: [(String, URL)] = []
        if let docs = fm.urls(for: .documentDirectory, in: .userDomainMask).first {
            // 放个占位文件，让系统把这个文件夹登记进文件 App
            let keep = docs.appendingPathComponent("blobswap.txt")
            if !fm.fileExists(atPath: keep.path) {
                try? "blobswap 汉化版".write(to: keep, atomically: true, encoding: .utf8)
            }
            candidates.append(("自己的 Documents 文件夹", docs))
        }
        let mobileDocs = URL(fileURLWithPath: NSHomeDirectory())
            .appendingPathComponent("Library/Mobile Documents")
        candidates.append(("iCloud 云盘", mobileDocs.appendingPathComponent("com~apple~CloudDocs")))
        candidates.append(("Mobile Documents", mobileDocs))

        for (label, url) in candidates {
            do {
                let bookmark = try url.bookmarkData(
                    options: [],
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                let has_fp = bookmark.range(of: Data("fp:/".utf8)) != nil
                print("(bs) 自动载体试 \(label)：书签 \(bookmark.count) 字节，FileProvider 标识 \(has_fp ? "有" : "没有")")
                if has_fp {
                    UserDefaults.standard.set(bookmark, forKey: "carrier_bm")
                    carrier_path = url.path
                    bs_set_carrier(bookmark)
                    print("(bs) 已自动设置载体文件夹：\(url.path)")
                    return
                }
            } catch {
                print("(bs) 自动载体试 \(label)：书签做不出来（\(error.localizedDescription)）")
            }
        }
        print("(bs) 自动载体没找到，还是得手动选文件夹")
    }

    func set_carrier(url: URL) {
        guard url.startAccessingSecurityScopedResource() else {
            print("(bs) 载体文件夹打不开（无访问权限）：\(url.path)")
            Alertinator.shared.alert(
                title: "载体文件夹保存失败",
                body: "这个文件夹打不开，换一个「我的 iPhone」下面的文件夹再试。"
            )
            return
        }
        do {
            let bookmark = try url.bookmarkData(
                options: [],
                includingResourceValuesForKeys: nil,
                relativeTo: nil
            )
            UserDefaults.standard.set(bookmark, forKey: "carrier_bm")
            carrier_path = url.path
            bs_set_carrier(bookmark)
            print("(bs) 载体文件夹已保存：\(url.path)")
        } catch {
            url.stopAccessingSecurityScopedResource()
            print("(bs) 载体文件夹保存失败：\(error.localizedDescription)")
            Alertinator.shared.alert(
                title: "载体文件夹保存失败",
                body: "保存书签时出错：\(error.localizedDescription)。换一个「我的 iPhone」下面的文件夹再试。"
            )
        }
    }

    func clear_carrier() {
        UserDefaults.standard.removeObject(forKey: "carrier_bm")
        carrier_path = nil
        bs_set_carrier(nil)
    }

    func issue_token() {
        if carrier_path == nil {
            try_auto_carrier()
        }
        if carrier_path == nil {
            token = "获取令牌失败。"
            print("(bs) 还没选载体文件夹，先在主界面点「选择载体文件夹」")
            return
        }

        path.withCString { bs_grant($0) }

        print("(bs) 正在为路径获取令牌：\(path)")
        guard let result = "com.apple.app-sandbox.read-write".withCString({
            sandbox_extension_issue_file($0, path, 0)
        }) else {
            print("(bs) 获取令牌失败")
            token = "获取令牌失败。"
            return
        }

        defer { free(result) }
        token = String(cString: result)
        print("(bs) 令牌获取成功")
    }

    func respring() {
        show_respring = true
    }

    func append_poster_file(_ url: URL) {
        guard is_pb_archive(url) else {
            print("(pb) 不是壁纸包，已忽略：\(url.lastPathComponent)")
            return
        }

        if poster_files.contains(url) {
            return
        }

        _ = url.startAccessingSecurityScopedResource()
        poster_files.append(url)
    }

    func remove_poster_files(at offsets: IndexSet) {
        for index in offsets {
            poster_files[index].stopAccessingSecurityScopedResource()
        }

        poster_files.remove(atOffsets: offsets)
    }

    func clear_pb_files() {
        for url in poster_files {
            url.stopAccessingSecurityScopedResource()
        }

        poster_files.removeAll()
    }
}

func is_pb_archive(_ url: URL) -> Bool {
    switch url.pathExtension.lowercased() {
    case "tendies", "zip":
        return true
    default:
        return false
    }
}
