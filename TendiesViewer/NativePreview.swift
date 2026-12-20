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
        isCancelled: () -> Bool,
        progress: (String) -> Void
    ) throws -> PreparedPreview {
        let fm = FileManager.default
        guard let projectDir = projectDirectory(projectId: projectId) else {
            throw NativePreviewError.missingOriginal
        }
        let coverCandidate = projectDir.appendingPathComponent("thumb.jpg")
        let coverURL = fm.fileExists(atPath: coverCandidate.path) ? coverCandidate : nil
        let originalURL = projectDir.appendingPathComponent("original.tendies")
        guard fm.fileExists(atPath: originalURL.path) else {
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

        if fm.fileExists(atPath: markerURL.path),
           let descriptor = TendiesRuntimeResolver.resolveDescriptors(
               in: cacheDir, fallbackTitle: name
           ).first {
            progress("正在打开预览…")
            return PreparedPreview(descriptor: descriptor, coverURL: coverURL)
        }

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
            let sealedData = try Data(contentsOf: originalURL)
            let plainData = try SealedPackage.decrypt(sealedData)
            try plainData.write(to: tempZipURL, options: .atomic)
            zipURL = tempZipURL
        } else {
            zipURL = originalURL
        }
        if isCancelled() {
            throw NativePreviewError.cancelled
        }

        progress("正在解压壁纸包…")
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
        guard TendiesRuntimeResolver.resolveDescriptors(
            in: tempDir, fallbackTitle: name
        ).first != nil else {
            throw NativePreviewError.noCanvasFound
        }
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
    var weight: Double = 700
    var opacity: Double = 1
    var stretch: Double = 1
    var styleId: String = "rounded"
    var solid: Bool = false
    var yOffset: Double = 0

    static func from(dict: [String: Any]?) -> NativeClockSettings {
        var out = NativeClockSettings()
        guard let dict else { return out }
        if let v = dict["color"] as? String, !v.isEmpty { out.colorHex = v }
        if let v = (dict["weight"] as? NSNumber)?.doubleValue { out.weight = min(max(v, 100), 900) }
        if let v = (dict["opacity"] as? NSNumber)?.doubleValue { out.opacity = min(max(v, 0.3), 1) }
        if let v = (dict["stretch"] as? NSNumber)?.doubleValue { out.stretch = min(max(v, 0.7), 3.2) }
        if let v = dict["style"] as? String, !v.isEmpty { out.styleId = v }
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
        case "default", "heavy", "condensed": return .default
        default: return .rounded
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

// MARK: - 系统原生液态玻璃时钟（iOS 26+）
//
// 哥哥 2026-12-21 定：时钟用苹果系统原生液态玻璃，不用网页/CSS 模拟。
// 做法：日期和时间文字本身套系统 glassEffect（.clear 清透档），
// 玻璃的折射、高光、明暗自适应全由系统算，套在原生预览画面上。
// 设置共存：颜色做玻璃色调 + 字色，粗细/字体照设置，透明度走整体
// 不透明度，拉长只竖向拉时间数字（日期固定，照系统），上下位置照设置；
// 实线模式不套玻璃、纯色字。iOS 26 以下没有系统玻璃，调用方保留
// 原烘焙时钟兜底（见 readyView 的 showClock 开关）。
// 取舍：玻璃时钟是视图层，盖在整张画面上，深景人物层不再压住时钟；
// 换来的是真系统玻璃质感。深景压时钟在网页预览里仍保留。

struct NativeGlassClockView: View {
    var settings: NativeClockSettings
    /// 时钟整体显隐程度 0...1（锁屏 1、息屏 0.58、解锁 0，跟手插值由调用方算）
    var visibility: CGFloat
    /// 预览框宽（pt），字号按 390 基准缩放，iPad 横屏不粗糙放大
    var frameWidth: CGFloat

    @State private var now = Date()
    private let minuteTimer = Timer.publish(every: 5, on: .main, in: .common).autoconnect()

    private var scale: CGFloat { min(max(frameWidth / 390, 0.72), 1.35) }

    var body: some View {
        VStack(spacing: 2 * scale) {
            glassText(
                NativePreviewClockText.dateString(now: now),
                size: 17 * scale,
                weight: .semibold
            )
            glassText(
                NativePreviewClockText.timeString(now: now),
                size: 104 * scale,
                weight: settings.fontWeight
            )
            // 拉长只拉时间数字：竖向缩放、顶不动，日期固定（照系统）
            .scaleEffect(x: 1, y: settings.stretch, anchor: .top)
            .frame(height: 112 * scale * settings.stretch, alignment: .top)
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
    private func glassText(_ text: String, size: CGFloat, weight: Font.Weight) -> some View {
        let label = Text(text)
            .font(.system(size: size, weight: weight, design: settings.fontDesign))
            .tracking(size > 40 ? -size * 0.02 : 0.3)
            .lineLimit(1)
            .fixedSize()
        if settings.solid {
            label
                .foregroundStyle(settings.color)
                .shadow(color: .black.opacity(0.3), radius: size * 0.06, y: size * 0.02)
        } else if #available(iOS 26.0, *) {
            // 系统原生液态玻璃：清透档 + 用户颜色做色调。
            // 字色压低不透明度让玻璃折射透出来，边缘高光由系统给。
            label
                .foregroundStyle(settings.color.opacity(0.92))
                .padding(.horizontal, size * 0.16)
                .padding(.vertical, size * 0.05)
                .glassEffect(
                    .clear.tint(settings.color.opacity(0.18)),
                    in: RoundedRectangle(cornerRadius: size * 0.32, style: .continuous)
                )
        } else {
            label
                .foregroundStyle(settings.color)
                .shadow(color: .black.opacity(0.3), radius: size * 0.06, y: size * 0.02)
        }
    }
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
    var onClose: () -> Void

    @StateObject private var loader = NativePreviewLoader()
    @State private var stage: LockScreenStage = .locked
    @State private var sessionToken = UUID()
    @State private var dragY: CGFloat = 0
    @State private var warnings: [String] = []
    @State private var canvasLoading = false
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

    private var phase: NativePreviewLoader.Phase { loader.phase }

    /// 陀螺仪开不开：包声明要设备运动、或探测到视差组、或分层包
    /// （分层包走假视差倾斜），三者任一就开。
    private func gyroEnabled(for descriptor: ResolvedCAPackageDescriptor) -> Bool {
        descriptor.wantsDeviceMotion || parallaxDetected || descriptor.defaultVariant.isLayered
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

    /// 玻璃时钟显隐：锁屏 1、息屏 0.58、解锁 0，按跟手进度插值。
    private var clockVisibility: CGFloat {
        let locked = amount(for: .locked)
        let sleep = amount(for: .sleep)
        return locked + sleep * 0.58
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
                Color.black
                switch phase {
                case .loading(let message):
                    loadingView(message: message)
                case .ready(let prepared):
                    readyView(prepared: prepared, geometry: geometry)
                case .failed(let message, let coverURL):
                    failedView(message: message, coverURL: coverURL)
                }
                if let toast {
                    VStack {
                        Spacer()
                        Text(toast)
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 14)
                            .padding(.vertical, 9)
                            .background(Color.black.opacity(0.72), in: Capsule())
                            .padding(.bottom, max(geometry.safeAreaInsets.bottom, 14) + 128)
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
                        .padding(.top, max(geometry.safeAreaInsets.top, 12) + 6)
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
                    .accessibilityLabel("分享原包")
                    Button(action: onClose) {
                        Image(systemName: "xmark")
                            .font(.system(size: 15, weight: .bold))
                            .foregroundStyle(.white)
                            .frame(width: 44, height: 44)
                            .background(.ultraThinMaterial, in: Circle())
                    }
                    .accessibilityLabel("关闭预览")
                }
                .padding(.trailing, 16)
                .padding(.top, max(geometry.safeAreaInsets.top, 12) + 6)
            }
        }
        .ignoresSafeArea(.all, edges: .all)
        .dynamicTypeSize(.small ... .large)
        .onAppear {
            shareAvailable = originalPackageURL() != nil
            loader.start(projectId: projectId, name: name)
        }
        .onDisappear {
            MotionTiltManager.shared.stopSession(token: sessionToken)
            loader.cancel()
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
        .onChange(of: gestureActive) { active in
            // 手势被系统取消时 onEnded 可能不来，靠 GestureState 复位兜底，
            // 防 dragY/进度残留把画面卡在半路。
            if !active && dragInProgress && !dragEndHandled {
                cancelDrag()
            }
        }
    }

    private func loadingView(message: String) -> some View {
        VStack(spacing: 14) {
            ProgressView()
                .tint(.white)
                .scaleEffect(1.3)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.85))
        }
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
                Button("关闭", action: onClose)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 28)
                    .padding(.vertical, 11)
                    .background(.ultraThinMaterial, in: Capsule())
            }
            .padding(24)
            .background(Color.black.opacity(0.55), in: RoundedRectangle(cornerRadius: 20))
            .padding(.horizontal, 28)
        }
    }

    private func readyView(prepared: PreparedPreview, geometry: GeometryProxy) -> some View {
        ZStack {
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
                        loader.markFailed(message: message, coverURL: prepared.coverURL)
                    }
                },
                onLoadWarnings: { newWarnings in
                    warnings = newWarnings
                },
                onCanvasLoading: { loading in
                    canvasLoading = loading
                },
                onScrubDetected: { detected in
                    scrubDetected = detected
                }
            )
            .offset(y: dragY * (scrubDetected ? 0.12 : 0.32))
            .scaleEffect(1 - min(abs(dragY), 220) / 220 * 0.02)

            // 系统原生液态玻璃时钟（iOS 26+）：盖在画面上、Dock 壳之下。
            // 显隐跟手：锁屏全显、息屏压到 0.58、解锁淡出，和烘焙时钟一致。
            if Self.systemGlassAvailable {
                VStack(spacing: 0) {
                    NativeGlassClockView(
                        settings: clockSettings,
                        visibility: clockVisibility,
                        frameWidth: geometry.size.width
                    )
                    .padding(.top, max(geometry.safeAreaInsets.top, 12)
                        + min(geometry.size.height, geometry.size.width) * 0.085)
                    Spacer()
                }
                .allowsHitTesting(false)
            }

            // 息屏变暗按跟手进度插值：拖向息屏渐暗、拖回渐亮。
            Color.black
                .opacity(0.25 * sleepAmount)
                .allowsHitTesting(false)

            if canvasLoading {
                loadingView(message: "正在打开画布…")
            }

            VStack {
                Spacer()
                ZStack(alignment: .bottom) {
                    if unlockAmount < 0.99 {
                        hintView
                            .opacity(1 - unlockAmount)
                            .padding(.bottom, 26)
                    }
                    if unlockAmount > 0.01 {
                        dockView
                            .opacity(unlockAmount)
                            .offset(y: (1 - unlockAmount) * 72)
                    }
                }
                .padding(.bottom, max(geometry.safeAreaInsets.bottom, 14) + 10)
                Capsule()
                    .fill(Color.white.opacity(stage == .sleep && scrubProgress < 0 ? 0.35 : 0.75))
                    .frame(width: 134, height: 5)
                    .padding(.bottom, max(geometry.safeAreaInsets.bottom, 8))
            }
            .allowsHitTesting(false)
        }
        .overlay(alignment: .top) {
            if !warnings.isEmpty {
                warningBar
                    .padding(.top, max(geometry.safeAreaInsets.top, 12) + 62)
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

    private var dockView: some View {
        HStack(spacing: 22) {
            dockIcon(symbol: "phone.fill", color: .green)
            dockIcon(symbol: "safari.fill", color: .blue)
            dockIcon(symbol: "message.fill", color: .green)
            dockIcon(symbol: "music.note", color: .pink)
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 30))
    }

    private func dockIcon(symbol: String, color: Color) -> some View {
        Image(systemName: symbol)
            .font(.system(size: 26, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 58, height: 58)
            .background(color.gradient, in: RoundedRectangle(cornerRadius: 15))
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
        let v = abs(velocity)
        guard v > 500 else { return 1.0 }
        return min(2.4, 1.0 + Double(v - 500) / 900.0)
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
            let up = dragBaseStage != .unlock && target != .sleep
            let distance = up ? -translation.height : translation.height
            let directionalVelocity = up ? -dragVelocity : dragVelocity
            scrubFrom = dragBaseStage
            scrubTo = target
            scrubProgress = max(0, min(1, distance / 170))
            if !committedEarly,
               distance >= 22 || (distance >= 12 && directionalVelocity >= 650) {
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
                case .locked: stage = .sleep
                case .sleep: stage = .locked
                case .unlock: break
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
                || scrubProgress >= 0.45
                || (distance >= 14 && directionalVelocity >= 550)
            transitionSpeed = shouldCommit
                ? speedForVelocity(directionalVelocity)
                : 1.0
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                stage = shouldCommit ? target : dragBaseStage
                dragY = 0
                scrubProgress = -1
            }
        } else {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.86)) {
                dragY = 0
                scrubProgress = -1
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

    @Published private(set) var phase: Phase = .loading("正在准备预览…")
    private var task: Task<Void, Never>?

    func start(projectId: String, name: String) {
        guard task == nil else { return }
        task = Task.detached(priority: .userInitiated) { [weak self] in
            do {
                let prepared = try PreviewPreparer.prepare(
                    projectId: projectId,
                    name: name,
                    isCancelled: { Task.isCancelled }
                ) { message in
                    DispatchQueue.main.async { [weak self] in
                        guard let self else { return }
                        if case .loading = self.phase {
                            self.phase = .loading(message)
                        }
                    }
                }
                await MainActor.run { [weak self] in
                    self?.phase = .ready(prepared)
                }
            } catch NativePreviewError.cancelled {
                // 用户关了预览，什么都不用做。
            } catch {
                // 只显示咱们自己的中文错误，系统英文错误不往界面上漏。
                let message = (error as? NativePreviewError)?.errorDescription
                    ?? "预览打开失败，包可能已损坏，重新导入一次试试。"
                let coverCandidate = PreviewPreparer
                    .projectDirectory(projectId: projectId)?
                    .appendingPathComponent("thumb.jpg")
                let coverURL = coverCandidate.flatMap {
                    FileManager.default.fileExists(atPath: $0.path) ? $0 : nil
                }
                await MainActor.run { [weak self] in
                    self?.phase = .failed(message, coverURL)
                }
            }
        }
    }

    func markFailed(message: String, coverURL: URL?) {
        phase = .failed(message, coverURL)
    }

    func cancel() {
        task?.cancel()
        task = nil
    }
}

// MARK: - 全屏呈现（盖在网页上，关闭后网页状态不丢）

enum NativePreviewPresenter {
    private static weak var currentController: UIViewController?

    /// 打开原生预览。reply(true) 表示预览界面已打开（包有问题会在界面里
    /// 显示中文提示 + 静态封面）；reply(false) 表示没打开（已有预览在开，
    /// 或找不到能呈现的窗口）。
    static func present(
        projectId: String,
        name: String,
        clockSettings: NativeClockSettings = NativeClockSettings(),
        reply: @escaping (Bool, String) -> Void
    ) {
        DispatchQueue.main.async {
            guard currentController == nil else {
                reply(false, "原生预览已经打开了")
                return
            }
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState == .foregroundActive }),
                var top = scene.windows.first(where: { $0.isKeyWindow })?
                    .rootViewController
            else {
                reply(false, "找不到能打开预览的窗口")
                return
            }
            while let presented = top.presentedViewController {
                top = presented
            }
            var hosting: UIHostingController<NativePreviewView>?
            let preview = NativePreviewView(projectId: projectId, name: name, clockSettings: clockSettings) {
                hosting?.dismiss(animated: true) {
                    currentController = nil
                }
            }
            let controller = UIHostingController(rootView: preview)
            hosting = controller
            controller.modalPresentationStyle = .fullScreen
            controller.view.backgroundColor = .black
            currentController = controller
            top.present(controller, animated: true) {
                reply(true, "已打开原生预览")
            }
        }
    }
}
