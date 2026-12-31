#pragma once

#include <array>
#include <cstddef>
#include <cstdint>
#include <span>
#include <string>
#include <string_view>
#include <vector>

namespace uclc::ipc {

inline constexpr std::size_t kFrameHeaderBytes = 4u;
inline constexpr std::uint32_t kMaxFrameBytes = 4u * 1024u * 1024u; // 4 MiB

// Encodes a 32-bit unsigned payload length into 4 little-endian bytes.
std::array<std::uint8_t, kFrameHeaderBytes> EncodeLengthPrefix(std::uint32_t length) noexcept;

// Decodes 4 little-endian bytes into a 32-bit unsigned payload length.
std::uint32_t DecodeLengthPrefix(std::span<const std::uint8_t, kFrameHeaderBytes> header) noexcept;

// Validates that a frame payload length is in [1, kMaxFrameBytes].
bool ValidateFrameLength(std::uint32_t length, std::string* err = nullptr);

// Encodes payload as [uint32_le length][payload bytes].
bool EncodeFrame(std::string_view payload, std::vector<std::uint8_t>& out_frame, std::string* err = nullptr);

} // namespace uclc::ipc
