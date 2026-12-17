import AssistantCore
import Foundation

// First tools for `ua-cli agent`. Mail tools reuse mailscan/sabai_ask.swift --tool (read-only Gmail).

let mailscanDir = ProcessInfo.processInfo.environment["SABAI_MAILSCAN"].map { URL(fileURLWithPath: $0) }
    ?? URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../mailscan").standardized

func mailTool(_ name: String, _ summary: String, _ key: String) -> AgentTool {
    AgentTool(name: name, summary: summary, kind: .read, personal: true) { _ in
        try await ToolProcess.run(["swift", "sabai_ask.swift", "--tool", key], in: mailscanDir)
    }
}

func googleTool(_ name: String, _ summary: String, _ action: String, kind: AgentTool.Kind, personal: Bool,
                undo: String? = nil, check: String? = nil, script: String = "google_act.py", properties: [String: Any], required: [String]) -> AgentTool {
    let schema: [String: Any] = ["type": "object", "properties": properties, "required": required]
    func call(_ action: String, _ args: [String: Any]) async throws -> String {
        let json = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return try await ToolProcess.run(["python3", script, action], in: mailscanDir, input: json)
    }
    return AgentTool(name: name, summary: summary, schema: schema, kind: kind, personal: personal, undo: undo,
                     check: check.map { action in { try await call(action, $0).trimmingCharacters(in: .whitespacesAndNewlines) } }) {
        try await call(action, $0)
    }
}

let text: [String: Any] = ["type": "string"]
let undoHint = "가능 — undo_action 도구로 Sabai가 만든 것만 삭제"

let agentTools: [AgentTool] = [
    googleTool("mail_search", "Gmail 검색(Gmail 검색어 문법). 최대 10통의 id·날짜·보낸 사람·제목만 돌려준다", "search",
               kind: .read, personal: true, properties: ["query": text], required: ["query"]),
    googleTool("calendar_list", "Google 캘린더 일정을 본다. start·end는 2026-12-10 형식(이 맥의 시간대), 없으면 오늘", "events",
               kind: .read, personal: true, properties: ["start": text, "end": text], required: []),
    googleTool("calendar_add", "Google 캘린더에 일정을 추가한다. 시간은 2026-12-10T15:00 형식(이 맥의 시간대)", "calendar",
               kind: .act, personal: true, undo: undoHint,
               properties: ["title": text, "start": text, "end": text, "location": text], required: ["title", "start", "end"]),
    googleTool("mail_draft", "Gmail 임시보관함에 초안을 저장한다(보내지 않음). 답장이면 reply_to에 mail_search의 id(받는 사람은 원래 보낸 사람으로 자동), 새 메일이면 to·subject. 주소를 지어내지 않는다", "draft",
               kind: .act, personal: true, undo: undoHint, check: "draft_check",
               properties: ["reply_to": text, "to": text, "subject": text, "body": text], required: ["body"]),
    googleTool("undo_action", "Sabai가 만든 일정·초안을 삭제해 되돌린다. id가 없으면 가장 최근 것", "undo",
               kind: .act, personal: true, properties: ["id": text], required: []),
    googleTool("cancel_links", "돈 찾기 결과에서 구독 해지·관리 링크를 본다(보낸 회사 도메인 링크만). 여는 것은 open_url", "links",
               kind: .read, personal: true, properties: ["service": text], required: []),
    googleTool("mail_thread_summary", "메일 하나가 속한 스레드를 이 맥의 로컬 모델로 요약한다(메일 원문은 맥 밖으로 안 나감). id는 mail_search의 id", "thread",
               kind: .read, personal: true, properties: ["id": text], required: ["id"]),
    googleTool("alert_mute", "보낸 회사 도메인(예: netflix.com)의 돈 알림·아침 브리핑 항목을 끈다. 유지할 구독이나 잘못 잡힌 곳", "mute",
               kind: .act, personal: false, undo: "가능 — alert_unmute 도구로 다시 켬", script: "watch.py",
               properties: ["domain": text], required: ["domain"]),
    googleTool("alert_unmute", "alert_mute로 끈 도메인의 알림을 다시 켠다", "unmute",
               kind: .act, personal: false, undo: "가능 — alert_mute 도구로 다시 끔", script: "watch.py",
               properties: ["domain": text], required: ["domain"]),
    mailTool("money_scan", "메일에서 최근 12개월 결제·구독·새는 돈, 월별·서비스별 결제 합계를 찾는다", "money"),
    mailTool("account_map", "메일에서 가입한 서비스·계정 목록을 만든다", "account"),
    mailTool("login_status", "Google 로그인 상태를 확인한다", "login"),
    AgentTool(name: "open_url", summary: "브라우저에서 웹 주소를 연다",
              schema: ["type": "object", "properties": ["url": ["type": "string"]], "required": ["url"]],
              kind: .act, personal: false) { args in
        guard let text = args["url"] as? String, let url = URL(string: text), ["http", "https"].contains(url.scheme ?? "") else {
            throw NSError(domain: "open_url", code: 1, userInfo: [NSLocalizedDescriptionKey: "http/https 주소만 열 수 있습니다"])
        }
        _ = try await ToolProcess.run(["open", url.absoluteString])
        return "열었습니다: \(url.absoluteString)"
    },
]

func askUser(_ question: String) async -> Bool {
    fputs("\n[승인 필요] \(question)\n진행할까요? (응/아니) ", stderr)
    let answer = readLine()?.trimmingCharacters(in: .whitespaces).lowercased() ?? ""
    return ["응", "네", "예", "y", "yes"].contains(answer)
}
