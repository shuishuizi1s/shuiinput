#include "TrayApp.h"
#include "RimeEngine.h"

#include <shlobj.h>
#include <filesystem>
#include <fstream>
#include <sstream>

namespace shuishui::server {

namespace {

constexpr UINT kMsgTrayIcon = WM_APP + 1;
constexpr UINT kMsgUpdateCandidateUi = WM_APP + 2;

enum MenuId : UINT {
    kCmdModePinyin = 2001,
    kCmdModeFlypy = 2002,
    kCmdModeZrm = 2003,
    kCmdModeMspy = 2004,
    kCmdModeSogou = 2005,
    kCmdModeWubi = 2006,
    kCmdModeEnglish = 2007,
    kCmdOpenSettings = 2010,
    kCmdExit = 2099,
};

std::wstring GetExeDirectory() {
    wchar_t path[MAX_PATH] = {};
    GetModuleFileNameW(nullptr, path, MAX_PATH);
    std::wstring s(path);
    auto pos = s.find_last_of(L"\\/");
    return pos == std::wstring::npos ? L"." : s.substr(0, pos);
}

std::wstring GetAppDataRoot() {
    PWSTR appdata = nullptr;
    std::wstring root;
    if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_RoamingAppData, 0, nullptr, &appdata)) && appdata) {
        root = std::wstring(appdata) + L"\\ShuiShuiInput";
        CoTaskMemFree(appdata);
    } else {
        root = GetExeDirectory() + L"\\UserData";
    }
    std::error_code ec;
    std::filesystem::create_directories(root, ec);
    return root;
}

}  // namespace

TrayApp::TrayApp() = default;

TrayApp::~TrayApp() {
    if (pipe_server_) pipe_server_->Stop();
    if (nid_.hWnd) Shell_NotifyIconW(NIM_DELETE, &nid_);
    if (candidate_window_) candidate_window_->Destroy();
    if (msg_hwnd_) DestroyWindow(msg_hwnd_);
}

std::wstring TrayApp::GetConfigFilePath() const {
    return GetAppDataRoot() + L"\\preferences.json";
}

WinPreferences TrayApp::LoadPreferences() const {
    std::ifstream in(GetConfigFilePath());
    if (!in.is_open()) return WinPreferences{};
    std::ostringstream oss;
    oss << in.rdbuf();
    return WinPreferences::DeserializeJson(oss.str());
}

void TrayApp::SavePreferences(const WinPreferences& prefs) {
    std::ofstream out(GetConfigFilePath(), std::ios::trunc);
    if (out.is_open()) {
        out << prefs.SerializeJson();
    }
    if (pipe_server_) {
        pipe_server_->UpdatePreferences(prefs);
    }
    if (settings_window_) {
        settings_window_->SyncExternalPreferences(prefs);
    }
}

int TrayApp::Run(HINSTANCE hinst, bool open_settings_on_start) {
    hinst_ = hinst;

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &TrayApp::WndProc;
    wc.hInstance = hinst;
    wc.lpszClassName = kTrayClassName;
    RegisterClassExW(&wc);

    msg_hwnd_ = CreateWindowExW(0, kTrayClassName, L"ShuiShuiServer", 0, 0, 0, 0, 0,
                                HWND_MESSAGE, nullptr, hinst, this);
    if (!msg_hwnd_) return 1;

    // 1. 初始化 Rime 引擎（复用 RimeData，用户词库独立存放于 %APPDATA%\ShuiShuiInput\Rime）
    auto rime = std::make_shared<RimeEngine>();
    std::wstring shared_rime = GetExeDirectory() + L"\\RimeData";
    std::wstring user_rime = GetAppDataRoot() + L"\\Rime";
    rime->Initialize(shared_rime, user_rime);
    engine_ = rime;

    // 2. 创建 Direct2D 候选窗与设置窗
    candidate_window_ = std::make_unique<CandidateWindow>([this](int32_t idx) {
        if (pipe_server_) pipe_server_->SelectCandidateFromUi(idx);
    });
    candidate_window_->Create(hinst);

    settings_window_ = std::make_unique<SettingsWindow>([this](const WinPreferences& updated) {
        SavePreferences(updated);
    });

    // 3. 启动 Named Pipe 服务
    UiUpdateCallback ui_cb;
    ui_cb.on_composition_changed = [this](const CompositionState& st, const CaretRect& caret, bool has_caret) {
        {
            std::lock_guard<std::mutex> lock(ui_mu_);
            pending_state_ = st;
            pending_caret_ = caret;
            pending_has_caret_ = has_caret;
            pending_visible_ = true;
        }
        PostMessageW(msg_hwnd_, kMsgUpdateCandidateUi, 0, 0);
    };
    ui_cb.on_hide_candidates = [this]() {
        {
            std::lock_guard<std::mutex> lock(ui_mu_);
            pending_visible_ = false;
        }
        PostMessageW(msg_hwnd_, kMsgUpdateCandidateUi, 0, 0);
    };
    ui_cb.on_open_settings = [this]() {
        PostMessageW(msg_hwnd_, kMsgOpenSettings, 0, 0);
    };

    pipe_server_ = std::make_unique<PipeServer>(engine_, LoadPreferences(), std::move(ui_cb));
    pipe_server_->Start();

    // 4. 注册系统托盘图标
    nid_.cbSize = sizeof(nid_);
    nid_.hWnd = msg_hwnd_;
    nid_.uID = 1;
    nid_.uFlags = NIF_MESSAGE | NIF_ICON | NIF_TIP;
    nid_.uCallbackMessage = kMsgTrayIcon;
    nid_.hIcon = LoadIconW(nullptr, IDI_APPLICATION);
    lstrcpynW(nid_.szTip, L"\u7761\u7761\u8F93\u5165\u6CD5", ARRAYSIZE(nid_.szTip));
    Shell_NotifyIconW(NIM_ADD, &nid_);

    if (open_settings_on_start && settings_window_ && pipe_server_) {
        settings_window_->Show(hinst_, pipe_server_->GetPreferences());
    }

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
    return 0;
}

void TrayApp::ShowContextMenu() {
    HMENU menu = CreatePopupMenu();
    if (!menu) return;

    auto prefs = pipe_server_ ? pipe_server_->GetPreferences() : WinPreferences{};
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::Pinyin26 ? MF_CHECKED : 0), kCmdModePinyin, L"\u5168\u62FC");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::DoubleFlypy ? MF_CHECKED : 0), kCmdModeFlypy, L"\u5C0F\u9E64\u53CC\u62FC");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::DoubleZrm ? MF_CHECKED : 0), kCmdModeZrm, L"\u81EA\u7136\u7801\u53CC\u62FC");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::DoubleMspy ? MF_CHECKED : 0), kCmdModeMspy, L"\u5FAE\u8F6F\u53CC\u62FC");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::DoubleSogou ? MF_CHECKED : 0), kCmdModeSogou, L"\u641C\u72D7\u53CC\u62FC");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::Wubi86 ? MF_CHECKED : 0), kCmdModeWubi, L"\u7EAF 86 \u4E94\u7B14");
    AppendMenuW(menu, MF_STRING | (prefs.mode == InputMode::English ? MF_CHECKED : 0), kCmdModeEnglish, L"\u82F1\u6587");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kCmdOpenSettings, L"\u504F\u597D\u8BBE\u7F6E...");
    AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
    AppendMenuW(menu, MF_STRING, kCmdExit, L"\u9000\u51FA\u7761\u7761\u670D\u52A1");

    POINT pt{};
    GetCursorPos(&pt);
    SetForegroundWindow(msg_hwnd_);
    TrackPopupMenu(menu, TPM_RIGHTBUTTON, pt.x, pt.y, 0, msg_hwnd_, nullptr);
    DestroyMenu(menu);
}

LRESULT CALLBACK TrayApp::WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param) {
    TrayApp* self = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(l_param);
        self = static_cast<TrayApp*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        self->msg_hwnd_ = hwnd;
    } else {
        self = reinterpret_cast<TrayApp*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    return self ? self->HandleMessage(msg, w_param, l_param) : DefWindowProcW(hwnd, msg, w_param, l_param);
}

LRESULT TrayApp::HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param) {
    if (msg == kMsgTrayIcon) {
        if (l_param == WM_RBUTTONUP) {
            ShowContextMenu();
        } else if ((l_param == WM_LBUTTONUP || l_param == WM_LBUTTONDBLCLK) && settings_window_ && pipe_server_) {
            settings_window_->Show(hinst_, pipe_server_->GetPreferences());
        }
        return 0;
    }

    if (msg == kMsgOpenSettings) {
        if (settings_window_ && pipe_server_) {
            settings_window_->Show(hinst_, pipe_server_->GetPreferences());
        }
        return 0;
    }

    if (msg == kMsgUpdateCandidateUi) {
        CompositionState st;
        CaretRect caret{};
        bool has_caret = false;
        bool visible = false;
        {
            std::lock_guard<std::mutex> lock(ui_mu_);
            st = pending_state_;
            caret = pending_caret_;
            has_caret = pending_has_caret_;
            visible = pending_visible_;
        }
        if (candidate_window_) {
            if (visible) {
                auto style = pipe_server_ ? pipe_server_->GetPreferences().candidate_style : CandidateStyle::FloatingCapsule;
                candidate_window_->ShowState(st, style, caret, has_caret);
            } else {
                candidate_window_->Hide();
            }
        }
        return 0;
    }

    if (msg == WM_COMMAND && pipe_server_) {
        auto prefs = pipe_server_->GetPreferences();
        switch (LOWORD(w_param)) {
            case kCmdModePinyin:
                prefs.mode = InputMode::Pinyin26;
                prefs.last_chinese_mode = InputMode::Pinyin26;
                SavePreferences(prefs);
                return 0;
            case kCmdModeFlypy:
                prefs.mode = InputMode::DoubleFlypy;
                prefs.last_chinese_mode = InputMode::DoubleFlypy;
                SavePreferences(prefs);
                return 0;
            case kCmdModeZrm:
                prefs.mode = InputMode::DoubleZrm;
                prefs.last_chinese_mode = InputMode::DoubleZrm;
                SavePreferences(prefs);
                return 0;
            case kCmdModeMspy:
                prefs.mode = InputMode::DoubleMspy;
                prefs.last_chinese_mode = InputMode::DoubleMspy;
                SavePreferences(prefs);
                return 0;
            case kCmdModeSogou:
                prefs.mode = InputMode::DoubleSogou;
                prefs.last_chinese_mode = InputMode::DoubleSogou;
                SavePreferences(prefs);
                return 0;
            case kCmdModeWubi:
                prefs.mode = InputMode::Wubi86;
                prefs.last_chinese_mode = InputMode::Wubi86;
                SavePreferences(prefs);
                return 0;
            case kCmdModeEnglish:
                prefs.mode = InputMode::English;
                SavePreferences(prefs);
                return 0;
            case kCmdOpenSettings:
                if (settings_window_) settings_window_->Show(hinst_, prefs);
                return 0;
            case kCmdExit:
                PostQuitMessage(0);
                return 0;
            default:
                break;
        }
    }

    return DefWindowProcW(msg_hwnd_, msg, w_param, l_param);
}

}  // namespace shuishui::server
