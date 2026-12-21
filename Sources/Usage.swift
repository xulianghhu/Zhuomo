import Foundation

struct PaintUsage: Codable, Equatable {
    var input: Int64?
    var output: Int64?
    var nano: Int64?
    var partial = false
    var backend: String?

    var credits: String {
        guard let nano else { return "未知" }
        return NSDecimalNumber(decimal:Decimal(nano)/1_000_000_000).stringValue
    }

    var summary: String {
        let i = input.map(String.init) ?? "未知", o = output.map(String.init) ?? "未知"
        if backend == "local" { return "本机离线推理 · 无云端用量" }
        let cost = backend == "api" ? "OpenAI 独立计费" : "\(credits) AI credits"
        return "输入 \(i) · 输出 \(o) tokens · \(cost)" + (partial ? "（部分）" : "")
    }

    static func read(_ file:URL) -> PaintUsage {
        guard FileManager.default.fileExists(atPath:file.path) else { return PaintUsage() }
        do {
            let attrs = try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            guard attrs.isRegularFile == true, attrs.isSymbolicLink != true, let size = attrs.fileSize,
                  size <= 2 << 20 else { return PaintUsage() }
            return try parse(Data(contentsOf:file))
        } catch {
            NSLog("本次 CLI 统计文件不完整，未能读取用量。")
            return PaintUsage()
        }
    }

    static func parse(_ data:Data) throws -> PaintUsage {
        let obj = try JSONSerialization.jsonObject(with:data)
        guard let root = obj as? [String:Any] else { return PaintUsage() }
        func number(_ raw:Any?) -> Int64? {
            guard let n = raw as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                  let value = Int64(n.stringValue), value >= 0 else { return nil }
            return value
        }
        let models = root["modelMetrics"] as? [String:Any] ?? [:]
        let metrics = models.values.compactMap { $0 as? [String:Any] }
        var result = PaintUsage()
        // Agent metrics describe the same calls. Cached and reasoning tokens are subsets.
        func sum(_ values:[Int64?]) -> Int64? {
            let reported = values.compactMap { $0 }
            guard !reported.isEmpty else { return nil }
            if reported.count != models.count { result.partial = true }
            var total: Int64 = 0
            for value in reported {
                guard total <= Int64.max-value else { result.partial = true; return nil }
                total += value
            }
            return total
        }
        let details = metrics.map { $0["usage"] as? [String:Any] }
        let perModel = metrics.map { number($0["totalNanoAiu"]) }
        result.input = sum(details.map { number($0?["inputTokens"]) })
        result.output = sum(details.map { number($0?["outputTokens"]) })
        result.nano = number(root["totalNanoAiu"]) ?? sum(perModel)
        let known = perModel.compactMap { $0 }.count
        if (known > 0 && known < models.count) || root["partial"] as? Bool == true ||
            root["isPartial"] as? Bool == true { result.partial = true }
        if [result.input,result.output,result.nano].contains(where: { $0 != nil }) &&
            [result.input,result.output,result.nano].contains(where: { $0 == nil }) { result.partial = true }
        return result
    }
}

struct PaintRecord: Identifiable, Codable {
    let id: UUID
    let time: Date
    let page: Int
    let model: String
    let outcome: String
    let usage: PaintUsage
}

struct UsageStore {
    let file: URL
    init() {
        #if UI_TEST
        file = URL(fileURLWithPath:CommandLine.arguments.last!).appendingPathComponent("test-history.json")
        #else
        file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/Zhuomo/history.json")
        #endif
    }
    func load() throws -> [PaintRecord] {
        guard FileManager.default.fileExists(atPath:file.path) else { return [] }
        return try JSONDecoder().decode([PaintRecord].self,from:Data(contentsOf:file))
    }
    func save(_ records:[PaintRecord]) throws {
        try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true,
                                                attributes:[.posixPermissions:0o700])
        try JSONEncoder().encode(records).write(to:file,options:.atomic)
        try FileManager.default.setAttributes([.posixPermissions:0o600],ofItemAtPath:file.path)
    }
}
