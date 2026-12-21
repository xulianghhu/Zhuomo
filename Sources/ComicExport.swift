import Foundation
import ImageIO
import CryptoKit

struct ComicPage {
    let number:Int
    let file:URL
    let digest:Data?

    static func selected(_ files:[URL]) throws -> [ComicPage] {
        let ordered = files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard Set(ordered.map { $0.deletingLastPathComponent().standardizedFileURL }).count == 1 else {
            throw DeskError("请选择同一个文件夹内的彩稿，避免混入其他书页。")
        }
        return ordered.enumerated().map { ComicPage(number:$0.offset+1,file:$0.element,digest:nil) }
    }

    func checkedData() throws -> Data {
        let info = try file.resourceValues(forKeys:[.fileSizeKey,.isRegularFileKey])
        guard info.isRegularFile == true, let size = info.fileSize, size <= 48 << 20 else {
            throw DeskError("图片不存在或超过 48 MB。")
        }
        let bytes = try Data(contentsOf:file)
        if let digest, Data(SHA256.hash(data:bytes)) != digest { throw DeskError("彩稿已被替换，请重新选择图片。") }
        return bytes
    }
    func image() throws -> (Data,Int,Int) {
        let bytes = try checkedData()
        let image = try Imaging.decode(bytes)
        let data = try digest == nil ? Imaging.png(image) : bytes
        guard data.count <= 48 << 20 else { throw DeskError("转换后的 PNG 超过 48 MB。") }
        return (data,image.width,image.height)
    }
}

enum ComicExport {
    static func write(_ pages:[ComicPage],to url:URL,progress:(Int)->Void) throws {
        guard (1...2000).contains(pages.count), url.pathExtension.lowercased() == "epub" else {
            throw DeskError("成书需要 1 至 2000 幅彩图及 EPUB 文件名。")
        }
        let fm = FileManager.default
        guard !fm.fileExists(atPath:url.path) else { throw DeskError("目标已存在，请另取文件名。") }
        let root = url.deletingLastPathComponent().appendingPathComponent(".zhuomo-"+UUID().uuidString)
        try fm.createDirectory(at:root,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { do { try fm.removeItem(at:root) } catch { NSLog("未能清理成书临时目录") } }
        for dir in ["META-INF","EPUB"] {
            try fm.createDirectory(at:root.appendingPathComponent(dir),withIntermediateDirectories:false)
        }
        func text(_ name:String,_ body:String) throws {
            try Data(body.utf8).write(to:root.appendingPathComponent(name))
        }
        try text("mimetype","application/epub+zip")
        try text("META-INF/container.xml","""
        <container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles><rootfile full-path="EPUB/book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """)
        let title = url.deletingPathExtension().lastPathComponent
            .replacingOccurrences(of:"&",with:"&amp;").replacingOccurrences(of:"<",with:"&lt;").replacingOccurrences(of:">",with:"&gt;")
        var manifest = "", spine = "", toc = "", total = 0
        for (i,page) in pages.enumerated() {
            progress(i+1)
            let id = "p\(i+1)"
            let label = "第 \(page.number) 幅"
            try autoreleasepool {
                let (data,w,h):(Data,Int,Int)
                do { (data,w,h) = try page.image() }
                catch { throw DeskError("\(label) · \(page.file.lastPathComponent)：\(error.localizedDescription)") }
                total += data.count
                guard total <= (4 << 30) - (16 << 20) else { throw DeskError("超过 EPUB 大小上限，请分册制作。") }
                try data.write(to:root.appendingPathComponent("EPUB/\(id).png"))
                try text("EPUB/\(id).xhtml","""
                <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh"><head><title>\(label)</title>
                <meta name="viewport" content="width=\(w), height=\(h)"/>
                <style>html,body{margin:0;padding:0;width:100%;height:100%}img{display:block;width:100%;height:100%;object-fit:contain}</style></head>
                <body><img src="\(id).png" width="\(w)" height="\(h)" alt="\(label)"/></body></html>
                """)
            }
            let cover = i == 0 ? " properties=\"cover-image\"" : ""
            manifest += "<item id=\"\(id)\" href=\"\(id).xhtml\" media-type=\"application/xhtml+xml\"/><item id=\"i\(id)\" href=\"\(id).png\" media-type=\"image/png\"\(cover)/>\n"
            spine += "<itemref idref=\"\(id)\"/>\n"
            toc += "<li><a href=\"\(id).xhtml\">\(label)</a></li>\n"
        }
        try text("EPUB/nav.xhtml","""
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh"><head><title>目录</title></head>
        <body><nav epub:type="toc"><h1>\(title)</h1><ol>\(toc)</ol></nav></body></html>
        """)
        try text("EPUB/book.opf","""
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">urn:uuid:\(UUID().uuidString)</dc:identifier>
        <dc:title>\(title)</dc:title><dc:language>zh</dc:language><meta property="dcterms:modified">\(ISO8601DateFormatter().string(from:Date()))</meta>
        <meta property="rendition:layout">pre-paginated</meta><meta property="rendition:spread">none</meta></metadata>
        <manifest><item id="nav" href="nav.xhtml" media-type="application/xhtml+xml" properties="nav"/>\(manifest)</manifest><spine>\(spine)</spine></package>
        """)
        let zip = Process()
        zip.currentDirectoryURL = root
        zip.executableURL = URL(fileURLWithPath:"/usr/bin/zip")
        zip.environment = ["PATH":"/usr/bin:/bin"]
        zip.arguments = ["-X","-0","-q","-r","book.zip","mimetype","META-INF","EPUB"]
        zip.standardInput = FileHandle.nullDevice
        try zip.run(); zip.waitUntilExit()
        guard zip.terminationStatus == 0 else { throw DeskError("打包 EPUB 失败，请检查剩余空间。") }
        let result = root.appendingPathComponent("book.zip")
        guard renamex_np(result.path,url.path,UInt32(RENAME_EXCL)) == 0 else {
            throw DeskError("无法保存 EPUB，请换一个新文件名并检查目录权限。")
        }
    }
}
