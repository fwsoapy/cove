// Remote Watch Guard's eyes. Both checks are plain system calls, cheap enough to run every second.
#include "CoveProbe.h"
#include <stdlib.h>
#include <string.h>
#include <libproc.h>
#include <sys/types.h>
#include <sys/sysctl.h>
#include <sys/socket.h>
#include <sys/socketvar.h>
#include <netinet/in.h>
#include <netinet/in_pcb.h>
#include <netinet/tcp.h>
#include <netinet/tcp_fsm.h>
#include <netinet/tcp_var.h>
#include <arpa/inet.h>

#ifndef INP_IPV4
#define INP_IPV4 0x1  // inp_vflag: the connection is IPv4 (not in every SDK's public headers)
#endif

static int loopback(const struct xinpcb64 *inp) {
    if (inp->inp_vflag & INP_IPV4) return (ntohl(inp->inp_dependfaddr.inp46_foreign.ia46_addr4.s_addr) >> 24) == 127;
    const struct in6_addr *a = &inp->inp_dependfaddr.inp6_foreign;
    if (IN6_IS_ADDR_LOOPBACK(a)) return 1;
    return IN6_IS_ADDR_V4MAPPED(a) && a->s6_addr[12] == 127;
}

// The kernel's own list of every TCP connection, the one netstat reads. It needs no extra rights and covers
// connections owned by root, which is how screensharingd runs.
int cove_inbound_session(const uint16_t *ports, int count) {
    size_t len = 0;
    if (sysctlbyname("net.inet.tcp.pcblist64", NULL, &len, NULL, 0) < 0) return -1;
    char *buf = malloc(len);
    if (!buf) return -1;
    if (sysctlbyname("net.inet.tcp.pcblist64", buf, &len, NULL, 0) < 0) { free(buf); return -1; }
    int found = 0;
    const struct xinpgen *head = (const struct xinpgen *)buf;
    // A record per connection, then a closing header that is shorter than a record.
    for (size_t at = head->xig_len; !found && at + sizeof(struct xtcpcb64) <= len;) {
        const struct xtcpcb64 *t = (const struct xtcpcb64 *)(buf + at);
        if (t->xt_len < sizeof(struct xtcpcb64)) break;
        const struct xinpcb64 *inp = &t->xt_inpcb;
        // An incoming connection has the watched port on this side; one this Mac opens has it on the far side.
        if (t->t_state == TCPS_ESTABLISHED && !loopback(inp)) {
            uint16_t local = ntohs(inp->inp_lport);
            for (int i = 0; i < count; i++) if (ports[i] == local) found = 1;
        }
        at += t->xt_len;
    }
    free(buf);
    return found;
}

int cove_running(const char *const *names, int count) {
    static pid_t pids[8192];
    int n = proc_listallpids(pids, sizeof(pids));
    if (n <= 0) return -1;
    char name[2 * MAXCOMLEN + 1];
    for (int i = 0; i < n; i++) {
        if (pids[i] <= 0 || proc_name(pids[i], name, sizeof(name)) <= 0) continue;
        for (int k = 0; k < count; k++) if (strncmp(name, names[k], sizeof(name) - 1) == 0) return 1;
    }
    return 0;
}
