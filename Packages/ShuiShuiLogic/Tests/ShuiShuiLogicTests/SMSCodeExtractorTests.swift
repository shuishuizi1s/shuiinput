import XCTest
@testable import ShuiShuiLogic

final class SMSCodeExtractorTests: XCTestCase {
    func testStandalonePureDigits() {
        XCTAssertEqual(SMSCodeExtractor.extract(from: "482910"), SMSVerificationCode(code: "482910", source: nil))
        XCTAssertEqual(SMSCodeExtractor.extract(from: "  7392 \n"), SMSVerificationCode(code: "7392", source: nil))
        XCTAssertEqual(SMSCodeExtractor.extract(from: "12345678"), SMSVerificationCode(code: "12345678", source: nil))
        XCTAssertEqual(SMSCodeExtractor.extract(from: "519-832"), SMSVerificationCode(code: "519832", source: nil))
        XCTAssertEqual(SMSCodeExtractor.extract(from: "519 832"), SMSVerificationCode(code: "519832", source: nil))
    }

    func testRejectsInvalidStandaloneStrings() {
        XCTAssertNil(SMSCodeExtractor.extract(from: ""))
        XCTAssertNil(SMSCodeExtractor.extract(from: "123"))
        XCTAssertNil(SMSCodeExtractor.extract(from: "13812345678"))
        XCTAssertNil(SMSCodeExtractor.extract(from: "A3F9K2"))
        XCTAssertNil(SMSCodeExtractor.extract(from: "今天天气不错"))
    }

    func testChineseSMSWithSourceAndNoise() {
        let alipay = "【支付宝】您的验证码是 482910，5分钟内有效，请勿泄露给他人。"
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: alipay),
            SMSVerificationCode(code: "482910", source: "支付宝")
        )

        let bank = "【招商银行】您尾号8848的储蓄卡消费1200元，动态验证码：604921，10分钟内有效，客服热线95555。"
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: bank),
            SMSVerificationCode(code: "604921", source: "招商银行")
        )

        let codeBeforeKeyword = "【美团】391048是您的登录验证码，请勿转发。"
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: codeBeforeKeyword),
            SMSVerificationCode(code: "391048", source: "美团")
        )

        let trailingSignature = "您的校验码为8274，3分钟内有效。[京东]"
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: trailingSignature),
            SMSVerificationCode(code: "8274", source: "京东")
        )
    }

    func testEnglishSMS() {
        let apple = "Your Apple ID verification code is: 519-832. Do not share it."
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: apple),
            SMSVerificationCode(code: "519832", source: nil)
        )

        let github = "[GitHub] Please use 904128 as your one-time passcode."
        XCTAssertEqual(
            SMSCodeExtractor.extract(from: github),
            SMSVerificationCode(code: "904128", source: "GitHub")
        )
    }

    func testRejectsNonOTPTextsWithNumbers() {
        XCTAssertNil(SMSCodeExtractor.extract(from: "【快递】您的包裹已到达菜鸟驿站，电话13800138000。"))
        XCTAssertNil(SMSCodeExtractor.extract(from: "【银行】您尾号8848的卡收入5000元，余额12345.67元。"))
        XCTAssertNil(SMSCodeExtractor.extract(from: "Please decode the 2026 report before 1800."))
        XCTAssertNil(SMSCodeExtractor.extract(from: "【平台】验证码为AB1234，请勿泄露。"))
    }
}
