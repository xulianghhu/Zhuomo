import Foundation
import zlib

// Index the central directory once. Only inflate the current document or image, never extract paths.
private struct ComicZip {
    private struct Entry {
        let start:Int, packed:Int, size:Int, method:Int, crc:Int
    }
    private let data:Data
    private var entries = [String:Entry]()
    private static let invalid = DeskError("EPUB 压缩包损坏或不支持（仅支持普通 ZIP 的存储与 Deflate）。")

    init(_ bytes:Data) throws {
        data = bytes
        func short(_ n:Int) -> Int { Int(bytes[n]) | Int(bytes[n+1]) << 8 }
        func long(_ n:Int) -> Int { short(n) | short(n+2) << 16 }
        guard bytes.count >= 22,
              let end = stride(from:bytes.count-22,through:max(0,bytes.count-65557),by:-1).first(where:{
                  long($0) == 0x06054b50 && $0+22+short($0+20) == bytes.count
              }), long(end+4) == 0, short(end+10) <= 16000 else { throw Self.invalid }
        var cursor = long(end+16)
        guard cursor+long(end+12) == end else { throw Self.invalid }
        for _ in 0..<short(end+10) {
            guard cursor+46 <= end, long(cursor) == 0x02014b50 else { throw Self.invalid }
            let length = short(cursor+28), offset = long(cursor+42)
            let next = cursor+46+length+short(cursor+30)+short(cursor+32)
            guard next <= end, length <= 2048, offset+30 <= end, long(offset) == 0x04034b50,
                  let name = String(data:bytes[cursor+46..<cursor+46+length],encoding:.utf8),
                  !name.hasPrefix("/"), !name.split(separator:"/").contains(".."), entries[name] == nil else { throw Self.invalid }
            guard (short(cursor+8) | short(offset+6)) & 1 == 0,
                  !["meta-inf/encryption.xml","meta-inf/rights.xml"].contains(name.lowercased()) else {
                throw DeskError("不支持加密、受保护或包含混淆资源的 EPUB。")
            }
            let start = offset+30+short(offset+26)+short(offset+28)
            let packed = long(cursor+20)
            guard start+packed <= long(end+16) else { throw Self.invalid }
            entries[name] = Entry(start:start,packed:packed,size:long(cursor+24),method:short(cursor+10),crc:long(cursor+16))
            cursor = next
        }
    }

    func read(_ name:String,limit:Int) throws -> Data {
        guard let e = entries[name] else { throw DeskError("EPUB 缺少引用的资源：\(name.prefix(100))") }
        guard e.size > 0, e.size <= limit, e.packed <= limit+65536 else { throw DeskError("EPUB 资源为空或超出大小限制。") }
        var result:Data
        switch e.method {
        case 0:
            guard e.packed == e.size else { throw Self.invalid }
            result = data.subdata(in:e.start..<e.start+e.size)
        case 8:
            result = Data(count:e.size)
            var stream = z_stream()
            guard inflateInit2_(&stream,-MAX_WBITS,ZLIB_VERSION,Int32(MemoryLayout<z_stream>.size)) == Z_OK else { throw Self.invalid }
            defer { inflateEnd(&stream) }
            try data.withUnsafeBytes { source in
                try result.withUnsafeMutableBytes { target in
                    stream.next_in = UnsafeMutablePointer(mutating:source.bindMemory(to:Bytef.self).baseAddress!.advanced(by:e.start))
                    stream.avail_in = uInt(e.packed)
                    stream.next_out = target.bindMemory(to:Bytef.self).baseAddress
                    stream.avail_out = uInt(e.size)
                    guard inflate(&stream,Z_FINISH) == Z_STREAM_END, stream.total_out == e.size else { throw Self.invalid }
                }
            }
        default: throw Self.invalid
        }
        let sum = result.withUnsafeBytes { crc32(0,$0.bindMemory(to:Bytef.self).baseAddress,uInt(e.size)) }
        guard sum == e.crc else { throw Self.invalid }
        return result
    }
}

struct ComicEPUB {
    private let zip:ComicZip
    let pages:[String]
    func image(_ i:Int) throws -> Data { try zip.read(pages[i],limit:48 << 20) }

    init(_ data:Data) throws {
        let archive = try ComicZip(data)
        zip = archive
        var budget = 32 << 20
        let invalid = DeskError("EPUB 目录、阅读顺序或页面标记无效。")
        func document(_ name:String) throws -> XMLDocument {
            let bytes = try archive.read(name,limit:min(4 << 20,budget))
            budget -= bytes.count
            guard let text = String(data:bytes,encoding:.utf8), !text.contains("<!ENTITY"), !text.contains("\0") else { throw invalid }
            do { return try XMLDocument(xmlString:text,options:[.nodeLoadExternalEntitiesNever]) }
            catch { throw invalid }
        }
        func resolve(_ reference:String,from path:String) throws -> String {
            var parts = path.split(separator:"/").dropLast().map(String.init)
            guard let ref = reference.components(separatedBy:CharacterSet(charactersIn:"?#")).first?.removingPercentEncoding,
                  !ref.isEmpty, !ref.hasPrefix("/"), !ref.contains(":"), !ref.contains("\\"),
                  ref.utf8.count <= 2048 else { throw DeskError("不支持外部或无效的 EPUB 资源地址。") }
            for part in ref.split(separator:"/") where part != "." {
                if part == ".." {
                    guard parts.popLast() != nil else { throw invalid }
                } else { parts.append(String(part)) }
            }
            return parts.joined(separator:"/")
        }
        let container = try document("META-INF/container.xml")
        guard let root = try container.nodes(forXPath:"//*[local-name()='rootfile']/@full-path").first?.stringValue else { throw invalid }
        let opf = try resolve(root,from:"")
        let package = try document(opf)
        var manifest = [String:String]()
        for case let item as XMLElement in try package.nodes(forXPath:"//*[local-name()='manifest']/*[local-name()='item']") {
            guard let id = item.attribute(forName:"id")?.stringValue, let ref = item.attribute(forName:"href")?.stringValue,
                  manifest[id] == nil else { throw invalid }
            manifest[id] = ref
        }
        let spine = try package.nodes(forXPath:"//*[local-name()='spine']/*[local-name()='itemref']")
        guard (1...4000).contains(spine.count) else { throw invalid }
        var sequence = [String]()
        let raster = ["jpg","jpeg","png","webp","gif","avif","heic"]
        for case let item as XMLElement in spine {
            guard let id = item.attribute(forName:"idref")?.stringValue, let ref = manifest[id] else { throw invalid }
            let path = try resolve(ref,from:opf)
            if raster.contains((path as NSString).pathExtension.lowercased()) {
                sequence.append(path)
            } else {
                try autoreleasepool {
                    let doc = try document(path)
                    for case let node as XMLElement in try doc.nodes(forXPath:"//*[local-name()='img' or local-name()='image']") {
                        guard let link = node.attributes?.first(where:{ ["src","href"].contains($0.localName ?? "") })?.stringValue else { throw invalid }
                        let name = try resolve(link,from:path)
                        guard raster.contains((name as NSString).pathExtension.lowercased()) else { throw DeskError("EPUB 含不支持的图像格式。") }
                        sequence.append(name)
                        guard sequence.count <= 2000 else { throw DeskError("EPUB 最多支持 2000 幅。") }
                    }
                }
            }
            guard sequence.count <= 2000 else { throw DeskError("EPUB 最多支持 2000 幅。") }
        }
        guard !sequence.isEmpty else { throw DeskError("未找到图像页。仅支持漫画 EPUB，不排版纯文字。") }
        pages = sequence
    }
}
