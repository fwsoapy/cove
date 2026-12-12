#include <stdint.h>

/// 1 when an established TCP connection comes in to one of these local ports from an address that is not loopback,
/// 0 when none does, -1 when the connection list could not be read.
int cove_inbound_session(const uint16_t *ports, int count);

/// 1 when a process with one of these names runs, 0 when none does, -1 when the process list could not be read.
int cove_running(const char *const *names, int count);
