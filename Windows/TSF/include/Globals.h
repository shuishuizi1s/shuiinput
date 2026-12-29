#pragma once

#include <windows.h>
#include <atomic>

namespace shuishui::tsf {

// {8E47C2A1-5F3B-4B9E-9A14-2D8F6E01A5C1}
inline constexpr GUID kClsidTextService = {
    0x8e47c2a1, 0x5f3b, 0x4b9e, {0x9a, 0x14, 0x2d, 0x8f, 0x6e, 0x01, 0xa5, 0xc1}};

// {A6B21D94-7E2C-48C3-B319-5C4A9E7D20F2}
inline constexpr GUID kGuidProfile = {
    0xa6b21d94, 0x7e2c, 0x48c3, {0xb3, 0x19, 0x5c, 0x4a, 0x9e, 0x7d, 0x20, 0xf2}};

// {C39D4F18-2B70-4E55-8D11-7A6E3B904C83}
inline constexpr GUID kGuidLangBarItem = {
    0xc39d4f18, 0x2b70, 0x4e55, {0x8d, 0x11, 0x7a, 0x6e, 0x3b, 0x90, 0x4c, 0x83}};

inline constexpr wchar_t kPipeName[] = L"\\\\.\\pipe\\ShuiShuiInput_v1";
inline constexpr wchar_t kDisplayName[] = L"\u7761\u7761\u8F93\u5165\u6CD5";  // 睡睡输入法

extern HINSTANCE g_dll_instance;
extern std::atomic<long> g_dll_ref_count;

inline void DllAddRef() { g_dll_ref_count.fetch_add(1, std::memory_order_relaxed); }
inline void DllRelease() { g_dll_ref_count.fetch_sub(1, std::memory_order_acq_rel); }

}  // namespace shuishui::tsf
