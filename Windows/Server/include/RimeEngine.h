#pragma once

#include "shuishui/InputSession.h"

#include <windows.h>
#include <mutex>
#include <string>

namespace shuishui::server {

// 动态加载 rime.dll（librime 1.18.0 + octagram），复用仓库 Resources/RimeData
class RimeEngine final : public IInputEngine {
public:
    RimeEngine();
    ~RimeEngine() override;

    bool Initialize(const std::wstring& shared_data_dir, const std::wstring& user_data_dir);
    void Shutdown();
    bool IsReady() const { return ready_; }

    bool SelectSchema(const std::string& schema_id) override;
    bool ProcessKey(int32_t keycode, int32_t mask) override;
    bool SelectCandidate(int32_t index) override;
    void ClearComposition() override;
    CompositionState QueryState() override;

private:
    HMODULE rime_dll_ = nullptr;
    void* api_ = nullptr;  // RimeApi*
    uintptr_t session_id_ = 0;
    bool ready_ = false;
    mutable std::mutex mu_;
};

}  // namespace shuishui::server
