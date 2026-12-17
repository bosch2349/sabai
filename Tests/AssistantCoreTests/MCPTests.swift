import XCTest
@testable import AssistantCore

/// Runs the MCP client against a tiny stdio server written in Python (no network, no packages).
final class MCPTests: XCTestCase {
    static let server = #"""
import sys, json
for line in sys.stdin:
    m = json.loads(line)
    if "id" not in m: continue
    meth = m["method"]
    if meth == "initialize":
        r = {"protocolVersion": m["params"]["protocolVersion"], "capabilities": {"tools": {}}, "serverInfo": {"name": "stub", "version": "1"}}
    elif meth == "tools/list":
        print(json.dumps({"jsonrpc": "2.0", "method": "notifications/message", "params": {}}), flush=True)
        r = {"tools": [{"name": "search_files", "description": "파일 검색", "inputSchema": {"type": "object"}}]}
    elif meth == "tools/call":
        q = m["params"]["arguments"].get("query", "")
        r = {"content": [{"type": "text", "text": "found: " + q}]}
    else:
        print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "error": {"code": -32601, "message": "no"}}), flush=True); continue
    print(json.dumps({"jsonrpc": "2.0", "id": m["id"], "result": r}), flush=True)
"""#

    func testListAndCall() throws {
        let script = FileManager.default.temporaryDirectory.appendingPathComponent("stub_mcp.py")
        try Self.server.write(to: script, atomically: true, encoding: .utf8)
        let client = MCPClient(config: MCPServerConfig(name: "stub", command: "python3", args: ["-I", script.path]))
        try client.start()
        defer { client.stop() }
        XCTAssertEqual(try client.listTools().map(\.name), ["search_files"])
        XCTAssertEqual(try client.callTool("search_files", argumentsJSON: #"{"query":"계약서"}"#), "found: 계약서")
    }

    func testMissingServerFails() {
        let client = MCPClient(config: MCPServerConfig(name: "x", command: "definitely-not-a-command-xyz"))
        XCTAssertThrowsError(try client.start(timeout: 3))
    }
}
