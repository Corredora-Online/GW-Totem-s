#ifndef RUNNER_BCI_WIRE_PROTOCOL_H_
#define RUNNER_BCI_WIRE_PROTOCOL_H_

#include <atomic>
#include <chrono>
#include <cstddef>
#include <cstdint>
#include <string>
#include <string_view>

namespace bci {

constexpr unsigned char kStx = 0x02;
constexpr unsigned char kEtx = 0x03;
constexpr unsigned char kAck = 0x06;
constexpr unsigned char kNak = 0x15;
constexpr size_t kMaxPayload = 200 * 1024;

std::string Frame(std::string_view json);
bool IsConnectionReply(std::string_view json);
std::string ConnectionRequest(std::string_view mid);
std::string SaleRequest(std::string_view mid, int64_t amount,
                        std::string_view ticket, bool print_on_pos,
                        std::string_view sale_type, std::string_view uuid);

struct Response {
  int code;
  bool delivered;
  std::string message;
  std::string json;
  std::string port;
};

// A COM write may partially succeed even when it reports an error.
class SerialIo {
 public:
  virtual ~SerialIo() = default;
  virtual bool Write(std::string_view bytes) = 0;
  virtual int Read(char* buffer, size_t capacity) = 0;
};

Response Exchange(SerialIo& io, std::string_view request,
                  std::chrono::milliseconds timeout,
                  const std::atomic<bool>& stopping);

}  // namespace bci
#endif  // RUNNER_BCI_WIRE_PROTOCOL_H_
