import Foundation

struct Batch {
    let pages: [Int]
    let folder: URL
    let options: Adjustments
    let painter: Painter
    var limit = 1
    var saved = 0
    var failed = 0
    var next = 0
    var failure = ""

    struct Running: Identifiable {
        let id = UUID()
        let page: Int
        let start = Date()
        var stage = PaintStage.loading
    }
    var running = [Running]()

    static func selection(_ input:String, all:Bool, count:Int) throws -> [Int] {
        let invalid = DeskError("请按阅读图序号输入 1 至 \(count) 的整数或升序范围，例如 1,3,5-8。")
        guard count > 0 else { throw invalid }
        if all { return Array(1...count) }
        guard input.utf8.count <= 16000 else { throw invalid }
        var pages = Set<Int>()
        for item in input.replacingOccurrences(of:"，",with:",").components(separatedBy:",") {
            let bounds = try item.components(separatedBy:"-").map { text -> Int in
                let s = text.trimmingCharacters(in:.whitespaces)
                guard s.allSatisfy(\.isNumber), let n = Int(s), (1...count).contains(n) else { throw invalid }
                return n
            }
            guard bounds.count <= 2, let first = bounds.first, let last = bounds.last, first <= last else { throw invalid }
            pages.formUnion(first...last)
        }
        return pages.sorted()
    }

    func destination(_ page:Int) -> URL {
        folder.appendingPathComponent(String(format:"%04d.png",page))
    }

    func validate() throws {
        let fm = FileManager.default
        guard fm.isWritableFile(atPath:folder.path) else { throw DeskError("无法写入所选文件夹。") }
        let names = Set(try fm.contentsOfDirectory(atPath:folder.path).map { $0.lowercased() })
        if let conflict = pages.first(where:{ names.contains(destination($0).lastPathComponent) }) {
            throw DeskError("\(destination(conflict).lastPathComponent) 已存在。请选择其他文件夹或排除已完成页。")
        }
    }

    func save(_ bytes:Data, page:Int, stop:PaintStop) throws {
        let temp = folder.appendingPathComponent(".zhuomo-\(UUID().uuidString).tmp")
        try stop.check()
        try bytes.write(to:temp,options:.withoutOverwriting)
        defer { if FileManager.default.fileExists(atPath:temp.path) { try? FileManager.default.removeItem(at:temp) } }
        try stop.check()
        // Publish only complete PNGs and never replace a file created since confirmation.
        guard renamex_np(temp.path,destination(page).path,UInt32(RENAME_EXCL)) == 0 else {
            if [EAGAIN,EBUSY,EINTR].contains(errno) { throw TemporaryFailure(operation:"本地 PNG 保存") }
            throw DeskError("无法安全保存第 \(page) 幅：\(String(cString:strerror(errno)))。未覆盖已有图片。")
        }
    }

    func process(_ page:Int,book:Book,stop:PaintStop,usage:(PaintUsage)->Void,
                 report:@escaping (PaintStage)->Void) throws -> ComicPage {
        try stop.check()
        guard !FileManager.default.fileExists(atPath:destination(page).path) else {
            throw DeskError("输出文件已存在，未提交本页。")
        }
        let source = try Imaging.decode(book.page(page-1))
        let data = try painter.paint(source,page:page,stop:stop,usage:usage,report:report)
        try stop.check()
        let image = try Imaging.decode(data)
        try stop.check()
        report(.enhancing)
        let result = try Imaging.render(source,color:image,settings:options)
        try stop.check()
        let png = try Imaging.png(result)
        try retryTransient(stop,page:page,report) {
            report(.saving)
            try localOperation("本地 PNG 保存") { try save(png,page:page,stop:stop) }
        }
        do {
            return try retryTransient(stop,page:page,finishCommitted:true,report) {
                try localOperation("自动保存") {
                    try ColorLibrary(book).store(png,raw:data,ext:"png",page:page,rotation:0,settings:options,stop:nil)
                }
            }
        } catch {
            throw LibraryWriteError(message:"已导出 \(destination(page).lastPathComponent)，但自动保存失败：\(error.localizedDescription) 请从输出目录导入彩稿，不要重复上色。")
        }
    }
}
