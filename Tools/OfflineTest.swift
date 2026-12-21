import Foundation
import CoreGraphics

// Use the actual signed helper, runtime and weights from a relocated release archive.
@main struct OfflineTest {
    static func main() throws {
        let paths = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath:$0) }
        let home = FileManager.default.homeDirectoryForCurrentUser
        guard paths.count == 3, ProcessInfo.processInfo.environment["CFFIXED_USER_HOME"] == home.path,
              !FileManager.default.fileExists(atPath:home.appendingPathComponent("Pictures").path),
              try FileManager.default.contentsOfDirectory(atPath:paths[2].path).isEmpty else {
            throw DeskError("请指定隔离的新用户目录、解压后的应用、至少七页的漫画及空输出目录。")
        }
        let bundle = Bundle(url:paths[0])!
        let engine = BundledEngine(bundle)
        precondition(bundle.object(forInfoDictionaryKey:"ZhuomoEmbedded") as? Bool == true && engine.ready)
        let book = try Book(paths[1])
        let out = paths[2]
        let painter = Painter.bundled(engine)
        let source = try Imaging.decode(book.page(5))
        try Imaging.png(source).write(to:out.appendingPathComponent("original.png"))
        var started = false
        let png = try painter.paint(source,page:6,stop:PaintStop(),usage:{_ in preconditionFailure()}) {
            if $0 == .offline { started = true }
        }
        let color = try Imaging.decode(png)
        precondition(started && color.width == source.width && color.height == source.height)
        try png.write(to:out.appendingPathComponent("single.png"))
        print("PASS: native single",color.width,color.height)
        let batch = Batch(pages:[4,6,7],folder:out,options:Adjustments(scale:1),painter:painter)
        try batch.validate()
        let control = PaintStop(pages:batch.pages)
        for page in batch.pages {
            do {
                let entry = try batch.process(page,book:book,stop:control,usage:{_ in preconditionFailure()}) { phase in
                    if page == 7 && phase == .offline {
                        Thread.sleep(forTimeInterval:0.05)
                        control.cancel()
                    }
                }
                let saved = try Data(contentsOf:batch.destination(page))
                let restored = try entry.checkedData()
                precondition(page != 7 && restored == saved)
            } catch is CancellationError {
                precondition(page == 7 && !control.canDispatch)
            }
        }
        let library = try ColorLibrary(book).entries()
        precondition(library.keys.sorted() == [4,6] && !FileManager.default.fileExists(atPath:batch.destination(7).path))
        print("PASS: archive batch, cancellation, saved pages",library.keys.sorted())
    }
}
