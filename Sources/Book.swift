import Foundation
import CoreGraphics
import CryptoKit

struct DeskError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct Book {
    let url: URL
    let identity:String
    private let read: (Int,Bool) throws -> Data
    let count: Int
    var title: String {
        let name = url.lastPathComponent
        if name.count > 37, name.dropFirst(36).first == "-", UUID(uuidString:String(name.prefix(36))) != nil {
            return String(name.dropFirst(37))
        }
        return name
    }
    func page(_ i: Int, thumb:Bool = false) throws -> Data {
        guard (0..<count).contains(i) else { throw DeskError("页码超出书籍范围。") }
        return try read(i,thumb)
    }

    init(_ url: URL) throws {
        self.url = url
        let info = try url.resourceValues(forKeys: [.fileSizeKey, .isRegularFileKey])
        let ext = url.pathExtension.lowercased()
        guard info.isRegularFile == true, let size = info.fileSize, size > 0,
              size <= (ext == "epub" ? Int(UInt32.max) : 300 << 20) else {
            throw DeskError("请选择非空文件，EPUB 小于 4 GiB，其他文件不超过 300 MB。")
        }
        let data = try Data(contentsOf: url, options: ext == "epub" ? .alwaysMapped : .mappedIfSafe)
        var hash = SHA256()
        hash.update(data:Data(url.resolvingSymlinksInPath().path.precomposedStringWithCanonicalMapping.utf8))
        hash.update(data:Data([0]))
        hash.update(data:data)
        identity = hash.finalize().map { String(format:"%02x",$0) }.joined()
        if ext == "pdf" || data.starts(with:"%PDF-".utf8) {
            guard let provider = CGDataProvider(data:data as CFData), let pdf = CGPDFDocument(provider) else {
                throw DeskError("无法打开 PDF，请检查文件是否完整。")
            }
            guard !pdf.isEncrypted, pdf.allowsCopying, pdf.allowsPrinting else { throw DeskError("不支持加密或权限受限的 PDF。") }
            guard (1...2000).contains(pdf.numberOfPages) else { throw DeskError("PDF 需包含 1 至 2000 页。") }
            count = pdf.numberOfPages
            let lock = NSLock()
            read = { i,thumb in
                try lock.withLock {
                    guard let page = pdf.page(at:i+1) else { throw DeskError("无法读取 PDF 第 \(i+1) 页。") }
                    let box = page.getBoxRect(.cropBox)
                    let side = max(box.width,box.height)
                    guard side.isFinite, side > 0, min(box.width,box.height) >= side/100 else { throw DeskError("PDF 页面尺寸异常。") }
                    let factor = (thumb ? 180.0 : 2048.0)/side
                    let rotated = page.rotationAngle % 180 != 0
                    let w = Int(((rotated ? box.height : box.width)*factor).rounded())
                    let h = Int(((rotated ? box.width : box.height)*factor).rounded())
                    guard let context = CGContext(data:nil,width:w,height:h,bitsPerComponent:8,bytesPerRow:0,
                        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.noneSkipLast.rawValue) else { throw DeskError("无法创建 PDF 画布。") }
                    let rect = CGRect(x:0,y:0,width:w,height:h)
                    context.setFillColor(gray:1,alpha:1); context.fill(rect)
                    // Quartz may center a smaller page without enlarging it. Scale its native box explicitly.
                    let native = CGRect(x:0,y:0,width:rotated ? box.height : box.width,height:rotated ? box.width : box.height)
                    context.scaleBy(x:rect.width/native.width,y:rect.height/native.height)
                    context.concatenate(page.getDrawingTransform(.cropBox,rect:native,rotate:0,preserveAspectRatio:true))
                    context.drawPDFPage(page)
                    guard let image = context.makeImage() else { throw DeskError("无法渲染 PDF。") }
                    return try Imaging.png(image)
                }
            }
            return
        }
        if ext == "epub" {
            let epub = try ComicEPUB(data)
            count = epub.pages.count
            read = { i,_ in try epub.image(i) }
            return
        }
        let ranges:[Range<Int>]
        if url.pathExtension.lowercased() == "mobi" || (data.count >= 68 && data[60..<68].elementsEqual("BOOKMOBI".utf8)) {
            ranges = try Self.indices(data)
        } else {
            ranges = [0..<data.count]
        }
        count = ranges.count
        read = { i,_ in data.subdata(in:ranges[i]) }
    }

    private static func indices(_ d: Data) throws -> [Range<Int>] {
        func u16(_ i: Int) -> Int { Int(d[i]) << 8 | Int(d[i+1]) }
        func u32(_ i: Int) -> Int { u16(i) << 16 | u16(i+2) }
        let invalid = DeskError("MOBI 记录或图像索引损坏。")
        guard d.count >= 86, d[60..<68].elementsEqual("BOOKMOBI".utf8) else { throw invalid }
        let n = u16(76)
        guard n >= 2, 78 + n*8 <= d.count else { throw invalid }
        let offsets = (0..<n).map { u32(78+$0*8) } + [d.count]
        let h = offsets[0]
        guard h >= 78+n*8, zip(offsets, offsets.dropFirst()).allSatisfy({ $0 <= $1 }),
              offsets[1]-h >= 112, d[h+16..<h+20].elementsEqual("MOBI".utf8) else { throw invalid }
        guard u16(h+12) == 0 else { throw DeskError("此书受 DRM 保护，无法打开。") }
        let compression = u16(h), texts = u16(h+8), first = u32(h+108)
        guard [1,2].contains(compression), u32(h+36) < 8 else {
            throw DeskError("仅支持未压缩或 PalmDOC 压缩的传统 MOBI 图片书，不支持纯 KF8 或 HUFF。")
        }
        guard texts < n, texts <= 4096, first > texts, first < n else { throw invalid }
        let flags = u32(h+20) >= 228 && offsets[1]-h >= 244 ? u16(h+242) : 0
        var html = Data()
        for i in 1..<(texts+1) {
            guard offsets[i+1]-offsets[i] <= 65536 else { throw invalid }
            let record = Array(d[offsets[i]..<offsets[i+1]])
            html.append(contentsOf: try unpack(record, flags, compression == 2))
            guard html.count <= 16 << 20 else { throw invalid }
        }
        // Read only image references in document order; never execute book HTML.
        let text = String(decoding: html, as: UTF8.self) as NSString
        let pattern = try NSRegularExpression(pattern: #"<img\b[^>]*?\brecindex\s*=\s*["']?(\d+)"#, options: .caseInsensitive)
        var pages = [Range<Int>]()
        var failed = false
        pattern.enumerateMatches(in: text as String, range: NSRange(location: 0, length: text.length)) { match, _, stop in
            guard pages.count < 2000, let m = match, let index = Int(text.substring(with: m.range(at: 1))),
                  index > 0, index <= n-first else { failed = true; stop.pointee = true; return }
            let i = first+index-1
            let range = offsets[i]..<offsets[i+1]
            guard range.count >= 4, range.count <= 48 << 20,
                  u16(range.lowerBound) == 0xffd8 || u32(range.lowerBound) == 0x89504e47 else {
                failed = true; stop.pointee = true; return
            }
            pages.append(range)
        }
        guard !failed, !pages.isEmpty else { throw DeskError("未找到可读取的 MOBI 图片序列（仅支持 JPEG / PNG，最多 2000 幅）。") }
        return pages
    }

    private static func unpack(_ b: [UInt8], _ flags: Int, _ compressed: Bool) throws -> [UInt8] {
        let error = DeskError("PalmDOC 压缩数据异常。")
        var end = b.count, mask = flags >> 1
        while mask > 0 {
            if mask & 1 != 0 {
                var size = 0
                for i in 0..<min(end,4) {
                    let value = Int(b[end-1-i])
                    size |= (value & 127) << (7*i)
                    if value >= 128 { break }
                }
                guard size > 0, size <= end else { throw error }
                end -= size
            }
            mask >>= 1
        }
        if flags & 1 != 0 {
            guard end > 0 else { throw error }
            end -= Int(b[end-1] & 3) + 1
        }
        guard end >= 0 else { throw error }
        if !compressed { return Array(b.prefix(end)) }
        var out = [UInt8](), i = 0
        while i < end {
            let c = b[i]; i += 1
            switch c {
            case 1...8:
                let j = i+Int(c)
                guard j <= end else { throw error }
                out.append(contentsOf: b[i..<j]); i = j
            case 0,9...127: out.append(c)
            case 192...255: out += [32,c ^ 128]
            default:
                guard i < end else { throw error }
                let v = Int(c) << 8 | Int(b[i]); i += 1
                let distance = (v >> 3) & 2047
                guard distance > 0, distance <= out.count else { throw error }
                for _ in 0..<((v & 7)+3) { out.append(out[out.count-distance]) }
            }
            guard out.count <= 65536 else { throw error }
        }
        return out
    }
}
