import SwiftUI
import UniformTypeIdentifiers

enum PreviewMode: String, CaseIterable {
    case original = "原图", split = "上色对比", detail = "画质对比", result = "成品"
    var divided:Bool { self == .split || self == .detail }
}

@MainActor final class Studio: ObservableObject {
    @Published var book: Book?
    @Published var index = 0
    @Published var original: CGImage?
    @Published var color: CGImage?
    @Published var result: CGImage?
    @Published var retouching = false
    @Published var addBackground = false
    @Published var localSelection = false
    @Published var region:CGRect?
    @Published private(set) var draft:CGImage?
    @Published var compareDraft = false
    @Published private(set) var retryRetouch = false
    private var paintingDetails = false

    func setRetouch(_ enabled:Bool) {
        guard !busy else { return }
        retouching = enabled && engine != .local
        region = nil; localSelection = false; addBackground = false
        draft = nil; compareDraft = false; retryRetouch = false
        mode = color == nil && !retouching ? .original : .result
        if retouching { note = "可双击放大框选。换页后退出补画。" }
    }

    func discardDraft() {
        guard !busy else { return }
        draft = nil; compareDraft = false
        note = "已放弃补画，原稿与已存彩稿未改变。"
    }

    func applyDraft() {
        guard !busy, let draft, let book else { return }
        let page = index+1, turns = rotation
        // The preview already contains the chosen enhancement. Never filter the outside a second time.
        let options = Adjustments(scale:settings.scale,detail:.off)
        work("正在保存补画…",{
            let png = try Imaging.png(draft)
            let entry = try ColorLibrary(book).store(png,raw:png,ext:"png",page:page,rotation:turns,settings:options,stop:nil)
            return (png,entry)
        }) { png,entry in
            self.colorData = png; self.colorExtension = "png"
            self.color = draft; self.result = draft; self.beforeDetail = draft
            self.settings = options; self.needsSave = false
            self.collected[page] = entry
            self.failedPages.remove(page); self.singleFailures.remove(page)
            self.setRetouch(false)
            self.note = "已保存第 \(page) 幅补画，画质效果已合并。"
        }
    }
    @Published private(set) var beforeDetail: CGImage?
    @Published var settings = Adjustments()
    @Published var mode = PreviewMode.original
    @Published var position = 0.48
    @Published var enlarged = false
    @Published var zoom = 1.0
    @Published var over = false
    @Published var job = ""
    @Published var choice = SessionChoice.standard
    let bundled = BundledEngine()
    static let offlineEdition = Bundle.main.object(forInfoDictionaryKey:"ZhuomoEmbedded") as? Bool == true
    @Published var engine:Engine = Studio.offlineEdition ? .local : .copilot
    @Published var useBundled = Studio.offlineEdition
    @Published var parallelism = 1
    @Published var automaticConsent = true
    @Published var apiKey = ""
    @Published var quality = "auto"
    @Published var localRoot = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zhuomo/LocalAI")
    @Published var customID = ""
    @Published private(set) var paintStarted: Date?
    @Published private(set) var stage: PaintStage?
    private var paintID: UUID?
    @Published private(set) var batch: Batch?
    @Published var selectingBatch = false
    @Published var allPages = false
    @Published var selection = ""
    var pendingPages: [Int]?
    @Published private(set) var stopping = false
    @Published private(set) var consents = [PaintConsent]()
    @Published private(set) var outputFolder: URL?
    @Published private(set) var collected = [Int:ComicPage]()
    @Published private(set) var failedPages = Set<Int>()
    private var singleFailures = Set<Int>()
    private var rotation = 0
    private var needsSave = false
    func clearCollection() {
        failedPages.removeAll()
        singleFailures.removeAll()
        collected.removeAll()
    }
    private var stop: PaintStop?
    @Published var showHistory = false
    @Published private(set) var history = [PaintRecord]()
    private let store = UsageStore()
    private var canSaveHistory = true
    private var usage = PaintUsage()
    private var paintModel = ""
    @Published var note = "选页、对比与清晰化均在本机完成。"
    @Published var error = ""
    @Published var jump = "1"
    private var colorData: Data?
    private var colorExtension = "png"
    var busy: Bool { !job.isEmpty }
    var count: Int { book?.count ?? 0 }
    var dirty: Bool { needsSave }

    init() {
        do { history = try store.load() }
        catch {
            canSaveHistory = false
            self.error = "无法读取用量记录，本次仅在内存中保留新记录。\(error.localizedDescription)"
        }
    }

    func confirm(_ title: String,_ detail: String,_ action: String) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle:"取消")
        alert.addButton(withTitle:action)
        return alert.runModal() == .alertSecondButtonReturn
    }

    func mayDiscard() -> Bool {
        !dirty || confirm("要替换当前彩稿吗？","尚未保存的彩稿会丢失。请先保存需要的图片。","继续")
    }

    private func work<T>(_ title: String,_ task: @escaping () throws -> T,_ apply: @escaping (T) -> Void) {
        guard !busy else { return }
        job = title
        DispatchQueue.global(qos:.userInitiated).async {
            let value = Result { try autoreleasepool(invoking:task) }
            DispatchQueue.main.async {
                self.job = ""
                switch value {
                case .success(let item): apply(item)
                case .failure(let failure):
                    if self.paintID != nil && (failure is CancellationError || self.stopping) {
                        self.endPaint("已取消")
                        return
                    }
                    self.error = failure.localizedDescription
                    if self.paintID != nil {
                        self.endPaint(self.failureStatus(failure))
                    }
                }
            }
        }
    }

    func choose(coloring: Bool = false) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        if !coloring {
            panel.allowedContentTypes += [.pdf,.epub]
            if let mobi = UTType(filenameExtension:"mobi") { panel.allowedContentTypes.append(mobi) }
        }
        panel.prompt = coloring ? "导入彩稿" : "打开原图或漫画"
        if coloring, let book {
            panel.message = "请核对「\(book.title)」第 \(index+1) 幅。导入后将按当前画质自动保存，替换本页已有彩稿。"
        }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        if coloring { loadColor(url) } else { open(url) }
    }

    func open(_ url: URL) {
        guard !busy, !selectingBatch else { return }
        guard mayDiscard() else { return }
        work("正在读取漫画…", {
            let book = try Book(url)
            let pages = try ColorLibrary(book).entries()
            return (book,pages,try Imaging.decode(book.page(0)))
        }) { book,pages,image in
            self.outputFolder = nil
            self.clearCollection()
            self.book = book
            self.collected = pages
            self.display(image,0)
        }
    }

    func select(_ i: Int) {
        jump = String(index+1)
        guard let book, !busy, i != index else { return }
        guard (0..<book.count).contains(i) else { error = "请输入 1 至 \(book.count) 的页序。"; return }
        guard mayDiscard() else { return }
        work("正在读取第 \(i+1) 幅…",{ try Imaging.decode(book.page(i)) }) { self.display($0,i) }
    }

    private func display(_ image: CGImage,_ i: Int) {
        setRetouch(false)
        index = i; jump = String(i+1)
        original = image; color = nil; colorData = nil; result = nil; beforeDetail = nil
        rotation = 0; needsSave = false; mode = .original
        if let book, collected[i+1] != nil {
            work("正在恢复彩稿…",{ try ColorLibrary(book).preview(i+1,source:image) }) { self.applyPreview($0) }
            return
        }
        note = count > 1 ? "按书内图片顺序编号，含封面，可能与印刷页码不同。" : "图片已载入，可清晰化或为本页上色。"
        render()
    }

    private func applyPreview(_ preview:ColorLibrary.Preview) {
        original = preview.source; color = preview.color; colorData = preview.raw
        colorExtension = preview.ext; result = preview.result; beforeDetail = preview.before
        settings = preview.settings; rotation = preview.rotation; needsSave = false
        mode = .result
        note = "已恢复第 \(index+1) 幅彩稿 · 可切换原图对比。"
    }

    func revealColor() {
        guard let page = collected[index+1] ?? bookPages.first else { return }
        NSWorkspace.shared.activateFileViewerSelecting([page.file])
    }

    func rotate() {
        guard !busy, draft == nil, let original else { return }
        region = nil; retryRetouch = false
        let current = color
        work("正在旋转…",{
            let paint = try current.map(Imaging.rotate)
            return (try Imaging.rotate(original),paint,try paint.map(Imaging.png))
        }) { source,paint,raw in
            self.rotation = (self.rotation+1)%4
            if let raw { self.colorData = raw; self.colorExtension = "png"; self.needsSave = true }
            self.original = source; self.color = paint; self.result = nil; self.render()
        }
    }

    func render() {
        guard !busy, let original else { return }
        let color = color, options = settings, library = book.map(ColorLibrary.init), page = index+1
        let raw = colorData, ext = colorExtension, turns = rotation
        let control = stop, ticket = paintID
        if paintID != nil { stage = .enhancing }
        work("正在生成清晰预览…",{
            let image = try Imaging.render(original,color:color,settings:options)
            let before = options.detail == .off ? image :
                try Imaging.render(original,color:color,settings:Adjustments(scale:options.scale,detail:.off))
            var snapshot:ComicPage?
            if color != nil, let raw, let library {
                do {
                    let png = try Imaging.png(image)
                    let save = { try library.store(png,raw:raw,ext:ext,page:page,rotation:turns,settings:options,stop:control) }
                    if let control, let ticket {
                        snapshot = try retryTransient(control,page:page,{ phase in
                            DispatchQueue.main.async { if self.paintID == ticket { self.stage = phase } }
                        }) { try localOperation("自动保存",save) }
                    } else { snapshot = try save() }
                } catch is CancellationError { throw CancellationError() }
                catch { throw LibraryWriteError(message:"自动保存到「图片/着墨」失败：\(error.localizedDescription) 请用「更多 → 保存原彩稿」另存。") }
            }
            return (image,before,snapshot)
        }) { image,before,snapshot in
            if let snapshot {
                self.needsSave = false
                self.collected[page] = snapshot
                self.failedPages.remove(page)
                self.singleFailures.remove(page)
            }
            self.beforeDetail = before
            self.result = image
            if self.paintID != nil { self.endPaint("完成") }
        }
    }

    func loadColor(_ url: URL) {
        guard original != nil, mayDiscard() else { return }
        work("正在导入彩稿…",{
            let book = try Book(url)
            guard book.count == 1, !["pdf","epub","mobi"].contains(url.pathExtension.lowercased()) else { throw DeskError("请选择单张彩色图片。") }
            let data = try book.page(0)
            return (data,try Imaging.decode(data))
        }) { bytes,im in self.setColor(bytes,im,url.pathExtension) }
    }

    private func setColor(_ bytes: Data,_ image: CGImage,_ ext: String) {
        guard let original else { return }
        let ratio = Double(image.width*original.height)/Double(image.height*original.width)
        if paintID == nil && abs(ratio-1) > 0.06 && !confirm("彩稿比例与原页不同","请确认是同一页。将等比缩放并留白，避免裁切。","仍然导入") {
            return
        }
        color = image; colorData = bytes; colorExtension = ext
        needsSave = true
        mode = .result
        note = "彩稿已载入 · 请核对对白、分镜与细节，AI 可能改字。"
        render()
    }

    func removeColor() {
        guard let book, mayDiscard(), confirm("移除本页彩稿？","不再自动显示或收录此页。已保存的 PNG 仍保留在 Finder。","移除") else { return }
        do { try ColorLibrary(book).detach(index+1) }
        catch { self.error = error.localizedDescription; return }
        collected.removeValue(forKey:index+1)
        needsSave = false; mode = .original
        color = nil; colorData = nil; note = "已切换到原图清晰化。"; render()
    }

    var localReady:Bool {
        if useBundled { return bundled.ready }
        return FileManager.default.isExecutableFile(atPath:localRoot.appendingPathComponent(".venv/bin/python").path) &&
        FileManager.default.isReadableFile(atPath:localRoot.appendingPathComponent("manga.onnx").path)
    }
    func selectLocal() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false
        panel.message = "仅选可信目录：将运行其中的 .venv/bin/python，读取 manga.onnx。"
        if panel.runModal() == .OK, let url = panel.url { localRoot = url; useBundled = false }
    }
    func configuredPainter() throws -> Painter {
        switch engine {
        case .copilot:
            guard let cli = Copilot.program else { throw DeskError("请先安装官方 Copilot CLI。") }
            _ = try choice.arguments(customID)
            return .cli(cli,choice,customID.trimmingCharacters(in:.whitespacesAndNewlines))
        case .api:
            let key = apiKey.trimmingCharacters(in:.whitespacesAndNewlines)
            guard !key.isEmpty, key.utf8.allSatisfy({ (33...126).contains($0) }) else {
                throw DeskError("请输入自己的 OpenAI API Key，不要输入 Copilot 凭据。")
            }
            return .api(key,quality)
        case .local:
            if useBundled {
                guard bundled.ready else { throw DeskError("内置引擎不完整，请重新解压完整应用。") }
                return .bundled(bundled)
            }
            guard localReady else { throw DeskError("未找到 manga.onnx 和 .venv/bin/python。请按「着墨 → 使用说明」准备本地目录。") }
            return .local(localRoot)
        }
    }

    func request(login: Bool) {
        guard !busy, draft == nil, login || original != nil else { return }
        if login {
            guard engine == .copilot, let cli = Copilot.program else { error = "请先安装官方 Copilot CLI。"; return }
            guard confirm("授权 GitHub Copilot？","将打开官方浏览器授权。" + (cli.lastPathComponent == "gh" ? "首次使用 gh 可能下载 CLI。" : ""),"继续授权") else { return }
            work("等待官方浏览器授权…",{ try Copilot.invoke(cli,["login","--web-flow"],FileManager.default.temporaryDirectory,240) }) {
                self.note = "登录命令已完成，图像权限仍取决于账号及组织策略。"
            }
            return
        }
        do {
            let painter = try configuredPainter()
            if retouching {
                guard engine != .local, result != nil else { throw DeskError("请先选择云端引擎并等待预览完成。") }
                guard !localSelection || region != nil else { throw DeskError("请在预览图上拖动框选补画范围。") }
                let edit = Retouch(region:localSelection ? region : nil,background:addBackground,colored:color != nil)
                beginPaint(painter:painter,retouch:edit)
            } else { beginPaint(painter:painter) }
        } catch { self.error = error.localizedDescription }
    }

    private func failureStatus(_ failure:Error) -> String {
        if failure is LibraryWriteError { return "自动保存失败" }
        if failure is ContentBlocked { return "安全策略拦截" }
        if failure is PermissionDenied { return "已拒绝" }
        return failure.localizedDescription.contains("超时") ? "超时" : "失败"
    }

    func retryFailed() {
        guard !busy, !retouching, !failedPages.isEmpty else { return }
        let pages = failedPages.sorted()
        if pages == [index+1], singleFailures.contains(index+1) {
            request(login:false)
        } else { requestBatch(pages,retrying:true) }
    }

    func requestBatch(_ pages:[Int],retrying:Bool = false) {
        guard !busy, let book, !pages.isEmpty, pages.allSatisfy({ (1...book.count).contains($0) }) else {
            error = "书目或任务状态已变化，请重新选页。"
            return
        }
        let painter:Painter
        do { painter = try configuredPainter() } catch { self.error = error.localizedDescription; return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true; panel.canChooseFiles = false; panel.canCreateDirectories = true
        let limit = engine == .copilot ? min(pages.count,max(1,min(4,parallelism))) : 1
        let scope = retrying ? "仅重试失败页" : pages.count == count ? "全本（含封面）" : "指定阅读图"
        let charge = retrying && engine != .local ? "重试可能额外计费。" : ""
        panel.message = "\(scope) · \(pages.count) 幅 · \(painter.name) · 并发 \(limit) · \(settings.scale)×\n\(engine.notice)\(charge)按原书方向处理，成功后替换对应彩稿，不覆盖目录内同名文件。"
        panel.prompt = "开始上色 \(pages.count) 幅"
        guard panel.runModal() == .OK, let folder = panel.url, book.url == self.book?.url else { return }
        let plan = Batch(pages:pages,folder:folder,options:settings,painter:painter,limit:limit)
        do {
            try plan.validate()
        } catch { self.error = error.localizedDescription; return }
        beginBatch(plan)
    }

    func beginBatch(_ plan:Batch) {
        guard !busy, !retouching, batch == nil, original != nil, !plan.pages.isEmpty,
              plan.pages.allSatisfy({ (1...count).contains($0) }) else { return }
        job = "批量上色"
        stop = paintControl(plan.pages)
        paintStarted = Date(); stage = .loading
        batch = plan
        outputFolder = plan.folder
        dispatchPages()
    }

    private func dispatchPages() {
        guard var plan = batch, let control = stop, let book else { return }
        let current = index+1
        while control.canDispatch && plan.next < plan.pages.count && plan.running.count < plan.limit {
            let item = Batch.Running(page:plan.pages[plan.next])
            plan.next += 1
            plan.running.append(item)
            DispatchQueue.global(qos:.userInitiated).async { [plan] in
                var stats = plan.painter.initialUsage
                let result = Result {
                    try autoreleasepool {
                        try plan.process(item.page,book:book,stop:control,usage:{ stats = $0 }) { phase in
                            DispatchQueue.main.async {
                                if let i = self.batch?.running.firstIndex(where: { $0.id == item.id }) {
                                    self.batch?.running[i].stage = phase
                                    self.stage = phase
                                }
                            }
                        }
                    }
                }
                if case .failure = result { control.cancel() }
                var preview:Result<ColorLibrary.Preview,Error>?
                if current == item.page, case .success = result {
                    preview = Result { try ColorLibrary(book).preview(current,source:Imaging.decode(book.page(current-1))) }
                }
                DispatchQueue.main.async { [stats,preview] in
                    if let preview {
                        do { self.applyPreview(try preview.get()) }
                        catch { self.error = "彩稿已保存，但刷新失败：\(error.localizedDescription)" }
                    }
                    self.finishPage(item,result,stats)
                }
            }
        }
        batch = plan
    }

    private func finishPage(_ item:Batch.Running,_ result:Result<ComicPage,Error>,_ stats:PaintUsage) {
        guard var plan = batch, let i = plan.running.firstIndex(where:{ $0.id == item.id }) else { return }
        plan.running.remove(at:i)
        let outcome:String
        switch result {
        case .success(let page):
            failedPages.remove(item.page)
            singleFailures.remove(item.page)
            collected[item.page] = page
            plan.saved += 1; outcome = "完成"
        case .failure(let e) where e is CancellationError: outcome = "已取消"
        case .failure(let e):
            if e is LibraryWriteError { plan.saved += 1 } else { plan.failed += 1 }
            outcome = failureStatus(e)
            singleFailures.remove(item.page)
            if outcome == "失败" || outcome == "超时" { failedPages.insert(item.page) }
            else { failedPages.remove(item.page) }
            if plan.failure.isEmpty { plan.failure = "第 \(item.page) 幅\(outcome)：\(e.localizedDescription)" }
        }
        var measured = stats
        if outcome != "完成" && measured != plan.painter.initialUsage { measured.partial = true }
        record(PaintRecord(id:item.id,time:item.start,page:item.page,model:plan.painter.name,outcome:outcome,usage:measured))
        if !error.isEmpty { stop?.cancel() }
        batch = plan
        dispatchPages()
        guard batch?.running.isEmpty == true else { return }
        let state = plan.saved == plan.pages.count ? "完成" : stopping ? "已取消" : "已停止"
        note = "批量\(state) · 已保存 \(plan.saved)/\(plan.pages.count) 幅 · 失败 \(plan.failed)" +
               (stopping && engine != .local ? "，已提交请求仍可能计费。" : "")
        if !plan.failure.isEmpty { error += "\(plan.failure)\n已保留 \(plan.saved) 幅，未继续提交。" }
        batch = nil; stop = nil; stopping = false; job = ""; paintStarted = nil; stage = nil
    }

    private func paintControl(_ pages:[Int]) -> PaintStop {
        PaintStop(pages:pages,automatic:engine == .copilot && automaticConsent) { [weak self] item,add in
            DispatchQueue.main.async {
                guard let self else { return }
                if add && !self.stopping { self.consents.append(item) }
                else { self.consents.removeAll { $0.id == item.id } }
            }
        }
    }

    func answer(_ item:PaintConsent,allow:Bool) {
        guard !stopping, consents.first?.id == item.id else { return }
        item.decide(allow)
        consents.removeFirst()
    }

    func cancelPaint() {
        guard let stop, !stopping else { return }
        stopping = true
        consents.removeAll()
        stop.cancel()
    }

    func beginPaint(painter:Painter,timeout: TimeInterval = 600,retouch:Retouch? = nil) {
        guard !busy, paintID == nil, let original else { return }
        guard let base = retouch == nil ? original : result else { return }
        paintingDetails = retouch != nil
        retryRetouch = false
        let ticket = UUID()
        let page = index+1
        let control = paintControl([page])
        stop = control
        usage = painter.initialUsage
        paintModel = (paintingDetails ? "补画 · " : "") + painter.name
        paintID = ticket; paintStarted = Date(); stage = .preparing
        let report: (PaintStage) -> Void = { phase in
            DispatchQueue.main.async {
                if self.paintID == ticket { self.stage = phase }
            }
        }
        work(paintingDetails ? "正在补画…" : "正在为本页上色…",{
            let area = try retouch?.pixels(base)
            let input:CGImage
            if let area {
                guard let crop = base.cropping(to:area) else { throw DeskError("无法裁出选区，未提交。") }
                input = crop
            } else { input = base }
            let data = try painter.paint(input,page:page,stop:control,timeout:timeout,retouch:retouch,usage:{ stats in
                DispatchQueue.main.async {
                    if self.paintID == ticket { self.usage = stats }
                }
            },report:report)
            try control.check()
            let image = try Imaging.decode(data)
            if let area { return (data,try Retouch.compose(image,over:base,in:area)) }
            return (data,image)
        }) { data,image in
            if self.stopping { self.endPaint("已取消"); return }
            if retouch != nil {
                self.draft = image; self.compareDraft = false
                self.endPaint("完成")
                self.note = "补画仅供预览，应用后才会保存。"
                return
            }
            self.setColor(data,image,"png")
        }
    }

    private func endPaint(_ outcome:String) {
        guard let id = paintID, let start = paintStarted else { return }
        let elapsed = Int(max(0,-start.timeIntervalSinceNow))
        if outcome != "完成" && usage != PaintUsage(backend:usage.backend) { usage.partial = true }
        let cancelled = stopping
        stopping = false; stop = nil
        record(PaintRecord(id:id,time:start,page:index+1,model:paintModel,outcome:outcome,usage:usage))
        paintID = nil; paintStarted = nil; stage = nil
        if paintingDetails {
            paintingDetails = false
            retryRetouch = outcome == "失败" || outcome == "超时"
            note = "补画\(outcome) · 用时 \(elapsed) 秒，原稿未改动。"
            return
        }
        if outcome == "失败" || outcome == "超时" {
            failedPages.insert(index+1)
            singleFailures.insert(index+1)
        } else if outcome != "已取消" {
            failedPages.remove(index+1)
            singleFailures.remove(index+1)
        }
        note = "上色\(outcome) · 用时 \(elapsed) 秒" + (outcome == "完成" ? " · 请核对对白和分镜。" : " · 未重复提交绘图。")
        if cancelled && engine != .local { note = "已取消，已提交请求仍可能计费。" }
    }

    private func record(_ entry:PaintRecord) {
        history.insert(entry,at:0)
        if canSaveHistory {
            do { try store.save(history) }
            catch { self.error += "\n用量记录写入失败：\(error.localizedDescription)" }
        }
    }

    func clearHistory() {
        guard !busy,confirm("清空本机上色记录？","不会影响 GitHub 账单或官方 CLI 会话。","清空") else { return }
        do { try store.save([]); history = []; canSaveHistory = true }
        catch { showHistory = false; self.error = "无法清空用量记录：\(error.localizedDescription)" }
    }

    var bookPages:[ComicPage] { collected.values.sorted { $0.number < $1.number } }

    func makeBook(selectFiles:Bool = false) {
        guard !busy else { return }
        let pages:[ComicPage], summary:String, title:String
        if selectFiles || collected.isEmpty {
            let picker = NSOpenPanel()
            picker.allowedContentTypes = [.image]
            picker.allowsMultipleSelection = true
            picker.message = "只使用选中的彩图，按文件名自然排序，不混入本书内容。"
            picker.prompt = "选取彩图"
            guard picker.runModal() == .OK else { return }
            do { pages = try ComicPage.selected(picker.urls) }
            catch { self.error = error.localizedDescription; return }
            guard let first = pages.first, let last = pages.last else { return }
            title = first.file.deletingLastPathComponent().lastPathComponent
            summary = "仅选中 \(pages.count) 幅 · 按文件名自然排序，不补页。\n\(first.file.lastPathComponent) → \(last.file.lastPathComponent)"
        } else {
            pages = bookPages
            title = book.map { ($0.title as NSString).deletingPathExtension } ?? "着墨"
            let missing = (1...count).filter { collected[$0] == nil }
            let list = missing.prefix(12).map(String.init).joined(separator:"、") + (missing.count > 12 ? "…" : "")
            summary = "按本书阅读顺序收录 \(pages.count)/\(count) 幅，每页取最近完成的彩稿。" +
                (missing.isEmpty ? "" : "\n跳过未收集的 \(missing.count) 幅（\(list)），不以原图补页。")
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.epub]
        panel.nameFieldStringValue = title+"-彩色版.epub"
        panel.message = summary
        panel.prompt = "制作 \(pages.count) 幅 EPUB"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        work("正在制作漫画书…",{
            try ComicExport.write(pages,to:url) { n in
                DispatchQueue.main.async { self.job = "正在成书 · \(n)/\(pages.count) 幅" }
            }
        }) {
            self.note = "已成书 · \(pages.count) 幅 · \(url.lastPathComponent)"
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    enum Export: String { case source = "原图", painted = "原彩稿", finished = "成品" }
    func save(_ kind: Export) {
        let panel = NSSavePanel()
        let ext = kind == .painted ? colorExtension : "png"
        panel.allowedContentTypes = [UTType(filenameExtension:ext) ?? .image]
        let name = book.map { ($0.title as NSString).deletingPathExtension } ?? "着墨"
        panel.nameFieldStringValue = "\(name)-\(String(format:"%03d",index+1))-\(kind.rawValue).\(ext)"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        save(kind,to:url)
    }

    func save(_ kind: Export,to url: URL) {
        guard url.standardizedFileURL != book?.url.standardizedFileURL else { error = "请另存，不要覆盖原书。"; return }
        let image = kind == .source ? original : result
        let raw = colorData
        work("正在保存…",{
            let data: Data
            if kind == .painted, let raw { data = raw }
            else if kind != .painted, let image { data = try Imaging.png(image) }
            else { throw DeskError("没有可保存的图片。") }
            try data.write(to:url,options:.atomic)
        }) { self.note = "已保存：\(url.lastPathComponent)" }
    }
}
