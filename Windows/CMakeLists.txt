cmake_minimum_required(VERSION 3.22)
project(ShuiShuiInputWindows VERSION 1.0.0 LANGUAGES CXX)

set(CMAKE_CXX_STANDARD 20)
set(CMAKE_CXX_STANDARD_REQUIRED ON)
set(CMAKE_CXX_EXTENSIONS OFF)

# 1. 跨平台纯 C++20 核心逻辑库（Windows / macOS / Linux 均可编译测试）
add_library(ShuiShuiWinCore STATIC
    Core/src/Preferences.cpp
    Core/src/SmartPunctuation.cpp
    Core/src/URLInputMatcher.cpp
    Core/src/MixedEnglishMatcher.cpp
    Core/src/InputSession.cpp
    Core/src/IpcProtocol.cpp
)
target_include_directories(ShuiShuiWinCore PUBLIC
    ${CMAKE_CURRENT_SOURCE_DIR}/Core/include
)

if(MSVC)
    target_compile_options(ShuiShuiWinCore PRIVATE /W4 /utf-8)
else()
    target_compile_options(ShuiShuiWinCore PRIVATE -Wall -Wextra -Werror)
endif()

# 2. 核心逻辑单元测试
enable_testing()
add_executable(ShuiShuiWinCoreTests Tests/main.cpp)
target_link_libraries(ShuiShuiWinCoreTests PRIVATE ShuiShuiWinCore)
add_test(NAME ShuiShuiWinCoreTests COMMAND ShuiShuiWinCoreTests)

# 3. Windows 原生 TSF COM DLL 与常驻 Server（仅在 WIN32 下构建）
if(WIN32)
    # 3a. 薄 TSF 前端：ShuiShuiTSF.dll（零重型依赖）
    add_library(ShuiShuiTSF SHARED
        TSF/src/DllMain.cpp
        TSF/src/IpcClient.cpp
        TSF/src/LangBarButton.cpp
        TSF/src/TextService.cpp
        TSF/src/Register.cpp
        TSF/src/ShuiShuiTSF.def
    )
    target_include_directories(ShuiShuiTSF PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/TSF/include
    )
    target_link_libraries(ShuiShuiTSF PRIVATE
        ShuiShuiWinCore
        ole32
        oleaut32
        uuid
        user32
        advapi32
        psapi
    )
    target_compile_definitions(ShuiShuiTSF PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
    if(MSVC)
        target_compile_options(ShuiShuiTSF PRIVATE /W4 /utf-8)
    endif()

    # 3b. 常驻后台服务与 Direct2D 候选窗：ShuiShuiServer.exe
    add_executable(ShuiShuiServer WIN32
        Server/src/main.cpp
        Server/src/RimeEngine.cpp
        Server/src/PipeServer.cpp
        Server/src/CandidateWindow.cpp
        Server/src/SettingsWindow.cpp
        Server/src/TrayApp.cpp
        Server/src/app.manifest
    )
    target_include_directories(ShuiShuiServer PRIVATE
        ${CMAKE_CURRENT_SOURCE_DIR}/Server/include
        # 单一信源复用仓库内的 rime_api.h
        ${CMAKE_CURRENT_SOURCE_DIR}/../Packages/ShuiShuiKit/Sources/ShuiShuiRimeObjC/C
    )
    target_link_libraries(ShuiShuiServer PRIVATE
        ShuiShuiWinCore
        d2d1
        dwrite
        dwmapi
        shell32
        ole32
        advapi32
        user32
        gdi32
        comctl32
    )
    target_compile_definitions(ShuiShuiServer PRIVATE UNICODE _UNICODE WIN32_LEAN_AND_MEAN NOMINMAX)
    if(MSVC)
        target_compile_options(ShuiShuiServer PRIVATE /W4 /utf-8)
    endif()
endif()
