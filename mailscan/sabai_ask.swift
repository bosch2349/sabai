// Sabai 에이전트: 한 문장 요청 → 맥 내장 모델이 도구를 골라 실행 → 답.
// 사용: swift sabai_ask.swift "새는 돈 있나 봐줘"
// 도구는 모두 읽기 전용. 메일 내용은 이 맥 밖으로 나가지 않는다.
import Foundation
import FoundationModels

let here = URL(fileURLWithPath: #filePath).deletingLastPathComponent()
let dataDir = ProcessInfo.processInfo.environment["UA_DATA_DIR"].map { URL(fileURLWithPath: $0, isDirectory: true) }
    ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/UniversalAssistant")
let reports = dataDir.appendingPathComponent("mailscan")
let reuseWithin: TimeInterval = 24 * 3600

func shell(_ args: [String]) -> String {
    let task = Process(), pipe = Pipe()
    task.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    task.arguments = args
    task.currentDirectoryURL = here
    task.standardOutput = pipe
    task.standardError = FileHandle.nullDevice
    try? task.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    task.waitUntilExit()
    let out = String(decoding: data, as: UTF8.self)
    return out.isEmpty ? "도구 실행 실패(종료 코드 \(task.terminationStatus))" : out   // empty tool output makes the model error
}

/// The account google_auth.py pinned for this data folder; never guessed from the Keychain (see signed_in there).
func signedInAccount() -> String? {
    let file = dataDir.appendingPathComponent("google_account")
    guard let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
    let address = text.trimmingCharacters(in: .whitespacesAndNewlines)
    let plain = "^[A-Za-z0-9._@+][A-Za-z0-9._@+-]*$"
    return address.range(of: plain, options: .regularExpression) == nil ? nil : address
}

extension URL {
    var modified: Date? { try? resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate }
}

func latestReport(prefix: String) -> URL? {
    let files = (try? FileManager.default.contentsOfDirectory(at: reports, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
    return files.filter { $0.lastPathComponent.hasPrefix(prefix) }
        .max { ($0.modified ?? .distantPast) < ($1.modified ?? .distantPast) }
}

/// Reuse today's report, otherwise run the scan script and read the file it wrote.
func report(prefix: String, command: [String]) -> String {
    var file = latestReport(prefix: prefix)
    if (file?.modified).map({ Date().timeIntervalSince($0) > reuseWithin }) ?? true {
        FileHandle.standardError.write("메일을 확인하는 중입니다(몇 분 걸릴 수 있음)…\n".data(using: .utf8)!)
        _ = shell(command)
        file = latestReport(prefix: prefix)
    }
    guard let file else { return "결과를 만들지 못했습니다." }
    return shell(["python3", "brief.py", file.path])   // counts + top items per section, sized for the on-device model
}

func prefix(_ kind: String, _ account: String) -> String {
    "\(kind)_\(account.replacingOccurrences(of: "@", with: "_at_"))_"   // trailing _: x.co must not match x.com
}

struct MoneyScan: Tool {
    let account: String
    let name = "moneyScan"
    let description = "돈 도구: 메일에서 정기결제·구독료, 구독료·요금·가격 인상, 무료체험 종료, 환불, 포인트 소멸, 결제 내역을 찾는다. 돈·결제·요금·구독료·환불 질문에 쓴다."
    @Generable struct Arguments {
        @Guide(description: "최근 몇 달을 볼지. 모르면 12") var months: Int
    }
    func call(arguments: Arguments) async throws -> String {
        report(prefix: prefix("report", account),
               command: ["python3", "mailscan.py", "scan", account, "--months", "\(max(1, arguments.months))"])
    }
}

struct AccountMap: Tool {
    let account: String
    let name = "accountMap"
    let description = "계정 도구: 가입한 사이트·서비스·금융기관 목록과 오래 안 쓴 계정(정리·탈퇴 후보)을 찾는다. 돈이 아니라 가입·계정·사이트 정리 질문에 쓴다."
    @Generable struct Arguments {
        @Guide(description: "최근 몇 달을 볼지. 모르면 120") var months: Int
    }
    func call(arguments: Arguments) async throws -> String {
        report(prefix: prefix("accounts", account),
               command: ["python3", "accounts.py", account, "--months", "\(max(1, arguments.months))"])
    }
}

struct LoginStatus: Tool {
    let account: String
    let name = "loginStatus"
    let description = "Google 로그인이 살아 있는지와 메일 수를 확인한다."
    @Generable struct Arguments {}
    func call(arguments: Arguments) async throws -> String {
        shell(["python3", "google_auth.py", "check", account])
    }
}

// Local model (Ollama, free): picks tools and polishes drafts — it won 7/7 at tool choice and invented nothing in drafts
//. Apple's model keeps the memory comparisons (6/6). Ollama off → Apple does everything.
let localModel = ProcessInfo.processInfo.environment["SABAI_LOCAL_MODEL"] ?? "qwen2.5:7b"

/// One structured field from the local model; nil when Ollama isn't running, the model is missing, or the reply doesn't parse.
func askLocal(_ system: String, _ user: String, field: String, schema: [String: Any]) async -> Any? {
    var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!)
    request.httpMethod = "POST"
    request.timeoutInterval = 120
    request.httpBody = try? JSONSerialization.data(withJSONObject: [
        "model": localModel, "stream": false, "options": ["temperature": 0],
        "format": ["type": "object", "properties": [field: schema], "required": [field]],
        "messages": [["role": "system", "content": system], ["role": "user", "content": user]]])
    guard let (data, _) = try? await URLSession.shared.data(for: request),
          let body = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
          let content = (body["message"] as? [String: Any])?["content"] as? String,
          let answer = try? JSONSerialization.jsonObject(with: Data(content.utf8)) as? [String: Any] else { return nil }
    return answer[field]
}

// Memory: only sentences the user explicitly asked to remember ("기억해").
// The model may *propose* that a new fact replaces an old one; only the user's "응" applies it. Old facts stay as history.
let memoryFile = ProcessInfo.processInfo.environment["SABAI_MEMORY"].map { URL(fileURLWithPath: $0) }
    ?? reports.deletingLastPathComponent().appendingPathComponent("memory.jsonl")
let pendingFile = memoryFile.appendingPathExtension("pending")
let declinedFile = memoryFile.appendingPathExtension("declined")   // pairs the user said to keep both of

func declined() -> [Pending] { readJSONLines(declinedFile, as: Pending.self) }

struct Memory: Codable { var text: String; var saved: String; var replacedBy: String? }
struct Pending: Codable { var text: String; var replaces: String }

func readJSONLines<T: Decodable>(_ url: URL, as: T.Type) -> [T] {
    ((try? String(contentsOf: url, encoding: .utf8)) ?? "").split(separator: "\n")
        .compactMap { try? JSONDecoder().decode(T.self, from: Data($0.utf8)) }
}

func writePrivate(_ text: String, to url: URL) {
    try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    try? text.write(to: url, atomically: true, encoding: .utf8)
    try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
}

func entries() -> [Memory] { readJSONLines(memoryFile, as: Memory.self) }

func saveEntries(_ list: [Memory]) {
    writePrivate(list.compactMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
        .map { $0 + "\n" }.joined(), to: memoryFile)
}

func memories() -> [String] { entries().filter { $0.replacedBy == nil }.map(\.text) }

func today() -> String {
    let format = DateFormatter()
    format.dateFormat = "yyyy-MM-dd"   // local date, not UTC
    return format.string(from: Date())
}

func strip(_ text: String, _ words: [String]) -> String {
    var out = text
    for word in words { out = out.replacingOccurrences(of: word, with: "") }
    return out.trimmingCharacters(in: CharacterSet(charactersIn: " ,.!?"))
}

/// True when `text` shares a word (first two letters) with `query`.
func overlaps(_ text: String, _ query: String) -> Bool {
    let words = query.split(whereSeparator: { " ,.?!".contains($0) }).filter { $0.count >= 2 }
    return words.contains { text.contains($0.prefix(2)) }
}

@Generable
struct Comparison {
    @Guide(description: "새 문장이 말하는 대상. 서비스·상품의 정확한 이름까지 (예: 유튜브 뮤직, 쿠팡 배송지)")
    var newTarget: String
    @Guide(description: "기존 기억이 말하는 대상. 정확한 이름까지")
    var oldTarget: String
    @Guide(description: "두 대상이 완전히 같은 것인가")
    var sameTarget: Bool
}

/// Asks the on-device model, one old memory at a time, whether the new fact is about the same target. Any failure → nil (just add, never delete).
func conflicting(_ fact: String) async -> String? {
    for old in memories() where overlaps(old, fact) {
        if await sameTarget(fact, old) { return old }   // ask whenever the target matches; the user decides
    }
    return nil
}

func sameTarget(_ new: String, _ old: String) async -> Bool {
    let session = LanguageModelSession(instructions: "두 문장이 같은 대상에 대한 결정인지 비교한다. 이름이 일부만 같으면 다른 대상이다.")
    let prompt = "새 문장: \(new)\n기존 기억: \(old)"
    return (try? await session.respond(to: prompt, generating: Comparison.self,
                                       options: GenerationOptions(sampling: .greedy)).content.sameTarget) ?? false
}

@Generable
struct Target {
    @Guide(description: "문장이 말하는 서비스·상품·대상의 이름만. 동작·요금제·날짜는 빼고 (예: 유튜브 프리미엄, 쿠팡 와우, 넷플릭스)")
    var name: String
}

func targetName(_ text: String) async -> String? {
    let session = LanguageModelSession(instructions: "문장에서 대상 이름만 뽑는다.")
    let name = try? await session.respond(to: text, generating: Target.self,
                                          options: GenerationOptions(sampling: .greedy)).content.name
    return name.map { $0.lowercased().filter { !$0.isWhitespace } }.flatMap { $0.isEmpty ? nil : $0 }
}

/// Second look, with a different method than at save time: the model only names each memory's target,
/// code groups equal names. Returns the first older/newer pair about the same target, if any.
func overlappingPair() async -> (old: String, new: String)? {
    var seen: [String: String] = [:]
    for memory in memories() {
        guard let name = await targetName(memory) else { continue }
        if let old = seen[name], !declined().contains(where: { $0.replaces == old && $0.text == memory }) { return (old, memory) }
        seen[name] = memory
    }
    return nil
}

func remember(_ fact: String) async -> String {
    if let old = await conflicting(fact) {
        writePrivate(String(decoding: try! JSONEncoder().encode(Pending(text: fact, replaces: old)), as: UTF8.self), to: pendingFile)
        return "예전에 '\(old)'라고 기억해 두었습니다. 새 내용으로 바꿀까요? (응 / 아니 = 둘 다 기억)"
    }
    saveEntries(entries() + [Memory(text: fact, saved: today())])
    return "기억했습니다: \(fact)"
}

/// Short yes/no replies only, so "네이버 메일 봐줘" is never read as "네". nil = not a reply.
func reply(_ q: String) -> Bool? {
    let word = q.trimmingCharacters(in: CharacterSet(charactersIn: " .!~"))
    if ["응", "네", "예", "그래", "좋아", "바꿔", "올려", "응 바꿔", "응 올려"].contains(word) { return true }
    if ["아니", "아니야", "아니요", "아뇨", "싫어", "취소"].contains(word) { return false }
    return nil
}

/// Applies or declines a pending replacement. Returns nil if there is none or the reply isn't yes/no.
func answerPending(_ q: String) -> String? {
    guard let pending = readJSONLines(pendingFile, as: Pending.self).first else { return nil }
    guard let yes = reply(q) else { return nil }
    var list = entries()
    if yes, let i = list.firstIndex(where: { $0.text == pending.replaces && $0.replacedBy == nil }) { list[i].replacedBy = pending.text }
    let alreadySaved = list.contains { $0.text == pending.text && $0.replacedBy == nil }
    if !yes && alreadySaved {
        let line = String(decoding: try! JSONEncoder().encode(pending), as: UTF8.self)
        writePrivate(declined().compactMap { try? String(decoding: JSONEncoder().encode($0), as: UTF8.self) }
            .map { $0 + "\n" }.joined() + line + "\n", to: declinedFile)
    }
    saveEntries(alreadySaved ? list : list + [Memory(text: pending.text, saved: today())])
    try? FileManager.default.removeItem(at: pendingFile)
    return yes ? "정리했습니다: \(pending.text) (예전 기억은 이력으로 남김)" : "둘 다 기억합니다: \(pending.text)"
}

func forget(_ q: String) -> String {
    let target = strip(q, ["잊어줘", "잊어 줘", "잊어버려", "잊어"])
    let all = target.isEmpty || target.hasPrefix("다") || target.hasPrefix("전부")
    let gone = entries().filter { $0.replacedBy == nil && (all || overlaps($0.text, target)) }.map(\.text)
    saveEntries(all ? [] : entries().filter { !gone.contains($0.text) && !gone.contains($0.replacedBy ?? "") })
    return gone.isEmpty ? "그런 기억은 없습니다." : "잊었습니다: " + gone.joined(separator: " / ")
}

func listMemories() async -> String {
    let all = entries()
    let lines = all.filter { $0.replacedBy == nil }.map { m -> String in
        let before = all.filter { $0.replacedBy == m.text }.map(\.text)
        return "- \(m.text) (\(m.saved))" + (before.isEmpty ? "" : " — 예전: " + before.joined(separator: " / "))
    }
    guard !lines.isEmpty else { return "기억하고 있는 것이 없습니다." }
    guard let pair = await overlappingPair() else { return lines.joined(separator: "\n") }
    writePrivate(String(decoding: try! JSONEncoder().encode(Pending(text: pair.new, replaces: pair.old)), as: UTF8.self), to: pendingFile)
    return lines.joined(separator: "\n") +
        "\n\n같은 대상으로 보이는 기억이 있습니다: '\(pair.old)' → '\(pair.new)'. 예전 것을 이력으로 돌릴까요? (응 / 아니)"
}

// Posting to X: the model only drafts; nothing goes out without the user's "응".
// ponytail: dry-run only. Step 2 plugs the X API into send(); until then every "응" is logged as 시험.
let postDir = memoryFile.deletingLastPathComponent()
let postPending = postDir.appendingPathComponent("post.pending")
let postLog = postDir.appendingPathComponent("posts.jsonl")
let postTriggers = ["X에 올려", "x에 올려", "엑스에 올려", "트위터에 올려", "트윗해"]

struct Post: Codable { var text: String; var date: String; var mode: String }

/// X counts most Latin text as 1 and Korean/CJK/emoji as 2; the limit is 280.
/// ponytail: URLs count as 23 on X but are counted by length here; fine while posts carry no links.
func xLength(_ text: String) -> Int {
    let light: [ClosedRange<UInt32>] = [0...4351, 8192...8205, 8208...8223, 8242...8247]
    return text.unicodeScalars.reduce(0) { sum, c in sum + (light.contains { $0.contains(c.value) } ? 1 : 2) }
}

/// The user's own words; only reported speech "~다고" turns into "~다.".
func postText(_ q: String) -> String {
    var text = strip(q, postTriggers.flatMap { [$0 + "줘", $0 + " 줘", $0] })
        .trimmingCharacters(in: CharacterSet(charactersIn: " :\"'“”‘’"))
    if text.hasSuffix("다고") { text = String(text.dropLast()) + "." }
    return text
}

/// Local model smooths the wording. Apple's model is not used for drafts: it invented content and tripped guardrails.
func polish(_ text: String) async -> String? {
    await askLocal("사용자의 문장을 X 게시글로 자연스럽게 다듬는다. 한국어 한두 문장. 사용자가 말하지 않은 사실·숫자·링크·해시태그·질문은 넣지 않는다.",
                   text, field: "text", schema: ["type": "string"]) as? String
}

struct PostDraft: Codable { var text: String; var original: String }

func preparePost(_ q: String) async -> String {
    let original = postText(q)
    guard !original.isEmpty else { return "무엇을 올릴지 같이 말해 주세요." }
    guard xLength(original) <= 280 else { return "X 기준 \(xLength(original))/280이라 너무 깁니다. 줄여서 다시 말해 주세요." }
    let polished = await polish(original).flatMap { xLength($0) <= 280 && !$0.isEmpty ? $0 : nil } ?? original
    writePrivate(String(decoding: try! JSONEncoder().encode(PostDraft(text: polished, original: original)), as: UTF8.self), to: postPending)
    let choices = polished == original ? "(응 / 아니)" : "(응 / 원문 = 내가 한 말 그대로 / 아니)\n원문: \(original)"
    let linkNote = polished.contains("http") ? "\n(링크가 들어간 글은 X API 비용이 건당 $0.20입니다.)" : ""
    return "이렇게 올릴까요? \(choices)\n\n\(polished)\n\n[X 기준 \(xLength(polished))/280]\(linkNote)"
}

func send(_ text: String) -> String {
    let line = String(decoding: try! JSONEncoder().encode(Post(text: text, date: today(), mode: "시험")), as: UTF8.self)
    let old = (try? String(contentsOf: postLog, encoding: .utf8)) ?? ""
    writePrivate(old + line + "\n", to: postLog)
    return "[시험 모드] X에는 올리지 않았습니다. 보낼 내용을 기록만 했습니다:\n\(text)"
}

/// Answers a pending draft if it is newer than any pending memory question. nil = not about the draft.
func answerPost(_ q: String) -> String? {
    guard let draft = readJSONLines(postPending, as: PostDraft.self).first,
          (postPending.modified ?? .distantPast) >= (pendingFile.modified ?? .distantPast) else { return nil }
    let original = q.trimmingCharacters(in: .whitespaces) == "원문"
    guard let yes = original ? true : reply(q) else { return nil }
    try? FileManager.default.removeItem(at: postPending)
    return yes ? send(original ? draft.original : draft.text) : "올리지 않았습니다. 초안은 버렸습니다."
}

/// Handles 기억해 / 잊어 / 뭐 기억 / pending 응·아니 without the answering model. nil = normal question.
func memoryCommand(_ q: String) async -> String? {
    if let reply = answerPost(q) { return reply }
    if let reply = answerPending(q) { return reply }
    if reply(q) != nil {
        return "지금 확인을 기다리는 것이 없습니다."
    }
    if postTriggers.contains(where: { q.contains($0) }) { return await preparePost(q) }
    if q.contains("기억해") {
        let fact = strip(q, ["기억해줘", "기억해 줘", "기억해"])
        return fact.isEmpty ? "무엇을 기억할지 같이 말해 주세요." : await remember(fact)
    }
    if q.contains("잊어") { return forget(q) }
    if q.contains("뭐 기억") || q.contains("기억하고 있") || q.contains("기억하는 거") { return await listMemories() }
    return nil
}

/// Memories sharing a word with the question; shown above the answer so they never get lost by the small model.
func relevantMemories(_ q: String) -> [String] { memories().filter { overlaps($0, q) } }

let memoryNote = memories().suffix(20).map { "- \($0)" }.joined(separator: "\n")

let instructions = """
너는 사용자의 맥에서 도는 개인 비서 Sabai다. 한국어로 짧게 답한다.
필요하면 도구를 불러 확인한 사실만 말한다. 도구 결과에 없는 내용은 추측하지 않는다.
해지·결제·메일 발송 같은 실행은 할 수 없다. 필요하면 사용자가 직접 할 일로 안내한다.
"""
let memoryPreamble = memoryNote.isEmpty ? "" :
    "사용자가 직접 정해 둔 사실(가장 먼저 확인하고 그대로 따른다. 이것으로 답할 수 있으면 도구를 부르지 않는다):\n\(memoryNote)\n\n"

let question = CommandLine.arguments.dropFirst().joined(separator: " ")
guard !question.isEmpty else { print("사용: swift sabai_ask.swift \"새는 돈 있나 봐줘\""); exit(1) }
if let reply = await memoryCommand(question) { print(reply); exit(0) }
let toolGuide = """
너는 개인 비서다. 사용자 질문에 맞는 도구 하나를 고른다.
money: 메일에서 정기결제·구독료, 요금·가격 인상, 무료체험 종료, 환불, 포인트 소멸, 결제 내역을 찾는다. 돈·결제·요금·구독료·환불 질문.
account: 가입한 사이트·서비스·금융기관 목록과 오래 안 쓴 계정(정리·탈퇴 후보)을 찾는다. 가입·계정·사이트 정리 질문.
login: Google 로그인이 살아 있는지와 메일 수를 확인한다.
none: 도구가 필요 없는 질문.
"""

/// Runs the tool the local model picked. Tool output is shown as brief.py wrote it, not re-told by a model.
/// ponytail: fixed look-back (12 / 120 months); parse "최근 N달" from the question if users ask for other ranges.
func runPicked(_ tool: String) async -> String {
    if tool == "none" {
        let answer = await askLocal(memoryPreamble + instructions, question, field: "answer", schema: ["type": "string"]) as? String
        return answer ?? "답을 만들지 못했습니다."
    }
    guard let account = signedInAccount() else { return "Google 로그인이 없습니다. 먼저: python3 google_auth.py login" }
    switch tool {
    case "money": return report(prefix: prefix("report", account), command: ["python3", "mailscan.py", "scan", account, "--months", "12"])
    case "account": return report(prefix: prefix("accounts", account), command: ["python3", "accounts.py", account, "--months", "120"])
    default: return shell(["python3", "google_auth.py", "check", account])
    }
}

// Direct mode for the multi-step agent (ua-cli agent): run one read tool, no model.
if CommandLine.arguments.count == 3, CommandLine.arguments[1] == "--tool",
   ["money", "account", "login"].contains(CommandLine.arguments[2]) {
    print(await runPicked(CommandLine.arguments[2])); exit(0)
}

if let tool = await askLocal(toolGuide, question, field: "tool",
                             schema: ["type": "string", "enum": ["money", "account", "login", "none"]]) as? String {
    FileHandle.standardError.write("[도구: \(tool) · \(localModel)]\n".data(using: .utf8)!)
    let pinned = relevantMemories(question)
    if !pinned.isEmpty { print("기억해 둔 것: " + pinned.joined(separator: " / ")) }
    print(await runPicked(tool))
    exit(0)
}
guard case .available = SystemLanguageModel.default.availability else {
    print("Apple 내장 모델을 쓸 수 없습니다: \(SystemLanguageModel.default.availability)"); exit(2)
}
guard let account = signedInAccount() else {
    print("Google 로그인이 없습니다. 먼저: python3 google_auth.py login"); exit(3)
}
// Reports quote mail subjects; default guardrails sometimes refuse them, and we only summarise the user's own data.
let model = SystemLanguageModel(guardrails: .permissiveContentTransformations)
let session = LanguageModelSession(
    model: model,
    tools: [MoneyScan(account: account), AccountMap(account: account), LoginStatus(account: account)],
    instructions: memoryPreamble + instructions)
do {
    let answer = try await session.respond(to: question, options: GenerationOptions(sampling: .greedy)).content
    let used = session.transcript.compactMap { entry -> String? in
        if case .toolCalls(let calls) = entry { return calls.map(\.toolName).joined(separator: ",") } else { return nil }
    }
    FileHandle.standardError.write("[도구: \(used.isEmpty ? "없음" : used.joined(separator: ","))]\n".data(using: .utf8)!)
    let pinned = relevantMemories(question)
    if !pinned.isEmpty { print("기억해 둔 것: " + pinned.joined(separator: " / ")) }
    print(answer)
} catch {
    print("답을 만들지 못했습니다: \(error)"); exit(4)
}
