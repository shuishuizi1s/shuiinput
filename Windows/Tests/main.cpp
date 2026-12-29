#include "shuishui/InputSession.h"
#include "shuishui/IpcProtocol.h"
#include "shuishui/MixedEnglishMatcher.h"
#include "shuishui/Preferences.h"
#include "shuishui/SmartPunctuation.h"
#include "shuishui/URLInputMatcher.h"

#include <iostream>
#include <memory>
#include <string>
#include <vector>

using namespace shuishui;

namespace {

int g_passed = 0;
int g_failed = 0;

#define CHECK(expr)                                                                         \
    do {                                                                                    \
        if (expr) {                                                                         \
            ++g_passed;                                                                     \
        } else {                                                                            \
            ++g_failed;                                                                     \
            std::cerr << "[FAIL] " << __FILE__ << ":" << __LINE__ << ": " #expr << "\n";    \
        }                                                                                   \
    } while (0)

class MockRimeEngine : public IInputEngine {
public:
    std::string active_schema;
    std::string buffer;
    std::optional<std::string> committed;

    bool SelectSchema(const std::string& schema_id) override {
        active_schema = schema_id;
        return true;
    }

    bool ProcessKey(int32_t keycode, int32_t /*mask*/) override {
        committed.reset();
        if (keycode == 0xFF08) {
            if (buffer.empty()) return false;
            buffer.pop_back();
            return true;
        }
        if (keycode >= 'a' && keycode <= 'z') {
            buffer.push_back(static_cast<char>(keycode));
            return true;
        }
        return false;
    }

    bool SelectCandidate(int32_t index) override {
        auto st = QueryState();
        if (index >= 0 && index < static_cast<int32_t>(st.candidates.size())) {
            committed = st.candidates[static_cast<size_t>(index)].text;
            buffer.clear();
            return true;
        }
        return false;
    }

    void ClearComposition() override {
        buffer.clear();
        committed.reset();
    }

    CompositionState QueryState() override {
        CompositionState st;
        if (committed.has_value()) {
            st.committed_text = committed;
            return st;
        }
        st.is_composing = !buffer.empty();
        st.preedit = buffer;
        st.caret_pos = static_cast<int32_t>(buffer.size());
        if (buffer == "nihao") {
            st.candidates = {{0, "\xE4\xBD\xA0\xE5\xA5\xBD", ""}, {1, "\xE6\x8B\x9F\xE5\xA5\xBD", ""}};
        } else if (buffer == "imya" && active_schema == "wubi86") {
            st.candidates = {{0, "\xE6\xB5\x8B\xE8\xAF\x95", ""}};
        } else if (buffer == "ggtt" && active_schema == "wubi86") {
            st.candidates = {{0, "\xE4\xBA\x94\xE7\xAC\x94", ""}, {1, "\xE6\x9D\xA5\xE6\x9D\xA5\xE5\xBE\x80\xE5\xBE\x80", ""}};
        } else if (buffer == "ios") {
            st.candidates = {{0, "\xE7\x88\xB1\xE5\x93\xA6\xE6\x96\xAF", ""}};
        } else if (!buffer.empty()) {
            st.candidates = {{0, "\xE5\x80\x99\xE9\x80\x89" + buffer, ""}};
        }
        return st;
    }
};

KeyEvent CharKey(char c) {
    KeyEvent ev;
    ev.vk_code = static_cast<uint32_t>(std::toupper(static_cast<unsigned char>(c)));
    ev.unicode_char = static_cast<char32_t>(c);
    return ev;
}

void TestSmartPunctuation() {
    // 汉字后：中文标点
    auto cn_comma = SmartPunctuation::MapPunctuation(',', true, false, true, false);
    CHECK(cn_comma.has_value() && *cn_comma == "\xEF\xBC\x8C");

    // 字母/数字后：英文标点（如 3.14, Mac,）
    auto en_dot = SmartPunctuation::MapPunctuation('.', true, false, true, true);
    CHECK(en_dot.has_value() && *en_dot == ".");

    // 关闭智能标点后恢复中文标点
    auto cn_dot = SmartPunctuation::MapPunctuation('.', true, false, false, true);
    CHECK(cn_dot.has_value() && *cn_dot == "\xE3\x80\x82");

    // 手动全角优先于智能标点
    auto wide_a = SmartPunctuation::MapPunctuation('A', false, true, true, true);
    CHECK(wide_a.has_value() && *wide_a == "\xEF\xBC\xA1");
}

void TestURLInputMatcher() {
    CHECK(URLInputMatcher::ShouldEnterURLMode("www", '.'));
    auto www = URLInputMatcher::Match("www.g", 5);
    CHECK(!www.empty() && www[0].text == "www.google.com");

    auto mail = URLInputMatcher::Match("test@q", 5);
    CHECK(!mail.empty() && mail[0].text == "test@qq.com");
}

void TestMixedEnglish() {
    auto matches = MixedEnglishMatcher::MatchPinyin("ios", 3);
    CHECK(!matches.empty() && matches[0].text == "iOS" && matches[0].is_exact);

    auto prefix = MixedEnglishMatcher::MatchPinyin("iph", 3);
    CHECK(!prefix.empty() && prefix[0].text == "iPhone" && !prefix[0].is_exact);
}

void TestSessionShiftAndModes() {
    auto engine = std::make_shared<MockRimeEngine>();
    WinPreferences prefs;
    InputSession session(engine, prefs);

    CHECK(engine->active_schema == "shuishui_pinyin");

    // 单按 Shift 切英文
    KeyEvent shift_down;
    shift_down.vk_code = vk::kLShift;
    shift_down.shift_down = true;
    session.HandleKey(shift_down);

    KeyEvent shift_up;
    shift_up.vk_code = vk::kLShift;
    shift_up.key_up = true;
    auto res = session.HandleKey(shift_up);
    CHECK(res.handled && res.mode_changed && res.current_mode == InputMode::English);

    // 再单按 Shift 回到全拼
    session.HandleKey(shift_down);
    res = session.HandleKey(shift_up);
    CHECK(res.handled && res.mode_changed && res.current_mode == InputMode::Pinyin26);
}

void TestSessionWubiFourCodeAutoCommit() {
    auto engine = std::make_shared<MockRimeEngine>();
    WinPreferences prefs;
    prefs.mode = InputMode::Wubi86;
    prefs.wubi_four_code_auto_commit = true;
    InputSession session(engine, prefs);

    session.HandleKey(CharKey('i'));
    session.HandleKey(CharKey('m'));
    session.HandleKey(CharKey('y'));
    auto r4 = session.HandleKey(CharKey('a'));
    CHECK(r4.handled && r4.commit_text.has_value() && *r4.commit_text == "\xE6\xB5\x8B\xE8\xAF\x95");

    // 重码 ggtt 不应自动上屏
    session.HandleKey(CharKey('g'));
    session.HandleKey(CharKey('g'));
    session.HandleKey(CharKey('t'));
    auto dup = session.HandleKey(CharKey('t'));
    CHECK(dup.handled && !dup.commit_text.has_value() && dup.ui_state.candidates.size() == 2);
}

void TestSessionURLAndMixedEnglish() {
    auto engine = std::make_shared<MockRimeEngine>();
    WinPreferences prefs;
    InputSession session(engine, prefs);

    // 中英混输：输入 ios -> 候选包含 iOS
    session.HandleKey(CharKey('i'));
    session.HandleKey(CharKey('o'));
    auto st = session.HandleKey(CharKey('s'));
    bool found_ios = false;
    for (const auto& c : st.ui_state.candidates) {
        if (c.text == "iOS") found_ios = true;
    }
    CHECK(found_ios);

    // 清空后输入 www.g -> 进入 URL 模式并候选 www.google.com
    KeyEvent esc;
    esc.vk_code = vk::kEscape;
    session.HandleKey(esc);

    session.HandleKey(CharKey('w'));
    session.HandleKey(CharKey('w'));
    session.HandleKey(CharKey('w'));
    auto dot = session.HandleKey(CharKey('.'));
    CHECK(dot.handled && dot.ui_state.mode_badge == "URL");
    auto g = session.HandleKey(CharKey('g'));
    CHECK(g.handled && !g.ui_state.candidates.empty() && g.ui_state.candidates[0].text == "www.google.com");

    // 退格两次回到纯字母 www，自动退出 URL 模式回到拼音
    KeyEvent bs;
    bs.vk_code = vk::kBackspace;
    session.HandleKey(bs);
    auto back = session.HandleKey(bs);
    CHECK(back.handled && back.ui_state.mode_badge != "URL");
}

void TestPreferencesAndIpcSerialization() {
    WinPreferences prefs;
    prefs.mode = InputMode::DoubleFlypy;
    prefs.candidate_style = CandidateStyle::SeamlessGrid;
    prefs.wubi_four_code_auto_commit = false;
    prefs.page_size = 7;

    auto json = prefs.SerializeJson();
    auto parsed = WinPreferences::DeserializeJson(json);
    CHECK(parsed.mode == InputMode::DoubleFlypy);
    CHECK(parsed.candidate_style == CandidateStyle::SeamlessGrid);
    CHECK(parsed.wubi_four_code_auto_commit == false);
    CHECK(parsed.page_size == 7);

    ipc::KeyEventRequest req;
    req.key = CharKey('a');
    req.has_caret = true;
    req.caret = {100, 200, 102, 224};
    auto payload = ipc::SerializeKeyEventRequest(req);
    auto frame = ipc::EncodeFrame(ipc::MessageType::KeyEvent, 42, payload);

    ipc::FrameHeader hdr;
    CHECK(ipc::DecodeHeader(frame.data(), frame.size(), hdr));
    CHECK(hdr.session_id == 42 && hdr.payload_size == payload.size());

    ipc::KeyEventRequest decoded_req;
    CHECK(ipc::DeserializeKeyEventRequest(frame.data() + sizeof(ipc::FrameHeader), hdr.payload_size, decoded_req));
    CHECK(decoded_req.key.unicode_char == 'a' && decoded_req.caret.left == 100 && decoded_req.has_caret);

    ipc::KeyResultResponse resp;
    resp.handled = true;
    resp.commit_text = "\xE4\xBD\xA0\xE5\xA5\xBD";
    resp.current_mode = InputMode::Pinyin26;
    auto resp_bytes = ipc::SerializeKeyResultResponse(resp);
    ipc::KeyResultResponse decoded_resp;
    CHECK(ipc::DeserializeKeyResultResponse(resp_bytes.data(), resp_bytes.size(), decoded_resp));
    CHECK(decoded_resp.handled && decoded_resp.commit_text.has_value() && *decoded_resp.commit_text == "\xE4\xBD\xA0\xE5\xA5\xBD");
}

}  // namespace

int main() {
    TestSmartPunctuation();
    TestURLInputMatcher();
    TestMixedEnglish();
    TestSessionShiftAndModes();
    TestSessionWubiFourCodeAutoCommit();
    TestSessionURLAndMixedEnglish();
    TestPreferencesAndIpcSerialization();

    std::cout << "ShuiShuiWinCoreTests: " << g_passed << " passed, " << g_failed << " failed.\n";
    return g_failed == 0 ? 0 : 1;
}
