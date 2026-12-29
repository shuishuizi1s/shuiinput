#include "shuishui/IpcProtocol.h"

#include <cstring>

namespace shuishui::ipc {

namespace {

template <typename T>
void AppendPod(std::vector<uint8_t>& buf, const T& value) {
    const auto* raw = reinterpret_cast<const uint8_t*>(&value);
    buf.insert(buf.end(), raw, raw + sizeof(T));
}

template <typename T>
bool ReadPod(const uint8_t* data, size_t size, size_t& offset, T& out) {
    if (offset + sizeof(T) > size) return false;
    std::memcpy(&out, data + offset, sizeof(T));
    offset += sizeof(T);
    return true;
}

void AppendString(std::vector<uint8_t>& buf, const std::string& s) {
    uint32_t len = static_cast<uint32_t>(s.size());
    AppendPod(buf, len);
    buf.insert(buf.end(), s.begin(), s.end());
}

bool ReadString(const uint8_t* data, size_t size, size_t& offset, std::string& out) {
    uint32_t len = 0;
    if (!ReadPod(data, size, offset, len)) return false;
    if (offset + len > size) return false;
    out.assign(reinterpret_cast<const char*>(data + offset), len);
    offset += len;
    return true;
}

}  // namespace

std::vector<uint8_t> EncodeFrame(MessageType type, uint32_t session_id, const std::vector<uint8_t>& payload) {
    FrameHeader header;
    header.magic = kProtocolMagic;
    header.version = kProtocolVersion;
    header.type = static_cast<uint16_t>(type);
    header.session_id = session_id;
    header.payload_size = static_cast<uint32_t>(payload.size());

    std::vector<uint8_t> frame;
    frame.reserve(sizeof(FrameHeader) + payload.size());
    AppendPod(frame, header);
    frame.insert(frame.end(), payload.begin(), payload.end());
    return frame;
}

bool DecodeHeader(const uint8_t* data, size_t size, FrameHeader& out_header) {
    if (size < sizeof(FrameHeader)) return false;
    std::memcpy(&out_header, data, sizeof(FrameHeader));
    if (out_header.magic != kProtocolMagic) return false;
    if (out_header.version != kProtocolVersion) return false;
    if (out_header.payload_size > 1024 * 1024) return false;
    return true;
}

std::vector<uint8_t> SerializeKeyEventRequest(const KeyEventRequest& req) {
    std::vector<uint8_t> buf;
    buf.reserve(48);
    AppendPod(buf, req.key.vk_code);
    AppendPod(buf, req.key.scan_code);
    AppendPod(buf, static_cast<uint32_t>(req.key.unicode_char));
    uint8_t flags = 0;
    if (req.key.key_up) flags |= 1 << 0;
    if (req.key.shift_down) flags |= 1 << 1;
    if (req.key.ctrl_down) flags |= 1 << 2;
    if (req.key.alt_down) flags |= 1 << 3;
    if (req.key.caps_lock) flags |= 1 << 4;
    if (req.key.is_repeat) flags |= 1 << 5;
    if (req.has_caret) flags |= 1 << 6;
    AppendPod(buf, flags);
    AppendPod(buf, req.caret);
    return buf;
}

bool DeserializeKeyEventRequest(const uint8_t* data, size_t size, KeyEventRequest& out_req) {
    size_t offset = 0;
    uint32_t cp = 0;
    uint8_t flags = 0;
    if (!ReadPod(data, size, offset, out_req.key.vk_code)) return false;
    if (!ReadPod(data, size, offset, out_req.key.scan_code)) return false;
    if (!ReadPod(data, size, offset, cp)) return false;
    if (!ReadPod(data, size, offset, flags)) return false;
    if (!ReadPod(data, size, offset, out_req.caret)) return false;
    out_req.key.unicode_char = static_cast<char32_t>(cp);
    out_req.key.key_up = (flags & (1 << 0)) != 0;
    out_req.key.shift_down = (flags & (1 << 1)) != 0;
    out_req.key.ctrl_down = (flags & (1 << 2)) != 0;
    out_req.key.alt_down = (flags & (1 << 3)) != 0;
    out_req.key.caps_lock = (flags & (1 << 4)) != 0;
    out_req.key.is_repeat = (flags & (1 << 5)) != 0;
    out_req.has_caret = (flags & (1 << 6)) != 0;
    return true;
}

std::vector<uint8_t> SerializeFocusChangedRequest(const FocusChangedRequest& req) {
    std::vector<uint8_t> buf;
    uint8_t focused = req.focused ? 1 : 0;
    AppendPod(buf, focused);
    AppendPod(buf, req.process_id);
    AppendString(buf, req.app_name);
    return buf;
}

bool DeserializeFocusChangedRequest(const uint8_t* data, size_t size, FocusChangedRequest& out_req) {
    size_t offset = 0;
    uint8_t focused = 0;
    if (!ReadPod(data, size, offset, focused)) return false;
    if (!ReadPod(data, size, offset, out_req.process_id)) return false;
    if (!ReadString(data, size, offset, out_req.app_name)) return false;
    out_req.focused = (focused != 0);
    return true;
}

std::vector<uint8_t> SerializeKeyResultResponse(const KeyResultResponse& resp) {
    std::vector<uint8_t> buf;
    uint8_t flags = 0;
    if (resp.handled) flags |= 1 << 0;
    if (resp.update_composition) flags |= 1 << 1;
    if (resp.clear_composition) flags |= 1 << 2;
    if (resp.mode_changed) flags |= 1 << 3;
    if (resp.commit_text.has_value()) flags |= 1 << 4;
    AppendPod(buf, flags);
    AppendPod(buf, static_cast<uint8_t>(resp.current_mode));
    AppendString(buf, resp.commit_text.value_or(""));
    AppendString(buf, resp.preedit_text);
    return buf;
}

bool DeserializeKeyResultResponse(const uint8_t* data, size_t size, KeyResultResponse& out_resp) {
    size_t offset = 0;
    uint8_t flags = 0;
    uint8_t mode_raw = 0;
    std::string commit;
    if (!ReadPod(data, size, offset, flags)) return false;
    if (!ReadPod(data, size, offset, mode_raw)) return false;
    if (!ReadString(data, size, offset, commit)) return false;
    if (!ReadString(data, size, offset, out_resp.preedit_text)) return false;
    out_resp.handled = (flags & (1 << 0)) != 0;
    out_resp.update_composition = (flags & (1 << 1)) != 0;
    out_resp.clear_composition = (flags & (1 << 2)) != 0;
    out_resp.mode_changed = (flags & (1 << 3)) != 0;
    out_resp.current_mode = static_cast<InputMode>(mode_raw);
    if ((flags & (1 << 4)) != 0) {
        out_resp.commit_text = std::move(commit);
    } else {
        out_resp.commit_text.reset();
    }
    return true;
}

}  // namespace shuishui::ipc
