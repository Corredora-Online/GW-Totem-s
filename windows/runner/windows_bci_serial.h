#ifndef RUNNER_WINDOWS_BCI_SERIAL_H_
#define RUNNER_WINDOWS_BCI_SERIAL_H_

#include <vector>

#include "bci_wire_protocol.h"

namespace bci {

std::vector<std::string> ListComPorts();
Response RunOnCom(const std::string& preferred_port,
                  const std::string& probe, const std::string& sale,
                  const std::atomic<bool>& stopping);

}  // namespace bci
#endif  // RUNNER_WINDOWS_BCI_SERIAL_H_
