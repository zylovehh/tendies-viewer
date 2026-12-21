import SwiftUI
import UIKit
import CryptoKit
import Compression

// 原生真机预览（查看器新写部分）：网页点“原生预览”后走
// tendiesNativePreview 桥到这里，原生读项目原包
// （Documents/Projects/<项目号>/original.tendies），加密包先解密、
// zip 解压到缓存，再交给搬来的舞台代码判定画布、叠放、夹时钟、切三态
// （LiveCAPreviewView.swift + CAPackageHost.h/.m，GPLv3，保留署名）。
// 本文件只管解密、解压、缓存、全屏界面（Dock/手势/关闭）和呈现。
// 任何一步失败都显示静态封面 + 中文提示，不崩、不白屏。

/// 预览日志：每步落盘 Documents/native-preview.log，加载/失败页有「分享日志」
/// 一键发出来查问题。日志只记步骤和耗时，不记用户文件内容。
enum PreviewLog {
    static var fileURL: URL? {
        FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)
            .first?.appendingPathComponent("native-preview.log")
    }
    private static let queue = DispatchQueue(label: "preview.log")
    /// 耗时统一格式，日志里每步完成都带，卡哪步一眼看出。
    static func elapsed(_ start: Date) -> String {
        String(format: "%.2f 秒", Date().timeIntervalSince(start))
    }
    static func write(_ message: String) {
        // 后台画布线程和主线程都会写日志，串行队列防交错/丢行。
        // build27 改异步：同步等落盘会冻主线程，卡点日志反而写不出。
        let stamp = Date()
        queue.async {
            guard let url = fileURL else { return }
            let formatter = DateFormatter()
            formatter.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
            let line = "\(formatter.string(from: stamp)) \(message)\n"
            if let handle = try? FileHandle(forWritingTo: url) {
                defer { try? handle.close() }
                _ = try? handle.seekToEnd()
                try? handle.write(contentsOf: Data(line.utf8))
                try? handle.synchronize()
            } else {
                try? Data(line.utf8).write(to: url)
            }
        }
    }
}

enum NativePreviewError: LocalizedError {
    case missingOriginal
    case sealedPackageBroken(String)
    case zipBroken(String)
    case noCanvasFound
    case canvasLoadFailed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .missingOriginal:
            return "这个项目没有保存原包（老项目导入时还没存原包），原生预览打不开。重新导入一次这个壁纸包就能预览了。"
        case .sealedPackageBroken(let detail):
            return "加密包打不开：\(detail)。包可能已损坏，重新导入一次试试。"
        case .zipBroken(let detail):
            return "壁纸包解压失败：\(detail)。包可能已损坏，重新导入一次试试。"
        case .noCanvasFound:
            return "这个包里没找到能预览的画布，原生预览打不开。"
        case .canvasLoadFailed(let detail):
            return "画布加载失败：\(detail)。先看静态封面，包可能和这个系统版本不合。"
        case .cancelled:
            return "预览已取消。"
        }
    }
}

// MARK: - 加密包解密（与网页侧算法逐项对齐）
//
// 包结构：头 32 字节 = 魔数(8) + 随机(16) + 明文长度大端(8)，整头作附加数据；
// 32 字节起 = 随机数(12) + 密文 + 校验标签(16)。
// 密钥：HKDF-SHA256，输入材料两段拼接、盐一段、派生信息一段，输出 32 字节，
// 再 AES-GCM 解密。材料是格式的固定常量（不是用户凭证），按字节写，
// 和网页实现里的数值逐字节一致，改任何一个字节都解不开。

private enum SealedPackage {
    static let magic: [UInt8] = [0x57, 0x41, 0x4C, 0x4C, 0x49, 0x56, 0x45, 0x31]
    private static let materialA: [UInt8] = [
        0x54, 0x97, 0xD1, 0x4E, 0x72, 0x0F, 0xAA, 0xA3,
        0xEB, 0x13, 0x69, 0x9F, 0x11, 0x1F, 0x4E, 0x12,
        0xF9, 0xBB, 0x67, 0x59, 0xB5, 0xCE, 0x0A, 0xC5,
        0x6D, 0xFD, 0x9E, 0xBD, 0x28, 0xDC, 0xEF, 0xC8,
    ]
    private static let materialB: [UInt8] = [
        0x6A, 0x06, 0xF3, 0xE1, 0x01, 0x37, 0xA0, 0x09,
        0x5B, 0x49, 0xFE, 0x52, 0x1A, 0x1B, 0x64, 0xDD,
        0x74, 0xB4, 0xB3, 0x3B, 0xF5, 0xDC, 0xE4, 0x21,
        0xFD, 0xCF, 0xDA, 0xC1, 0x9B, 0x3B, 0x9E, 0x82,
    ]
    private static let salt: [UInt8] = [
        0xFF, 0x9F, 0xBC, 0xE3, 0xF8, 0xD8, 0xAE, 0x22,
        0x1B, 0x6E, 0x16, 0x10, 0x63, 0xEC, 0xD0, 0x2F,
    ]
    private static let info: [UInt8] = [
        0x57, 0x61, 0x6C, 0x6C, 0x69, 0x76, 0x65, 0x2D,
        0x6F, 0x66, 0x66, 0x6C, 0x69, 0x6E, 0x65, 0x2D,
        0x76, 0x31,
    ]

    static func isSealed(head: Data) -> Bool {
        head.count >= magic.count && Array(head.prefix(magic.count)) == magic
    }

    /// 解密整包，返回明文 zip 数据。不是加密包、太短、解不开、长度对不上都抛错。
    static func decrypt(_ data: Data) throws -> Data {
        guard isSealed(head: data) else {
            throw NativePreviewError.sealedPackageBroken("不是加密包")
        }
        // 头 32 + 随机数 12 + 标签 16，少于这个数不可能是合法包。
        guard data.count >= 32 + 12 + 16 else {
            throw NativePreviewError.sealedPackageBroken("包太短")
        }
        let header = data.prefix(32)
        let nonceData = data.subdata(in: 32..<44)
        let cipherAndTag = data.suffix(from: 44)
        guard cipherAndTag.count >= 16 else {
            throw NativePreviewError.sealedPackageBroken("包太短")
        }
        let ciphertext = cipherAndTag.dropLast(16)
        let tag = cipherAndTag.suffix(16)

        let inputKey = SymmetricKey(data: Data(materialA + materialB))
        let key = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: inputKey,
            salt: Data(salt),
            info: Data(info),
            outputByteCount: 32
        )
        let plaintext: Data
        do {
            let nonce = try AES.GCM.Nonce(data: nonceData)
            let sealedBox = try AES.GCM.SealedBox(
                nonce: nonce,
                ciphertext: ciphertext,
                tag: tag
            )
            plaintext = try AES.GCM.open(sealedBox, using: key, authenticating: header)
        } catch {
            throw NativePreviewError.sealedPackageBroken("解密校验没通过")
        }
        // 头里写的明文长度（大端 8 字节）必须和解出的长度一致。
        var expected: UInt64 = 0
        for i in 24..<32 {
            expected = (expected << 8) | UInt64(data[data.startIndex + i])
        }
        guard expected == UInt64(plaintext.count) else {
            throw NativePreviewError.sealedPackageBroken("解出的长度和包头对不上")
        }
        return plaintext
    }
}

// MARK: - zip 解压（自己读中央目录，不依赖第三方库）
//
// 只认两种压缩方式：0 原样存、8 deflate（系统 Compression 框架解）。
// 中央目录里的大小和校验和为准（带数据描述符的包本地头里大小可能是 0）。
// 路径做安全过滤：绝对路径、..、符号链接一律不落盘；
// __MACOSX 和 .DS_Store 是打包时混进来的垃圾文件，直接跳过。
// 整棵目录原样解出（.wallpaper 下的 assets 不能和 .ca 分家，
// 有些包的图片靠 ../assets 相对路径找，分开拷就断图）。

private struct ZipEntry {
    var name: String
    var method: UInt16
    var flags: UInt16
    var crc32: UInt32
    var compressedSize: UInt64
    var uncompressedSize: UInt64
    var localHeaderOffset: UInt64
    var externalAttributes: UInt32
}

private enum ZipExtractor {
    private static let maxEntries = 5000
    private static let maxFileSize: UInt64 = 128 * 1024 * 1024
    private static let maxTotalSize: UInt64 = 512 * 1024 * 1024

    private static func u16(_ bytes: [UInt8], _ offset: Int) -> UInt16 {
        UInt16(bytes[offset]) | (UInt16(bytes[offset + 1]) << 8)
    }
    private static func u32(_ bytes: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(bytes[offset])
            | (UInt32(bytes[offset + 1]) << 8)
            | (UInt32(bytes[offset + 2]) << 16)
            | (UInt32(bytes[offset + 3]) << 24)
    }
    private static func u64(_ bytes: [UInt8], _ offset: Int) -> UInt64 {
        UInt64(u32(bytes, offset)) | (UInt64(u32(bytes, offset + 4)) << 32)
    }

    /// 把 zip 文件整棵解到目标目录。progress 报 (已解条目, 总条目)。
    static func extract(
        zipURL: URL,
        to destination: URL,
        isCancelled: () -> Bool,
        progress: (Int, Int) -> Void
    ) throws {
        let handle = try FileHandle(forReadingFrom: zipURL)
        defer { try? handle.close() }
        let fileSize = try handle.seekToEnd()
        let entries = try readCentralDirectory(handle: handle, fileSize: fileSize)
        guard entries.count <= maxEntries else {
            throw NativePreviewError.zipBroken("包里文件太多")
        }
        var totalUncompressed: UInt64 = 0
        for entry in entries {
            let (sum, overflow) = totalUncompressed
                .addingReportingOverflow(entry.uncompressedSize)
            guard !overflow else {
                throw NativePreviewError.zipBroken("包解开后太大")
            }
            totalUncompressed = sum
        }
        guard totalUncompressed <= maxTotalSize else {
            throw NativePreviewError.zipBroken("包解开后太大")
        }

        let fm = FileManager.default
        try fm.createDirectory(at: destination, withIntermediateDirectories: true)
        var done = 0
        for entry in entries {
            if isCancelled() {
                throw NativePreviewError.cancelled
            }
            done += 1
            progress(done, entries.count)
            if entry.name.hasSuffix("/") {
                continue
            }
            guard let safeRelative = safeRelativePath(entry.name) else {
                continue
            }
            // 符号链接不落盘，防链接指向沙盒外。
            let unixMode = entry.externalAttributes >> 16
            if unixMode & 0o170000 == 0o120000 {
                continue
            }
            guard entry.flags & 0x0001 == 0 else {
                throw NativePreviewError.zipBroken("包带密码，解不开")
            }
            guard entry.uncompressedSize <= maxFileSize else {
                throw NativePreviewError.zipBroken("包里有单个文件太大")
            }
            let target = destination.appendingPathComponent(safeRelative)
            try fm.createDirectory(
                at: target.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try extractEntry(entry, handle: handle, to: target)
        }
    }

    /// 相对路径安全过滤：去掉空段和 . 段，出现 .. 或绝对路径整条不要。
    private static func safeRelativePath(_ rawName: String) -> String? {
        let name = rawName.replacingOccurrences(of: "\\", with: "/")
        if name.hasPrefix("/") {
            return nil
        }
        let parts = name.split(separator: "/").map(String.init)
        if parts.contains("..") {
            return nil
        }
        let kept = parts.filter { !$0.isEmpty && $0 != "." }
        guard let first = kept.first, first != "__MACOSX" else {
            return nil
        }
        if kept.last == ".DS_Store" {
            return nil
        }
        return kept.isEmpty ? nil : kept.joined(separator: "/")
    }

    private static func readExactly(
        _ handle: FileHandle,
        at offset: UInt64,
        count: Int
    ) throws -> [UInt8] {
        try handle.seek(toOffset: offset)
        var data = Data()
        while data.count < count {
            guard let chunk = try handle.read(upToCount: count - data.count),
                  !chunk.isEmpty else {
                throw NativePreviewError.zipBroken("包不完整")
            }
            data.append(chunk)
        }
        return [UInt8](data)
    }

    private static func readCentralDirectory(
        handle: FileHandle,
        fileSize: UInt64
    ) throws -> [ZipEntry] {
        guard fileSize >= 22 else {
            throw NativePreviewError.zipBroken("不是 zip 包")
        }
        // 结尾记录在最后 64KB + 22 字节内（注释最长 64KB），从后往前找签名。
        let tailCount = Int(min(fileSize, 65536 + 22))
        let tail = try readExactly(
            handle,
            at: fileSize - UInt64(tailCount),
            count: tailCount
        )
        var eocdOffset: Int? = nil
        var i = tailCount - 22
        while i >= 0 {
            if u32(tail, i) == 0x06054B50,
               i + 22 + Int(u16(tail, i + 20)) == tailCount {
                eocdOffset = i
                break
            }
            i -= 1
        }
        guard let eocd = eocdOffset else {
            throw NativePreviewError.zipBroken("不是 zip 包")
        }
        var entryCount = UInt64(u16(tail, eocd + 10))
        var directorySize = UInt64(u32(tail, eocd + 12))
        var directoryOffset = UInt64(u32(tail, eocd + 16))

        // 大包走 zip64：结尾记录前面有定位器，指向 zip64 结尾记录。
        if entryCount == 0xFFFF || directorySize == 0xFFFFFFFF
            || directoryOffset == 0xFFFFFFFF {
            let locatorPosition = Int64(fileSize) - Int64(tailCount) + Int64(eocd) - 20
            guard locatorPosition >= 0 else {
                throw NativePreviewError.zipBroken("大包目录读不到")
            }
            let locatorAbsolute = UInt64(locatorPosition)
            let locator = try readExactly(handle, at: locatorAbsolute, count: 20)
            guard u32(locator, 0) == 0x07064B50 else {
                throw NativePreviewError.zipBroken("大包目录读不到")
            }
            let recordOffset = u64(locator, 8)
            let record = try readExactly(handle, at: recordOffset, count: 56)
            guard u32(record, 0) == 0x06064B50 else {
                throw NativePreviewError.zipBroken("大包目录读不到")
            }
            entryCount = u64(record, 32)
            directorySize = u64(record, 40)
            directoryOffset = u64(record, 48)
        }
        guard entryCount <= UInt64(maxEntries),
              directoryOffset <= fileSize,
              directorySize <= fileSize - directoryOffset,
              directorySize <= 64 * 1024 * 1024 else {
            throw NativePreviewError.zipBroken("包目录不对")
        }

        let directory = try readExactly(
            handle,
            at: directoryOffset,
            count: Int(directorySize)
        )
        var entries: [ZipEntry] = []
        var cursor = 0
        while cursor + 46 <= directory.count {
            guard u32(directory, cursor) == 0x02014B50 else {
                throw NativePreviewError.zipBroken("包目录不对")
            }
            let flags = u16(directory, cursor + 8)
            let method = u16(directory, cursor + 10)
            let crc = u32(directory, cursor + 16)
            var compressedSize = UInt64(u32(directory, cursor + 20))
            var uncompressedSize = UInt64(u32(directory, cursor + 24))
            let nameLength = Int(u16(directory, cursor + 28))
            let extraLength = Int(u16(directory, cursor + 30))
            let commentLength = Int(u16(directory, cursor + 32))
            let externalAttributes = u32(directory, cursor + 38)
            var localOffset = UInt64(u32(directory, cursor + 42))
            let nameStart = cursor + 46
            let extraStart = nameStart + nameLength
            let entryEnd = extraStart + extraLength + commentLength
            guard entryEnd <= directory.count else {
                throw NativePreviewError.zipBroken("包目录不完整")
            }
            let nameBytes = Array(directory[nameStart..<extraStart])
            // 文件名一般是 UTF-8；解不出来退回 Latin-1，保证不丢条目。
            let name = String(bytes: nameBytes, encoding: .utf8)
                ?? String(bytes: nameBytes, encoding: .isoLatin1)
                ?? ""
            // zip64 扩展字段：哪个字段写满了最大值，哪个就从扩展里按顺序读 8 字节。
            if uncompressedSize == 0xFFFFFFFF || compressedSize == 0xFFFFFFFF
                || localOffset == 0xFFFFFFFF {
                var extraCursor = extraStart
                let extraEnd = extraStart + extraLength
                while extraCursor + 4 <= extraEnd {
                    let fieldId = u16(directory, extraCursor)
                    let fieldSize = Int(u16(directory, extraCursor + 2))
                    let fieldStart = extraCursor + 4
                    guard fieldStart + fieldSize <= extraEnd else { break }
                    if fieldId == 0x0001 {
                        var p = fieldStart
                        if uncompressedSize == 0xFFFFFFFF, p + 8 <= fieldStart + fieldSize {
                            uncompressedSize = u64(directory, p)
                            p += 8
                        }
                        if compressedSize == 0xFFFFFFFF, p + 8 <= fieldStart + fieldSize {
                            compressedSize = u64(directory, p)
                            p += 8
                        }
                        if localOffset == 0xFFFFFFFF, p + 8 <= fieldStart + fieldSize {
                            localOffset = u64(directory, p)
                            p += 8
                        }
                    }
                    extraCursor = fieldStart + fieldSize
                }
            }
            entries.append(ZipEntry(
                name: name,
                method: method,
                flags: flags,
                crc32: crc,
                compressedSize: compressedSize,
                uncompressedSize: uncompressedSize,
                localHeaderOffset: localOffset,
                externalAttributes: externalAttributes
            ))
            cursor = entryEnd
        }
        guard UInt64(entries.count) == entryCount else {
            throw NativePreviewError.zipBroken("包目录条目数对不上")
        }
        return entries
    }

    private static func extractEntry(
        _ entry: ZipEntry,
        handle: FileHandle,
        to target: URL
    ) throws {
        guard entry.localHeaderOffset <= UInt64(Int64.max) - 1024 * 1024 else {
            throw NativePreviewError.zipBroken("包里有文件头不对")
        }
        // 本地头：固定 30 字节 + 文件名 + 扩展，数据在它后面。
        let local = try readExactly(handle, at: entry.localHeaderOffset, count: 30)
        guard u32(local, 0) == 0x04034B50 else {
            throw NativePreviewError.zipBroken("包里有文件头不对")
        }
        let dataOffset = entry.localHeaderOffset + 30
            + UInt64(u16(local, 26)) + UInt64(u16(local, 28))

        let fm = FileManager.default
        // 同名条目重复出现时先删旧的，防短文件盖长文件留尾巴。
        try? fm.removeItem(at: target)
        fm.createFile(atPath: target.path, contents: nil)
        let out = try FileHandle(forWritingTo: target)
        defer { try? out.close() }
        var crc = CRC32()

        switch entry.method {
        case 0:
            // 原样存：分块拷，边拷边算校验和，大文件不整块进内存。
            var remaining = entry.compressedSize
            var offset = dataOffset
            while remaining > 0 {
                let step = Int(min(remaining, 256 * 1024))
                let bytes = try readExactly(handle, at: offset, count: step)
                crc.update(bytes)
                try out.write(contentsOf: Data(bytes))
                remaining -= UInt64(step)
                offset += UInt64(step)
            }
        case 8:
            // deflate：压缩数据读进内存，系统框架一次性解到目标大小。
            // 单文件上限已在前面卡住，内存峰值可控。
            guard entry.compressedSize <= maxFileSize else {
                throw NativePreviewError.zipBroken("包里有单个文件太大")
            }
            let compressed = try readExactly(
                handle,
                at: dataOffset,
                count: Int(entry.compressedSize)
            )
            let expected = Int(entry.uncompressedSize)
            var decoded = [UInt8](repeating: 0, count: max(expected, 1))
            let written = compressed.withUnsafeBufferPointer { src -> Int in
                decoded.withUnsafeMutableBufferPointer { dst -> Int in
                    guard let srcBase = src.baseAddress,
                          let dstBase = dst.baseAddress else {
                        return 0
                    }
                    return compression_decode_buffer(
                        dstBase, expected,
                        srcBase, compressed.count,
                        nil, COMPRESSION_ZLIB
                    )
                }
            }
            guard written == expected else {
                throw NativePreviewError.zipBroken("包里有文件解不开")
            }
            crc.update(decoded.prefix(expected))
            try out.write(contentsOf: Data(decoded.prefix(expected)))
        default:
            throw NativePreviewError.zipBroken("包用了不支持的压缩方式")
        }
        guard crc.value == entry.crc32 else {
            throw NativePreviewError.zipBroken("包里有文件校验对不上")
        }
    }
}

/// 标准 CRC-32（zip 用的那种），边写边算。
private struct CRC32 {
    private static let table: [UInt32] = (0..<256).map { seed in
        var value = UInt32(seed)
        for _ in 0..<8 {
            value = (value & 1) != 0 ? (0xEDB88320 ^ (value >> 1)) : (value >> 1)
        }
        return value
    }
    private var state: UInt32 = 0xFFFFFFFF
    var value: UInt32 { state ^ 0xFFFFFFFF }

    mutating func update(_ bytes: some Collection<UInt8>) {
        for byte in bytes {
            let index = Int((state ^ UInt32(byte)) & 0xFF)
            state = CRC32.table[index] ^ (state >> 8)
        }
    }
}

// MARK: - 准备预览（解密 + 解压 + 缓存，后台线程跑）
//
// 解压结果按 项目号 + 原包大小 + 原包修改时间 缓存到 Caches，
// 同一张壁纸第二次打开直接用缓存，不重复解大包。
// 先解到临时目录、判定成功再改名成正式缓存，半成品不留。
// 缓存最多留 5 张，旧的清掉，防大包把空间吃光。

struct PreparedPreview {
    var descriptor: ResolvedCAPackageDescriptor
    var coverURL: URL?
    /// 画布控制器（按画布目录路径索引），准备阶段不再预加载：
    /// build22 把 CAPackage 加载挪后台线程，Minecraft 真机仍加载不出，
    /// 私有引擎大概率只能在主线程加载、后台会挂。build23 改主线程
    /// 分片逐层加载（见 CAPackageCanvasHostView），先出封面和进度。
    var preloadedControllers: [String: CamloCAStageController] = [:]
}

private enum PreviewPreparer {
    static func projectDirectory(projectId: String) -> URL? {
        let safeId = projectId.filter {
            $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_"
        }
        guard !safeId.isEmpty,
              let docs = FileManager.default.urls(
                  for: .documentDirectory, in: .userDomainMask
              ).first
        else {
            return nil
        }
        return docs.appendingPathComponent("Projects").appendingPathComponent(safeId)
    }

    static func prepare(
        projectId: String,
        name: String,
        forceRefresh: Bool = false,
        isCancelled: () -> Bool,
        progress: (String) -> Void
    ) throws -> PreparedPreview {
        let prepareStart = Date()
        PreviewLog.write("[开始] 准备预览：项目 \(projectId)，强制刷新=\(forceRefresh)")
        progress("正在打开壁纸包…")
        let fm = FileManager.default
        guard let projectDir = projectDirectory(projectId: projectId) else {
            throw NativePreviewError.missingOriginal
        }
        let coverCandidate = projectDir.appendingPathComponent("thumb.jpg")
        let coverURL = fm.fileExists(atPath: coverCandidate.path) ? coverCandidate : nil
        let originalURL = projectDir.appendingPathComponent("original.tendies")
        guard fm.fileExists(atPath: originalURL.path) else {
            PreviewLog.write("[失败] 准备预览：原包不存在，路径 \(originalURL.path)")
            throw NativePreviewError.missingOriginal
        }
        let attributes = try fm.attributesOfItem(atPath: originalURL.path)
        let fileSize = (attributes[.size] as? NSNumber)?.int64Value ?? 0
        let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
        // 原包太大直接拒绝：解密要整包进内存（密文+明文两份），
        // 256MB 上限峰值约 512MB，再大有被系统杀的风险。
        guard fileSize <= 256 * 1024 * 1024 else {
            throw NativePreviewError.zipBroken("包太大了，原生预览打不开")
        }
        PreviewLog.write("[完成] 打开壁纸包：原包 \(fileSize) 字节，封面=\(coverURL != nil)，耗时 \(PreviewLog.elapsed(prepareStart))")
        let safeId = projectDir.lastPathComponent
        // 缓存键：项目号+大小+修改时间+头尾各 1MB 的哈希。
        // 只靠大小+时间，同大小换包可能撞缓存；整包哈希又太费，
        // 头尾采样够挡住实际换包场景，中间同大小同头尾的极端情况接受。
        var hasher = SHA256()
        if let handle = try? FileHandle(forReadingFrom: originalURL) {
            let sample: UInt64 = 1024 * 1024
            if let headData = try? handle.read(upToCount: Int(sample)) {
                hasher.update(data: headData)
            }
            if fileSize > Int64(sample),
               (try? handle.seek(toOffset: UInt64(fileSize) - sample)) != nil,
               let tailData = try? handle.read(upToCount: Int(sample)) {
                hasher.update(data: tailData)
            }
            try? handle.close()
        }
        let digest = hasher.finalize().prefix(8)
            .map { String(format: "%02x", $0) }.joined()
        let cacheKey = "\(safeId)-\(fileSize)-\(Int(modified))-\(digest)"

        guard let caches = fm.urls(for: .cachesDirectory, in: .userDomainMask).first else {
            throw NativePreviewError.zipBroken("缓存目录不可用")
        }
        let cacheRoot = caches.appendingPathComponent("NativePreview", isDirectory: true)
        try fm.createDirectory(at: cacheRoot, withIntermediateDirectories: true)
        let cacheDir = cacheRoot.appendingPathComponent(cacheKey, isDirectory: true)
        let markerURL = cacheDir.appendingPathComponent(".preview-complete")

        if forceRefresh {
            // 重试时清掉本项目全部旧缓存：缓存半成品/毒缓存是
            // 加载挂死的嫌疑之一，清掉重新解一遍自愈。
            if let items = try? fm.contentsOfDirectory(atPath: cacheRoot.path) {
                for item in items where item.hasPrefix("\(safeId)-") {
                    try? fm.removeItem(at: cacheRoot.appendingPathComponent(item))
                }
            }
        }
        if fm.fileExists(atPath: markerURL.path),
           let descriptor = TendiesRuntimeResolver.resolveDescriptors(
               in: cacheDir, fallbackTitle: name
           ).first {
            PreviewLog.write("[完成] 命中解包缓存：\(cacheKey)，画布判定 \(descriptor.styleSummary)，准备总耗时 \(PreviewLog.elapsed(prepareStart))")
            progress("正在打开画布…")
            return PreparedPreview(descriptor: descriptor, coverURL: coverURL)
        }
        PreviewLog.write("[开始] 解包缓存未命中：\(cacheKey)，走解密/解压")

        let tempDir = cacheRoot.appendingPathComponent(
            ".tmp-\(UUID().uuidString)", isDirectory: true
        )
        let tempZipURL = cacheRoot.appendingPathComponent(".tmp-\(UUID().uuidString).zip")
        defer {
            try? fm.removeItem(at: tempDir)
            try? fm.removeItem(at: tempZipURL)
        }

        // 加密包先解密成明文 zip 落临时文件，再走同一套解压。
        let headHandle = try FileHandle(forReadingFrom: originalURL)
        let head = (try? headHandle.read(upToCount: 8)) ?? nil
        try? headHandle.close()
        let zipURL: URL
        if let head, SealedPackage.isSealed(head: head) {
            progress("正在解密壁纸包…")
            let decryptStart = Date()
            PreviewLog.write("[开始] 解密壁纸包：密文 \(fileSize) 字节")
            let sealedData = try Data(contentsOf: originalURL)
            let plainData = try SealedPackage.decrypt(sealedData)
            try plainData.write(to: tempZipURL, options: .atomic)
            PreviewLog.write("[完成] 解密壁纸包：明文 \(plainData.count) 字节，耗时 \(PreviewLog.elapsed(decryptStart))")
            zipURL = tempZipURL
        } else {
            PreviewLog.write("[跳过] 解密：原包是明文包")
            zipURL = originalURL
        }
        if isCancelled() {
            throw NativePreviewError.cancelled
        }

        progress("正在解压壁纸包…")
        let unzipStart = Date()
        PreviewLog.write("[开始] 解压壁纸包")
        var lastPercent = -1
        try ZipExtractor.extract(
            zipURL: zipURL,
            to: tempDir,
            isCancelled: isCancelled
        ) { done, total in
            let percent = total > 0 ? done * 100 / total : 100
            if percent != lastPercent {
                lastPercent = percent
                progress("正在解压壁纸包… \(percent)%")
            }
        }
        PreviewLog.write("[完成] 解压壁纸包：耗时 \(PreviewLog.elapsed(unzipStart))")
        guard TendiesRuntimeResolver.resolveDescriptors(
            in: tempDir, fallbackTitle: name
        ).first != nil else {
            PreviewLog.write("[失败] 画布判定：解压后没找到可用画布")
            throw NativePreviewError.noCanvasFound
        }
        PreviewLog.write("[完成] 画布判定：找到可用画布")
        try Data(cacheKey.utf8).write(
            to: tempDir.appendingPathComponent(".preview-complete"),
            options: .atomic
        )
        if fm.fileExists(atPath: cacheDir.path) {
            try fm.removeItem(at: cacheDir)
        }
        try fm.moveItem(at: tempDir, to: cacheDir)
        pruneCache(cacheRoot: cacheRoot, keeping: cacheDir)
        // 改名后路径变了，重新判定一次拿正式缓存里的画布路径。
        guard let descriptor = TendiesRuntimeResolver.resolveDescriptors(
            in: cacheDir, fallbackTitle: name
        ).first else {
            throw NativePreviewError.noCanvasFound
        }
        PreviewLog.write("[完成] 准备预览：画布判定 \(descriptor.styleSummary)，总耗时 \(PreviewLog.elapsed(prepareStart))")
        progress("正在打开画布…")
        return PreparedPreview(descriptor: descriptor, coverURL: coverURL)
    }

    private static func pruneCache(cacheRoot: URL, keeping current: URL) {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(
            at: cacheRoot,
            includingPropertiesForKeys: [.contentModificationDateKey, .isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else {
            return
        }
        let dirs = items.filter {
            (try? $0.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true
        }
        guard dirs.count > 5 else { return }
        let sorted = dirs.sorted {
            let a = (try? $0.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            let b = (try? $1.resourceValues(forKeys: [.contentModificationDateKey]))?
                .contentModificationDate ?? .distantPast
            return a > b
        }
        for dir in sorted.dropFirst(5) where dir.path != current.path {
            try? fm.removeItem(at: dir)
        }
    }
}

// MARK: - 时钟文字（真实日期时间，含农历）

enum NativePreviewClockText {
    static func timeString(now: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_Hans")
        formatter.dateFormat = "HH:mm"
        return formatter.string(from: now)
    }

    static func dateString(now: Date = Date()) -> String {
        let weeks = ["周日", "周一", "周二", "周三", "周四", "周五", "周六"]
        let components = Calendar.current.dateComponents(
            [.month, .day, .weekday], from: now
        )
        let month = components.month ?? 1
        let day = components.day ?? 1
        let weekday = weeks[max(0, min(6, (components.weekday ?? 1) - 1))]
        var text = "\(month)月\(day)日\(weekday)"
        // 农历：干支年 + 农历月日，十一月写冬月、十二月写腊月，和网页时钟一致。
        let lunarFormatter = DateFormatter()
        lunarFormatter.locale = Locale(identifier: "zh_Hans@calendar=chinese")
        lunarFormatter.dateFormat = "U年M月d日"
        let lunar = lunarFormatter.string(from: now)
            .replacingOccurrences(of: "十一月", with: "冬月")
            .replacingOccurrences(of: "十二月", with: "腊月")
        if lunar.contains("年") && lunar.contains("月") {
            text += " · \(lunar)"
        }
        return text
    }
}


// MARK: - 时钟设置（网页时钟面板调的值，原生预览共用同一套）
//
// 网页把颜色/粗细/透明度/拉长/字体/玻璃或实线/上下位置存在
// localStorage，打开原生预览时由 WebView 读出来传进来（见 WebView.swift）。
// 原生玻璃时钟照这套值走，设置不丢；读不到就用和网页一致的默认值。

struct NativeClockSettings {
    var colorHex: String = "#ffffff"
    var weight: Double = 600
    var opacity: Double = 1
    var stretch: Double = 1
    var styleId: String = "default"
    var solid: Bool = false
    var yOffset: Double = 0

    static func from(dict: [String: Any]?) -> NativeClockSettings {
        var out = NativeClockSettings()
        guard let dict else { return out }
        if let v = dict["color"] as? String, !v.isEmpty {
            out.colorHex = v.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        if let v = (dict["weight"] as? NSNumber)?.doubleValue { out.weight = min(max(v, 100), 900) }
        if let v = (dict["opacity"] as? NSNumber)?.doubleValue { out.opacity = min(max(v, 0.3), 1) }
        if let v = (dict["stretch"] as? NSNumber)?.doubleValue { out.stretch = min(max(v, 0.7), 3.2) }
        if let v = dict["style"] as? String, !v.isEmpty {
            out.styleId = v.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        if let v = dict["mode"] as? String { out.solid = (v == "solid") }
        if let v = (dict["y"] as? NSNumber)?.doubleValue { out.yOffset = v }
        return out
    }

    var color: Color {
        var hex = colorHex.trimmingCharacters(in: .whitespaces)
        if hex.hasPrefix("#") { hex.removeFirst() }
        guard hex.count == 6, let n = UInt64(hex, radix: 16) else { return .white }
        return Color(
            red: Double((n >> 16) & 255) / 255,
            green: Double((n >> 8) & 255) / 255,
            blue: Double(n & 255) / 255
        )
    }

    var fontDesign: Font.Design {
        switch styleId {
        case "serif": return .serif
        case "mono": return .monospaced
        case "rounded": return .rounded
        // 默认体照真机时钟（系统默认无衬线，不是圆体）。
        default: return .default
        }
    }

    var uiFontWeight: UIFont.Weight {
        switch weight {
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }

    var fontWeight: Font.Weight {
        switch weight {
        case ..<250: return .thin
        case ..<350: return .light
        case ..<450: return .regular
        case ..<550: return .medium
        case ..<650: return .semibold
        case ..<750: return .bold
        case ..<850: return .heavy
        default: return .black
        }
    }
}

// MARK: - 液态玻璃时钟（字形玻璃，不是底板）
//
// 照真机锁屏量测对齐（440×956 基准）：日期字顶距屏顶约 68pt、
// 数字字顶约 97pt，数字字号约 128pt、粗细 600、默认体，小时补零。
// 玻璃就是字形本身：渐变裁到字形上（上沿亮、中间半透透出壁纸、
// 下沿回光）+ 折射暗边 + 镜面高光，和网页预览同一套停靠点。
// build24 哥哥定：日期汉字与时钟数字同套系统原生液态玻璃
// （glassEffect 清透档），不再只靠渐变仿。字形渐变保留在玻璃下
// 保可读性，折射高光由系统玻璃给。
// 设置共存：颜色做玻璃色调 + 字色，粗细/字体照设置，透明度走整体
// 不透明度，拉长只竖向拉时间数字（顶不动，日期固定），上下照设置；
// 实线模式纯色字。iOS 26 以下调用方保留原烘焙时钟兜底。
// 取舍：玻璃时钟是视图层盖在画面上，深景人物层不再压住时钟；
// 深景压时钟在网页预览里仍保留。

struct NativeGlassClockView: View {
    var settings: NativeClockSettings
    /// 时钟整体显隐程度 0...1（锁屏/解锁 1、息屏 0.58，跟手插值由调用方算；
    /// 解锁时整卡上滑带走，不靠淡出）
    var visibility: CGFloat
    /// 预览框宽（pt），字号按 390 基准缩放，iPad 横屏不粗糙放大
    var frameWidth: CGFloat

    @State private var now = Date()
    private let minuteTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var scale: CGFloat { min(max(frameWidth / 390, 0.72), 1.35) }
    private var dateSize: CGFloat { 17 * scale }
    private var timeSize: CGFloat { 114 * scale }

    /// 字形顶到文字框顶的距离：行高留白一半 + 上伸部到大写字母顶。
    /// 拿系统字体量测算，时钟位置才能对到真机的字顶，而不是框顶。
    private func glyphTopInset(size: CGFloat, weight: UIFont.Weight) -> CGFloat {
        let font = UIFont.systemFont(ofSize: size, weight: weight)
        let halfLeading = (font.lineHeight - (font.ascender - font.descender)) / 2
        return halfLeading + (font.ascender - font.capHeight)
    }

    var body: some View {
        VStack(spacing: 0) {
            // 日期：与数字同套系统原生液态玻璃，字顶对齐容器顶。
            dateText
                .offset(y: -glyphTopInset(size: dateSize, weight: .semibold))
                .frame(height: 24 * scale, alignment: .top)
            // 时间：字形玻璃。字顶在日期字顶下方 26×scale（440 宽时
            // 68→97pt）；拉长只拉字形、顶不动，所以偏移里扣掉拉长后的留白。
            glassTimeText
                .scaleEffect(x: 1, y: settings.stretch, anchor: .top)
                .offset(y: 2 * scale
                    - glyphTopInset(size: timeSize, weight: settings.uiFontWeight) * settings.stretch)
                .frame(height: 88 * scale * settings.stretch, alignment: .top)
        }
        .opacity(Double(visibility) * settings.opacity)
        .offset(y: settings.yOffset * scale)
        .allowsHitTesting(false)
        .onReceive(minuteTimer) { tick in
            // 跨分钟才换字，避免每 5 秒重排
            if Calendar.current.component(.minute, from: tick)
                != Calendar.current.component(.minute, from: now) {
                now = tick
            }
        }
    }

    @ViewBuilder
    private var dateText: some View {
        let label = Text(NativePreviewClockText.dateString(now: now))
            .font(.system(size: dateSize, weight: .semibold, design: settings.fontDesign))
            .tracking(0.3)
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(settings.color)
        if settings.solid {
            label.shadow(color: .black.opacity(0.3), radius: dateSize * 0.06, y: dateSize * 0.02)
        } else {
            // build32 去底板：glassEffect 套胶囊是一块玻璃板，真机
            // 锁屏日期没有板。玻璃只长在字形上（遮罩），无板。
            glyphGlass(label, size: dateSize)
        }
    }

    @ViewBuilder
    private var glassTimeText: some View {
        let label = Text(NativePreviewClockText.timeString(now: now))
            .font(.system(size: timeSize, weight: settings.fontWeight, design: settings.fontDesign))
            .tracking(-timeSize * 0.02)
            .lineLimit(1)
            .fixedSize()
        if settings.solid {
            label
                .foregroundStyle(settings.color)
                .shadow(color: .black.opacity(0.3), radius: timeSize * 0.06, y: timeSize * 0.02)
        } else {
            // 字形玻璃四层：折射暗边 / 玻璃字身渐变 / 上沿镜面 / 下沿回光。
            // 停靠点和网页 clock-glass 同一套，字身半透、壁纸透得出来。
            ZStack {
                label
                    .foregroundStyle(Color.black.opacity(0.38))
                    .offset(y: timeSize * 0.022)
                    .blur(radius: timeSize * 0.018)
                label
                    .foregroundStyle(LinearGradient(
                        stops: [
                            .init(color: settings.color.opacity(0.88), location: 0),
                            .init(color: settings.color.opacity(0.66), location: 0.1),
                            .init(color: settings.color.opacity(0.45), location: 0.3),
                            .init(color: settings.color.opacity(0.38), location: 0.55),
                            .init(color: settings.color.opacity(0.48), location: 0.82),
                            .init(color: settings.color.opacity(0.7), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                label
                    .foregroundStyle(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0.75), location: 0),
                            .init(color: .white.opacity(0.28), location: 0.14),
                            .init(color: .white.opacity(0), location: 0.32),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
                label
                    .foregroundStyle(LinearGradient(
                        stops: [
                            .init(color: .white.opacity(0), location: 0.78),
                            .init(color: .white.opacity(0.18), location: 0.92),
                            .init(color: .white.opacity(0.5), location: 1),
                        ],
                        startPoint: .top, endPoint: .bottom
                    ))
            }
            .shadow(color: .black.opacity(0.28), radius: timeSize * 0.06, y: timeSize * 0.02)
            // build32 去底板：不再套 glassEffect 圆角矩形，
            // 那是一块玻璃板，真机锁屏时钟只有玻璃字、没有板。
        }
    }
}

/// 字形玻璃（build32）：系统 glassEffect 只能套形状，套时钟就是
/// 一块圆角玻璃板，真机锁屏没有这块板。改遮罩：玻璃材质和
/// 高光渐变只长在字形笔画上，字外全透明，就是玻璃字。
private func glyphGlass<Label: View>(_ label: Label, size: CGFloat) -> some View {
    ZStack {
        label.foregroundStyle(Color.black.opacity(0.35))
            .offset(y: size * 0.03)
            .blur(radius: size * 0.02)
        label.foregroundStyle(LinearGradient(
            stops: [
                .init(color: .white.opacity(0.85), location: 0),
                .init(color: .white.opacity(0.45), location: 0.45),
                .init(color: .white.opacity(0.65), location: 1),
            ],
            startPoint: .top, endPoint: .bottom
        ))
    }
    .shadow(color: .black.opacity(0.25), radius: size * 0.05, y: size * 0.02)
}

// MARK: - SwiftUI 预览界面（手势 + Dock + 关闭 + 加载/失败提示）
//
// 手势：上滑/下滑逐级切态（息屏→锁屏→解锁），拖动进度驱动
// 时钟/压暗/Dock 插值，属性组包画面本体真插值；横滑手动视差；
// 点按息屏/点亮。Dock 浮条随解锁进度浮现。顶栏右上分享原包 + 关闭，
// 关闭后回到网页，网页状态原样保留。陀螺仪倾斜见 MotionTiltManager。

struct NativePreviewView: View {
    var projectId: String
    var name: String
    var clockSettings: NativeClockSettings = NativeClockSettings()
    /// build28：阶段由呈现层（UIKit）直接换根视图喂进来，不靠
    /// SwiftUI 订阅装载器的发布值。build24-27 真机实证：装载器
    /// 阶段已切到上屏、日志也写了，界面却停在首帧加载文案不重绘，
    /// ready 界面和画布宿主根本没出现。呈现层换根视图是硬驱动，
    /// 阶段一变界面必换。externalPhase 为空时退回订阅（兜底）。
    var externalPhase: NativePreviewLoader.Phase? = nil
    /// build29：每阶段一个身份号，强制 SwiftUI 重建分支。
    /// build28 日志实证：界面切换上屏成功，但上屏界面出现/画布宿主创建
    /// 一条没出——同类型换根视图保留身份，ready 分支没真正建起来。
    var phaseTag: Int = 0
    var loaderRef: NativePreviewLoader? = nil
    /// build31：画布由 UIKit 呈现层直接挂载时为 true，ready 界面
    /// 只出时钟/锁屏壳/手势，画布位置留透明，不再走
    /// UIViewRepresentable 创建宿主（真机实证那条路组装不启动）。
    var externalCanvasHost: Bool = false
    /// 手势切态/跟手进度回告 UIKit 画布宿主驱动画面。
    var onStageDrive: ((LockScreenStage, LockScreenStage, LockScreenStage, CGFloat, Double) -> Void)? = nil
    var onClose: () -> Void

    @StateObject private var loader = NativePreviewLoader()
    @State private var stage: LockScreenStage = .locked
    @State private var sessionToken = UUID()
    @State private var dragY: CGFloat = 0
    /// 锁屏整卡上滑偏移：时钟/圆钮/横条一起跟手走，解锁落位滑出屏外。
    @State private var lockCardOffsetY: CGFloat = 0
    @State private var viewSize: CGSize = .zero
    @State private var warnings: [String] = []
    @State private var canvasLoading = false
    @State private var canvasDone = false
    @State private var canvasProgress = "正在打开画布…"
    @State private var canvasWatchdogToken = 0
    @State private var parallaxDetected = false
    @State private var scrubDetected = false
    @State private var shareAvailable = false
    @State private var toast: String?
    /// 回前台时 +1，舞台重申当前态防动画停在半路。
    @State private var resumeToken = 0
    @Environment(\.scenePhase) private var scenePhase

    // 跟手手势状态：拖动起点态、目标态、进度、方向锁、速度采样。
    @State private var scrubFrom: LockScreenStage = .locked
    @State private var scrubTo: LockScreenStage = .locked
    @State private var scrubProgress: CGFloat = -1
    @State private var transitionSpeed: Double = 1.0
    @State private var dragBaseStage: LockScreenStage = .locked
    @State private var dragTargetStage: LockScreenStage?
    @State private var dragAxis: DragAxis = .undecided
    @State private var dragInProgress = false
    @State private var dragEndHandled = false
    @State private var committedEarly = false
    @State private var dragStartTime: Date = Date()
    @State private var lastSampleTime: Date = Date()
    @State private var lastSampleY: CGFloat = 0
    @State private var dragVelocity: CGFloat = 0
    @GestureState private var gestureActive = false

    private enum DragAxis {
        case undecided
        case vertical
        case horizontal
    }

    private var activeLoader: NativePreviewLoader { loaderRef ?? loader }
    private var phase: NativePreviewLoader.Phase { externalPhase ?? loader.phase }

    /// 真实顶部安全区：整屏 ignoresSafeArea 后 GeometryReader 的
    /// safeAreaInsets 归零，顶栏会贴进状态栏被系统层挡住点不动
    /// （build20 真机实证）。改从窗口读，读不到按灵动岛机型兜底 59。
    private var windowSafeTop: CGFloat {
        let top = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
            .first { $0.isKeyWindow }?.safeAreaInsets.top ?? 0
        return top > 0 ? top : 59
    }

    /// 陀螺仪开不开：只认包自己声明的——Wallpaper.plist 写了
    /// wantsDeviceMotion、或是参数化包、或画布里探测到视差组。
    /// build31 哥哥实证：看石穿海本来没陀螺仪，分层包被硬加
    /// 假视差倾斜，预览不是真机效果。没声明就不加倾斜。
    private func gyroEnabled(for descriptor: ResolvedCAPackageDescriptor) -> Bool {
        descriptor.wantsDeviceMotion || parallaxDetected
    }

    private var currentGyroEnabled: Bool {
        if case .ready(let prepared) = phase {
            return gyroEnabled(for: prepared.descriptor)
        }
        return false
    }

    /// 解锁程度 0...1：拖动中按跟手进度插值，平时按当前态。
    private var unlockAmount: CGFloat {
        amount(for: .unlock)
    }

    private var sleepAmount: CGFloat {
        amount(for: .sleep)
    }

    /// 系统原生液态玻璃可用（iOS 26+；哥哥手机 27.0.1、iPad 27.2.1 都在内）。
    static var systemGlassAvailable: Bool {
        if #available(iOS 26.0, *) { return true }
        return false
    }

    /// 玻璃时钟显隐：锁屏/解锁 1、息屏 0.58。解锁不淡出，
    /// 整张锁屏卡上滑把时钟带出屏外，照真机动法。
    private var clockVisibility: CGFloat {
        1 - sleepAmount * 0.42
    }

    /// Dock/分页点入场进度：解锁进度后段才升起落位，照真机。
    private var dockEase: CGFloat {
        let p = min(max((unlockAmount - 0.25) / 0.75, 0), 1)
        return 1 - pow(1 - p, 3)
    }

    private var cardTravel: CGFloat {
        viewSize.height > 0 ? viewSize.height : UIScreen.main.bounds.height
    }

    private func amount(for target: LockScreenStage) -> CGFloat {
        if scrubProgress >= 0 {
            let from: CGFloat = scrubFrom == target ? 1 : 0
            let to: CGFloat = scrubTo == target ? 1 : 0
            return from + (to - from) * scrubProgress
        }
        return stage == target ? 1 : 0
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack {
                if externalCanvasHost {
                    Color.clear
                } else {
                    Color.black
                }
                Group {
                    switch phase {
                    case .loading(let message):
                        loadingView(message: message)
                    case .ready(let prepared):
                        readyView(prepared: prepared, geometry: geometry)
                    case .failed(let message, let coverURL):
                        failedView(message: message, coverURL: coverURL)
                    }
                }
                .id(phaseTag)
                if let toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(.bottom, 176)
                    }
                    .allowsHitTesting(false)
                    .transition(.opacity)
                }
            }
            .overlay(alignment: .topLeading) {
                if !name.isEmpty {
                    Text(name)
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .frame(maxWidth: geometry.size.width * 0.52, alignment: .leading)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 7)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.leading, 16)
                        .padding(.top, windowSafeTop + 6)
                        .opacity(1 - sleepAmount)
                }
            }
            .overlay(alignment: .topTrailing) {
                HStack(spacing: 10) {
                    Button(action: shareOriginal) {
                        Image(systemName: "square.and.arrow.up")
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(.white.opacity(shareAvailable ? 1 : 0.45))
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .accessibilityLabel("分享原包")
                    Button(action: closePreview) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .buttonStyle(.plain)
                    .contentShape(Circle())
                    .accessibilityLabel("关闭预览")
                }
                .padding(.trailing, 16)
                .padding(.top, windowSafeTop + 6)
                .opacity(1 - sleepAmount)
                .allowsHitTesting(sleepAmount < 0.5)
            }
            .onAppear { viewSize = geometry.size }
            .onChange(of: geometry.size) { viewSize = $0 }
        }
        .ignoresSafeArea(.all, edges: .all)
        .dynamicTypeSize(.small ... .large)
        .onAppear {
            PreviewLog.write("预览页出现：\(name)")
            shareAvailable = originalPackageURL() != nil
            activeLoader.start(projectId: projectId, name: name)
        }
        .onDisappear {
            // 不在这里取消加载：SwiftUI 呈现动画/身份变化会误触发 onDisappear，
            // 一取消代次就变、进度全被丢、看门狗被撤，界面停在初始文案
            // 无限转圈（build24 看石穿海等 66 秒实证）。取消只走关闭按钮。
            PreviewLog.write("预览页消失（不取消加载）")
            MotionTiltManager.shared.stopSession(token: sessionToken)
        }
        .onChange(of: scenePhase) { newPhase in
            if newPhase == .active {
                resumeToken += 1
                if currentGyroEnabled {
                    MotionTiltManager.shared.startSession(token: sessionToken)
                }
            } else {
                // 切后台停传感器，手势残留一并清掉。
                MotionTiltManager.shared.stopSession(token: sessionToken)
                if dragInProgress {
                    cancelDrag()
                }
            }
        }
        .onChange(of: parallaxDetected) { _ in
            if currentGyroEnabled {
                MotionTiltManager.shared.startSession(token: sessionToken)
            }
        }
        .onChange(of: canvasLoading) { loading in
            // 画布上屏看门狗：90 秒还没打开（分片加载逐层报进度，慢包给足时间）就报中文错+封面，
            // 不许无限转圈。token 防旧定时器误杀新一次加载。
            canvasWatchdogToken += 1
            guard loading else { return }
            let token = canvasWatchdogToken
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                if canvasLoading && canvasWatchdogToken == token {
                    PreviewLog.write("画布上屏超时（60 秒），进度：\(canvasProgress)")
                    canvasLoading = false
                    activeLoader.markFailed(
                        message: "画布打开超时，这张壁纸可能和当前系统不合。点重新打开再试，或先看静态封面。",
                        coverURL: nil
                    )
                }
            }
        }
        .onChange(of: stage) { _ in driveExternalCanvas() }
        .onChange(of: scrubProgress) { _ in driveExternalCanvas() }
        .onChange(of: gestureActive) { active in
            // 手势被系统取消时 onEnded 可能不来，靠 GestureState 复位兜底，
            // 防 dragY/进度残留把画面卡在半路。
            if !active && dragInProgress && !dragEndHandled {
                cancelDrag()
            }
        }
    }

    private func driveExternalCanvas() {
        guard externalCanvasHost else { return }
        onStageDrive?(stage, scrubFrom, scrubTo, scrubProgress, transitionSpeed)
    }

    private func loadingView(message: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.3)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
                .multilineTextAlignment(.center)
            // 阶段计时：卡住时一眼看出卡在哪一步、卡了多久，
            // 不再只有一个转圈猜（build23 看石穿海黑屏教训）。
            TimelineView(.periodic(from: .now, by: 1)) { context in
                Text("已等 \(max(0, Int(context.date.timeIntervalSince(activeLoader.startedAt)))) 秒")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.55))
            }
            HStack(spacing: 12) {
                Button("取消", action: closePreview)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
                Button("分享日志", action: shareLog)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 10)
                    .background(.ultraThinMaterial, in: Capsule())
            }
        }
        .padding(.horizontal, 28)
    }

    private func closePreview() {
        PreviewLog.write("用户关闭预览")
        activeLoader.cancel()
        onClose()
    }

    /// 一键分享日志：拷一份改名后弹系统分享单，哥哥点一下就能发出来。
    private func shareLog() {
        guard let logURL = PreviewLog.fileURL,
              FileManager.default.fileExists(atPath: logURL.path) else {
            showToast("还没有日志")
            return
        }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreviewLogShare-\(UUID().uuidString)")
        let tempURL = tempDir.appendingPathComponent("查看器日志.txt")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: logURL, to: tempURL)
        } catch {
            showToast("日志拷不出来")
            return
        }
        presentShareSheet(fileURL: tempURL, tempDir: tempDir)
    }

    private func failedView(message: String, coverURL: URL?) -> some View {
        ZStack {
            if let coverURL,
               let data = try? Data(contentsOf: coverURL),
               let image = UIImage(data: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .ignoresSafeArea()
            }
            Color.black.opacity(0.45)
            VStack(spacing: 16) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: 34))
                    .foregroundStyle(.yellow)
                Text(message)
                    .font(.subheadline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                HStack(spacing: 12) {
                    Button("重新打开") {
                        activeLoader.restart(projectId: projectId, name: name)
                    }
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 11)
                    .background(Color.white, in: Capsule())
                    Button("关闭", action: closePreview)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(.ultraThinMaterial, in: Capsule())
                    Button("分享日志", action: shareLog)
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 18)
                        .padding(.vertical, 11)
                        .background(.ultraThinMaterial, in: Capsule())
                }
            }
            .padding(24)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 18)
        }
    }

    private func readyView(prepared: PreparedPreview, geometry: GeometryProxy) -> some View {
        ZStack {
            if externalCanvasHost {
                Color.clear
            } else {
            CAPackageCanvasHostView(
                descriptor: prepared.descriptor,
                stage: stage,
                nightMode: false,
                duoSurface: .outerCover,
                // iOS 26+ 时钟走系统原生液态玻璃层（下面 overlay），
                // 烘焙时钟关掉防双影；旧系统保留烘焙时钟兜底。
                showClock: !Self.systemGlassAvailable,
                gyroEnabled: gyroEnabled(for: prepared.descriptor),
                sessionToken: sessionToken,
                scrubFrom: scrubFrom,
                scrubTo: scrubTo,
                scrubProgress: scrubProgress,
                transitionSpeed: transitionSpeed,
                resumeToken: resumeToken,
                onParallaxDetected: { detected in
                    if detected != parallaxDetected {
                        parallaxDetected = detected
                    }
                },
                onLoadError: { message in
                    if let message {
                        activeLoader.markFailed(message: message, coverURL: prepared.coverURL)
                    }
                },
                onLoadWarnings: { newWarnings in
                    warnings = newWarnings
                },
                onCanvasLoading: { loading in
                    canvasLoading = loading
                    if !loading {
                        canvasDone = true
                        activeLoader.assemblyFinished()
                    }
                },
                onCanvasProgress: { text in
                    canvasProgress = text
                },
                coverURL: prepared.coverURL,
                onScrubDetected: { detected in
                    scrubDetected = detected
                },
                preloadedControllers: prepared.preloadedControllers
            )
            .offset(y: dragY * (scrubDetected ? 0.12 : 0.32))
            .scaleEffect(1 - min(abs(dragY), 220) / 220 * 0.02)
            }

            // 液态玻璃时钟：盖在画面上、Dock 壳之下。位置照真机：
            // 日期字顶距屏顶约 68pt（440 宽时 60×scale），不靠安全区读数，
            // 免得 ignoresSafeArea 后读数不准、时钟位置飘。解锁整卡上滑带走。
            if Self.systemGlassAvailable {
                VStack(spacing: 0) {
                    NativeGlassClockView(
                        settings: clockSettings,
                        visibility: clockVisibility,
                        frameWidth: geometry.size.width
                    )
                    .padding(.top, 60 * min(max(geometry.size.width / 390, 0.72), 1.35))
                    Spacer()
                }
                .offset(y: lockCardOffsetY)
                .allowsHitTesting(false)
            }

            // 息屏变暗按跟手进度插值：拖向息屏渐暗、拖回渐亮。
            Color.black
                .opacity(0.25 * sleepAmount)
                .allowsHitTesting(false)

            if canvasLoading {
                // 加载中先铺静态封面，不黑屏；进度逐层报，右上叉号可取消返回。
                ZStack {
                    if let coverURL = prepared.coverURL,
                       let data = try? Data(contentsOf: coverURL),
                       let image = UIImage(data: data) {
                        Image(uiImage: image).resizable().scaledToFill().ignoresSafeArea()
                    }
                    Color.black.opacity(0.45)
                    loadingView(message: canvasProgress)
                }
                .allowsHitTesting(false)
            }

            // 锁屏壳 + 主屏壳，尺寸照真机量测（440×956 基准，scale 随宽缩放）：
            // 圆钮直径 58、圆心距边 83 距底 106；横条 157×5 纯白距底 27；
            // Dock 391×123、图标 68、距底 15，上方分页点。
            // 解锁时锁屏那套（时钟/圆钮/提示/横条）整卡跟手上滑离场，
            // Dock 和分页点随后升起落位，主屏横条在 Dock 下方。
            let shell = min(max(geometry.size.width / 440, 0.72), 1.35)
            ZStack(alignment: .bottom) {
                // 手电筒 / 相机圆钮
                HStack {
                    lockButton(symbol: "flashlight.fill", glyphSize: 32 * shell, shell: shell)
                    Spacer()
                    lockButton(symbol: "camera.fill", glyphSize: 27 * shell, shell: shell)
                }
                .padding(.horizontal, 54 * shell)
                .padding(.bottom, 77 * shell)
                .offset(y: lockCardOffsetY)
                .opacity(1 - sleepAmount)

                // 操作提示药丸留着（查看器自己的提示，真机没有）：
                // 放在两钮中间，不挡锁屏壳元素，息屏时藏起来。
                hintView
                    .padding(.bottom, 84 * shell)
                    .offset(y: lockCardOffsetY)
                    // build33：提示药丸随解锁进度淡出，桌面不残留
                    .opacity((1 - sleepAmount) * (1 - unlockAmount))

                // 锁屏横条：随整卡上滑
                homeBar(shell: shell)
                    .padding(.bottom, 27 * shell)
                    .offset(y: lockCardOffsetY)
                    .opacity(1 - sleepAmount)

                // 分页点 + Dock：解锁后段升起
                VStack(spacing: 38 * shell) {
                    pageDots(shell: shell)
                    dockView(shell: shell)
                }
                .padding(.bottom, 15 * shell)
                .opacity(dockEase)
                .offset(y: (1 - dockEase) * (123 * shell + 15 * shell + 16))

                // 主屏横条：解锁落位后在 Dock 下方
                homeBar(shell: shell)
                    .padding(.bottom, 27 * shell)
                    .opacity(dockEase)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if !warnings.isEmpty {
                warningBar
                    .padding(.top, max(geometry.safeAreaInsets.top, 12) + 196)
                    .padding(.horizontal, 16)
            }
        }
        .contentShape(Rectangle())
        .gesture(
            DragGesture(minimumDistance: 0)
                .updating($gestureActive) { _, state, _ in
                    state = true
                }
                .onChanged { value in
                    handleDragChanged(value)
                }
                .onEnded { value in
                    handleDragEnded(value)
                }
        )
        .animation(.spring(response: 0.42, dampingFraction: 0.86), value: stage)
        .onAppear {
            PreviewLog.write("上屏界面出现，等待画布组装")
            driveExternalCanvas()
            if !externalCanvasHost && !canvasLoading && !canvasDone { canvasLoading = true }
            if gyroEnabled(for: prepared.descriptor) {
                MotionTiltManager.shared.startSession(token: sessionToken)
            }
        }
        .onDisappear {
            MotionTiltManager.shared.stopSession(token: sessionToken)
        }
    }

    private var warningBar: some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: "exclamationmark.triangle.fill")
                .font(.footnote)
                .foregroundStyle(.yellow)
            VStack(alignment: .leading, spacing: 2) {
                ForEach(warnings, id: \.self) { warning in
                    Text(warning)
                        .font(.footnote)
                        .foregroundStyle(.white)
                }
            }
            Spacer(minLength: 4)
            Button {
                warnings = []
            } label: {
                Image(systemName: "xmark")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 28, height: 28)
            }
            .accessibilityLabel("关掉提示")
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 9)
        .background(Color.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 14))
    }

    private var hintView: some View {
        Text(stage == .sleep ? "点按点亮 · 上滑回锁屏" : "上滑解锁 · 点按息屏")
            .font(.footnote.weight(.medium))
            .foregroundStyle(.white.opacity(0.9))
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(Color.black.opacity(0.28), in: Capsule())
    }

    /// 手电筒/相机圆钮：直径 58、底色很透、实心白图，照真机。
    /// 只展示不接点按（整屏手势管点按息屏/上滑解锁，钮不抢手势）。
    @ViewBuilder
    private func lockButton(symbol: String, glyphSize: CGFloat, shell: CGFloat) -> some View {
        let glyph = Image(systemName: symbol)
            .font(.system(size: glyphSize, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 58 * shell, height: 58 * shell)
        if #available(iOS 26.0, *) {
            glyph.glassEffect(.regular.tint(Color.black.opacity(0.35)), in: Circle())
        } else {
            glyph
                .background(Color.black.opacity(0.35), in: Circle())
                .overlay(Circle().stroke(Color.white.opacity(0.35), lineWidth: 0.5))
        }
    }

    /// 底部横条：157×5 纯白，照真机。
    private func homeBar(shell: CGFloat) -> some View {
        Capsule()
            .fill(Color.white)
            .frame(width: 157 * shell, height: 5 * shell)
    }

    /// 主屏分页点：5 点，当前页实心白、其余半透。
    private func pageDots(shell: CGFloat) -> some View {
        HStack(spacing: 8.5 * shell) {
            ForEach(0..<5, id: \.self) { i in
                Circle()
                    .fill(i == 2 ? Color.white : Color.white.opacity(0.45))
                    .frame(width: 7.5 * shell, height: 7.5 * shell)
            }
        }
    }

    /// Dock：391×123、图标 68、间隙 27、圆角约 42，照真机量测。
    /// 四图标照桌面：电话（角标 6）/ 浏览器 / 文件夹 / 微信（角标 22）。
    private func dockView(shell: CGFloat) -> some View {
        HStack(spacing: 27 * shell) {
            dockIcon(symbol: "phone.fill", foreground: .white,
                     background: [Color(red: 0.37, green: 0.91, blue: 0.42),
                                  Color(red: 0.07, green: 0.79, blue: 0.24)],
                     badge: 6, shell: shell)
            dockIcon(symbol: "safari.fill", foreground: Color(red: 0.11, green: 0.49, blue: 0.95),
                     background: [.white, Color(red: 0.93, green: 0.95, blue: 0.98)],
                     badge: nil, shell: shell)
            dockIcon(symbol: "folder.fill", foreground: .white.opacity(0.92),
                     background: [Color.white.opacity(0.28), Color.white.opacity(0.16)],
                     badge: nil, shell: shell)
            dockIcon(symbol: "ellipsis.message.fill", foreground: .white,
                     background: [Color(red: 0.18, green: 0.88, blue: 0.42),
                                  Color(red: 0.03, green: 0.76, blue: 0.38)],
                     badge: 22, shell: shell)
        }
        .padding(.horizontal, 19.5 * shell)
        .padding(.vertical, 27.5 * shell)
        .modifier(DockGlassModifier(shell: shell))
    }

    /// Dock 系统原生液态玻璃（build33）：glassEffect 清透档，
    /// 不是 ultraThinMaterial 仿的。iOS 26 以下材料兜底。
    private struct DockGlassModifier: ViewModifier {
        var shell: CGFloat
        @ViewBuilder
        func body(content: Content) -> some View {
            if #available(iOS 26.0, *) {
                content.glassEffect(.clear, in: RoundedRectangle(cornerRadius: 42 * shell, style: .continuous))
            } else {
                content
                    .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 42 * shell, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 42 * shell, style: .continuous)
                        .stroke(Color.white.opacity(0.35), lineWidth: 0.5))
            }
        }
    }

    private func dockIcon(
        symbol: String, foreground: Color, background: [Color],
        badge: Int?, shell: CGFloat
    ) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 34 * shell, weight: .semibold))
            .foregroundStyle(foreground)
            .frame(width: 68 * shell, height: 68 * shell)
            .background(
                LinearGradient(colors: background, startPoint: .top, endPoint: .bottom),
                in: RoundedRectangle(cornerRadius: 16 * shell, style: .continuous)
            )
            .overlay(alignment: .topTrailing) {
                if let badge {
                    Text("\(badge)")
                        .font(.system(size: 16 * shell, weight: .semibold))
                        .foregroundStyle(.white)
                        .padding(.horizontal, 6 * shell)
                        .frame(minWidth: 24 * shell, minHeight: 24 * shell)
                        .background(Color(red: 1, green: 0.23, blue: 0.19), in: Capsule())
                        .offset(x: 10 * shell, y: -10 * shell)
                }
            }
    }

    // MARK: - 手势（跟手进度 + 方向锁 + 逐级切态）
    //
    // 上滑/下滑都逐级走：息屏→锁屏→解锁、解锁→锁屏→息屏，
    // 不再上滑跳过锁屏直接解锁。拖动进度驱动时钟/压暗/Dock 插值，
    // 属性组包画面本体也真插值；拖过约 22pt 或甩速够快提前切态，
    // 倍速按甩速缩放；拖回起点附近反悔切回。横滑锁方向后走手动视差。

    private func targetStage(from base: LockScreenStage, up: Bool) -> LockScreenStage? {
        switch (base, up) {
        case (.sleep, true): return .locked
        case (.locked, true): return .unlock
        case (.unlock, false): return .locked
        case (.locked, false): return .sleep
        default: return nil
        }
    }

    private func speedForVelocity(_ velocity: CGFloat) -> Double {
        // build32：倍速封顶 1.2。之前最高 2.4 倍，包里约 2 秒的
        // 解锁推进过渡被压到 1 秒内，哥哥看着就是没动画直接跳桌面。
        let v = abs(velocity)
        guard v > 500 else { return 0.65 }
        return min(0.9, 0.65 + Double(v - 500) / 1400.0)
    }

    private func handleDragChanged(_ value: DragGesture.Value) {
        let translation = value.translation
        if !dragInProgress {
            dragInProgress = true
            dragEndHandled = false
            committedEarly = false
            dragAxis = .undecided
            dragBaseStage = stage
            dragTargetStage = nil
            dragStartTime = value.time
            lastSampleTime = value.time
            lastSampleY = translation.height
            dragVelocity = 0
        }
        // 速度采样（手动算，不依赖新系统手势速度接口）。
        let dt = value.time.timeIntervalSince(lastSampleTime)
        if dt > 0.008 {
            let instant = (translation.height - lastSampleY) / CGFloat(dt)
            dragVelocity = dragVelocity * 0.6 + instant * 0.4
            lastSampleTime = value.time
            lastSampleY = translation.height
        }

        if dragAxis == .undecided,
           max(abs(translation.width), abs(translation.height)) > 12 {
            dragAxis = abs(translation.width) > abs(translation.height) * 1.2
                ? .horizontal
                : .vertical
            if dragAxis == .vertical {
                dragTargetStage = targetStage(
                    from: dragBaseStage, up: translation.height < 0
                )
            }
        }

        switch dragAxis {
        case .undecided:
            dragY = max(-60, min(60, translation.height))
        case .horizontal:
            dragY = 0
            if currentGyroEnabled {
                MotionTiltManager.shared.setManualDragTilt(
                    x: max(-1, min(1, translation.width / 140)),
                    y: max(-1, min(1, translation.height / 240))
                )
            }
        case .vertical:
            // 没提前切态前改主意反向拖，目标态跟着换。
            if !committedEarly, abs(translation.height) > 12 {
                let newTarget = targetStage(
                    from: dragBaseStage, up: translation.height < 0
                )
                if newTarget != dragTargetStage {
                    dragTargetStage = newTarget
                }
            }
            dragY = max(-260, min(260, translation.height))
            guard let target = dragTargetStage else {
                scrubProgress = -1
                return
            }
            // 锁屏整卡跟手：解锁往上滑多少卡走多少；从主屏下拉回锁屏，
            // 卡从屏外跟着手指回来。息屏/锁屏之间卡不动。
            if dragBaseStage == .locked && target == .unlock {
                lockCardOffsetY = min(0, translation.height)
            } else if dragBaseStage == .unlock && target == .locked {
                lockCardOffsetY = -cardTravel + max(0, translation.height)
            } else {
                lockCardOffsetY = dragBaseStage == .unlock ? -cardTravel : 0
            }
            let up = dragBaseStage != .unlock && target != .sleep
            let distance = up ? -translation.height : translation.height
            let directionalVelocity = up ? -dragVelocity : dragVelocity
            scrubFrom = dragBaseStage
            scrubTo = target
            // build33 全程映射：进度按整屏上滑距离算（约六成屏高走满），
            // 不再 170pt 就满格。之前满格太早 + 60pt 提前切态整段
            // 过渡播完，刚上滑一点就到海面、没有推进动画。
            scrubProgress = max(0, min(1, distance / max(320, cardTravel * 0.6)))
            if !committedEarly,
               scrubProgress >= 0.55 || (distance >= 120 && directionalVelocity >= 900) {
                committedEarly = true
                transitionSpeed = speedForVelocity(directionalVelocity)
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    stage = target
                }
            } else if committedEarly, distance < 6 {
                committedEarly = false
                transitionSpeed = 1.0
                withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                    stage = dragBaseStage
                }
            }
        }
    }

    private func handleDragEnded(_ value: DragGesture.Value) {
        guard dragInProgress else { return }
        dragEndHandled = true
        dragInProgress = false
        if dragAxis == .horizontal {
            MotionTiltManager.shared.endManualDragTilt()
        }
        let translation = value.translation
        let duration = value.time.timeIntervalSince(dragStartTime)

        // 点按：位移小且时长短才算，防长按/慢拖误触发息屏。
        if dragAxis == .undecided,
           abs(translation.height) < 10, abs(translation.width) < 10,
           duration < 0.35 {
            transitionSpeed = 1.0
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                dragY = 0
                scrubProgress = -1
                switch stage {
                case .locked: stage = .sleep; lockCardOffsetY = 0
                case .sleep: stage = .locked; lockCardOffsetY = 0
                case .unlock: lockCardOffsetY = -cardTravel
                }
            }
            resetDragState()
            return
        }

        if dragAxis == .vertical, let target = dragTargetStage {
            let up = dragBaseStage != .unlock && target != .sleep
            let distance = up ? -translation.height : translation.height
            let directionalVelocity = up ? -dragVelocity : dragVelocity
            let shouldCommit = committedEarly
                || scrubProgress >= 0.4
                || (distance >= 14 && directionalVelocity >= 550)
            transitionSpeed = shouldCommit
                ? speedForVelocity(directionalVelocity)
                : 1.0
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                stage = shouldCommit ? target : dragBaseStage
                dragY = 0
                scrubProgress = -1
                // 整卡落位：解锁滑出屏外，回锁屏/息屏滑回原位。
                lockCardOffsetY = stage == .unlock ? -cardTravel : 0
            }
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                dragY = 0
                scrubProgress = -1
                lockCardOffsetY = stage == .unlock ? -cardTravel : 0
            }
        }
        resetDragState()
    }

    private func cancelDrag() {
        if dragAxis == .horizontal {
            MotionTiltManager.shared.endManualDragTilt()
        }
        dragInProgress = false
        transitionSpeed = 1.0
        withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
            stage = dragBaseStage
            dragY = 0
            scrubProgress = -1
            lockCardOffsetY = dragBaseStage == .unlock ? -cardTravel : 0
        }
        resetDragState()
    }

    private func resetDragState() {
        dragAxis = .undecided
        dragTargetStage = nil
        committedEarly = false
        dragVelocity = 0
    }

    // MARK: - 分享原包

    private func originalPackageURL() -> URL? {
        guard let dir = PreviewPreparer.projectDirectory(projectId: projectId) else {
            return nil
        }
        let url = dir.appendingPathComponent("original.tendies")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    private func shareOriginal() {
        guard let originalURL = originalPackageURL() else {
            showToast("这个项目没有保存原包，分享不了")
            return
        }
        let cleaned = name
            .components(separatedBy: CharacterSet(charactersIn: "/\\:*?\"<>|"))
            .joined(separator: "-")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let fileName = (cleaned.isEmpty ? "壁纸" : cleaned) + ".tendies"
        // 拷到临时目录改成壁纸名再分享，不直接分享项目目录里的原文件。
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("NativePreviewShare-\(UUID().uuidString)", isDirectory: true)
        let tempURL = tempDir.appendingPathComponent(fileName)
        DispatchQueue.global(qos: .userInitiated).async {
            do {
                try FileManager.default.createDirectory(
                    at: tempDir, withIntermediateDirectories: true
                )
                try FileManager.default.copyItem(at: originalURL, to: tempURL)
            } catch {
                DispatchQueue.main.async {
                    showToast("原包拷不出来，分享不了")
                }
                return
            }
            DispatchQueue.main.async {
                presentShareSheet(fileURL: tempURL, tempDir: tempDir)
            }
        }
    }

    private func presentShareSheet(fileURL: URL, tempDir: URL) {
        guard let scene = UIApplication.shared.connectedScenes
            .compactMap({ $0 as? UIWindowScene })
            .first(where: { $0.activationState == .foregroundActive }),
            var top = scene.windows.first(where: { $0.isKeyWindow })?.rootViewController
        else {
            try? FileManager.default.removeItem(at: tempDir)
            return
        }
        while let presented = top.presentedViewController {
            top = presented
        }
        let sheet = UIActivityViewController(
            activityItems: [fileURL], applicationActivities: nil
        )
        sheet.excludedActivityTypes = [.assignToContact]
        if let popover = sheet.popoverPresentationController {
            // iPad 弹层锚在顶栏右上分享钮附近。
            popover.sourceView = top.view
            popover.sourceRect = CGRect(
                x: top.view.bounds.width - 118,
                y: top.view.safeAreaInsets.top + 12,
                width: 44,
                height: 44
            )
            popover.permittedArrowDirections = [.up]
        }
        sheet.completionWithItemsHandler = { _, _, _, _ in
            // 晚 60 秒再删临时文件：系统拷文件到目标应用需要时间，
            // 分享单刚关就删可能还没拷完（照网页分享的老做法）。
            DispatchQueue.main.asyncAfter(deadline: .now() + 60) {
                try? FileManager.default.removeItem(at: tempDir)
            }
        }
        top.present(sheet, animated: true)
    }

    private func showToast(_ message: String) {
        withAnimation(.easeInOut(duration: 0.2)) {
            toast = message
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            if toast == message {
                withAnimation(.easeInOut(duration: 0.2)) {
                    toast = nil
                }
            }
        }
    }
}

/// 预览装载器：后台解密/解压/判定，进度和结果回主线程改界面状态。
/// 关预览时 cancel，解压循环里会查取消标记停下来。
final class NativePreviewLoader: ObservableObject {
    enum Phase {
        case loading(String)
        case ready(PreparedPreview)
        case failed(String, URL?)
    }

    @Published private(set) var phase: Phase = .loading("正在准备预览…") {
        didSet {
            // build28：阶段一变就回调呈现层换根视图（见 NativePreviewView
            // externalPhase 注释），不只靠 SwiftUI 订阅发布值重绘。
            let newPhase = phase
            DispatchQueue.main.async { [weak self] in
                self?.onPhaseChange?(newPhase)
            }
        }
    }
    /// 阶段变化回调，呈现层用它换根视图硬驱动界面。
    var onPhaseChange: ((Phase) -> Void)?

    static func phaseName(_ phase: Phase) -> String {
        switch phase {
        case .loading(let message): return "加载中：\(message)"
        case .ready: return "上屏"
        case .failed(let message, _): return "失败：\(message)"
        }
    }
    /// 本次打开的起始时刻，加载界面显示已等秒数。
    private(set) var startedAt = Date()
    /// 最近一步进度，超时报错时带上，真机能报卡在哪一步。
    private var lastStep = "正在准备预览…"
    /// 阶段日志落盘（Documents/native-preview.log），卡死后也能查到最后一步。
    private func logStep(_ message: String) {
        lastStep = message
        PreviewLog.write(message)
    }
    private var task: Task<Void, Never>?
    /// 代次号：取消/重试/超时都 +1，旧任务晚到的结果一律丢弃，
    /// 防关掉又打开时旧任务把新界面改回转圈或错图。
    private var generation = 0
    private var watchdog: DispatchWorkItem?
    private var assemblyWatchdog: DispatchWorkItem?
    private var assemblyDone = false

    func start(projectId: String, name: String) {
        // 已上屏/已失败不重开：build28 换根视图可能让出现回调再触发，
        // 上屏后 task 已清空，不挡住会把预览重新打开一遍打转。
        if case .ready = phase { return }
        if case .failed = phase { return }
        // 任务不在跑就（重新）开始：此前被误取消后 task=nil、phase 停在
        // 初始文案，再 start 必须能自愈，不能守着空任务无限转圈。
        guard task == nil else {
            PreviewLog.write("start 被忽略：已有任务在跑")
            return
        }
        begin(projectId: projectId, name: name, forceRefresh: false)
    }

    /// 失败页重试：清本项目缓存重新解包打开。
    func restart(projectId: String, name: String) {
        task?.cancel()
        task = nil
        begin(projectId: projectId, name: name, forceRefresh: true)
    }

    private func begin(projectId: String, name: String, forceRefresh: Bool) {
        generation += 1
        let gen = generation
        startedAt = Date()
        logStep("开始打开：\(name)（项目 \(projectId)，强制刷新=\(forceRefresh)）")
        // 首步文案立现，不停在无步骤名的初始文案。
        phase = .loading("正在打开壁纸包…")
        armWatchdog(generation: gen, projectId: projectId)
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let prepared = try PreviewPreparer.prepare(
                    projectId: projectId,
                    name: name,
                    forceRefresh: forceRefresh,
                    isCancelled: { Task.isCancelled }
                ) { message in
                    DispatchQueue.main.async { [weak self] in
                        guard let self, self.generation == gen else { return }
                        self.logStep(message)
                        if case .loading = self.phase {
                            self.phase = .loading(message)
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.watchdog?.cancel()
                    self.task = nil
                    PreviewLog.write("准备完成，切到画布上屏")
                    self.phase = .ready(prepared)
                    self.armAssemblyWatchdog(coverURL: prepared.coverURL)
                }
            } catch NativePreviewError.cancelled {
                // 只有真关闭（代次已变）才静默；代次没变说明取消
                // 不是用户关的，不能停在转圈，必须报出来能重试。
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.watchdog?.cancel()
                    self.task = nil
                    self.phase = .failed(
                        "预览打开被打断了，点重新打开再试。",
                        self.coverURL(projectId: projectId)
                    )
                }
            } catch {
                // 只显示咱们自己的中文错误，系统英文错误不往界面上漏。
                PreviewLog.write("[失败] 准备预览：\(error.localizedDescription)（\(String(describing: error))）")
                let message = (error as? NativePreviewError)?.errorDescription
                    ?? "预览打开失败，包可能已损坏，重新导入一次试试。"
                await MainActor.run { [weak self] in
                    guard let self, self.generation == gen else { return }
                    self.watchdog?.cancel()
                    self.task = nil
                    self.phase = .failed(message, self.coverURL(projectId: projectId))
                }
            }
        }
    }

    /// 看门狗：25 秒还没打开就超时报错+封面，绝不无限转圈
    /// （build21 Minecraft 黑屏一直加载的教训）。
    private func armWatchdog(generation gen: Int, projectId: String) {
        watchdog?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self, self.generation == gen else { return }
            if case .loading = self.phase {
                self.generation += 1
                self.task?.cancel()
                self.task = nil
                self.logStep("准备阶段超时，最后一步：\(self.lastStep)")
                self.phase = .failed(
                    "预览打开超时，卡在「\(self.lastStep)」。点重新打开会清缓存再试一次。",
                    self.coverURL(projectId: projectId)
                )
            }
        }
        watchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 25, execute: work)
    }

    private func coverURL(projectId: String) -> URL? {
        let candidate = PreviewPreparer
            .projectDirectory(projectId: projectId)?
            .appendingPathComponent("thumb.jpg")
        return candidate.flatMap {
            FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
        }
    }

    /// 组装看门狗（build29）：上屏后 60 秒画布还没组装完就报错+封面。
    /// 此前看门狗挂在界面 canvasLoading 上，ready 分支没建起来时
    /// 根本不启动，无限转圈。挪到装载器层，界面死活都兜得住。
    private func armAssemblyWatchdog(coverURL: URL?) {
        assemblyWatchdog?.cancel()
        assemblyDone = false
        let work = DispatchWorkItem { [weak self] in
            guard let self, !self.assemblyDone else { return }
            if case .ready = self.phase {
                PreviewLog.write("画布组装超时（60 秒，上屏后无组装完成回告）")
                self.phase = .failed(
                    "画布组装超时，这张壁纸可能和当前系统不合。点重新打开再试，或先看静态封面。",
                    coverURL
                )
            }
        }
        assemblyWatchdog = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
    }

    func assemblyFinished() {
        assemblyDone = true
        assemblyWatchdog?.cancel()
        PreviewLog.write("装载器收到组装完成回告")
    }

    func markFailed(message: String, coverURL: URL?) {
        watchdog?.cancel()
        phase = .failed(message, coverURL ?? phaseCoverURL())
    }

    private func phaseCoverURL() -> URL? {
        if case .ready(let prepared) = phase { return prepared.coverURL }
        if case .failed(_, let cover) = phase { return cover }
        return nil
    }

    func cancel() {
        generation += 1
        watchdog?.cancel()
        assemblyWatchdog?.cancel()
        task?.cancel()
        task = nil
    }
}

// MARK: - 全屏呈现（盖在网页上，关闭后网页状态不丢）
//
// build31 换路：呈现层是 UIKit 容器控制器。画布宿主由 UIKit
// 直接创建、addSubview 挂载、直接启动组装；SwiftUI 界面
// （加载/失败/时钟锁屏壳手势）作子控制器整换，不靠 rootView
// 替换触发 SwiftUI 分支重建。build24-30 日志实证旧路阶段切到
// 上屏、界面切换已投递，组装一条没出。

final class NativePreviewViewController: UIViewController {
    private let projectId: String
    private let name: String
    private let clockSettings: NativeClockSettings
    private let loader = NativePreviewLoader()
    private let canvasHost = UIKitCanvasStageHost()
    private var hostingChild: UIHostingController<NativePreviewView>?
    private var phaseTag = 0
    private var presentationDone = false
    private var bufferedPhase: NativePreviewLoader.Phase?
    private var canvasMountedKey: String?
    var onDismissed: (() -> Void)?

    // UIKit 加载遮罩：画布组装期间盖封面+进度+取消/分享日志，
    // 不靠 SwiftUI 状态（组装回调直接改 UIKit 控件）。
    private let overlayView = UIView()
    private let coverImageView = UIImageView()
    private let progressLabel = UILabel()
    private let elapsedLabel = UILabel()
    private var elapsedTimer: Timer?
    private let warningLabel = UILabel()

    init(projectId: String, name: String, clockSettings: NativeClockSettings) {
        self.projectId = projectId
        self.name = name
        self.clockSettings = clockSettings
        super.init(nibName: nil, bundle: nil)
        modalPresentationStyle = .fullScreen
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        // 画布宿主 UIKit 直接挂载：最底层全屏，先藏，ready 时显示组装。
        let stage = canvasHost.stageView
        stage.translatesAutoresizingMaskIntoConstraints = false
        stage.isHidden = true
        view.addSubview(stage)
        NSLayoutConstraint.activate([
            stage.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            stage.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            stage.topAnchor.constraint(equalTo: view.topAnchor),
            stage.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        PreviewLog.write("UIKit画布宿主已挂载到呈现层")
        installHostingChild(phase: loader.phase)
        buildOverlay()
        loader.onPhaseChange = { [weak self] phase in
            guard let self else { return }
            if self.presentationDone {
                self.applyPhase(phase)
            } else {
                self.bufferedPhase = phase
                PreviewLog.write("阶段已缓冲（呈现动画未完）：\(NativePreviewLoader.phaseName(phase))")
            }
        }
        // 装载器由呈现层直接启动，不等 SwiftUI 出现回调。
        PreviewLog.write("呈现层直接启动装载器")
        loader.start(projectId: projectId, name: name)
    }

    func presentationFinished() {
        presentationDone = true
        PreviewLog.write("呈现动画完成")
        if let bufferedPhase {
            PreviewLog.write("投递缓冲阶段：\(NativePreviewLoader.phaseName(bufferedPhase))")
            applyPhase(bufferedPhase)
            self.bufferedPhase = nil
        }
    }

    private func applyPhase(_ phase: NativePreviewLoader.Phase) {
        phaseTag += 1
        PreviewLog.write("界面切换阶段：\(NativePreviewLoader.phaseName(phase))，身份号 \(phaseTag)，宿主在窗口=\(view.window != nil)")
        installHostingChild(phase: phase)
        PreviewLog.write("界面切换已投递：\(NativePreviewLoader.phaseName(phase))")
        switch phase {
        case .ready(let prepared):
            mountCanvas(prepared: prepared)
        case .loading, .failed:
            canvasHost.stageView.isHidden = true
            hideOverlay()
            if canvasMountedKey != nil {
                canvasMountedKey = nil
                canvasHost.resetForReload()
            }
        }
    }

    /// SwiftUI 界面整换子控制器：旧的移除、新的加入，强制新层级。
    private func installHostingChild(phase: NativePreviewLoader.Phase) {
        let child = UIHostingController(rootView: NativePreviewView(
            projectId: projectId,
            name: name,
            clockSettings: clockSettings,
            externalPhase: phase,
            phaseTag: phaseTag,
            loaderRef: loader,
            externalCanvasHost: true,
            onStageDrive: { [weak self] stage, from, to, progress, speed in
                self?.canvasHost.drive(
                    stage: stage, scrubFrom: from, scrubTo: to,
                    scrubProgress: progress, transitionSpeed: speed
                )
            }
        ) { [weak self] in
            self?.close()
        })
        child.view.backgroundColor = .clear
        child.view.translatesAutoresizingMaskIntoConstraints = false
        if let old = hostingChild {
            old.willMove(toParent: nil)
            old.view.removeFromSuperview()
            old.removeFromParent()
        }
        addChild(child)
        view.addSubview(child.view)
        NSLayoutConstraint.activate([
            child.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            child.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            child.view.topAnchor.constraint(equalTo: view.topAnchor),
            child.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
        ])
        child.didMove(toParent: self)
        hostingChild = child
        // 遮罩和警告条始终在界面层之上。
        view.bringSubviewToFront(overlayView)
        view.bringSubviewToFront(warningLabel)
        PreviewLog.write("SwiftUI子控制器已整换：\(NativePreviewLoader.phaseName(phase))")
    }

    private func mountCanvas(prepared: PreparedPreview) {
        let key = prepared.descriptor.id
        canvasHost.stageView.isHidden = false
        canvasHost.setClockVisible(!NativePreviewView.systemGlassAvailable)
        // 陀螺仪只认包声明（build32）：没声明不加倾斜，
        // 视差组探测到再由 onParallaxDetected 打开。
        canvasHost.setGyroEnabled(prepared.descriptor.wantsDeviceMotion)
        guard canvasMountedKey != key else {
            PreviewLog.write("UIKit画布已挂载，忽略重复组装")
            return
        }
        canvasMountedKey = key
        PreviewLog.write("UIKit直接启动画布组装")
        showOverlay(coverURL: prepared.coverURL)
        canvasHost.load(
            descriptor: prepared.descriptor,
            preloadedControllers: prepared.preloadedControllers,
            onProgress: { [weak self] text in
                DispatchQueue.main.async { self?.progressLabel.text = text }
            },
            onLoading: { [weak self] loading in
                DispatchQueue.main.async {
                    guard let self else { return }
                    if loading {
                        self.showOverlay(coverURL: prepared.coverURL)
                    } else {
                        self.hideOverlay()
                        self.loader.assemblyFinished()
                    }
                }
            },
            onError: { [weak self] message in
                DispatchQueue.main.async {
                    guard let self, let message else { return }
                    self.hideOverlay()
                    self.loader.markFailed(message: message, coverURL: prepared.coverURL)
                }
            },
            onWarnings: { [weak self] warnings in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.warningLabel.text = warnings.joined(separator: "\n")
                    self.warningLabel.isHidden = warnings.isEmpty
                }
            },
            onParallaxDetected: { [weak self] detected in
                if detected { self?.canvasHost.setGyroEnabled(true) }
            },
            onScrubDetected: { detected in
                PreviewLog.write("跟手插值探测：\(detected ? "有" : "无")")
            }
        )
    }

    // MARK: UIKit 加载遮罩

    private func buildOverlay() {
        overlayView.backgroundColor = UIColor.black.withAlphaComponent(0.45)
        overlayView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.isHidden = true
        coverImageView.contentMode = .scaleAspectFill
        coverImageView.clipsToBounds = true
        coverImageView.translatesAutoresizingMaskIntoConstraints = false
        overlayView.addSubview(coverImageView)

        let spinner = UIActivityIndicatorView(style: .large)
        spinner.color = .white
        spinner.startAnimating()
        spinner.translatesAutoresizingMaskIntoConstraints = false
        progressLabel.textColor = UIColor.white.withAlphaComponent(0.9)
        progressLabel.font = .preferredFont(forTextStyle: .subheadline)
        progressLabel.textAlignment = .center
        progressLabel.numberOfLines = 0
        elapsedLabel.textColor = UIColor.white.withAlphaComponent(0.55)
        elapsedLabel.font = .preferredFont(forTextStyle: .caption1)
        elapsedLabel.textAlignment = .center

        let cancelButton = overlayButton(title: "取消", action: #selector(close))
        let logButton = overlayButton(title: "分享日志", action: #selector(shareLog))
        let buttonRow = UIStackView(arrangedSubviews: [cancelButton, logButton])
        buttonRow.axis = .horizontal
        buttonRow.spacing = 12
        let stack = UIStackView(arrangedSubviews: [spinner, progressLabel, elapsedLabel, buttonRow])
        stack.axis = .vertical
        stack.alignment = .center
        stack.spacing = 14
        stack.translatesAutoresizingMaskIntoConstraints = false
        overlayView.addSubview(stack)

        warningLabel.textColor = .white
        warningLabel.font = .preferredFont(forTextStyle: .footnote)
        warningLabel.numberOfLines = 0
        warningLabel.backgroundColor = UIColor.black.withAlphaComponent(0.62)
        warningLabel.isHidden = true
        warningLabel.translatesAutoresizingMaskIntoConstraints = false

        view.addSubview(overlayView)
        view.addSubview(warningLabel)
        NSLayoutConstraint.activate([
            overlayView.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            overlayView.trailingAnchor.constraint(equalTo: view.trailingAnchor),
            overlayView.topAnchor.constraint(equalTo: view.topAnchor),
            overlayView.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            coverImageView.leadingAnchor.constraint(equalTo: overlayView.leadingAnchor),
            coverImageView.trailingAnchor.constraint(equalTo: overlayView.trailingAnchor),
            coverImageView.topAnchor.constraint(equalTo: overlayView.topAnchor),
            coverImageView.bottomAnchor.constraint(equalTo: overlayView.bottomAnchor),
            stack.centerXAnchor.constraint(equalTo: overlayView.centerXAnchor),
            stack.centerYAnchor.constraint(equalTo: overlayView.centerYAnchor),
            stack.leadingAnchor.constraint(greaterThanOrEqualTo: overlayView.leadingAnchor, constant: 28),
            stack.trailingAnchor.constraint(lessThanOrEqualTo: overlayView.trailingAnchor, constant: -28),
            warningLabel.leadingAnchor.constraint(equalTo: view.leadingAnchor, constant: 16),
            warningLabel.trailingAnchor.constraint(equalTo: view.trailingAnchor, constant: -16),
            warningLabel.topAnchor.constraint(equalTo: view.safeAreaLayoutGuide.topAnchor, constant: 196),
        ])
    }

    private func overlayButton(title: String, action: Selector) -> UIButton {
        var config = UIButton.Configuration.filled()
        config.title = title
        config.baseBackgroundColor = UIColor.white.withAlphaComponent(0.22)
        config.baseForegroundColor = .white
        config.cornerStyle = .capsule
        config.contentInsets = NSDirectionalEdgeInsets(top: 10, leading: 28, bottom: 10, trailing: 28)
        let button = UIButton(configuration: config)
        button.addTarget(self, action: action, for: .touchUpInside)
        return button
    }

    private func showOverlay(coverURL: URL?) {
        if let coverURL, let data = try? Data(contentsOf: coverURL) {
            coverImageView.image = UIImage(data: data)
        }
        if progressLabel.text == nil { progressLabel.text = "正在打开画布…" }
        overlayView.isHidden = false
        view.bringSubviewToFront(overlayView)
        elapsedTimer?.invalidate()
        elapsedTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            guard let self else { return }
            let seconds = max(0, Int(Date().timeIntervalSince(self.loader.startedAt)))
            self.elapsedLabel.text = "已等 \(seconds) 秒"
        }
    }

    private func hideOverlay() {
        overlayView.isHidden = true
        elapsedTimer?.invalidate()
        elapsedTimer = nil
    }

    @objc private func shareLog() {
        guard let logURL = PreviewLog.fileURL,
              FileManager.default.fileExists(atPath: logURL.path) else { return }
        let tempDir = FileManager.default.temporaryDirectory
            .appendingPathComponent("PreviewLogShare-\(UUID().uuidString)")
        let tempURL = tempDir.appendingPathComponent("查看器日志.txt")
        do {
            try FileManager.default.createDirectory(at: tempDir, withIntermediateDirectories: true)
            try FileManager.default.copyItem(at: logURL, to: tempURL)
        } catch {
            return
        }
        present(UIActivityViewController(activityItems: [tempURL], applicationActivities: nil),
                animated: true)
    }

    @objc func close() {
        PreviewLog.write("用户关闭预览")
        loader.cancel()
        canvasHost.teardown()
        hideOverlay()
        dismiss(animated: true) { [weak self] in
            self?.onDismissed?()
        }
    }
}

enum NativePreviewPresenter {
    private static weak var currentController: NativePreviewViewController?
    /// 占锁标记：present 入口同步置位，自动开和手动点共用同一把锁，
    /// 二次触发直接回绝，不排队二次打开。
    private static var presenting = false
    private static let lock = NSLock()

    /// 打开原生预览。reply(true) 表示预览界面已打开（包有问题会在界面里
    /// 显示中文提示 + 静态封面）；reply(false) 表示没打开（已有预览在开，
    /// 或找不到能呈现的窗口）。
    static func present(
        projectId: String,
        name: String,
        clockSettings: NativeClockSettings = NativeClockSettings(),
        reply: @escaping (Bool, String) -> Void
    ) {
        lock.lock()
        if presenting {
            lock.unlock()
            reply(false, "原生预览已经打开了")
            return
        }
        presenting = true
        lock.unlock()
        DispatchQueue.main.async {
            guard currentController == nil else {
                lock.lock()
                presenting = false
                lock.unlock()
                reply(false, "原生预览已经打开了")
                return
            }
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
                var top = scene.windows.first(where: { $0.isKeyWindow })?
                    .rootViewController
            else {
                lock.lock()
                presenting = false
                lock.unlock()
                reply(false, "找不到能打开预览的窗口")
                return
            }
            while let presented = top.presentedViewController {
                top = presented
            }
            let controller = NativePreviewViewController(
                projectId: projectId, name: name, clockSettings: clockSettings
            )
            controller.onDismissed = {
                lock.lock()
                presenting = false
                lock.unlock()
                currentController = nil
            }
            currentController = controller
            top.present(controller, animated: true) {
                controller.presentationFinished()
                reply(true, "已打开原生预览")
            }
        }
    }
}
