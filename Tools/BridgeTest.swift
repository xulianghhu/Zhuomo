import Foundation
import CoreGraphics

@main struct BridgeTest {
    static func main() throws {
        let fm = FileManager.default
        let dir = fm.temporaryDirectory.appendingPathComponent("着墨 ACP " + UUID().uuidString)
        try fm.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? fm.removeItem(at:dir) }
        let binary = URL(fileURLWithPath:CommandLine.arguments[0]).deletingLastPathComponent().appendingPathComponent("mock-acp")
        let ctx = CGContext(data:nil,width:24,height:24,bitsPerComponent:8,bytesPerRow:0,
                            space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let input = ctx.makeImage()!
        ctx.setFillColor(red:0.1,green:0.4,blue:0.2,alpha:1)
        ctx.fill(CGRect(x:0,y:0,width:24,height:24))
        let output = try Imaging.png(ctx.makeImage()!)
        try output.write(to:dir.appendingPathComponent("sample.png"))
        for scenario in ["temporary","exhaust","backoff","auth","blocked","after","retouch"] {
            let folder = dir.appendingPathComponent(scenario)
            try fm.createDirectory(at:folder,withIntermediateDirectories:false)
            let peer = folder.appendingPathComponent("mock")
            try fm.copyItem(at:binary,to:peer)
            let stop = PaintStop(pages:[6],automatic:true)
            var attempts = [PaintStage](), usage = PaintUsage()
            let acp = ACP(page:6,stop:stop,timeout:12) { stage in
                if [.retryFirst,.retrySecond,.retryLast].contains(stage) { attempts.append(stage) }
                if scenario == "backoff" && stage == .retryFirst { stop.cancel() }
            }
            do {
                let edit = scenario == "retouch" ? Retouch(region:nil,background:true,colored:false) : nil
                let data = try acp.run(input,program:peer,choice:.standard,customID:"",retouch:edit,usage:{ usage = $0 })
                precondition(["temporary","retouch"].contains(scenario) && data == output)
            } catch is ContentBlocked { precondition(scenario == "blocked") }
            catch is CancellationError { precondition(scenario == "backoff") }
            catch is TemporaryFailure { precondition(scenario == "exhaust") }
            catch { precondition(["auth","after"].contains(scenario),error.localizedDescription) }
            let files = try fm.contentsOfDirectory(atPath:folder.path)
            let four = ["temporary","exhaust"].contains(scenario)
            let sent = ["temporary","blocked","after","retouch"].contains(scenario)
            precondition(files.filter { $0.hasPrefix("attempt") }.count == (four ? 4 : 1))
            precondition(attempts == (four ? [.retryFirst,.retrySecond,.retryLast] : scenario == "backoff" ? [.retryFirst] : []))
            if four { precondition(stop.nextRetry(6) == nil && stop.nextRetry(7) == 1) }
            precondition(files.contains("allowed-1") == sent && usage.credits == (sent ? "0.25" : "未知"))
            print("PASS:",scenario)
        }
        for scenario in ["approve","deny","cancelled","unknown","foreign","missing","duplicate","auto","ambiguous","wrong-id","outside","stopped"] {
            let folder = dir.appendingPathComponent(scenario)
            try fm.createDirectory(at:folder,withIntermediateDirectories:false)
            let peer = folder.appendingPathComponent("mock")
            try fm.copyItem(at:binary,to:peer)
            var requests = 0
            var stop:PaintStop!
            let manual = ["approve","deny","cancelled"].contains(scenario)
            stop = PaintStop(pages:scenario == "outside" ? [7] : [6],automatic:!manual) { item,pending in
                guard pending else { return }
                requests += 1
                precondition(item.page == 6 && !stop.canDispatch)
                if scenario == "cancelled" { stop.cancel() }
                else { item.decide(scenario != "deny") }
            }
            if scenario == "stopped" { stop.cancel() }
            var usage = PaintUsage()
            do {
                let data = try ACP(page:6,stop:stop,timeout:5,report:{_ in})
                    .run(input,program:peer,choice:.custom,customID:"test-model",usage:{usage = $0})
                precondition(["approve","auto"].contains(scenario) && data == output && usage.credits == "0.25")
                precondition((try? stop.claim(6)) == nil)
            } catch is PermissionDenied { precondition(scenario == "deny") }
            catch is CancellationError { precondition(["cancelled","stopped"].contains(scenario)) }
            catch { precondition(["unknown","missing","foreign","duplicate","ambiguous","wrong-id","outside"].contains(scenario),error.localizedDescription) }
            let files = try fm.contentsOfDirectory(atPath:folder.path)
            let marker = ["approve":"allowed-1","auto":"allowed-1","deny":"denied","duplicate":"blocked","wrong-id":"cancelled-1"][scenario] ?? "cancelled-1"
            if ["unknown","outside","stopped"].contains(scenario) { precondition(files == ["mock"]) }
            else { precondition(files.contains(marker),"\(scenario) \(files)") }
            precondition(requests == (manual ? 1 : 0))
            print("PASS:",scenario)
        }
        let zero = try PaintUsage.parse(Data(#"{"totalNanoAiu":0,"modelMetrics":{"a":{"usage":{"inputTokens":0,"outputTokens":0}}}}"#.utf8))
        precondition(zero == PaintUsage(input:0,output:0,nano:0))
        let legacy = try PaintUsage.parse(Data(#"{"totalPremiumRequestCost":12,"agentMetrics":{"main":{"inputTokens":87}}}"#.utf8))
        precondition(legacy == PaintUsage())
        let mixed = try PaintUsage.parse(Data(#"{"modelMetrics":{"a":{"totalNanoAiu":30,"usage":{"inputTokens":100,"outputTokens":7}},"b":{"usage":{"inputTokens":4}}}}"#.utf8))
        precondition(mixed == PaintUsage(input:104,output:7,nano:30,partial:true))
        precondition((try? SessionChoice.custom.arguments("--allow-all")) == nil)
    }
}
