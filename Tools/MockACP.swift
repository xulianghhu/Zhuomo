import Foundation

// Offline ACP peer. No model, network or command execution.
typealias JSON = [String:Any]
let executable = URL(fileURLWithPath:CommandLine.arguments[0])
let dir = executable.deletingLastPathComponent()
let scenario = dir.lastPathComponent
let sid = UUID().uuidString.lowercased()
let args = CommandLine.arguments.dropFirst()
precondition(args.prefix(3).elementsEqual(["--acp","--stdio","--available-tools=image_generation"]))
precondition(!args.contains { $0.contains("--allow") || $0 == "-p" })
let model = args.first { $0.hasPrefix("--model=") }.map { String($0.dropFirst(8)) } ?? "default"
func emit(_ json:JSON) {
    let data = try! JSONSerialization.data(withJSONObject:json.merging(["jsonrpc":"2.0"]){a,_ in a})
    FileHandle.standardOutput.write(data.prefix(7))
    FileHandle.standardOutput.write(data.dropFirst(7)+Data([10]))
}
func read() -> JSON {
    guard let s = readLine() else { exit(0) }
    return try! JSONSerialization.jsonObject(with:Data(s.utf8)) as! JSON
}
func update(_ fields:JSON) { emit(["method":"session/update","params":["sessionId":sid,"update":fields] as JSON]) }
func mark(_ name:String) { try! Data().write(to:dir.appendingPathComponent(name),options:.withoutOverwriting) }
precondition(read()["method"] as? String == "initialize")
emit(["id":1,"result":["protocolVersion":1,"agentCapabilities":["promptCapabilities":["image":true],"sessionCapabilities":["close":[:]]] as JSON] as JSON])
precondition(read()["method"] as? String == "session/new")
if ["temporary","exhaust","backoff","auth","blocked","after","retouch"].contains(scenario) {
    let attempt = try FileManager.default.contentsOfDirectory(atPath:dir.path).filter { $0.hasPrefix("attempt") }.count+1
    mark("attempt-\(attempt)")
    if ["exhaust","backoff","auth"].contains(scenario) || (scenario == "temporary" && attempt < 4) {
        emit(["id":2,"error":["code":-32603,"message":scenario == "auth" ? "Authentication required" : "EAI_AGAIN"] as JSON])
        exit(0)
    }
}
emit(["id":2,"result":["sessionId":sid,"configOptions":[["id":"allow_all","currentValue":"off"],["id":"model","currentValue":model]]] as JSON])
let request = read()
precondition(request["method"] as? String == "session/prompt")
let params = request["params"] as! JSON
precondition(params["sessionId"] as? String == sid)
let blocks = params["prompt"] as! [[String:String]]
precondition(blocks.count == 2 && blocks[1]["mimeType"] == "image/png")
let image = Data(base64Encoded:blocks[1]["data"]!)!
if scenario == "retouch" {
    let prompt = blocks[0]["text"]!
    precondition(prompt.contains("image_generation") && prompt.contains("manga page") &&
                 prompt.contains("Extend existing background") && prompt.contains("identity"))
} else { precondition(!blocks[0]["text"]!.contains("Lightly refine")) }
let root = dir.deletingLastPathComponent()
var page = 1
var nano = 250000000
let parallel = ["abort","complete","stop"].contains(scenario)
let demo = executable.lastPathComponent == "demo-cli"
if parallel {
    page = (1...5).first { (try? Data(contentsOf:root.appendingPathComponent("source-\($0).png"))) == image }!
    nano = page
    mark("started-\(page)")
} else if ["cancel","failure","success"].contains(scenario) {
    let log = dir.appendingPathComponent("calls")
    var data = (try? Data(contentsOf:log)) ?? Data()
    data.append(Data("submitted\n".utf8))
    try data.write(to:log)
    page = data.filter { $0 == 10 }.count
} else if demo {
    precondition(model == "mai-code-2-flash")
    nano = 1250000000
}
let call = "tool-\(sid)"
let named = scenario == "unknown" ? "shell" : "image_generation"
if scenario != "missing" {
    update(["sessionUpdate":"tool_call","toolCallId":call,"name":named,"title":"image_generation","status":"pending"])
}
var options = [["kind":"allow_always","optionId":"never"],["kind":"reject_once","optionId":"no-"+sid],["kind":"allow_once","optionId":"yes-"+sid]]
if scenario == "ambiguous" { options.append(["kind":"allow_once","optionId":"other"]) }
let permission:JSON = ["id":"r-"+sid,"method":"session/request_permission",
    "params":["sessionId":scenario == "foreign" ? "foreign" : sid,"toolCall":["toolCallId":scenario == "wrong-id" ? "other" : call],"options":options] as JSON]
if scenario != "timeout" {
    emit(permission)
    let reply = read()
    precondition(reply["id"] as? String == "r-"+sid)
    let decision = (reply["result"] as! JSON)["outcome"] as! [String:String]
    if decision["outcome"] == "cancelled" { mark("cancelled-\(page)"); exit(0) }
    if decision["optionId"] == "no-"+sid { mark("denied"); exit(0) }
    precondition(decision["optionId"] == "yes-"+sid && decision["outcome"] == "selected")
    if !demo || !FileManager.default.fileExists(atPath:dir.appendingPathComponent("demo-used").path) { mark("allowed-\(page)") }
    if scenario == "duplicate" {
        emit(permission)
        let end = (read()["result"] as! JSON)["outcome"] as! [String:String]
        precondition(end["outcome"] == "cancelled")
        mark("blocked"); exit(0)
    }
}
if !demo || !FileManager.default.fileExists(atPath:dir.appendingPathComponent("demo-used").path) {
    let usage:JSON = ["totalNanoAiu":nano,"modelMetrics":["m":["usage":["inputTokens":23,"outputTokens":7]]]]
    emit(["method":"github.com/copilot/sessionEvent","params":["sessionId":sid,"type":"session.usage_checkpoint","data":usage] as JSON])
}
if demo {
    if FileManager.default.fileExists(atPath:dir.appendingPathComponent("demo-used").path) { sleep(8); exit(1) }
    mark("demo-used"); sleep(4)
}
if scenario == "blocked" {
    let content:JSON = ["type":"content","content":["type":"text","text":"image_generation_content_blocked: blocked"]]
    update(["sessionUpdate":"tool_call_update","toolCallId":call,"status":"failed","content":[content]])
    exit(0)
}
if scenario == "after" {
    emit(["id":3,"error":["code":-32603,"message":"ECONNRESET"] as JSON])
    exit(0)
}
if scenario == "failure" && page == 2 { usleep(250000);exit(42) }
if scenario == "stop" && page == 1 { sleep(1);exit(42) }
if scenario == "stop" || (scenario == "cancel" && page == 2) { sleep(30);exit(1) }
if scenario == "complete" { usleep(page == 1 ? 2500000 : 250000) }
let file = demo ? dir.appendingPathComponent("fixture.png") :
    scenario == "detail-batch" ? dir.appendingPathComponent("painted.png") : root.appendingPathComponent("sample.png")
let result = try Data(contentsOf:file)
if ["approve","auto"].contains(scenario) {
    let block:JSON = ["type":"content","content":["type":"image","mimeType":"image/png","data":result.base64EncodedString()]]
    update(["sessionUpdate":"tool_call_update","toolCallId":call,"status":"completed","content":[block]])
} else {
    try result.write(to:URL(fileURLWithPath:"result.png"))
    update(["sessionUpdate":"tool_call_update","toolCallId":call,"status":"completed"])
}
emit(["id":3,"result":["stopReason":"end_turn"]])
precondition(read()["method"] as? String == "session/close")
emit(["id":4,"result":JSON()])
