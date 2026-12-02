#include "bci_wire_protocol.h"

#include <algorithm>
#include <array>
#include <set>
#include <utility>

namespace bci {
namespace {

// Supplier's C# diagnostic: CRC-16/ARC over JSON + ETX, without STX.
uint16_t UpdateCrc(uint16_t crc, unsigned char byte) {
  crc = static_cast<uint16_t>(crc ^ byte);
  for (int bit = 0; bit < 8; ++bit) {
    crc = static_cast<uint16_t>((crc >> 1) ^ ((crc & 1) ? 0xA001 : 0));
  }
  return crc;
}

uint16_t PayloadCrc(std::string_view payload) {
  uint16_t crc = 0;
  for (const char byte : payload) {
    crc = UpdateCrc(crc, static_cast<unsigned char>(byte));
  }
  return UpdateCrc(crc, kEtx);
}

bool Digits(std::string_view value, size_t max_size) {
  return !value.empty() && value.size() <= max_size &&
      std::all_of(value.begin(), value.end(), [](char c) {
        return c >= '0' && c <= '9';
      });
}

bool IsUuid(std::string_view value) {
  if (value.size() != 36) return false;
  for (size_t i = 0; i < value.size(); ++i) {
    const char c = value[i];
    if (i == 8 || i == 13 || i == 18 || i == 23) {
      if (c != '-') return false;
    } else if (!((c >= '0' && c <= '9') || (c >= 'a' && c <= 'f') ||
                 (c >= 'A' && c <= 'F'))) {
      return false;
    }
  }
  return true;
}

// Only the flat JSON produced by CONNTEST can authorize routing a SALE.
// Never search a raw response for a success code inside quoted text.
class DiagnosticJson {
 public:
  explicit DiagnosticJson(std::string_view json) : json_(json) {}

  bool IsProbe() {
    if (json_.size() > 4096 || !Take('{')) return false;
    std::set<std::string_view> fields;
    bool code_ok = false;
    do {
      std::string_view key;
      if (!String(&key) || key.find('\\') != std::string_view::npos ||
          !fields.insert(key).second || !Take(':')) return false;
      if (key == "saleAmount" || key == "authorizationCode" ||
          key == "operationId" || key == "ticketValue" || key == "saleBIN") {
        return false;
      }
      SkipSpace();
      const bool quoted = !json_.empty() && json_.front() == '"';
      std::string_view value;
      if (!(quoted ? String(&value) : Scalar(&value))) return false;
      if (key == "responseCode") code_ok = value == "0" || value == "-1";
      if (key == "transactionType" && (!quoted || value != "CONNTEST")) {
        return false;
      }
    } while (Take(','));
    if (!Take('}')) return false;
    SkipSpace();
    return code_ok && json_.empty();
  }

 private:
  void SkipSpace() {
    while (!json_.empty() && (json_.front() == ' ' || json_.front() == '\t' ||
                             json_.front() == '\r' || json_.front() == '\n')) {
      json_.remove_prefix(1);
    }
  }

  bool Take(char value) {
    SkipSpace();
    if (json_.empty() || json_.front() != value) return false;
    json_.remove_prefix(1);
    return true;
  }

  bool String(std::string_view* value) {
    if (!Take('"')) return false;
    for (size_t i = 0; i < json_.size(); ++i) {
      const char c = json_[i];
      if (c == '"') {
        *value = json_.substr(0, i);
        json_.remove_prefix(i + 1);
        return true;
      }
      if (static_cast<unsigned char>(c) < 0x20) return false;
      if (c == '\\') {
        if (++i >= json_.size()) return false;
        const char escaped = json_[i];
        if (escaped == 'u') {
          if (json_.size() - i < 5) return false;
          for (int digit = 0; digit < 4; ++digit) {
            const char h = json_[++i];
            if (!((h >= '0' && h <= '9') || (h >= 'a' && h <= 'f') ||
                  (h >= 'A' && h <= 'F'))) return false;
          }
        } else if (std::string_view("\"\\/bfnrt").find(escaped) ==
                   std::string_view::npos) {
          return false;
        }
      }
    }
    return false;
  }

  bool Scalar(std::string_view* value) {
    const auto end = json_.find_first_of(" ,}\t\n\r");
    *value = json_.substr(0, end);
    json_.remove_prefix(value->size());
    if (*value == "null" || *value == "true" || *value == "false") return true;
    auto digits = *value;
    if (!digits.empty() && digits.front() == '-') digits.remove_prefix(1);
    return Digits(digits, 20) && (digits.size() == 1 || digits.front() != '0');
  }

  std::string_view json_;
};

}  // namespace

std::string ConnectionRequest(std::string_view mid) {
  if (mid.empty()) return "{\"transactionType\":\"CONNTEST\"}";
  if (!Digits(mid, 24)) return {};
  return "{\"transactionType\":\"CONNTEST\",\"mid\":\"" +
      std::string(mid) + "\"}";
}

std::string SaleRequest(std::string_view mid, int64_t amount,
                        std::string_view ticket, bool print_on_pos,
                        std::string_view sale_type, std::string_view uuid) {
  if (!Digits(mid, 24) || amount <= 0 || !Digits(ticket, 24) ||
      !IsUuid(uuid) || (sale_type != "AFECTA" && sale_type != "EXENTA")) {
    return {};
  }
  return "{\"transactionType\":\"SALE\",\"mid\":\"" + std::string(mid) +
      "\",\"saleAmount\":" + std::to_string(amount) + ",\"ticketValue\":\"" +
      std::string(ticket) + "\",\"printOnPos\":" + (print_on_pos ? "true" : "false") +
      ",\"saleType\":\"" + std::string(sale_type) +
      "\",\"saleTip\":0,\"sharesNumber\":1,\"metadata\":\"" + std::string(uuid) + "\"}";
}

bool IsConnectionReply(std::string_view json) {
  return DiagnosticJson(json).IsProbe();
}

std::string Frame(std::string_view json) {
  if (json.empty() || json.size() > kMaxPayload ||
      std::any_of(json.begin(), json.end(), [](unsigned char c) { return c < 0x20; })) {
    return {};
  }
  const uint16_t crc = PayloadCrc(json);
  std::string packet;
  packet.reserve(json.size() + 4);
  packet.push_back(static_cast<char>(kStx));
  packet.append(json);
  packet.push_back(static_cast<char>(kEtx));
  packet.push_back(static_cast<char>(crc & 0xff));
  packet.push_back(static_cast<char>(crc >> 8));
  return packet;
}

Response Exchange(SerialIo& io, std::string_view request,
                  std::chrono::milliseconds timeout,
                  const std::atomic<bool>& stopping) {
  const std::string frame = Frame(request);
  if (frame.empty() || stopping) {
    return {4, false, "No se pudo iniciar la solicitud BCI.", {}, {}};
  }
  const auto deadline = std::chrono::steady_clock::now() + timeout;
  const Response failure{4, true, "Falló la comunicación COM BCI. No se reenvió la solicitud.", {}, {}};
  if (!io.Write(frame)) return failure;

  enum class Stage { idle, payload, crc_low, crc_high };
  Stage stage = Stage::idle;
  std::string json;
  unsigned char low = 0;
  int bad_frames = 0;
  std::array<char, 4096> buffer{};
  while (!stopping && std::chrono::steady_clock::now() < deadline) {
    const int size = io.Read(buffer.data(), buffer.size());
    if (size < 0 || static_cast<size_t>(size) > buffer.size()) return failure;
    for (int i = 0; i < size; ++i) {
      const auto byte = static_cast<unsigned char>(buffer[static_cast<size_t>(i)]);
      switch (stage) {
        case Stage::idle:
          if (byte == kStx) {
            json.clear();
            stage = Stage::payload;
          } else if (byte == kNak) {
            return {7, true, "El POS rechazó la trama BCI. No se reenvió la solicitud.", {}, {}};
          }
          break;
        case Stage::payload:
          if (byte == kStx) json.clear();
          else if (byte == kEtx) stage = Stage::crc_low;
          else if (json.size() == kMaxPayload) return failure;
          else json.push_back(static_cast<char>(byte));
          break;
        case Stage::crc_low:
          low = byte;
          stage = Stage::crc_high;
          break;
        case Stage::crc_high: {
          const auto actual = static_cast<uint16_t>(low | (byte << 8));
          stage = Stage::idle;
          if (actual != PayloadCrc(json)) {
            const char nak = static_cast<char>(kNak);
            if (!io.Write(std::string_view(&nak, 1)) || ++bad_frames >= 3) return failure;
          } else {
            const char ack = static_cast<char>(kAck);
            if (!io.Write(std::string_view(&ack, 1))) return failure;
            return {0, true, "Respuesta BCI con CRC verificado", std::move(json), {}};
          }
          break;
        }
      }
    }
  }
  if (stopping) return failure;
  return {6, true, "El POS BCI no respondió a tiempo. No se reenvió la solicitud.", {}, {}};
}

}  // namespace bci
