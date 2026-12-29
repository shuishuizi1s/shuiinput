#include "RimeEngine.h"

#include "rime_api.h"

#include <filesystem>

namespace shuishui::server {

namespace {

using RimeGetApiFn = RimeApi* (*)();

std::string WideToUtf8(const std::wstring& w) {
    if (w.empty()) return {};
    int len = WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), nullptr, 0, nullptr, nullptr);
    if (len <= 0) return {};
    std::string out(static_cast<size_t>(len), '\0');
    WideCharToMultiByte(CP_UTF8, 0, w.data(), static_cast<int>(w.size()), out.data(), len, nullptr, nullptr);
    return out;
}

}  // namespace

RimeEngine::RimeEngine() = default;

RimeEngine::~RimeEngine() {
    Shutdown();
}

bool RimeEngine::Initialize(const std::wstring& shared_data_dir, const std::wstring& user_data_dir) {
    std::lock_guard<std::mutex> lock(mu_);
    if (ready_) return true;

    rime_dll_ = LoadLibraryW(L"rime.dll");
    if (!rime_dll_) {
        return false;
    }

    auto get_api = reinterpret_cast<RimeGetApiFn>(GetProcAddress(rime_dll_, "rime_get_api"));
    if (!get_api) {
        FreeLibrary(rime_dll_);
        rime_dll_ = nullptr;
        return false;
    }

    RimeApi* api = get_api();
    if (!api) {
        FreeLibrary(rime_dll_);
        rime_dll_ = nullptr;
        return false;
    }

    std::error_code ec;
    std::filesystem::create_directories(user_data_dir, ec);

    std::string shared_utf8 = WideToUtf8(shared_data_dir);
    std::string user_utf8 = WideToUtf8(user_data_dir);

    RIME_STRUCT(RimeTraits, traits);
    traits.shared_data_dir = shared_utf8.c_str();
    traits.user_data_dir = user_utf8.c_str();
    traits.distribution_name = "ShuiShuiInput";
    traits.distribution_code_name = "ShuiShuiWin";
    traits.distribution_version = "1.0.0";
    traits.app_name = "rime.shuishui.win";

    api->setup(&traits);
    api->initialize(&traits);
    if (api->start_maintenance(False)) {
        api->join_maintenance_thread();
    }

    session_id_ = static_cast<uintptr_t>(api->create_session());
    if (session_id_ == 0) {
        api->finalize();
        FreeLibrary(rime_dll_);
        rime_dll_ = nullptr;
        return false;
    }

    api_ = api;
    ready_ = true;
    return true;
}

void RimeEngine::Shutdown() {
    std::lock_guard<std::mutex> lock(mu_);
    if (ready_ && api_) {
        auto* api = static_cast<RimeApi*>(api_);
        if (session_id_ != 0) {
            api->destroy_session(static_cast<RimeSessionId>(session_id_));
            session_id_ = 0;
        }
        api->finalize();
        api_ = nullptr;
        ready_ = false;
    }
    if (rime_dll_) {
        FreeLibrary(rime_dll_);
        rime_dll_ = nullptr;
    }
}

bool RimeEngine::SelectSchema(const std::string& schema_id) {
    std::lock_guard<std::mutex> lock(mu_);
    if (!ready_ || !api_ || session_id_ == 0) return false;
    auto* api = static_cast<RimeApi*>(api_);
    return api->select_schema(static_cast<RimeSessionId>(session_id_), schema_id.c_str()) == True;
}

bool RimeEngine::ProcessKey(int32_t keycode, int32_t mask) {
    std::lock_guard<std::mutex> lock(mu_);
    if (!ready_ || !api_ || session_id_ == 0) return false;
    auto* api = static_cast<RimeApi*>(api_);
    return api->process_key(static_cast<RimeSessionId>(session_id_), keycode, mask) == True;
}

bool RimeEngine::SelectCandidate(int32_t index) {
    std::lock_guard<std::mutex> lock(mu_);
    if (!ready_ || !api_ || session_id_ == 0) return false;
    auto* api = static_cast<RimeApi*>(api_);
    return api->select_candidate(static_cast<RimeSessionId>(session_id_), static_cast<size_t>(index)) == True;
}

void RimeEngine::ClearComposition() {
    std::lock_guard<std::mutex> lock(mu_);
    if (!ready_ || !api_ || session_id_ == 0) return;
    auto* api = static_cast<RimeApi*>(api_);
    api->clear_composition(static_cast<RimeSessionId>(session_id_));
}

CompositionState RimeEngine::QueryState() {
    std::lock_guard<std::mutex> lock(mu_);
    CompositionState st;
    if (!ready_ || !api_ || session_id_ == 0) return st;
    auto* api = static_cast<RimeApi*>(api_);
    auto sid = static_cast<RimeSessionId>(session_id_);

    RIME_STRUCT(RimeCommit, commit);
    if (api->get_commit(sid, &commit)) {
        if (commit.text) {
            st.committed_text = std::string(commit.text);
        }
        api->free_commit(&commit);
        return st;
    }

    RIME_STRUCT(RimeContext, ctx);
    if (api->get_context(sid, &ctx)) {
        if (ctx.composition.length > 0 && ctx.composition.preedit) {
            st.is_composing = true;
            st.preedit = std::string(ctx.composition.preedit);
            st.caret_pos = ctx.composition.cursor_pos;
        }
        if (ctx.menu.num_candidates > 0 && ctx.menu.candidates) {
            st.candidates.reserve(static_cast<size_t>(ctx.menu.num_candidates));
            for (int i = 0; i < ctx.menu.num_candidates; ++i) {
                Candidate c;
                c.index = i;
                if (ctx.menu.candidates[i].text) {
                    c.text = ctx.menu.candidates[i].text;
                }
                if (ctx.menu.candidates[i].comment) {
                    c.comment = ctx.menu.candidates[i].comment;
                }
                st.candidates.push_back(std::move(c));
            }
        }
        api->free_context(&ctx);
    }
    return st;
}

}  // namespace shuishui::server
