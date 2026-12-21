import SwiftUI

// Only linked into the UI_TEST executable. Inputs and outputs are provided by the caller.
@MainActor func exercise(_ app: DeskApp) {
    let args = CommandLine.arguments.dropFirst().map { URL(fileURLWithPath:$0) }
    guard args.count == 4, let page = Int(CommandLine.arguments[3]), page > 0 else {
        fatalError("Expected: MOBI, color image, 1-based image index, output folder")
    }
    let model = app.studio
    let folder = args[3]
    func check(_ condition: Bool,_ message:String) {
        if !condition { FileHandle.standardError.write(Data((message+"\n").utf8)); exit(1) }
    }
    func wait(_ step: @escaping @MainActor () throws -> Void) {
        DispatchQueue.main.asyncAfter(deadline:.now()+0.45) {
            check(model.error.isEmpty,model.error)
            if model.busy { wait(step); return }
            do { try step() }
            catch { check(false,error.localizedDescription) }
        }
    }
    DispatchQueue.main.asyncAfter(deadline:.now()+160) { check(false,"Timeout") }
    if CommandLine.arguments[1] == "--retouch" {
        model.open(args[1])
        wait {
            model.select(page-1)
            wait {
                let book = model.book!, base = model.result!, old = model.collected[page]!.file
                let a = CGPoint(x:360,y:250), b = CGPoint(x:197,y:98)
                let region = Retouch.selection(a,b,in:CGSize(width:400,height:600))
                check(region == Retouch.selection(CGPoint(x:394,y:196),CGPoint(x:720,y:500),in:CGSize(width:800,height:1200)),"缩放选区变化")
                let edit = Retouch(region:region,background:false,colored:true)
                let area = try edit.pixels(base)
                let rotated = try Imaging.rotate(base)
                let turned = try edit.pixels(rotated)
                check(turned.minX == ceil(region.minX*CGFloat(base.height)) && turned.minY == ceil(region.minY*CGFloat(base.width)),"旋转映射错误")
                try Imaging.png(base.cropping(to:area)!).write(to:folder.appendingPathComponent("crop.png"))
                let ctx = CGContext(data:nil,width:48,height:48,bitsPerComponent:8,bytesPerRow:192,
                                    space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
                ctx.setFillColor(red:1,green:0,blue:0,alpha:1); ctx.fill(CGRect(x:0,y:0,width:48,height:48))
                try Imaging.png(ctx.makeImage()!).write(to:folder.appendingPathComponent("patch.png"))
                model.setRetouch(true); model.localSelection = true
                wait {
                    model.region = region
                    wait {
                        let view = app.window.contentView!
                        view.layoutSubtreeIfNeeded()
                        let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                        view.cacheDisplay(in:view.bounds,to:rep)
                        try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("retouch.png"))
                        model.engine = .api
                        wait {
                            model.apiKey = "test-only"; model.quality = "max"
                            model.setRetouch(true); model.localSelection = true
                            wait {
                                model.region = region; model.request(login:false)
                                wait {
                                    guard let draft = model.draft else { throw DeskError("补画预览缺失") }
                                    check(model.result === base && model.collected[page]?.file == old,"预览提前替换")
                                    let png = try Imaging.png(draft)
                                    for rect in [
                                        CGRect(x:0,y:0,width:base.width,height:Int(area.minY)),
                                        CGRect(x:0,y:area.maxY,width:CGFloat(base.width),height:CGFloat(base.height)-area.maxY),
                                        CGRect(x:0,y:area.minY,width:area.minX,height:area.height),
                                        CGRect(x:area.maxX,y:area.minY,width:CGFloat(base.width)-area.maxX,height:area.height)
                                    ] {
                                        check(try Imaging.png(base.cropping(to:rect)!) == Imaging.png(draft.cropping(to:rect)!),"框外图像变化")
                                    }
                                    try png.write(to:folder.appendingPathComponent("candidate.png"))
                                    try Imaging.png(base).write(to:folder.appendingPathComponent("before.png"))
                                    print("PATCH",area)
                                    model.discardDraft()
                                    check(model.draft == nil && model.result === base,"放弃未还原")
                                    check(try ColorLibrary(book).entries()[page]?.file == old,"放弃后存档改变")
                                    model.request(login:false)
                                    wait {
                                        model.applyDraft()
                                        wait {
                                            check(model.draft == nil && !model.retouching && model.region == nil,"选区残留")
                                            check(try model.collected[page]!.checkedData() == png,"保存成品与预览不同")
                                            try Imaging.png(model.result!.cropping(to:area)!).write(to:folder.appendingPathComponent("crop.png"))
                                            model.setRetouch(true); model.localSelection = true
                                            model.region = region; model.request(login:false)
                                            wait {
                                                model.select(6)
                                                wait {
                                                    check(model.draft == nil && model.region == nil && !model.retouching,"换页残留")
                                                    print("PASS: crop, preview, discard, apply, persisted page, navigation")
                                                    exit(0)
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
        return
    }
    if CommandLine.arguments[1] == "--restore" {
        model.open(args[1])
        wait {
            check(model.collected.count == 6 && model.mode == .result,"未恢复批量彩图")
            model.select(6)
            wait {
                check(model.color == nil && model.mode == .original,"未上色页混入彩稿")
                model.select(page-1)
                wait {
                    guard let result = model.result, let book = model.book else { throw DeskError("没有恢复成品") }
                    let source = try Imaging.decode(book.page(page-1))
                    check(try Imaging.png(source) == Imaging.png(model.original!),"上色输入不再是原图")
                    check(model.mode == .result && !model.dirty,"未优先显示彩稿")
                    check(try Imaging.png(result) == model.collected[page]!.checkedData(),"恢复后像素改变")
                    let library = ColorLibrary(book)
                    let cancelled = PaintStop()
                    cancelled.cancel()
                    let png = try Imaging.png(result)
                    do {
                        _ = try library.store(png,raw:png,ext:"png",page:page,rotation:0,settings:model.settings,stop:cancelled)
                        check(false,"取消后仍然替换了彩稿")
                    } catch is CancellationError {}
                    check(try library.entries()[page]?.file == model.collected[page]?.file,"取消后丢失旧版")
                    try ComicExport.write(model.bookPages,to:folder.appendingPathComponent("重启成书.epub")) { _ in }
                    let view = app.window.contentView!
                    view.layoutSubtreeIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                    view.cacheDisplay(in:view.bounds,to:rep)
                    try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("restored.png"))
                    print("PASS: restart, navigation, untouched source, recovered batch EPUB")
                    exit(0)
                }
            }
        }
        return
    }
    if CommandLine.arguments[1] == "--images" {
        Task { @MainActor in
            do {
                let files = try FileManager.default.contentsOfDirectory(at:args[1],includingPropertiesForKeys:nil,options:.skipsHiddenFiles)
                let sorted = try ComicPage.selected(files)
                let album = folder.appendingPathComponent("选择 & 合集.epub")
                try ComicExport.write(sorted,to:album) { _ in }
                precondition((try? ComicExport.write(sorted,to:album) { _ in }) == nil)
                for entry in sorted {
                    let single = Studio()
                    single.open(entry.file)
                    while single.busy { try await Task.sleep(nanoseconds:80_000_000) }
                    check(single.count == 1 && single.color == nil && single.original != nil,single.error)
                    single.engine = .local
                    single.beginPaint(painter:try single.configuredPainter())
                    while single.busy { try await Task.sleep(nanoseconds:80_000_000) }
                    check(single.error.isEmpty && single.bookPages.count == 1 && single.color != nil,single.error)
                    let url = folder.appendingPathComponent("单图-\(entry.number).epub")
                    try ComicExport.write(single.bookPages,to:url) { _ in }
                    let saved = try Book(url).page(0)
                    check(saved == (try Imaging.png(single.result!)),"单图成书与预览不一致")
                    let reopened = Studio()
                    reopened.open(entry.file)
                    while reopened.busy { try await Task.sleep(nanoseconds:80_000_000) }
                    check(reopened.mode == .result && reopened.bookPages.count == 1 && !reopened.dirty,"未自动恢复单图")
                    check(try reopened.bookPages[0].checkedData() == saved,"单图存档不一致")
                    let copy = folder.appendingPathComponent(entry.file.lastPathComponent)
                    try FileManager.default.copyItem(at:entry.file,to:copy)
                    check(try ColorLibrary(Book(copy)).entries().isEmpty,"同名不同路径不应共用彩稿")
                    print("PASS: offline",entry.file.lastPathComponent,single.original!.width,single.original!.height)
                }
                exit(0)
            } catch { check(false,error.localizedDescription) }
        }
        return
    }
    model.open(args[0])
    wait {
        guard let book = model.book, page <= book.count else { throw DeskError("未读到目标页") }
        print(book.url.pathExtension,book.count)
        for i in 0..<book.count {
            try autoreleasepool { _ = try Imaging.decode(book.page(i,thumb:true),thumb:true) }
        }
        model.select(page-1)
        wait {
            guard let original = model.original, let result = model.result else { throw DeskError("缺失图像") }
            check(model.index == page-1 && result.width == original.width*2,"错误的选页或倍数")
            let plain = try Imaging.render(original,color:nil,settings:Adjustments(scale:2,noise:0,sharp:0))
            check(try Imaging.png(result) != Imaging.png(plain),"未应用图像处理")
            let file = folder.appendingPathComponent("enhanced.png")
            model.save(.finished,to:file)
            wait {
                let saved = try Imaging.decode(Data(contentsOf:file))
                check(saved.height == result.height,"导出尺寸错误")
                model.rotate()
                wait {
                    check(model.original?.width == original.height,"旋转失败")
                    model.select(page == 1 ? 1 : 0)
                    wait {
                        model.select(page-1)
                        wait {
                            model.loadColor(args[1])
                            wait {
                                check(model.color != nil && model.mode == .result && !model.dirty,"彩稿导入失败")
                                let raw = folder.appendingPathComponent("原彩稿.png")
                                model.save(.painted,to:raw)
                                wait {
                                    check(try Data(contentsOf:raw) == Data(contentsOf:args[1]),"彩稿保存错误")
                                    model.note = "彩稿已载入 · 请核对对白、分镜与细节，AI 可能改字。"
                                    let view = app.window.contentView!
                                    view.layoutSubtreeIfNeeded()
                                    let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
                                    view.cacheDisplay(in:view.bounds,to:rep)
                                    try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("window.png"))
                                    model.mode = .detail
                                    model.position = 0.76
                                    model.zoom = 1
                                    model.enlarged = true
                                    wait {
                                        guard let sheet = app.window.attachedSheet, let panel = sheet.contentView else {
                                            throw DeskError("放大预览未显示")
                                        }
                                        panel.layoutSubtreeIfNeeded()
                                        let bitmap = panel.bitmapImageRepForCachingDisplay(in:panel.bounds)!
                                        panel.cacheDisplay(in:panel.bounds,to:bitmap)
                                        try bitmap.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("detail.png"))
                                        let ratio = sheet.backingScaleFactor
                                        print("Display scale:",ratio,"panel:",panel.bounds,"pixels:",bitmap.pixelsWide,bitmap.pixelsHigh)
                                        model.enlarged = false
                                        model.mode = .split; model.position = 0.48
                                        print("PASS:",result.width,result.height,"px; thumbnails, enhance, export, rotate, color, comparison, zoom")
                                        DispatchQueue.main.asyncAfter(deadline:.now()+0.6) {
                                            Task { @MainActor in
                                                do {
                                                    try await detailExercise(app,folder,args[1])
                                                    try await batchExercise(app,folder,args[1])
                                                    try await engineExercise(app,folder)
                                                    try await progressExercise(app,folder,args[1])
                                                } catch { check(false,error.localizedDescription) }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

@MainActor private func detailExercise(_ app:DeskApp,_ folder:URL,_ fixture:URL) async throws {
    let model = app.studio
    guard let original = model.original, let color = model.color, let result = model.result,
          let before = model.beforeDetail else { throw DeskError("没有画质预览") }
    let current = try Imaging.png(result)
    let baseline = try Imaging.png(before)
    let classic = try Imaging.png(Imaging.render(original,color:color,settings:Adjustments(detail:.classic)))
    try classic.write(to:folder.appendingPathComponent("classic.png"))
    let plain = try Imaging.render(original,color:color,settings:Adjustments(noise:100,sharp:100,detail:.off))
    let unfiltered = try Imaging.png(plain)
    precondition(unfiltered == baseline && baseline != current && current != classic)
    precondition(before.width == result.width && before.height == result.height)
    let single = folder.appendingPathComponent("single.png")
    model.save(.finished,to:single)
    while model.busy { try await Task.sleep(nanoseconds:100_000_000) }
    let exported = try Data(contentsOf:single)
    precondition(exported == current)
    let dir = folder.appendingPathComponent("detail-batch")
    try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
    let cli = dir.appendingPathComponent("mock")
    try FileManager.default.copyItem(at:folder.appendingPathComponent("mock-acp"),to:cli)
    try Data(contentsOf:fixture).write(to:dir.appendingPathComponent("painted.png"))
    let page = model.index+1
    let batch = Batch(pages:[page],folder:dir,options:model.settings,painter:.cli(cli,.standard,""))
    precondition(model.automaticConsent)
    model.beginBatch(batch)
    while model.busy {
        precondition(model.consents.isEmpty)
        try await Task.sleep(nanoseconds:100_000_000)
    }
    let saved = try Data(contentsOf:batch.destination(page))
    precondition(saved == current && model.mode == .result && model.color != nil)
    precondition((try? model.collected[page]?.checkedData()) == current)
    print("PASS: same color source, off, classic, enhanced, identical preview/single/batch PNG")
}

@MainActor private func batchExercise(_ app:DeskApp,_ folder:URL,_ fixture:URL) async throws {
    let model = app.studio, fm = FileManager.default
    guard model.count >= 3 else { throw DeskError("批量测试至少需要三幅。") }
    let all = try Batch.selection("",all:true,count:model.count)
    precondition(all == Array(1...model.count))
    let subset = try Batch.selection("3，1, 5-8,6",all:false,count:8)
    precondition(subset == [1,3,5,6,7,8])
    for bad in ["","-1","0","3-2","1,,2","9","1-2-3","2-"] {
        precondition((try? Batch.selection(bad,all:false,count:8)) == nil)
    }
    func wait(_ condition:() -> Bool) async throws {
        for _ in 0..<250 {
            if condition() { return }
            try await Task.sleep(nanoseconds:100_000_000)
        }
        throw DeskError("批量测试超时："+model.error)
    }
    model.selectingBatch = true
    try await wait { app.window.attachedSheet != nil }
    model.allPages = true
    model.selectingBatch = false
    try await wait { app.window.attachedSheet == nil }
    precondition(!model.busy)
    try Data(contentsOf:fixture).write(to:folder.appendingPathComponent("sample.png"))
    for name in ["success","cancel","failure"] {
        let dir = folder.appendingPathComponent(name)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        let cli = dir.appendingPathComponent("mock")
        try FileManager.default.copyItem(at:folder.appendingPathComponent("mock-acp"),to:cli)
        let target = name == "failure" ? Studio() : model
        target.book = model.book; target.original = model.original
        let pages = name == "success" ? [1,3] : name == "failure" ? all : [1,2,3]
        let plan = Batch(pages:pages,folder:dir,options:model.settings,painter:.cli(cli,.standard,""))
        try plan.validate()
        let before = target.history.count
        target.beginBatch(plan)
        if name == "cancel" {
            try await wait { target.batch?.saved == 1 && target.stage == .approved }
            try await Task.sleep(nanoseconds:1_200_000_000)
            let view = app.window.contentView!
            view.layoutSubtreeIfNeeded()
            let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
            view.cacheDisplay(in:view.bounds,to:rep)
            try rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent("batch.png"))
            let start = Date()
            target.cancelPaint(); target.cancelPaint()
            try await wait { !target.busy }
            precondition(-start.timeIntervalSinceNow < 3)
        }
        try await wait { !target.busy }
        let calls = try String(contentsOf:dir.appendingPathComponent("calls"),encoding:.utf8)
        precondition(calls == "submitted\nsubmitted\n" && target.batch == nil && target.history.count == before+2)
        let record = try UsageStore().load().first!
        precondition(record.page == pages[1] && record.usage.credits == "0.25")
        precondition(record.outcome == (name == "success" ? "完成" : name == "failure" ? "失败" : "已取消"))
        precondition(record.usage.partial == (name != "success"))
        let outputs = try fm.contentsOfDirectory(atPath:dir.path).filter { $0.hasSuffix(".png") }.sorted()
        precondition(outputs == (name == "success" ? ["0001.png","0003.png"] : ["0001.png"]))
        let saved = try Data(contentsOf:plan.destination(1))
        let source = try Imaging.decode(model.book!.page(0))
        let result = try Imaging.decode(saved)
        precondition(result.width == 2*source.width && result.height == 2*source.height)
        precondition((try? plan.validate()) == nil)
        precondition((try? plan.save(Data([1]),page:1,stop:PaintStop())) == nil)
        precondition((try? Data(contentsOf:plan.destination(1))) == saved)
        if name == "failure" {
            precondition(target.failedPages == [2])
            target.error = ""
            let retry = Batch(pages:target.failedPages.sorted(),folder:dir,options:model.settings,painter:.cli(cli,.standard,""))
            try retry.validate()
            target.beginBatch(retry)
            try await wait { !target.busy }
            precondition(target.failedPages.isEmpty && target.bookPages.map(\.number) == [1,2])
            precondition(target.history.first?.page == 2 && target.history.first?.outcome == "完成")
            precondition((try? Data(contentsOf:plan.destination(1))) == saved)
        }
    }
    print("PASS: batch selection, full list, PNG output, no overwrite, stop on second error/cancel, persisted usage")
}

@MainActor private func progressExercise(_ app:DeskApp,_ folder:URL,_ fixture:URL) async throws {
    let model = app.studio
    let cli = folder.appendingPathComponent("demo-cli")
    do {
        try FileManager.default.copyItem(at:folder.appendingPathComponent("mock-acp"),to:cli)
        try Data(contentsOf:fixture).write(to:folder.appendingPathComponent("fixture.png"))
    } catch { fatalError(error.localizedDescription) }
    let before = model.history.count
    model.automaticConsent = false
    model.choice = .efficient
    model.beginPaint(painter:.cli(cli,.efficient,""))
    let started = model.paintStarted
    model.beginPaint(painter:.cli(cli,.efficient,""))
    precondition(started != nil && started == model.paintStarted)
    func snapshot(_ name:String) {
        let view = app.window.contentView!
        view.layoutSubtreeIfNeeded()
        let rep = view.bitmapImageRepForCachingDisplay(in:view.bounds)!
        view.cacheDisplay(in:view.bounds,to:rep)
        try! rep.representation(using:.png,properties:[:])!.write(to:folder.appendingPathComponent(name))
    }
    do {
        while model.busy && model.consents.isEmpty { try await Task.sleep(nanoseconds:100_000_000) }
        precondition(model.busy && model.stage == .permission && model.history.count == before)
        snapshot("progress.png")
        model.answer(model.consents.first!,allow:true)
        while model.busy { try await Task.sleep(nanoseconds:100_000_000) }
        precondition(!model.busy && model.stage == nil && model.paintStarted == nil && model.history.count == before+1)
        precondition(model.history.first?.usage.credits == "1.25" && model.history.first?.outcome == "完成")
        snapshot("usage.png")
        let previous = model.collected[model.index+1]!
        model.beginPaint(painter:.cli(cli,.efficient,""),timeout:0.5)
        DispatchQueue.main.asyncAfter(deadline:.now()+2) {
            precondition(!model.busy && model.stage == nil && model.paintStarted == nil && model.consents.isEmpty)
            precondition(model.history.first?.outcome == "超时" && model.history.first?.usage == PaintUsage())
            precondition(model.failedPages == [model.index+1])
            precondition(model.collected[model.index+1]?.file == previous.file && (try? previous.checkedData()) != nil)
            model.error = ""
            snapshot("retry.png")
            precondition((try? UsageStore().load().count) == before+2)
            print("PASS: live progress, repeated-click guard, success & timeout cleanup, isolated persisted history")
            exit(0)
        }
    }
}
