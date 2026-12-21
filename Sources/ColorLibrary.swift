import Foundation
import CoreGraphics
import CryptoKit

struct LibraryWriteError:LocalizedError {
    let message:String
    var errorDescription:String? { message }
}

struct ColorLibrary {
    private struct Record:Codable {
        let source:String
        let page:Int
        let revision:UUID
        let finished:Data
        let raw:Data
        let ext:String
        let rotation:Int
        let settings:Adjustments
    }
    struct Preview {
        let source:CGImage
        let raw:Data
        let ext:String
        let color:CGImage
        let result:CGImage
        let before:CGImage
        let settings:Adjustments
        let rotation:Int
    }
    let folder:URL
    private let identity:String
    private let count:Int
    private let fm = FileManager.default
    init(_ book:Book) {
        #if UI_TEST
        let root = URL(fileURLWithPath:CommandLine.arguments.last!).appendingPathComponent("Pictures")
        #else
        let root = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Pictures")
        #endif
        identity = book.identity
        count = book.count
        let title = String(book.title.prefix(32).unicodeScalars.prefix(32))
        folder = root.appendingPathComponent("着墨").appendingPathComponent(title+"-"+identity.prefix(20))
    }
    private func index(_ page:Int) -> URL { folder.appendingPathComponent(String(format:".%04d.json",page)) }
    private func entry(_ record:Record) -> ComicPage {
        let name = String(format:"%04d-",record.page)+record.revision.uuidString+".png"
        return ComicPage(number:record.page,file:folder.appendingPathComponent(name),digest:record.finished)
    }
    private func rawFile(_ record:Record) -> URL { folder.appendingPathComponent("."+record.revision.uuidString+".raw") }
    private func record(_ page:Int) throws -> Record {
        let file = index(page)
        let info = try file.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey])
        guard info.isRegularFile == true, (info.fileSize ?? Int.max) < 16384 else { throw DeskError("彩稿索引无效。") }
        let r = try JSONDecoder().decode(Record.self,from:Data(contentsOf:file))
        guard r.source == identity, r.page == page, (0...3).contains(r.rotation),
              (1...3).contains(r.settings.scale), (0...100).contains(r.settings.noise),
              (0...100).contains(r.settings.sharp), r.ext.range(of:"^[a-zA-Z0-9]{1,12}$",options:.regularExpression) != nil
        else { throw DeskError("第 \(page) 幅彩稿索引与原书不匹配。") }
        return r
    }
    func entries() throws -> [Int:ComicPage] {
        var result = [Int:ComicPage]()
        guard fm.fileExists(atPath:folder.path) else { return result }
        let names = Set(try fm.contentsOfDirectory(atPath:folder.path))
        for i in 1...count where names.contains(index(i).lastPathComponent) {
            result[i] = entry(try record(i))
        }
        return result
    }
    func preview(_ page:Int,source:CGImage) throws -> Preview {
        let r = try record(page)
        let file = rawFile(r)
        guard (try file.resourceValues(forKeys:[.fileSizeKey]).fileSize ?? Int.max) <= 48 << 20 else { throw DeskError("原彩稿过大。") }
        let bytes = try Data(contentsOf:file)
        guard Data(SHA256.hash(data:bytes)) == r.raw else { throw DeskError("原彩稿已改变，无法自动恢复。") }
        var original = source
        let paint = try Imaging.decode(bytes)
        for _ in 0..<r.rotation { original = try Imaging.rotate(original) }
        let result = try Imaging.decode(entry(r).checkedData())
        let before = try Imaging.render(original,color:paint,settings:Adjustments(scale:r.settings.scale,detail:.off))
        return Preview(source:original,raw:bytes,ext:r.ext,color:paint,result:result,before:before,settings:r.settings,rotation:r.rotation)
    }
    func store(_ png:Data,raw:Data,ext:String,page:Int,rotation:Int,settings:Adjustments,stop:PaintStop?) throws -> ComicPage {
        guard png.count <= 48 << 20, raw.count <= 48 << 20 else { throw DeskError("彩稿超过 48 MB，无法自动保存。") }
        guard ext.range(of:"^[a-zA-Z0-9]{1,12}$",options:.regularExpression) != nil else { throw DeskError("请使用带有效扩展名的彩稿。") }
        let r = Record(source:identity,page:page,revision:UUID(),finished:Data(SHA256.hash(data:png)),
                       raw:Data(SHA256.hash(data:raw)),ext:ext,rotation:rotation,settings:settings)
        let item = entry(r)
        try fm.createDirectory(at:folder,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        let old = fm.fileExists(atPath:index(page).path) ? try record(page) : nil
        let metadata = try JSONEncoder().encode(r)
        try png.write(to:item.file,options:.withoutOverwriting)
        do {
            try raw.write(to:rawFile(r),options:.withoutOverwriting)
            // Commit only after both files exist. A failed or cancelled replacement leaves the previous revision live.
            let commit = { try metadata.write(to:index(page),options:.atomic) }
            if let stop { try stop.replyIfActive(commit) } else { try commit() }
        } catch {
            try? fm.removeItem(at:item.file)
            try? fm.removeItem(at:rawFile(r))
            throw error
        }
        if let old {
            do { try fm.removeItem(at:entry(old).file); try fm.removeItem(at:rawFile(old)) }
            catch { NSLog("旧彩稿未清理，已保留新版。") }
        }
        return item
    }
    func detach(_ page:Int) throws {
        let file = index(page)
        if fm.fileExists(atPath:file.path) { try fm.removeItem(at:file) }
    }
}
