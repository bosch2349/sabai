// 맥 내장 Apple 모델로 메일 후보를 다시 분류한다. 입력: 한 줄에 JSON 하나 {"subject","sender","snippet"}.
// 출력: 한 줄에 라벨 하나. 모델을 쓸 수 없으면 종료 코드 2.
import Foundation
import FoundationModels

@Generable
enum MailKind: String {
    case trial_ending, price_change, refund, points_expiring, subscription, receipt, none
}

@Generable
struct Verdict {
    @Guide(description: "이 메일이 무슨 일인지 한 문장 요약 (광고인지, 실제 결제·환불·요금 변경인지)")
    var summary: String
    var kind: MailKind
}

let instructions = """
메일이 사용자의 돈과 관련된 어떤 종류인지 고른다.
trial_ending=무료체험 종료 예정, price_change=이용 중인 서비스의 요금 인상·변경, refund=환불 처리,
points_expiring=포인트·마일리지·쿠폰 소멸 예정, subscription=정기결제·구독 갱신 결제,
receipt=일회성 결제·주문 영수증, none=광고·할인 홍보·배송 안내·뉴스레터 등 그 밖의 모든 것.
광고·홍보 메일은 '구독','무료','가격' 같은 단어가 있어도 none.
"""

func classify(_ line: String) async -> String {
    guard let data = line.data(using: .utf8),
          let item = try? JSONSerialization.jsonObject(with: data) as? [String: String] else { return "none" }
    let prompt = "발신: \(item["sender"] ?? "")\n제목: \(item["subject"] ?? "")\n본문 앞부분: \(item["snippet"] ?? "")"
    for _ in 0..<2 {  // 가끔 생성이 실패하므로 한 번 더 시도
        let session = LanguageModelSession(instructions: instructions)
        let options = GenerationOptions(sampling: .greedy)
        if let answer = try? await session.respond(to: prompt, generating: Verdict.self, options: options) {
            return answer.content.kind.rawValue
        }
    }
    return "error"
}

guard case .available = SystemLanguageModel.default.availability else {
    FileHandle.standardError.write("Apple 내장 모델을 쓸 수 없음: \(SystemLanguageModel.default.availability)\n".data(using: .utf8)!)
    exit(2)
}
while let line = readLine() {
    print(await classify(line))
}
