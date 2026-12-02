#include "../runner/bci_wire_protocol.h"

#include <cassert>
#include <chrono>
#include <cstring>
#include <deque>
#include <string>
#include <vector>

using namespace std::chrono_literals;

namespace {

class FakeCom final : public bci::SerialIo {
 public:
  std::deque<std::string> received;
  std::vector<std::string> writes;
  bool fail_write = false;

  bool Write(std::string_view bytes) override {
    writes.emplace_back(bytes);
    return !fail_write;
  }

  int Read(char* buffer, size_t capacity) override {
    if (received.empty()) return -1;
    const auto& next = received.front();
    assert(next.size() <= capacity);
    std::memcpy(buffer, next.data(), next.size());
    const auto size = static_cast<int>(next.size());
    received.pop_front();
    return size;
  }
};

void TestReferenceFrame() {
  // Independent vector from Form1.cs and the Android transport tests.
  const auto request = bci::ConnectionRequest("");
  assert(bci::Frame(request) == "\x02{\"transactionType\":\"CONNTEST\"}\x03\xd2\x45");
  assert(bci::ConnectionRequest("123\"}").empty());
  assert(bci::SaleRequest("1000829", 1000, "42", false, "EXENTA",
         "302ec8d7-eb0f-466e-bea4-1387d054a054").find("\"sharesNumber\":1") != std::string::npos);
  assert(bci::SaleRequest("1000829", 1000, "42", false, "EXENTA", "not-uuid").empty());
}

void TestOnlyConntestIsRecognized() {
  assert(bci::IsConnectionReply("{\"responseCode\":0,\"responseMessage\":\"Conectado\"}"));
  assert(bci::IsConnectionReply("{\"transactionType\":\"CONNTEST\",\"responseCode\":\"-1\"}"));
  assert(!bci::IsConnectionReply("{\"responseCode\":0,\"operationId\":42}"));
  assert(!bci::IsConnectionReply("{\"responseCode\":-1,\"transactionType\":\"SALE\"}"));
  assert(!bci::IsConnectionReply("{\"responseCode\":0,\"responseCode\":5}"));
  assert(!bci::IsConnectionReply("{\"message\":\"\\\"responseCode\\\":0\"}"));
  assert(!bci::IsConnectionReply("{\"responseCode\":0,\"op\\u0065rationId\":42}"));
}

void TestFragmentationAndResponseRetransmission() {
  const auto probe = bci::ConnectionRequest("1000829");
  const std::string raw = "{\"responseCode\":0,\"metadata\":\"1068\"}";
  const auto frame = bci::Frame(raw);
  assert(static_cast<unsigned char>(frame[frame.size() - 2]) == bci::kEtx);
  FakeCom io;
  auto damaged = frame;
  damaged.back() = 0;
  io.received.push_back("\x06" + damaged + frame.substr(0, frame.size() - 1));
  io.received.push_back(frame.substr(frame.size() - 1));
  const std::atomic<bool> stopping{false};
  const auto reply = bci::Exchange(io, probe, 1s, stopping);
  assert(reply.code == 0 && reply.delivered && reply.json == raw);
  assert((io.writes == std::vector<std::string>{bci::Frame(probe), "\x15", "\x06"}));
}

void TestFinancialRequestNeverResent() {
  const auto sale = bci::SaleRequest("1000829", 1000, "42", false, "AFECTA",
                                    "302ec8d7-eb0f-466e-bea4-1387d054a054");
  const std::atomic<bool> stopping{false};
  for (const char byte : {'\x06', '\x15'}) {
    FakeCom io;
    io.received.emplace_back(1, byte);
    const auto reply = bci::Exchange(io, sale, 1s, stopping);
    assert(reply.code != 0 && reply.delivered && io.writes.size() == 1);
  }
  FakeCom timeout;
  const auto no_reply = bci::Exchange(timeout, sale, 0ms, stopping);
  assert(no_reply.code == 6 && no_reply.delivered && timeout.writes.size() == 1);
  FakeCom partial_write;
  partial_write.fail_write = true;
  const auto partial = bci::Exchange(partial_write, sale, 1s, stopping);
  assert(partial.code == 4 && partial.delivered && partial_write.writes.size() == 1);
}

}  // namespace

int main() {
  TestReferenceFrame();
  TestOnlyConntestIsRecognized();
  TestFragmentationAndResponseRetransmission();
  TestFinancialRequestNeverResent();
}
