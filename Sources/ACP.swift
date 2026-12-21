import Foundation
import CoreGraphics

// Each page owns a fresh ACP server and a single session. No RPC IDs cross page boundaries.
final class ACP {
    private typealias Object = [String:Any]
    private let stop:PaintStop
    private let page:Int
    private let report:(PaintStage)->Void
    private let input = Pipe(), output = Pipe()
    private var buffer = Data()
    private var deadline:DispatchTime
    private var session = ""
    private var call:String?
    private var authorized = false
    private var complete = false
    private var png:Data?
    private var stats = PaintUsage()
    private var eventOffset:UInt64 = 0
    private var eventBytes = Data()
    private var ended = false
    private var blocked = false
    private var sessionDir:URL? {
        guard UUID(uuidString:session) != nil else { return nil }
        let home = ProcessInfo.processInfo.environment["COPILOT_HOME"].map { URL(fileURLWithPath:$0) }
            ?? Copilot.home.appendingPathComponent(".copilot")
        return home.appendingPathComponent("session-state").appendingPathComponent(session)
    }
    init(page:Int,stop:PaintStop,timeout:TimeInterval,report:@escaping (PaintStage)->Void) {
        self.page = page; self.stop = stop; self.report = report; deadline = .now()+timeout
    }
    private func check() throws {
        try stop.check()
        if DispatchTime.now() >= deadline { throw DeskError("Copilot 等待超时，请核对会话与用量，未重试。") }
    }
    private func send(_ message:Object,cleanup:Bool = false) throws {
        let fd = input.fileHandleForWriting.fileDescriptor
        var data = try JSONSerialization.data(withJSONObject:message.merging(["jsonrpc":"2.0"]){ a,_ in a })
        data.append(10)
        try data.withUnsafeBytes { raw in
            var sent = 0
            while sent < data.count {
                if !cleanup { try check() }
                let n = Darwin.write(fd,raw.baseAddress!.advanced(by:sent),data.count-sent)
                if n > 0 { sent += n }
                else if !cleanup && (errno == EAGAIN || errno == EINTR) { usleep(10000) }
                else { throw DeskError("无法写入 Copilot ACP，请检查 CLI 版本和登录。") }
            }
        }
    }
    private func receive() throws -> Object {
        var bytes = [UInt8](repeating:0,count:65536)
        var cursor = buffer.startIndex
        while true {
            try check()
            if let end = buffer[cursor...].firstIndex(of:10) {
                let line = buffer[..<end]
                buffer.removeSubrange(...end)
                guard let obj = try JSONSerialization.jsonObject(with:line) as? Object else { throw DeskError("ACP 数据格式异常。") }
                return obj
            }
            let n = Darwin.read(output.fileHandleForReading.fileDescriptor,&bytes,bytes.count)
            if n == 0 { throw DeskError("Copilot ACP 已退出，请检查版本、登录或模型权限。") }
            if n < 0 {
                guard errno == EAGAIN || errno == EINTR else { throw DeskError("读取 ACP 失败。") }
                usleep(30000); continue
            }
            cursor = buffer.endIndex
            buffer.append(contentsOf:bytes.prefix(n))
            guard buffer.count <= 96 << 20 else { throw DeskError("ACP 响应过大。") }
        }
    }
    private func rpc(_ id:Int,_ method:String,_ params:Object) throws -> Object {
        try send(["id":id,"method":method,"params":params])
        while true {
            let message = try receive()
            if let name = message["method"] as? String {
                let args = message["params"] as? Object ?? [:]
                if let request = message["id"] {
                    guard name == "session/request_permission", id == 3 else {
                        try send(["id":request,"error":["code":-32601,"message":"Not supported"]])
                        throw DeskError("已阻止本次图像编辑以外的请求。")
                    }
                    try permission(request,args)
                } else if !session.isEmpty, args["sessionId"] as? String == session {
                    if name == "session/update", let update = args["update"] as? Object { try updateCall(update) }
                    if name == "github.com/copilot/sessionEvent" { try event(args) }
                }
                continue
            }
            guard message["id"] as? Int == id else { continue }
            guard let result = message["result"] as? Object else {
                let text = ((message["error"] as? Object)?["message"] as? String) ?? ""
                if id == 3 { throw failure(text) }
                let code = (((message["error"] as? Object)?["data"] as? Object)?["code"] as? String) ?? text
                if id <= 2 && ["ECONNRESET","EAI_AGAIN","ECONNREFUSED","ETIMEDOUT"].contains(code) {
                    throw TemporaryFailure(operation:"Copilot 提交前连接")
                }
                throw DeskError("Copilot \(method) 未完成，请检查登录、模型权限和额度。未重试。")
            }
            return result
        }
    }
    private func identify(_ tool:Object) throws {
        guard let key = tool["toolCallId"] as? String, !key.isEmpty else { throw DeskError("缺少图像工具调用编号。") }
        let meta = (tool["_meta"] as? Object)?["github.com/copilot"] as? Object
        let names = [tool["name"],tool["toolName"],meta?["toolName"]].compactMap { $0 as? String }
        guard names.allSatisfy({ $0 == "image_generation" }), call == nil || call == key,
              !["execute","delete","move","read","fetch","search"].contains(tool["kind"] as? String ?? "") else {
            throw DeskError("已阻止非图像工具或重复调用。")
        }
        if call == nil && !names.isEmpty { call = key; report(.painting) }
    }
    private func permission(_ request:Any,_ params:Object) throws {
        var replied = false
        defer {
            if !replied {
                try? send(["id":request,"result":["outcome":["outcome":"cancelled"]]],cleanup:true)
            }
        }
        guard params["sessionId"] as? String == session, !authorized, !complete,
              let tool = params["toolCall"] as? Object, let options = params["options"] as? [Object] else {
            throw DeskError("已取消未知或重复的授权请求。")
        }
        if call == nil {
            for _ in 0..<15 {
                try check(); try readEvents()
                if call != nil { break }
                usleep(30000)
            }
        }
        func option(_ kind:String) -> String? {
            let choices = options.filter { $0["kind"] as? String == kind }
            guard choices.count == 1, let id = choices[0]["optionId"] as? String, !id.isEmpty,
                  options.filter({$0["optionId"] as? String == id}).count == 1 else { return nil }
            return id
        }
        guard let call, tool["toolCallId"] as? String == call, let allow = option("allow_once") else {
            throw DeskError("未确认 image_generation 的单次授权选项，已安全停止。请更新官方 CLI。")
        }
        try identify(tool)
        let item = stop.automatic ? nil : PaintConsent(page:page)
        defer {
            if !authorized { stop.cancel() }
            if let item { stop.waiting(item,false) }
        }
        if let item {
            stop.waiting(item,true); report(.permission)
            while item.answer == nil { try check(); usleep(40000) }
        }
        try check()
        let approved = stop.automatic || item?.answer == true
        guard let selected = approved ? allow : option("reject_once") else { throw PermissionDenied() }
        try stop.replyIfActive {
            try send(["id":request,"result":["outcome":["outcome":"selected","optionId":selected]]],cleanup:true)
        }
        replied = true
        guard approved else { throw PermissionDenied() }
        authorized = true
        report(.approved)
    }
    private func failure(_ message:String) -> Error {
        do { try readEvents() } catch { NSLog("无法核对本页工具失败事件") }
        if blocked || message.contains("image_generation_content_blocked") { return ContentBlocked() }
        return DeskError("Copilot 未完成本页绘图，已停止。请先核对会话结果与用量，重新提交可能另计费。")
    }
    private func updateCall(_ update:Object) throws {
        guard let kind = update["sessionUpdate"] as? String, ["tool_call","tool_call_update"].contains(kind) else { return }
        try identify(update)
        guard let call, update["toolCallId"] as? String == call else { return }
        if update["status"] as? String == "failed" {
            let messages = (update["content"] as? [Object] ?? []).compactMap { ($0["content"] as? Object)?["text"] as? String }
            throw failure(messages.joined(separator:" "))
        }
        if update["status"] as? String == "completed" { complete = true; report(.finishing) }
        for block in update["content"] as? [Object] ?? [] {
            if let value = block["content"] as? Object, value["type"] as? String == "image",
               value["mimeType"] as? String == "image/png", let base64 = value["data"] as? String {
                png = Data(base64Encoded:base64)
            }
        }
    }
    private func event(_ event:Object) throws {
        guard let data = event["data"] as? Object, event["agentId"] == nil else { return }
        switch event["type"] as? String {
        case "tool.execution_start": try identify(data)
        case "tool.execution_complete":
            if let call, data["toolCallId"] as? String == call {
                if data["success"] as? Bool == true { complete = true }
                if let error = data["error"] as? Object,
                   (error["message"] as? String)?.contains("image_generation_content_blocked") == true { blocked = true }
            }
        case "assistant.turn_start": if call == nil { report(.session) }
        case "session.usage_checkpoint","session.shutdown":
            let usage = try PaintUsage.parse(JSONSerialization.data(withJSONObject:data))
            if usage != PaintUsage() { stats = usage }
        default: break
        }
    }
    private func readEvents() throws {
        guard let file = sessionDir?.appendingPathComponent("events.jsonl"),
              file.resolvingSymlinksInPath().path == file.path,
              let handle = try? FileHandle(forReadingFrom:file) else { return }
        defer { handle.closeFile() }
        try handle.seek(toOffset:eventOffset)
        while eventOffset < 96 << 20, let chunk = try handle.read(upToCount:1 << 20), !chunk.isEmpty {
            eventOffset += UInt64(chunk.count)
            eventBytes.append(chunk)
            while let end = eventBytes.firstIndex(of:10) {
                let line = eventBytes[..<end]
                if let obj = try? JSONSerialization.jsonObject(with:line) as? Object { try event(obj) }
                eventBytes.removeSubrange(...end)
            }
        }
    }
    private func image(_ dir:URL,source:Data) throws -> Data {
        var candidates = [dir.appendingPathComponent("result.png")]
        if let folder = sessionDir?.appendingPathComponent("images"),
           let images = try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil) {
            let generated = images.filter { $0.lastPathComponent.hasPrefix("image-") && $0.pathExtension == "png" }
            if generated.count == 1 { candidates += generated }
        }
        for url in candidates where url.resolvingSymlinksInPath().path == url.standardizedFileURL.path {
            guard let info = try? url.resourceValues(forKeys:[.isRegularFileKey,.fileSizeKey]),
                  info.isRegularFile == true, let size = info.fileSize, size <= 48 << 20 else { continue }
            let data = try Data(contentsOf:url)
            if data != source && data.starts(with:[137,80,78,71,13,10,26,10]) { return data }
        }
        if let png, png != source, png.starts(with:[137,80,78,71,13,10,26,10]) { return png }
        throw DeskError("未找到本页新 PNG，请核对 Copilot 会话 \(session) 并手动导入，勿重复提交。")
    }
    func run(_ source:CGImage,program:URL,choice:SessionChoice,customID:String,retouch:Retouch? = nil,usage:(PaintUsage)->Void) throws -> Data {
        try stop.claim(page)
        return try retryTransient(stop,page:page,report) {
            let attempt = ACP(page:page,stop:stop,timeout:0,report:report)
            attempt.deadline = deadline
            return try attempt.execute(source,program:program,choice:choice,customID:customID,retouch:retouch,usage:usage)
        }
    }
    private func execute(_ source:CGImage,program:URL,choice:SessionChoice,customID:String,retouch:Retouch?,usage:(PaintUsage)->Void) throws -> Data {
        try check()
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent("Zhuomo-"+UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false,attributes:[.posixPermissions:0o700])
        defer { do { try fm.removeItem(at:dir) } catch { NSLog("未能清理临时图像目录") } }
        report(.preparing)
        let data = try Imaging.png(source)
        guard data.count <= 24 << 20 else { throw DeskError("本页 PNG 超过 24 MiB，未提交。") }
        let options = try choice.arguments(customID)
        let args = ["--acp","--stdio","--available-tools=image_generation","--disable-builtin-mcps",
                    "--no-custom-instructions","--no-ask-user","--no-auto-update"] + options
        let task = Copilot.process(program,args,dir)
        task.standardInput = input; task.standardOutput = output
        let writer = input.fileHandleForWriting.fileDescriptor
        guard fcntl(writer,F_SETNOSIGPIPE,1) == 0, fcntl(writer,F_SETFL,O_NONBLOCK) == 0,
              fcntl(output.fileHandleForReading.fileDescriptor,F_SETFL,O_NONBLOCK) == 0 else {
            throw DeskError("无法建立 ACP 双向连接。")
        }
        report(.checking)
        try stop.launch(task)
        var submitted = false, succeeded = false
        defer {
            if submitted && !succeeded { stop.cancel() }
            if !session.isEmpty && !ended {
                try? send(["method":"session/cancel","params":["sessionId":session]],cleanup:true)
            }
            input.fileHandleForWriting.closeFile()
            for _ in 0..<15 where task.isRunning { usleep(30000) }
            Copilot.terminate(task)
            do { try readEvents() } catch { NSLog("本次 ACP 用量可能不完整") }
            usage(stats)
        }
        let caps:Object = ["_meta":["github.com/copilot":["interactive":true,"events":["assistant.turn_start","session.usage_checkpoint"]] as Object]]
        let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "1.3"
        let hello = try rpc(1,"initialize",["protocolVersion":1,"clientInfo":["name":"Zhuomo","version":version],"clientCapabilities":caps])
        guard hello["protocolVersion"] as? Int == 1,
              let agent = hello["agentCapabilities"] as? Object,
              (agent["promptCapabilities"] as? Object)?["image"] as? Bool == true else {
            throw DeskError("该版本 ACP 未声明图片输入能力，未发送原图。")
        }
        let created = try rpc(2,"session/new",["cwd":dir.path,"mcpServers":[]])
        guard let sid = created["sessionId"] as? String, !sid.isEmpty else { throw DeskError("未建立 ACP 会话。") }
        session = sid
        let config = created["configOptions"] as? [Object] ?? []
        guard config.first(where:{$0["id"] as? String == "allow_all"})?["currentValue"] as? String == "off" else {
            throw DeskError("无法确认 Copilot 使用手动权限模式，未发送原图。")
        }
        if let option = options.first {
            let selected = String(option.dropFirst("--model=".count))
            guard config.first(where:{$0["id"] as? String == "model"})?["currentValue"] as? String == selected else {
                throw DeskError("ACP 未采用所选模型，未发送原图。请改用 CLI 默认或可用模型。")
            }
        }
        report(.submitting)
        let prompt = retouch.map { "Edit the attached PNG exactly once with image_generation. No other tools or retries.\n" + $0.prompt } ?? Copilot.prompt
        let blocks = [["type":"text","text":prompt],["type":"image","mimeType":"image/png","data":data.base64EncodedString()]]
        submitted = true
        report(.waiting)
        let result = try rpc(3,"session/prompt",["sessionId":session,"prompt":blocks])
        ended = true
        try readEvents()
        if blocked { throw ContentBlocked() }
        if let usage = result["usage"] as? Object, stats == PaintUsage() {
            stats = PaintUsage(input:usage["inputTokens"] as? Int64,output:usage["outputTokens"] as? Int64,partial:true)
        }
        guard result["stopReason"] as? String == "end_turn", authorized, complete else {
            throw DeskError("未收到对应图像工具的成功结果。请检查会话 \(session) 与用量，未自动重试。")
        }
        report(.reading)
        let bytes = try image(dir,source:data)
        if (agent["sessionCapabilities"] as? Object)?["close"] != nil {
            deadline = min(deadline,.now()+2)
            do { _ = try rpc(4,"session/close",["sessionId":sid]) } catch { NSLog("ACP 会话关闭未确认，已断开本地连接") }
        }
        succeeded = true
        return bytes
    }
}
