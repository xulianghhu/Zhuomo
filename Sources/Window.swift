import SwiftUI
import UniformTypeIdentifiers

private let ink = Color(red:0.11, green:0.29, blue:0.26)
private let paper = Color(red:0.978, green:0.973, blue:0.952)
private let gray = Color(red:0.36, green:0.39, blue:0.37)
private let muted = Color(red:0.26,green:0.36,blue:0.33)
private let rule = Color.black.opacity(0.10)

private struct Hint:View {
    let text:String
    init(_ text:String) { self.text = text }
    var body:some View {
        HStack(alignment:.firstTextBaseline,spacing:7) {
            Image(systemName:"info.circle")
            Text(text).fixedSize(horizontal:false,vertical:true)
        }.font(.system(size:12)).foregroundStyle(muted)
            .frame(maxWidth:.infinity,alignment:.leading).padding(9)
            .background(ink.opacity(0.055),in:RoundedRectangle(cornerRadius:8))
    }
}

private struct InkButton: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(.system(size:primary ? 14 : 13,weight:.medium))
            .foregroundStyle(primary ? Color.white : ink)
            .padding(.horizontal,primary ? 17 : 11).frame(height:primary ? 40 : 32)
            .background(primary ? ink : .white,in:RoundedRectangle(cornerRadius:8))
            .overlay(RoundedRectangle(cornerRadius:8).strokeBorder(primary ? .clear : rule))
            .opacity(enabled ? (configuration.isPressed ? 0.65 : 1) : 0.4)
    }
}

private final class Thumbnail: ObservableObject {
    @Published var image: CGImage?
    @Published var failed = false
}

private struct Miniature: View {
    let book: Book
    let painted:ComicPage?
    let number: Int
    let active: Bool
    @StateObject private var thumb = Thumbnail()
    var body: some View {
        VStack(spacing:4) {
            ZStack {
                if let image = thumb.image {
                    Image(decorative:image,scale:1).resizable().scaledToFit()
                } else if thumb.failed { Image(systemName:"exclamationmark.triangle.fill").foregroundStyle(ink).help("无法读取此页") }
                else { ProgressView().controlSize(.mini) }
            }.frame(width:54,height:74)
            Text(String(format:"%03d",number+1)).font(.system(size:11,weight:.medium,design:.monospaced))
        }.padding(5).foregroundStyle(active ? ink : gray)
            .background(active ? ink.opacity(0.08) : .white,in:RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(active ? ink : rule,lineWidth:active ? 1.5 : 0.6))
            .task(id:painted?.file) {
                thumb.failed = false
                thumb.image = nil
                do {
                    let value = try await Task.detached(priority:.utility) {
                        try Imaging.decode(painted?.checkedData() ?? book.page(number,thumb:true),thumb:true)
                    }.value
                    if !Task.isCancelled { thumb.image = value }
                } catch { if !Task.isCancelled { thumb.failed = true } }
            }
    }
}

private struct PaperPage: View {
    @ObservedObject var model: Studio
    var body: some View {
        GeometryReader { geo in
            let x = geo.size.width * model.position
            ZStack(alignment:.leading) {
                Color.white
                if let image = (model.compareDraft ? nil : model.draft) ?? model.result ?? model.original {
                    Image(decorative:image,scale:1).resizable()
                }
                if !model.retouching, model.mode != .result, let source = model.mode == .detail ? model.beforeDetail : model.original {
                    Image(decorative:source,scale:1).resizable()
                        .mask(alignment:.leading) { Rectangle().frame(width:model.mode.divided ? x : geo.size.width) }
                }
                if model.retouching, model.localSelection, model.draft == nil, let region = model.region {
                    let r = region.applying(CGAffineTransform(scaleX:geo.size.width,y:geo.size.height))
                    Rectangle().fill(ink.opacity(0.08))
                        .overlay(Rectangle().strokeBorder(.white,lineWidth:4))
                        .overlay(Rectangle().strokeBorder(ink,lineWidth:2))
                        .frame(width:r.width,height:r.height).position(x:r.midX,y:r.midY)
                } else if !model.retouching && model.mode.divided {
                    Rectangle().fill(ink).frame(width:1.5).offset(x:x)
                    Image(systemName:"arrow.left.and.right").font(.system(size:12,weight:.semibold))
                        .foregroundStyle(.white).frame(width:32,height:32).background(ink,in:Circle())
                        .overlay(Circle().strokeBorder(.white,lineWidth:1.5)).shadow(radius:2)
                        .offset(x:x-16)
                }
            }.contentShape(Rectangle())
                .gesture(DragGesture(minimumDistance:1).onChanged { drag in
                    if model.retouching {
                        guard model.localSelection, !model.busy, model.draft == nil else { return }
                        model.region = Retouch.selection(drag.startLocation,drag.location,in:geo.size)
                        return
                    }
                    guard model.mode.divided else { return }
                    model.position = min(1,max(0,drag.location.x / max(1,geo.size.width)))
                })
        }
    }
}

struct StudioWindow: View {
    @ObservedObject var model: Studio
    @Environment(\.displayScale) private var displayScale
    var body: some View {
        HStack(spacing:0) {
            ViewThatFits(in:.vertical) {
                controls
                ScrollView { controls }
            }.frame(width:396).background(.white)
            Divider()
            preview.padding(24).frame(maxWidth:.infinity,maxHeight:.infinity).background(paper)
        }.frame(minWidth:945,minHeight:670)
            .foregroundStyle(Color(red:0.12,green:0.16,blue:0.15)).tint(ink).environment(\.colorScheme,.light)
            .overlay {
                if model.over {
                    RoundedRectangle(cornerRadius:12).strokeBorder(ink,lineWidth:3)
                        .background(ink.opacity(0.09)).padding(5).allowsHitTesting(false)
                }
            }
            .onDrop(of:[UTType.fileURL],isTargeted:$model.over) { providers in
                guard !model.busy, let file = providers.first else { return false }
                _ = file.loadObject(ofClass:URL.self) { url, failure in
                    DispatchQueue.main.async {
                        if let url, url.isFileURL { model.open(url) }
                        else { model.error = failure?.localizedDescription ?? "请拖入本地文件。" }
                    }
                }
                return true
            }
            .alert("着墨",isPresented:Binding(get:{!model.error.isEmpty},set:{ if !$0 {model.error = ""} })) {
                Button("好",role:.cancel) {}
            } message: { Text(model.error) }
            .sheet(isPresented:$model.enlarged) { largePreview }
            .sheet(isPresented:$model.showHistory) { historySheet }
            .overlay {
                if let item = model.consents.first {
                    ZStack {
                        Color.black.opacity(0.24).contentShape(Rectangle()).onTapGesture {}
                        VStack(alignment:.leading,spacing:16) {
                            Label("第 \(item.page) 幅 · Copilot 图像授权",systemImage:"hand.raised")
                                .font(.system(size:20,weight:.semibold,design:.serif)).foregroundStyle(ink)
                            Text("是否允许本页调用一次 image_generation？已将该页和提示提交给 Copilot，不授权其他工具或其他页。")
                            Hint("绘图可能另扣 AI credits。拒绝将停止本次任务，已提交的请求仍可能计费。")
                            if model.consents.count > 1 { Text("另有 \(model.consents.count-1) 幅等待单独确认").foregroundStyle(gray) }
                            HStack {
                                Button("取消任务") { model.cancelPaint() }
                                Spacer()
                                Button("拒绝本次") { model.answer(item,allow:false) }.buttonStyle(InkButton())
                                Button("仅允许第 \(item.page) 幅一次") { model.answer(item,allow:true) }.buttonStyle(InkButton(primary:true))
                            }
                        }.fixedSize(horizontal:false,vertical:true).padding(24).frame(width:480)
                            .background(paper,in:RoundedRectangle(cornerRadius:16)).shadow(radius:14)
                            .environment(\.colorScheme,.light).id(item.id)
                    }
                }
            }
            .sheet(isPresented:$model.selectingBatch,onDismiss:{
                if let pages = model.pendingPages {
                    model.pendingPages = nil
                    model.requestBatch(pages)
                }
            }) { batchSheet }
    }

    private var batchSheet: some View {
        let pages = try? Batch.selection(model.selection,all:model.allPages,count:model.count)
        return VStack(alignment:.leading,spacing:16) {
            Text("批量上色").font(.system(size:22,weight:.semibold,design:.serif)).foregroundStyle(ink)
            Picker("范围",selection:$model.allPages) {
                Text("指定多页").tag(false)
                Text("全本 · \(model.count) 幅").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if !model.allPages {
                TextField("例如 1,3,5-8",text:$model.selection).textFieldStyle(.roundedBorder)
            }
            Text("按阅读图序号 1–\(model.count) 选择，含封面，与印刷页码可能不同。自动去重，按书中顺序处理。").foregroundStyle(gray)
            if let pages {
                Text("已选 \(pages.count) 幅 · \(model.settings.scale)× 清晰化 · 逐幅导出 PNG").bold().foregroundStyle(ink)
            } else {
                Label("请输入有效序号或范围，范围起点不能大于终点。",systemImage:"exclamationmark.triangle").foregroundStyle(ink)
            }
            if model.engine == .copilot {
                consentToggle
                Picker("同时处理",selection:$model.parallelism) {
                    ForEach(1...4,id:\.self) { Text("\($0) 幅").tag($0) }
                }.pickerStyle(.segmented)
                Text("并发可能触发限流，取消后在途请求仍可能计费。").foregroundStyle(muted)
            }
            Hint(model.engine.notice + "成功后替换对应彩稿，遇错停止，保留已完成文件。")
            HStack {
                Button("取消") { model.selectingBatch = false }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("选择输出文件夹…") {
                    guard let pages else { return }
                    model.pendingPages = pages
                    model.selectingBatch = false
                }.buttonStyle(InkButton(primary:true)).disabled(pages == nil)
            }
        }.padding(24).frame(width:455).fixedSize(horizontal:false,vertical:true).background(paper)
    }

    private var controls: some View {
        VStack(alignment:.leading,spacing:12) {
                heading.disabled(model.busy)
                if model.book != nil { pages.disabled(model.busy) }
                Divider()
                if model.paintStarted == nil && model.book != nil {
                    coloring.disabled(model.busy)
                    Divider()
                }
                if let start = model.paintStarted, let stage = model.stage {
                    paintProgress(start,stage)
                } else if model.book != nil && !model.retouching {
                    DisclosureGroup {
                        adjustments.padding(.top,10)
                    } label: {
                        HStack {
                            Text("画质设置").font(.headline)
                            Spacer()
                            Text("\(model.settings.detail.rawValue) · \(model.settings.scale)×").foregroundStyle(gray)
                        }
                    }.disabled(model.busy)
                }
                Spacer(minLength:0)
                if model.retouching {
                    Text(model.note).font(.callout).foregroundStyle(gray)
                } else if model.book != nil { actions.disabled(model.busy) }
                else {
                    Button { model.makeBook(selectFiles:true) } label: {
                        Label("选择彩图成书…",systemImage:"book.closed")
                    }.buttonStyle(InkButton()).disabled(model.busy)
                }
        }.padding(24).frame(maxHeight:.infinity,alignment:.top)
    }

    private var historySheet: some View {
        VStack(alignment:.leading,spacing:15) {
            HStack {
                Text("上色用量记录").font(.system(size:21,weight:.semibold,design:.serif)).foregroundStyle(ink)
                Spacer()
                Button("清空本机记录") { model.clearHistory() }.disabled(model.history.isEmpty)
                Button("完成") { model.showHistory = false }.keyboardShortcut(.cancelAction)
            }
            Hint("Copilot 用量可能不含图像费用；OpenAI API 单独结算。本地不调用云端。未知不等于零，失败或已取消的云端请求也可能计费。")
            ScrollView {
                LazyVStack(alignment:.leading,spacing:12) {
                    if model.history.isEmpty { Text("还没有本机上色记录。").foregroundStyle(gray) }
                    ForEach(model.history) { entry in
                        HStack {
                            Text(entry.time.formatted(date:.abbreviated,time:.standard))
                            Text("第 \(entry.page) 幅").bold()
                            Text(entry.model).lineLimit(1).foregroundStyle(gray).help(entry.model)
                            Spacer()
                            Label(entry.outcome,systemImage:entry.outcome == "完成" ? "checkmark.circle" : "exclamationmark.circle").foregroundStyle(ink)
                        }
                        Text(entry.usage.summary).monospacedDigit().textSelection(.enabled)
                        Divider()
                    }
                }
            }
            Text("模型为提交时的选择。缓存和推理 token 不重复计入；不保存图像、提示词或 CLI 日志。")
                .font(.caption).foregroundStyle(gray)
        }.padding(24).frame(width:630,height:465).background(paper)
    }

    private var heading: some View {
        HStack(spacing:10) {
            Image(nsImage:NSApp.applicationIconImage).resizable().frame(width:52,height:52)
            Text("着墨").font(.system(size:26,weight:.semibold,design:.serif)).foregroundStyle(ink)
            Spacer()
            Button { model.choose() } label: { Label("打开图片或漫画",systemImage:"plus") }.buttonStyle(InkButton())
        }
    }

    private var pages: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:7) {
                if let book = model.book {
                    Text(book.title).lineLimit(1).truncationMode(.middle)
                        .font(.system(size:12)).foregroundStyle(gray).help(book.url.path)
                    Spacer()
                    if model.count > 1 {
                    Button { model.select(model.index-1) } label: { Image(systemName:"chevron.left") }.disabled(model.index==0)
                    TextField("",text:$model.jump).multilineTextAlignment(.center).frame(width:40)
                        .onSubmit { model.select((Int(model.jump).flatMap { $0 > 0 ? $0 : nil } ?? 0)-1) }
                    Text("/ \(model.count)").font(.callout).foregroundStyle(gray)
                    Button { model.select(model.index+1) } label: { Image(systemName:"chevron.right") }.disabled(model.index+1>=model.count)
                    } else { Text("单图").font(.caption).foregroundStyle(gray) }
                }
            }.buttonStyle(.plain).frame(height:24)
            if let book = model.book, book.count > 1 {
                ScrollViewReader { proxy in
                    ScrollView(.horizontal,showsIndicators:true) {
                        LazyHStack(spacing:10) {
                            ForEach(0..<book.count,id:\.self) { i in
                                Button { model.select(i) } label: {
                                    Miniature(book:book,painted:model.collected[i+1],number:i,active:i==model.index)
                                }.buttonStyle(.plain).id(i)
                            }
                        }.padding(.bottom,7)
                    }.frame(height:113).onChange(of:model.index) { new in
                        proxy.scrollTo(new,anchor:.center)
                    }
                }.id(book.identity)
            }
        }
    }

    private var coloring: some View {
        VStack(alignment:.leading,spacing:10) {
            HStack {
                Text("上色").font(.headline)
                if model.engine == .copilot && Copilot.program == nil { Text("未找到 CLI").font(.caption).foregroundStyle(gray) }
                Spacer()
                Button { model.showHistory = true } label: { Label("用量记录",systemImage:"clock.arrow.circlepath") }
                    .buttonStyle(.plain).foregroundStyle(ink)
                if model.engine == .copilot {
                    Button("官方登录 ↗") { model.request(login:true) }.buttonStyle(.plain).foregroundStyle(ink)
                }
            }
            if model.draft != nil {
                Label("补画预览 · 未保存",systemImage:"sparkles").font(.headline).foregroundStyle(ink)
                Hint("请核对文字、表情与构图。应用会替换本页彩稿；换页或关闭将放弃预览。")
                HStack {
                    Button("放弃") { model.discardDraft() }.buttonStyle(InkButton())
                    Spacer()
                    Button("应用并保存") { model.applyDraft() }.buttonStyle(InkButton(primary:true))
                }
            } else {
                Picker("上色引擎",selection:$model.engine) {
                    ForEach(Engine.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden().onChange(of:model.engine) { _ in
                    model.apiKey = ""
                    if model.retouching { model.setRetouch(false) }
                }
                engineOptions
                if model.engine == .local {
                    Text("本地模型仅上色，不支持 AI 补画。").font(.caption).foregroundStyle(gray)
                } else {
                    Toggle("AI 补画 · 仅当前页",isOn:Binding(get:{model.retouching},set:model.setRetouch))
                        .toggleStyle(.checkbox)
                }
                if model.retouching { retouchControls } else { paintButtons }
            }
        }
    }

    private var retouchControls:some View {
        VStack(alignment:.leading,spacing:10) {
            Picker("补画范围",selection:$model.localSelection) {
                Text("整页").tag(false)
                Text("框选区域").tag(true)
            }.labelsHidden().pickerStyle(.segmented).onChange(of:model.localSelection) { _ in model.region = nil }
            Toggle("同时补充背景",isOn:$model.addBackground).toggleStyle(.checkbox)
            Text("轻补发丝、衣褶与光影。细节由 AI 生成，并非原稿还原。").font(.callout).foregroundStyle(gray)
            let source = model.color == nil ? "原图" : "当前彩稿"
            let scope = model.localSelection ? "仅发送\(source)框内图像" : "发送整页\(source)"
            let charge = model.engine == .api ? "OpenAI 独立计费" : "Copilot 可能消耗 AI credits"
            Hint("\(scope)和提示，\(charge)。" + (model.retryRetouch ? "重试可能再次计费。" : "先预览，不自动替换。"))
            Button { model.request(login:false) } label: {
                Label(model.retryRetouch ? "重试补画" : "生成补画预览",systemImage:"sparkles")
            }.buttonStyle(InkButton(primary:true)).disabled(model.result == nil || (model.localSelection && model.region == nil))
        }
    }

    private var consentToggle:some View {
        Toggle("本次选页自动授权 · 每幅仅一次",isOn:$model.automaticConsent)
            .toggleStyle(.checkbox).tint(ink).disabled(model.busy)
    }

    @ViewBuilder private var engineOptions:some View {
        switch model.engine {
        case .copilot:
            DisclosureGroup("会话模型 · \(model.choice.rawValue)") {
                Picker("会话模型",selection:$model.choice) {
                    ForEach(SessionChoice.allCases,id:\.self) { option in Text(option.rawValue).tag(option) }
                }.labelsHidden().frame(width:148)
                if model.choice == .custom {
                    TextField("输入可用模型 ID",text:$model.customID).textFieldStyle(.roundedBorder)
                }
                Text("仅影响调度，绘图仍用 GPT Image 2.5 Flare。").font(.caption).foregroundStyle(gray)
            }
            consentToggle
        case .api:
            HStack {
                SecureField("OpenAI API Key · 仅本次使用",text:$model.apiKey).textFieldStyle(.roundedBorder)
                Button("清除") { model.apiKey = "" }.disabled(model.apiKey.isEmpty)
            }
            HStack {
                Text("GPT Image 2.5 Flare").font(.caption).foregroundStyle(gray)
                Spacer()
                Picker("质量",selection:$model.quality) {
                    ForEach(["auto","low","medium","high","xhigh","max"],id:\.self) { Text($0).tag($0) }
                }.frame(width:140)
            }
        case .local:
            HStack {
                Text("Manga Colorization v2 · ONNX").font(.headline)
                Spacer()
                if Studio.offlineEdition && !model.useBundled {
                    Button("切回内置") { model.useBundled = true }
                } else {
                    Button(Studio.offlineEdition ? "使用外部引擎…" : "选择引擎目录…") { model.selectLocal() }
                }
            }
            if model.useBundled {
                Text(model.localReady ? "内置模型与运行库 · 无需安装，离线可用" : "内置引擎缺失，请重新解压完整应用。")
                    .font(.caption).foregroundStyle(ink)
            } else {
                Text(model.localReady ? "已找到本地文件 · " + model.localRoot.lastPathComponent : "请按「着墨 → 使用说明」准备引擎目录")
                    .font(.caption).foregroundStyle(gray).help(model.localRoot.path)
            }
        }
    }

    private var paintButtons:some View {
        VStack(alignment:.leading,spacing:10) {
            HStack(spacing:9) {
                Button { model.request(login:false) } label: { Label("当前页上色",systemImage:"sparkles") }
                    .buttonStyle(InkButton(primary:true))
                if model.count > 1 {
                    Button("批量 / 全本") {
                        model.selection = ""; model.allPages = false; model.parallelism = 1; model.selectingBatch = true
                    }.buttonStyle(InkButton())
                }
                Button("导入彩稿") { model.choose(coloring:true) }.buttonStyle(.plain).foregroundStyle(ink)
            }.disabled(model.original == nil)
            HStack(alignment:.center) {
                Hint(model.engine.notice + (model.color != nil ? "\n点击即上色，成功后替换本页彩稿。" : "点击即上色。"))
                if model.color != nil {
                    Button("移除彩稿") { model.removeColor() }.buttonStyle(.plain).foregroundStyle(gray)
                }
            }
        }
    }

    private func paintProgress(_ start:Date,_ stage:PaintStage) -> some View {
            VStack(alignment:.leading,spacing:12) {
                if let batch = model.batch {
                    HStack {
                        Text("批量上色").font(.system(size:18,weight:.semibold,design:.serif)).foregroundStyle(ink)
                        Spacer()
                        Text("已处理 \(batch.saved+batch.failed) / \(batch.pages.count) 幅").monospacedDigit()
                    }
                    ProgressView(value:Double(batch.saved+batch.failed),total:Double(batch.pages.count)).tint(ink)
                    Text("\(model.engine.rawValue)  ·  并发 \(batch.limit)  ·  成功 \(batch.saved)  ·  失败 \(batch.failed)  ·  \(batch.options.scale)× PNG").foregroundStyle(gray)
                    Divider()
                    TimelineView(.periodic(from:start,by:1)) { tick in
                        ForEach(batch.running) { item in
                            HStack {
                                Text("第 \(item.page) 幅").bold().foregroundStyle(ink)
                                Text(item.stage.rawValue).lineLimit(1)
                                Spacer()
                                Text("\(max(0,Int(tick.date.timeIntervalSince(item.start)))) 秒").monospacedDigit()
                            }
                        }
                    }
                    if model.stopping || batch.failed > 0 { Label("正在停止剩余任务…",systemImage:"pause.circle").foregroundStyle(muted) }
                } else {
                HStack {
                    Label("第 \(model.index+1) 幅 · \(model.retouching ? "补画" : "上色")进度",systemImage:"paintbrush.pointed")
                        .font(.headline).foregroundStyle(ink)
                    Spacer()
                    TimelineView(.periodic(from:start,by:1)) { tick in
                        let seconds = max(0,Int(tick.date.timeIntervalSince(start)))
                        Text(verbatim:String(format:"已等待 %02d:%02d",seconds/60,seconds%60))
                            .font(.system(size:13,weight:.medium,design:.monospaced)).foregroundStyle(ink)
                    }
                }
                Text(model.stopping ? "正在取消，等待当前操作结束…" : stage.rawValue).font(.system(size:17,weight:.semibold,design:.serif))
                }
                ProgressView().progressViewStyle(.linear).tint(ink)
                if model.batch != nil || stage != .enhancing {
                    HStack {
                        Text(model.engine == .local ? "本机处理，无云端费用。" : "已提交请求仍可能计费。").font(.system(size:12)).foregroundStyle(gray)
                        Spacer()
                        Button(model.retouching ? "取消补画" : model.batch == nil ? "取消上色" : "取消批量上色") { model.cancelPaint() }
                            .buttonStyle(InkButton()).disabled(model.stopping)
                    }
                }
            }.padding(15).background(ink.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
                .overlay(RoundedRectangle(cornerRadius:10).strokeBorder(ink.opacity(0.16)))
    }

    private func slider(_ name: String,_ value: Binding<Double>) -> some View {
        HStack(spacing:14) {
            Text(name).frame(width:66,alignment:.leading)
            Slider(value:value,in:0...100,onEditingChanged:{ editing in if !editing { model.render() } })
            Text("\(Int(value.wrappedValue))").monospacedDigit().foregroundStyle(ink).frame(width:32,alignment:.trailing)
        }
    }
    private var adjustments: some View {
        VStack(alignment:.leading,spacing:11) {
            HStack {
                Text("本机处理 · 无需重新上色").font(.caption).foregroundStyle(gray)
                Spacer()
                Button("恢复默认") { model.settings = Adjustments(); model.render() }.buttonStyle(.plain).foregroundStyle(ink)
            }
            HStack(spacing:14) {
                Text("增强方式").frame(width:66,alignment:.leading)
                Picker("增强方式",selection:Binding(get:{model.settings.detail},set:{model.settings.detail = $0; model.render()})) {
                    ForEach(DetailMode.allCases,id:\.self) { Text($0.rawValue).tag($0) }
                }.labelsHidden().pickerStyle(.segmented)
            }
            HStack(spacing:14) {
                Text("输出尺寸").frame(width:66,alignment:.leading)
                Picker("倍数",selection:Binding(get:{model.settings.scale},set:{model.settings.scale = $0; model.render()})) {
                    Text("1× 原尺寸").tag(1); Text("2× 放大").tag(2); Text("3× 放大").tag(3)
                }.labelsHidden().pickerStyle(.segmented)
            }
            if model.settings.detail != .off {
                slider(model.settings.detail == .ink ? "沿线平滑" : "扫描降噪",$model.settings.noise)
                slider(model.settings.detail == .ink ? "笔画增强" : "边缘锐化",$model.settings.sharp)
            }
        }.disabled(model.original == nil)
    }
    private var actions: some View {
        VStack(alignment:.leading,spacing:12) {
            if !model.collected.isEmpty {
                Button { model.revealColor() } label: {
                    Label("已存 \(model.collected.count) 幅 · 在 Finder 中显示",systemImage:"folder")
                }.buttonStyle(.plain).foregroundStyle(ink)
            }
            if !model.failedPages.isEmpty && !model.busy {
                Button { model.retryFailed() } label: {
                    Label("仅重试失败页 · \(model.failedPages.count) 幅",systemImage:"arrow.clockwise")
                }.buttonStyle(InkButton())
                Text((model.engine == .local ? "本机处理" : "重新提交可能额外计费") + " · 第 " +
                     model.failedPages.sorted().map(String.init).joined(separator:"、") + " 幅")
                    .font(.caption).foregroundStyle(muted).lineLimit(2)
            }
            if let folder = model.outputFolder, !model.busy {
                Button { NSWorkspace.shared.open(folder) } label: {
                    Label("打开输出文件夹 · " + folder.lastPathComponent,systemImage:"folder").lineLimit(1)
                }.buttonStyle(.plain).foregroundStyle(ink).help(folder.path)
            }
            if let last = model.history.first, model.paintStarted == nil {
                Button { model.showHistory = true } label: {
                    Text("上次 · 第 \(last.page) 幅 \(last.outcome) · \(last.usage.summary)")
                        .font(.caption).foregroundStyle(ink).multilineTextAlignment(.leading)
                }.buttonStyle(.plain)
            }
            HStack(spacing:7) {
                if model.busy && model.paintStarted == nil { ProgressView().controlSize(.small) }
                Text(model.paintStarted != nil ? "安全的临时故障最多重试 3 次，结果不明不重发。" : model.busy ? model.job : model.note)
                    .lineLimit(2).font(.system(size:12)).foregroundStyle(gray)
            }.frame(minHeight:20)
            HStack {
                Menu("更多") {
                    Button("保存原图") { model.save(.source) }
                    Button("保存原彩稿") { model.save(.painted) }.disabled(model.color==nil)
                    Divider()
                    Button("选择其他彩图成书…") { model.makeBook(selectFiles:true) }
                }.fixedSize()
                Spacer()
                Button { model.makeBook() } label: {
                    Label("一键成书",systemImage:"book.closed")
                }.buttonStyle(InkButton()).help("本书已收集 \(model.collected.count) 幅。也可从「更多」选择其他彩图。")
                Button { model.save(.finished) } label: { Label("导出 PNG",systemImage:"square.and.arrow.down") }
                    .buttonStyle(InkButton(primary:true)).disabled(model.result==nil)
            }.disabled(model.original==nil)
        }
    }

    @ViewBuilder private var modes: some View {
        if model.draft != nil {
            Picker("预览",selection:$model.compareDraft) {
                Text("补画前").tag(true); Text("补画后").tag(false)
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        } else if model.retouching {
            Text(model.localSelection ? "在画面上拖动框选" : "整页补画").foregroundStyle(ink)
        } else {
            Picker("预览",selection:$model.mode) {
                ForEach(PreviewMode.allCases,id:\.self) { mode in Text(mode.rawValue).tag(mode) }
            }.labelsHidden().pickerStyle(.segmented).fixedSize()
        }
    }
    private var preview: some View {
        VStack(spacing:14) {
            if model.original == nil {
                Button { model.choose() } label: {
                    VStack(spacing:16) {
                        if model.busy { ProgressView() }
                        else { Image(systemName:"book").font(.system(size:48,weight:.thin)).foregroundStyle(ink) }
                        Text(model.busy ? model.job : "拖入单张原图或漫画").font(.system(size:22,design:.serif))
                        Text("PNG · JPEG · WebP · HEIC · TIFF").foregroundStyle(gray)
                        Text("EPUB  ·  MOBI  ·  PDF").foregroundStyle(gray)
                        Text("仅限无保护文件，预览不上传").font(.caption).foregroundStyle(gray)
                    }.padding(44).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.busy)
            } else {
            HStack(spacing:14) {
                Text(model.batch == nil ? "预览" : "第 \(model.index+1) 幅").font(.system(size:16,weight:.semibold,design:.serif))
                Spacer()
                modes
                if model.draft == nil {
                    Button { model.rotate() } label: { Image(systemName:"rotate.right") }.help("顺时针旋转")
                }
                Button { model.enlarged = true } label: { Image(systemName:"arrow.up.left.and.arrow.down.right") }.help("放大预览")
            }.frame(height:32).buttonStyle(.plain).disabled(model.original==nil || model.busy)
            ZStack {
                if let im = model.original {
                    PaperPage(model:model).aspectRatio(CGFloat(im.width)/CGFloat(im.height),contentMode:.fit)
                        .shadow(color:.black.opacity(0.14),radius:9,y:3)
                        .onTapGesture(count:2) { if !model.busy { model.enlarged = true } }
                }
            }.frame(maxWidth:.infinity,maxHeight:.infinity)
            HStack {
                if let a = model.original, let b = model.result {
                    Text(verbatim:"\(a.width) × \(a.height)  →  \(b.width) × \(b.height) px")
                    Spacer()
                    Button(model.retouching ? "100% 放大预览" : "100% 画质对比") {
                        if !model.retouching { model.mode = .detail }
                        model.zoom = 1; model.position = 0.5; model.enlarged = true
                    }.buttonStyle(.plain).foregroundStyle(ink).disabled(model.busy)
                } else { Text("本地预览不上传文件") }
            }.font(.system(size:12)).foregroundStyle(gray).frame(height:20)
            }
        }
    }

    private var largePreview: some View {
        let screen = NSScreen.main?.visibleFrame.size ?? CGSize(width:1100,height:800)
        return VStack(spacing:12) {
            HStack {
                Text("第 \(model.index+1) 幅").font(.headline)
                modes
                Spacer()
                Button("1:1 像素") { model.zoom = 1 }
                Slider(value:$model.zoom,in:0.4...3).frame(width:120)
                Text("\(Int(model.zoom*100))%").monospacedDigit().frame(width:48)
                Button("完成") { model.enlarged = false }.keyboardShortcut(.cancelAction)
            }
            if let im = model.result {
                if model.mode == .detail {
                    HStack {
                        Text("左：\(model.color == nil ? "原图" : "同一彩稿") · 仅缩放")
                        Spacer()
                        Text("拖动分隔线比较同一位置")
                        Spacer()
                        Text("右：\(model.settings.detail.rawValue) · 导出效果")
                    }.font(.callout).foregroundStyle(ink)
                }
                ScrollView([.horizontal,.vertical]) {
                    PaperPage(model:model).frame(width:CGFloat(im.width)*model.zoom/displayScale,
                                                 height:CGFloat(im.height)*model.zoom/displayScale)
                }
            }
        }.padding(18).frame(width:min(1100,screen.width-100),height:min(940,screen.height-110)).background(paper)
    }
}
