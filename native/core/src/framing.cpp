#include "framing.hpp"

#include <algorithm>
#include <cstring>

namespace uclc::ipc {

std::array<std::uint8_t, kFrameHeaderBytes> EncodeLengthPrefix(std::uint32_t length) noexcept {
    return {
        static_cast<std::uint8_t>(length & 0xFFu),
        static_cast<std::uint8_t>((length >> 8u) & 0xFFu),
        static_cast<std::uint8_t>((length >> 16u) & 0xFFu),
        static_cast<std::uint8_t>((length >> 24u) & 0xFFu),
    };
}

std::uint32_t DecodeLengthPrefix(std::span<const std::uint8_t, kFrameHeaderBytes> header) noexcept {
    return static_cast<std::uint32_t>(header[0]) |
           (static_cast<std::uint32_t>(header[1]) << 8u) |
           (static_cast<std::uint32_t>(header[2]) << 16u) |
           (static_cast<std::uint32_t>(header[3]) << 24u);
}

bool ValidateFrameLength(std::uint32_t length, std::string* err) {
    if (length == 0u) {
        if (err != nullptr) {
            *err = "Frame length must be greater than zero";
        }
        return false;
    }
    if (length > kMaxFrameBytes) {
        if (err != nullptr) {
            *err = "Frame length exceeds maximum limit of " + std::to_string(kMaxFrameBytes) + " bytes";
        }
        return false;
    }
    return true;
}

bool EncodeFrame(std::string_view payload, std::vector<std::uint8_t>& out_frame, std::string* err) {
    out_frame.clear();

    if (payload.empty()) {
        if (err != nullptr) {
            *err = "Frame payload must not be empty";
        }
        return false;
    }

    if (payload.size() > static_cast<std::size_t>(kMaxFrameBytes)) {
        if (err != nullptr) {
            *err = "Frame payload exceeds maximum limit of " + std::to_string(kMaxFrameBytes) + " bytes";
        }
        return false;
    }

    const auto length = static_cast<std::uint32_t>(payload.size());
    if (!ValidateFrameLength(length, err)) {
        return false;
    }

    const auto header = EncodeLengthPrefix(length);
    out_frame.resize(kFrameHeaderBytes + payload.size());
    std::copy(header.begin(), header.end(), out_frame.begin());
    std::memcpy(out_frame.data() + kFrameHeaderBytes, payload.data(), payload.size());
    return true;
}

} // namespace uclc::ipc
