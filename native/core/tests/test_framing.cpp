#include "doctest.h"
#include "framing.hpp"

#include <array>
#include <cstdint>
#include <string>
#include <vector>

TEST_CASE("framing: EncodeLengthPrefix and DecodeLengthPrefix use little-endian") {
    const auto bytes = uclc::ipc::EncodeLengthPrefix(0x12345678u);
    CHECK(bytes[0] == 0x78u);
    CHECK(bytes[1] == 0x56u);
    CHECK(bytes[2] == 0x34u);
    CHECK(bytes[3] == 0x12u);
    CHECK(uclc::ipc::DecodeLengthPrefix(bytes) == 0x12345678u);

    const std::array<std::uint32_t, 5> samples = {
        0u,
        1u,
        255u,
        uclc::ipc::kMaxFrameBytes,
        0xFFFFFFFFu,
    };
    for (const std::uint32_t v : samples) {
        const auto encoded = uclc::ipc::EncodeLengthPrefix(v);
        CHECK(uclc::ipc::DecodeLengthPrefix(encoded) == v);
    }
}

TEST_CASE("framing: ValidateFrameLength enforces [1, 4 MiB]") {
    std::string err;

    CHECK_FALSE(uclc::ipc::ValidateFrameLength(0u, &err));
    CHECK_FALSE(err.empty());

    err.clear();
    CHECK(uclc::ipc::ValidateFrameLength(1u, &err));
    CHECK(err.empty());

    CHECK(uclc::ipc::ValidateFrameLength(uclc::ipc::kMaxFrameBytes, &err));
    CHECK(err.empty());

    CHECK_FALSE(uclc::ipc::ValidateFrameLength(uclc::ipc::kMaxFrameBytes + 1u, &err));
    CHECK_FALSE(err.empty());
}

TEST_CASE("framing: EncodeFrame packs length prefix and UTF-8 payload") {
    const std::string payload = R"({"jsonrpc":"2.0","method":"sys.ping","id":"凸台-1"})";
    std::vector<std::uint8_t> frame;
    std::string err;

    REQUIRE(uclc::ipc::EncodeFrame(payload, frame, &err));
    CHECK(err.empty());
    REQUIRE(frame.size() == uclc::ipc::kFrameHeaderBytes + payload.size());

    const std::array<std::uint8_t, uclc::ipc::kFrameHeaderBytes> hdr = {
        frame[0], frame[1], frame[2], frame[3]
    };
    CHECK(uclc::ipc::DecodeLengthPrefix(hdr) == payload.size());

    const std::string decoded(
        reinterpret_cast<const char*>(frame.data() + uclc::ipc::kFrameHeaderBytes),
        payload.size()
    );
    CHECK(decoded == payload);
}

TEST_CASE("framing: EncodeFrame rejects empty and oversized payloads") {
    std::vector<std::uint8_t> frame;
    std::string err;

    CHECK_FALSE(uclc::ipc::EncodeFrame("", frame, &err));
    CHECK(frame.empty());
    CHECK_FALSE(err.empty());

    err.clear();
    const std::string oversized(static_cast<std::size_t>(uclc::ipc::kMaxFrameBytes) + 1u, 'x');
    CHECK_FALSE(uclc::ipc::EncodeFrame(oversized, frame, &err));
    CHECK(frame.empty());
    CHECK_FALSE(err.empty());
}
