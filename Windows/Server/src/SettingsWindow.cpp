#include "SettingsWindow.h"

#include <commctrl.h>

namespace shuishui::server {

namespace {

constexpr wchar_t kSettingsClass[] = L"ShuiShuiSettingsWindow";
constexpr int kIdSave = 1001;
constexpr int kIdClose = 1002;

}  // namespace

SettingsWindow::SettingsWindow(OnSaveCallback on_save)
    : on_save_(std::move(on_save)) {}

SettingsWindow::~SettingsWindow() {
    if (hwnd_) {
        DestroyWindow(hwnd_);
        hwnd_ = nullptr;
    }
}

void SettingsWindow::Show(HINSTANCE hinst, const WinPreferences& current) {
    prefs_ = current;
    if (hwnd_ && IsWindow(hwnd_)) {
        SyncFromPreferences();
        ShowWindow(hwnd_, SW_RESTORE);
        SetForegroundWindow(hwnd_);
        return;
    }

    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.lpfnWndProc = &SettingsWindow::WndProc;
    wc.hInstance = hinst;
    wc.hCursor = LoadCursorW(nullptr, IDC_ARROW);
    wc.hbrBackground = reinterpret_cast<HBRUSH>(COLOR_WINDOW + 1);
    wc.lpszClassName = kSettingsClass;
    RegisterClassExW(&wc);

    hwnd_ = CreateWindowExW(
        0,
        kSettingsClass,
        L"\u7761\u7761\u8F93\u5165\u6CD5 \u00B7 \u504F\u597D\u8BBE\u7F6E",
        WS_OVERLAPPED | WS_CAPTION | WS_SYSMENU | WS_MINIMIZEBOX,
        CW_USEDEFAULT, CW_USEDEFAULT, 440, 380,
        nullptr, nullptr, hinst, this);

    if (hwnd_) {
        CreateControls();
        SyncFromPreferences();
        ShowWindow(hwnd_, SW_SHOW);
        UpdateWindow(hwnd_);
    }
}

void SettingsWindow::CreateControls() {
    HFONT font = static_cast<HFONT>(GetStockObject(DEFAULT_GUI_FONT));
    auto set_font = [&](HWND h) {
        if (h) SendMessageW(h, WM_SETFONT, reinterpret_cast<WPARAM>(font), TRUE);
    };

    HWND lbl_mode = CreateWindowW(L"STATIC", L"\u8F93\u5165\u65B9\u6848\uFF1A", WS_CHILD | WS_VISIBLE,
                                  24, 24, 90, 24, hwnd_, nullptr, nullptr, nullptr);
    combo_mode_ = CreateWindowW(L"COMBOBOX", L"", WS_CHILD | WS_VISIBLE | CBS_DROPDOWNLIST | WS_VSCROLL,
                                120, 20, 270, 200, hwnd_, nullptr, nullptr, nullptr);
    const wchar_t* modes[] = {
        L"\u5168\u62FC\uFF0826\u952E\uFF09",
        L"\u5C0F\u9E64\u53CC\u62FC",
        L"\u81EA\u7136\u7801\u53CC\u62FC",
        L"\u5FAE\u8F6F\u53CC\u62FC",
        L"\u641C\u72D7\u53CC\u62FC",
        L"\u7EAF 86 \u4E94\u7B14",
        L"\u82F1\u6587\u76F4\u51FA",
    };
    for (const auto* m : modes) SendMessageW(combo_mode_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(m));

    HWND lbl_style = CreateWindowW(L"STATIC", L"\u5019\u9009\u680F\u5916\u89C2\uFF1A", WS_CHILD | WS_VISIBLE,
                                   24, 62, 90, 24, hwnd_, nullptr, nullptr, nullptr);
    combo_style_ = CreateWindowW(L"COMBOBOX", L"", WS_CHILD | WS_VISIBLE | CBS_DROPDOWNLIST | WS_VSCROLL,
                                 120, 58, 270, 160, hwnd_, nullptr, nullptr, nullptr);
    const wchar_t* styles[] = {
        L"\u60AC\u6D6E\u80F6\u56CA\uFF08\u8DDF\u968F\u7CFB\u7EDF\u6DF1\u6D45\u8272\uFF09",
        L"\u65E0\u754C\u6D6E\u5149",
        L"\u65E0\u754C\u6805\u683C",
        L"\u65E0\u754C\u7EB5\u5217",
    };
    for (const auto* s : styles) SendMessageW(combo_style_, CB_ADDSTRING, 0, reinterpret_cast<LPARAM>(s));

    chk_smart_punct_ = CreateWindowW(L"BUTTON", L"\u5B57\u6BCD\u6216\u6570\u5B57\u540E\u4F7F\u7528\u82F1\u6587\u6807\u70B9",
                                     WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 106, 360, 24, hwnd_, nullptr, nullptr, nullptr);
    chk_wubi_auto_ = CreateWindowW(L"BUTTON", L"\u4E94\u7B14\u56DB\u7801\u552F\u4E00\u81EA\u52A8\u4E0A\u5C4F",
                                   WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 136, 360, 24, hwnd_, nullptr, nullptr, nullptr);
    chk_mixed_en_ = CreateWindowW(L"BUTTON", L"\u5168\u62FC\u4E2D\u82F1\u6DF7\u8F93\uFF08iOS / WiFi / GitHub \u7B49\uFF09",
                                  WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 166, 360, 24, hwnd_, nullptr, nullptr, nullptr);
    chk_full_width_ = CreateWindowW(L"BUTTON", L"\u5168\u89D2\u5B57\u7B26\u6A21\u5F0F",
                                    WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 196, 360, 24, hwnd_, nullptr, nullptr, nullptr);
    chk_shift_toggle_ = CreateWindowW(L"BUTTON", L"\u5355\u6309 Shift \u5207\u6362\u4E2D\u82F1\u6587",
                                      WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 226, 360, 24, hwnd_, nullptr, nullptr, nullptr);
    chk_per_app_ = CreateWindowW(L"BUTTON", L"\u6309\u5E94\u7528\u8BB0\u5FC6\u4E2D\u82F1\u6587\u72B6\u6001",
                                 WS_CHILD | WS_VISIBLE | BS_AUTOCHECKBOX, 24, 256, 360, 24, hwnd_, nullptr, nullptr, nullptr);

    HWND btn_save = CreateWindowW(L"BUTTON", L"\u4FDD\u5B58\u5E76\u5E94\u7528", WS_CHILD | WS_VISIBLE | BS_DEFPUSHBUTTON,
                                  190, 298, 100, 30, hwnd_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdSave)), nullptr, nullptr);
    HWND btn_close = CreateWindowW(L"BUTTON", L"\u5173\u95ED", WS_CHILD | WS_VISIBLE,
                                   302, 298, 88, 30, hwnd_, reinterpret_cast<HMENU>(static_cast<INT_PTR>(kIdClose)), nullptr, nullptr);

    for (HWND h : {lbl_mode, combo_mode_, lbl_style, combo_style_, chk_smart_punct_, chk_wubi_auto_,
                   chk_mixed_en_, chk_full_width_, chk_shift_toggle_, chk_per_app_, btn_save, btn_close}) {
        set_font(h);
    }
}

void SettingsWindow::SyncFromPreferences() {
    SendMessageW(combo_mode_, CB_SETCURSEL, static_cast<WPARAM>(prefs_.mode), 0);
    SendMessageW(combo_style_, CB_SETCURSEL, static_cast<WPARAM>(prefs_.candidate_style), 0);
    SendMessageW(chk_smart_punct_, BM_SETCHECK, prefs_.smart_punctuation ? BST_CHECKED : BST_UNCHECKED, 0);
    SendMessageW(chk_wubi_auto_, BM_SETCHECK, prefs_.wubi_four_code_auto_commit ? BST_CHECKED : BST_UNCHECKED, 0);
    SendMessageW(chk_mixed_en_, BM_SETCHECK, prefs_.mixed_english_input ? BST_CHECKED : BST_UNCHECKED, 0);
    SendMessageW(chk_full_width_, BM_SETCHECK, prefs_.full_width ? BST_CHECKED : BST_UNCHECKED, 0);
    SendMessageW(chk_shift_toggle_, BM_SETCHECK, prefs_.shift_toggle_english ? BST_CHECKED : BST_UNCHECKED, 0);
    SendMessageW(chk_per_app_, BM_SETCHECK, prefs_.per_app_mode_memory ? BST_CHECKED : BST_UNCHECKED, 0);
}

void SettingsWindow::ApplyAndSave() {
    LRESULT m = SendMessageW(combo_mode_, CB_GETCURSEL, 0, 0);
    if (m >= 0 && m <= 6) {
        prefs_.mode = static_cast<InputMode>(m);
        if (IsChineseMode(prefs_.mode)) prefs_.last_chinese_mode = prefs_.mode;
    }
    LRESULT s = SendMessageW(combo_style_, CB_GETCURSEL, 0, 0);
    if (s >= 0 && s <= 3) {
        prefs_.candidate_style = static_cast<CandidateStyle>(s);
    }
    prefs_.smart_punctuation = (SendMessageW(chk_smart_punct_, BM_GETCHECK, 0, 0) == BST_CHECKED);
    prefs_.wubi_four_code_auto_commit = (SendMessageW(chk_wubi_auto_, BM_GETCHECK, 0, 0) == BST_CHECKED);
    prefs_.mixed_english_input = (SendMessageW(chk_mixed_en_, BM_GETCHECK, 0, 0) == BST_CHECKED);
    prefs_.full_width = (SendMessageW(chk_full_width_, BM_GETCHECK, 0, 0) == BST_CHECKED);
    prefs_.shift_toggle_english = (SendMessageW(chk_shift_toggle_, BM_GETCHECK, 0, 0) == BST_CHECKED);
    prefs_.per_app_mode_memory = (SendMessageW(chk_per_app_, BM_GETCHECK, 0, 0) == BST_CHECKED);

    if (on_save_) on_save_(prefs_);
}

LRESULT CALLBACK SettingsWindow::WndProc(HWND hwnd, UINT msg, WPARAM w_param, LPARAM l_param) {
    SettingsWindow* self = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(l_param);
        self = static_cast<SettingsWindow*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(self));
        self->hwnd_ = hwnd;
    } else {
        self = reinterpret_cast<SettingsWindow*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    return self ? self->HandleMessage(msg, w_param, l_param) : DefWindowProcW(hwnd, msg, w_param, l_param);
}

LRESULT SettingsWindow::HandleMessage(UINT msg, WPARAM w_param, LPARAM l_param) {
    switch (msg) {
        case WM_COMMAND:
            if (LOWORD(w_param) == kIdSave) {
                ApplyAndSave();
                ShowWindow(hwnd_, SW_HIDE);
                return 0;
            }
            if (LOWORD(w_param) == kIdClose) {
                ShowWindow(hwnd_, SW_HIDE);
                return 0;
            }
            break;
        case WM_CLOSE:
            ShowWindow(hwnd_, SW_HIDE);
            return 0;
        default:
            break;
    }
    return DefWindowProcW(hwnd_, msg, w_param, l_param);
}

}  // namespace shuishui::server
