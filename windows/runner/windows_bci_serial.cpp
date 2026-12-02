#include "windows_bci_serial.h"

#include <windows.h>
#include <devguid.h>
#include <setupapi.h>

#include <algorithm>
#include <cwchar>
#include <cwctype>
#include <iterator>
#include <memory>
#include <utility>

namespace bci {
namespace {
using namespace std::chrono_literals;

std::string NormalizePort(std::string port) {
  for (char& c : port) {
    if (c >= 'a' && c <= 'z') c = static_cast<char>(c - 'a' + 'A');
  }
  if (port.size() < 4 || port.size() > 11 || port.compare(0, 3, "COM") != 0 ||
      port[3] == '0' || !std::all_of(port.begin() + 3, port.end(), [](char c) {
        return c >= '0' && c <= '9';
      })) return {};
  return port;
}

struct Port { std::string name; bool known_bci; };

bool IsKnownBciPort(HDEVINFO devices, SP_DEVINFO_DATA* info) {
  wchar_t ids[1024]{};
  DWORD kind = 0;
  if (!SetupDiGetDeviceRegistryPropertyW(devices, info, SPDRP_HARDWAREID,
        &kind, reinterpret_cast<BYTE*>(ids), static_cast<DWORD>(sizeof(ids)), nullptr) ||
      kind != REG_MULTI_SZ) return false;
  ids[std::size(ids) - 1] = 0;
  ids[std::size(ids) - 2] = 0;
  for (const wchar_t* item = ids; *item; item += std::wcslen(item) + 1) {
    std::wstring id(item);
    std::transform(id.begin(), id.end(), id.begin(), [](wchar_t c) {
      return static_cast<wchar_t>(std::towupper(c));
    });
    // USB identity observed on the PAX A920Pro in BCI wired integration mode.
    if (id.find(L"VID_2FB8&PID_224E") != std::wstring::npos) return true;
  }
  return false;
}

std::vector<Port> EnumeratePorts() {
  struct DeviceList {
    HDEVINFO handle = SetupDiGetClassDevsW(&GUID_DEVCLASS_PORTS, nullptr, nullptr, DIGCF_PRESENT);
    ~DeviceList() { if (handle != INVALID_HANDLE_VALUE) SetupDiDestroyDeviceInfoList(handle); }
  } devices;
  std::vector<Port> ports;
  if (devices.handle == INVALID_HANDLE_VALUE) return ports;
  for (DWORD index = 0; ; ++index) {
    SP_DEVINFO_DATA info{};
    info.cbSize = static_cast<DWORD>(sizeof(info));
    if (!SetupDiEnumDeviceInfo(devices.handle, index, &info)) break;
    HKEY key = SetupDiOpenDevRegKey(devices.handle, &info, DICS_FLAG_GLOBAL,
                                   0, DIREG_DEV, KEY_QUERY_VALUE);
    if (key == INVALID_HANDLE_VALUE) continue;
    wchar_t name[32]{};
    DWORD bytes = static_cast<DWORD>(sizeof(name));
    DWORD kind = 0;
    const LSTATUS status = RegQueryValueExW(key, L"PortName", nullptr, &kind,
        reinterpret_cast<BYTE*>(name), &bytes);
    RegCloseKey(key);
    if (status != ERROR_SUCCESS || kind != REG_SZ) continue;
    name[std::size(name) - 1] = 0;
    std::string ascii;
    for (const wchar_t* ch = name; *ch && *ch <= 127; ++ch) {
      ascii.push_back(static_cast<char>(*ch));
    }
    if (ascii.size() != std::wcslen(name)) continue;
    auto port = NormalizePort(std::move(ascii));
    if (port.empty()) continue;
    const bool known = IsKnownBciPort(devices.handle, &info);
    const auto existing = std::find_if(ports.begin(), ports.end(), [&](const Port& p) {
      return p.name == port;
    });
    if (existing == ports.end()) ports.push_back({std::move(port), known});
    else existing->known_bci = existing->known_bci || known;
  }
  std::sort(ports.begin(), ports.end(), [](const Port& a, const Port& b) {
    return a.name < b.name;
  });
  return ports;
}

class ComPort final : public SerialIo {
 public:
  ~ComPort() override {
    if (handle_ != INVALID_HANDLE_VALUE) CloseHandle(handle_);
  }

  bool Open(const std::string& port) {
    const std::wstring path = L"\\\\.\\" + std::wstring(port.begin(), port.end());
    handle_ = CreateFileW(path.c_str(), GENERIC_READ | GENERIC_WRITE, 0,
                          nullptr, OPEN_EXISTING, 0, nullptr);
    if (handle_ == INVALID_HANDLE_VALUE) return false;

    DCB format{};
    format.DCBlength = static_cast<DWORD>(sizeof(format));
    if (!GetCommState(handle_, &format)) return false;
    format.BaudRate = CBR_9600;
    format.ByteSize = 8;
    format.Parity = NOPARITY;
    format.StopBits = ONESTOPBIT;
    format.fBinary = TRUE;
    format.fParity = FALSE;
    format.fAbortOnError = FALSE;
    format.fOutxCtsFlow = FALSE;
    format.fOutxDsrFlow = FALSE;
    format.fDsrSensitivity = FALSE;
    format.fOutX = FALSE;
    format.fInX = FALSE;
    format.fErrorChar = FALSE;
    format.fNull = FALSE;
    format.fDtrControl = DTR_CONTROL_ENABLE;
    format.fRtsControl = RTS_CONTROL_ENABLE;
    COMMTIMEOUTS timeouts{};
    timeouts.ReadIntervalTimeout = 100;
    timeouts.ReadTotalTimeoutConstant = 100;
    timeouts.WriteTotalTimeoutConstant = 2000;
    return SetCommState(handle_, &format) && SetCommTimeouts(handle_, &timeouts) &&
        PurgeComm(handle_, PURGE_RXCLEAR | PURGE_TXCLEAR);
  }

  bool Write(std::string_view bytes) override {
    // A short write is uncertain. Leave the frame unrepeated.
    DWORD written = 0;
    const auto size = static_cast<DWORD>(bytes.size());
    return WriteFile(handle_, bytes.data(), size, &written, nullptr) && written == size;
  }

  int Read(char* buffer, size_t capacity) override {
    DWORD bytes = 0;
    return ReadFile(handle_, buffer, static_cast<DWORD>(capacity), &bytes, nullptr)
        ? static_cast<int>(bytes) : -1;
  }

 private:
  HANDLE handle_ = INVALID_HANDLE_VALUE;
};

bool ValidUtf8(const std::string& bytes) {
  return !bytes.empty() && MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS,
      bytes.data(), static_cast<int>(bytes.size()), nullptr, 0) > 0;
}

}  // namespace

std::vector<std::string> ListComPorts() {
  std::vector<std::string> names;
  for (const auto& port : EnumeratePorts()) names.push_back(port.name);
  return names;
}

Response RunOnCom(const std::string& preferred_port,
                  const std::string& probe, const std::string& sale,
                  const std::atomic<bool>& stopping) {
  const std::string requested = NormalizePort(preferred_port);
  if (probe.empty() || (!preferred_port.empty() && requested.empty())) {
    return {4, false, "Revisa el MID y el puerto COM BCI.", {}, {}};
  }
  std::vector<std::string> candidates;
  if (!requested.empty()) {
    candidates.push_back(requested);
  } else {
    for (const auto& port : EnumeratePorts()) {
      if (port.known_bci) candidates.push_back(port.name);
    }
  }
  if (candidates.empty()) {
    return {4, false, "No se detectó el puerto BCI. Elige el COM del POS instalado en Windows.", {}, {}};
  }
  if (candidates.size() > 8) {
    return {4, false, "Hay demasiados puertos BCI. Configura el COM del POS.", {}, {}};
  }

  std::unique_ptr<ComPort> selected;
  Response verification{4, false, "Ningún puerto COM confirmó CONNTEST de BCI.", {}, {}};
  for (const auto& candidate : candidates) {
    if (stopping) break;
    auto port = std::make_unique<ComPort>();
    if (!port->Open(candidate)) continue;
    auto reply = Exchange(*port, probe, 3s, stopping);
    if (reply.code != 0 || !ValidUtf8(reply.json) || !IsConnectionReply(reply.json)) continue;
    if (selected) {
      return {4, false, "Más de un puerto respondió a BCI. Selecciona el COM del POS.", {}, {}};
    }
    reply.port = candidate;
    verification = std::move(reply);
    selected = std::move(port);
  }
  if (stopping) return {4, false, "La operación BCI se interrumpió antes de enviar la venta.", {}, {}};
  if (!selected || sale.empty()) return verification;

  // One financial request, on the same open handle that answered CONNTEST.
  auto result = Exchange(*selected, sale, 60s, stopping);
  result.port = verification.port;
  if (result.code == 0 && !ValidUtf8(result.json)) {
    result.code = 4;
    result.message = "La respuesta del POS no está en UTF-8; revisa la operación antes de repetir.";
    result.json.clear();
  }
  return result;
}

}  // namespace bci
