import SwiftUI

final class MockEdit: URLProtocol, @unchecked Sendable {
    static let lock = NSLock()
    static var calls = [String:Int]()
    override class func canInit(with request:URLRequest) -> Bool { true }
    override class func canonicalRequest(for request:URLRequest) -> URLRequest { request }
    override func stopLoading() {}
    override func startLoading() {
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/images/edits")
        precondition(request.httpMethod == "POST" && request.value(forHTTPHeaderField:"Authorization") == "Bearer test-only")
        var data = request.httpBody ?? Data()
        if let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating:0,count:4096)
            while true {
                let n = stream.read(&buffer,maxLength:buffer.count)
                if n <= 0 { break }
                data.append(contentsOf:buffer.prefix(n))
            }
        }
        let json = try! JSONSerialization.jsonObject(with:data) as! [String:Any]
        precondition(json["model"] as? String == "gpt-image-2.5-flare" && json["prompt"] != nil)
        let images = json["images"] as! [[String:String]]
        let image = images[0]["image_url"]!
        precondition(image.hasPrefix("data:image/png;base64,iVBOR") && images.count == 1)
        let quality = json["quality"] as! String
        if quality == "max" {
            let prompt = json["prompt"] as! String
            precondition(prompt.contains("manga crop") && prompt.contains("existing palette") &&
                         prompt.contains("Leave all backgrounds") && prompt.contains("text glyph"))
            let folder = URL(fileURLWithPath:CommandLine.arguments.last!)
            let actual = Data(base64Encoded:String(image.dropFirst(22)))!
            let expected = try! Data(contentsOf:folder.appendingPathComponent("crop.png"))
            precondition(actual == expected)
            let patch = try! Data(contentsOf:folder.appendingPathComponent("patch.png"))
            let response = HTTPURLResponse(url:request.url!,statusCode:200,httpVersion:nil,headerFields:nil)!
            client!.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
            client!.urlProtocol(self,didLoad:try! JSONSerialization.data(withJSONObject:["data":[["b64_json":patch.base64EncodedString()]]]))
            client!.urlProtocolDidFinishLoading(self)
            return
        }
        let attempt = Self.lock.withLock {
            Self.calls[quality,default:0] += 1
            return Self.calls[quality]!
        }
        if quality == "auto" { return }
        let limited = quality == "medium" && attempt == 1
        let status = quality == "low" || limited ? 429 : 200
        let response = HTTPURLResponse(url:request.url!,statusCode:status,httpVersion:nil,headerFields:nil)!
        client!.urlProtocol(self,didReceive:response,cacheStoragePolicy:.notAllowed)
        let result = try! JSONSerialization.data(withJSONObject:[
            "data":[["b64_json":String(image.dropFirst(22))]],"usage":["input_tokens":140,"output_tokens":89]
        ])
        let rejected = try! JSONSerialization.data(withJSONObject:["error":["code":limited ? "rate_limit_exceeded" : "insufficient_quota","type":"requests"]])
        client!.urlProtocol(self,didLoad:status == 429 ? rejected : result)
        client!.urlProtocolDidFinishLoading(self)
    }
}

@MainActor func engineExercise(_ app:DeskApp,_ folder:URL) async throws {
    let model = app.studio, fm = FileManager.default, book = model.book!
    func wait(_ condition:() -> Bool) async throws {
        for _ in 0..<400 {
            if condition() { return }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        throw DeskError("引擎超时："+model.error)
    }
    func capture(_ name:String) throws {
        let view = app.window.contentView!
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:rep)
        try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
    }
    model.engine = .api
    precondition((try? model.configuredPainter()) == nil)
    let synthetic = CGContext(data:nil,width:24,height:24,bitsPerComponent:8,bytesPerRow:0,
        space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!.makeImage()!
    for quality in ["high","medium","low","auto"] {
        let api = Studio()
        api.original = synthetic; api.engine = .api; api.apiKey = "test-only"; api.quality = quality
        api.color = synthetic
        api.request(login:false)
        if quality == "auto" {
            try await wait { api.stage == .api }
            api.cancelPaint()
        }
        try await wait { !api.busy }
        let entry = api.history.first!
        precondition(entry.usage.backend == "api" && entry.usage.nano == nil)
        if quality == "high" || quality == "medium" {
            precondition(entry.outcome == "完成" && entry.usage.input == 140 && entry.usage.output == 89)
        } else if quality == "low" {
            precondition(api.error.contains("429") && api.color === synthetic)
            api.error = ""; api.quality = "high"
            api.retryFailed()
            try await wait { !api.busy }
            precondition(api.failedPages.isEmpty && api.history.first?.outcome == "完成")
        }
        else { precondition(entry.outcome == "已取消") }
        let history = try String(contentsOf:UsageStore().file,encoding:.utf8)
        precondition(!history.contains("test-only"))
    }
    precondition(MockEdit.lock.withLock { MockEdit.calls == ["high":2,"medium":2,"low":1,"auto":1] })
    print("PASS: direct paint, retry failed, temporary rate limit, quota, usage, cancel, no key persisted")
    let edit = Studio()
    edit.original = synthetic; edit.color = synthetic; edit.result = synthetic
    edit.engine = .local; edit.setRetouch(true)
    precondition(!edit.retouching)
    edit.engine = .api; edit.apiKey = "test-only"; edit.setRetouch(true)
    for quality in ["auto","low"] {
        edit.quality = quality
        edit.request(login:false)
        if quality == "auto" {
            try await wait { edit.stage == .api }
            edit.cancelPaint()
        }
        try await wait { !edit.busy }
        precondition(edit.result === synthetic && edit.color === synthetic && edit.draft == nil)
        precondition(edit.failedPages.isEmpty && edit.retryRetouch == (quality == "low"))
    }
    print("PASS: retouch cancellation and rejection preserve base, no batch retry")
    model.engine = .copilot
    guard book.count >= 5 else { throw DeskError("并发测试需要至少五页") }
    for p in 1...5 {
        try autoreleasepool {
            let png = try Imaging.png(Imaging.decode(book.page(p-1)))
            try png.write(to:folder.appendingPathComponent("source-\(p).png"))
        }
    }
    for name in ["abort","stop","complete"] {
        let dir = folder.appendingPathComponent(name)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        let cli = dir.appendingPathComponent("mock")
        try FileManager.default.copyItem(at:folder.appendingPathComponent("mock-acp"),to:cli)
        let target = name == "stop" ? Studio() : model
        target.book = book; target.original = model.original
        let limit = name == "abort" ? 4 : 2
        let plan = Batch(pages:Array(1...5),folder:dir,options:Adjustments(scale:1),painter:.cli(cli,.standard,""),limit:limit)
        let before = target.history.count
        target.automaticConsent = name == "complete"
        target.beginBatch(plan)
        if name == "complete" {
            target.automaticConsent = false
            try await wait { precondition(target.consents.isEmpty); return !target.busy }
        } else {
            try await wait { target.consents.count == limit }
            precondition(Set(target.consents.map(\.page)) == Set(1...limit))
        }
        if name == "abort" {
            try await Task.sleep(nanoseconds:300_000_000)
            try capture("permission.png")
            target.cancelPaint()
        } else {
            while target.busy {
                if let item = target.consents.first {
                    target.answer(item,allow:true)
                    try await wait { fm.fileExists(atPath:dir.appendingPathComponent("allowed-\(item.page)").path) }
                }
                try await Task.sleep(nanoseconds:50_000_000)
            }
        }
        try await wait { !target.busy }
        let done = name == "complete" ? 5 : limit
        let files = try fm.contentsOfDirectory(atPath:dir.path)
        precondition(files.filter { $0.hasPrefix("started-") }.count == done)
        if name == "complete" { precondition(files.filter { $0.hasPrefix("allowed-") }.count == done) }
        precondition(target.history.count == before+done)
        for record in target.history.prefix(done) {
            if name == "abort" {
                precondition(record.usage.nano == nil && files.contains("cancelled-\(record.page)"))
            } else { precondition(record.usage.nano == Int64(record.page)) }
            if name == "complete" {
                let out = try Imaging.decode(Data(contentsOf:plan.destination(record.page)))
                let src = try Imaging.decode(book.page(record.page-1))
                precondition(out.width == src.width && out.height == src.height && record.outcome == "完成")
            } else {
                precondition(!fm.fileExists(atPath:plan.destination(record.page).path))
                precondition(record.outcome == (name == "stop" && record.page == 1 ? "失败" : "已取消"))
            }
        }
    }
    print("PASS: 4-way cancel, 2-way failure, out-of-order page and usage mapping")
    let pages = model.bookPages
    precondition(pages.map(\.number) == [1,2,3,4,5,model.index+1].reduce(into:Set<Int>()) { $0.insert($1) }.sorted())
    let url = folder.appendingPathComponent("批量成书.epub")
    try ComicExport.write(pages,to:url) { _ in }
    let volume = try Book(url)
    precondition(volume.count == pages.count)
    for (offset,page) in pages.enumerated() {
        let data = try volume.page(offset)
        let expected = try Data(contentsOf:page.file)
        precondition(data == expected)
    }
    let first = pages[0]
    try Data([1]).write(to:first.file)
    let bad = folder.appendingPathComponent("被替换.epub")
    precondition((try? ComicExport.write(pages,to:bad) { _ in }) == nil && !fm.fileExists(atPath:bad.path))
    try volume.page(0).write(to:first.file)
    print("PASS: mixed batch and single EPUB, lossless order, replaced page rejected")
    if model.localReady {
        model.engine = .local
        model.request(login:false)
        try await wait { !model.busy }
        guard model.error.isEmpty,model.history.first?.usage.backend == "local",model.history.first?.outcome == "完成",
              let image = model.color else { throw DeskError("本地推理失败："+model.error) }
        try Imaging.png(image).write(to:folder.appendingPathComponent("offline.png"))
        try await Task.sleep(nanoseconds:500_000_000)
        try capture("engines.png")
        print("PASS: real ONNX inference",image.width,image.height)
        model.engine = .copilot
    } else { print("SKIP: local model not installed") }
}
