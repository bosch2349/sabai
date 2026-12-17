import XCTest
@testable import AssistantCore

final class OutsideTests: XCTestCase {
    func testLunchIsForTheMap() {
        let lunch = Outside.place("난 그것보다 역삼동에서 맛있는 점심 파는곳을 10000원이내로 찾고 싶어")
        XCTAssertEqual(lunch, Outside(words: "역삼동 점심 맛집", isMap: true))
        XCTAssertEqual(lunch?.url.host, "map.naver.com")
        XCTAssertTrue(Outside.answer("점심 10000원이내").hasSuffix(Outside.noPrices))
        XCTAssertEqual(Outside.place("여기 근처 카페 추천해줘")?.words, "카페")
        let english = Outside.place("Find me a good lunch place in Yeoksam & around?")
        XCTAssertEqual(english?.words, "good lunch place in Yeoksam & around")
        XCTAssertEqual(english?.url.absoluteString, "https://www.google.com/maps/search/?api=1&query=good%20lunch%20place%20in%20Yeoksam%20%26%20around")
    }

    func testMailAndPlansStayWithTheMail() {
        for text in ["When is lunch with Mina?", "Find my hotel receipt", "Find the hotel reservation", "점심 약속 메일 찾아줘", "호텔 영수증 찾아줘", "What am I subscribed to?", "Did Mina mail me?", "Good morning"] {
            XCTAssertNil(Outside.place(text), text)
        }
    }

    func testOnlyOpenQuestionsGoToTheAIWhenNoMailWasFound() {
        for text in ["Any mail from Amazon?", "When do I meet Mina?", "What did Mina write?", "구독 뭐 있어?"] { XCTAssertTrue(Outside.isAboutMail(text), text) }
        for text in ["What is the capital of France?", "김치찌개 맛있게 끓이는 법 알려줘"] { XCTAssertFalse(Outside.isAboutMail(text), text) }
    }

    func testFactsOfTheDayNeverGoToTheAI() {
        for text in ["오늘 서울 날씨 어때?", "Tesla stock price?", "Any good cafes nearby?", "환율 알려줘"] { XCTAssertTrue(Outside.isLive(text), text) }
        for text in ["What is the capital of France?", "김치찌개 맛있게 끓이는 법 알려줘"] { XCTAssertFalse(Outside.isLive(text), text) }
        XCTAssertEqual(Outside.plain("**Hi** [Seoul](https://fake.example/x)\n\n\n\n* one https://fake.example"), "Hi Seoul\n\n- one")
        XCTAssertEqual(Outside.plain("김치를 " + String(repeating: "끓는 물에 담근 후 ", count: 9)), "")
    }

    func testTheRealModelAnswersOpenQuestions() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        guard #available(macOS 26, *) else { return }
        for text in ["김치찌개 맛있게 끓이는 법 알려줘", "What is the capital of France?", "친구 생일 선물 뭐가 좋을까?"] {
            print("Q \(text)\nA \(Outside.plain(try await SystemOpenChat.answer(text)))\n")
        }
    }
}
