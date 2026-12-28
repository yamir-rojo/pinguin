#define FD_SETSIZE 256
#include <winsock2.h>
#include <windows.h>
#include <stdint.h>
#include <stdbool.h>

#pragma comment(lib, "ws2_32.lib")

typedef struct { uint8_t *data; int64_t len; } Bytes;

int64_t tcp_listen(int32_t port) {
    WSADATA data;
    if (WSAStartup(MAKEWORD(2, 2), &data)) return -1;
    SOCKET listener = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (listener != INVALID_SOCKET) {
        BOOL exclusive = TRUE;
        struct sockaddr_in address = {0};
        address.sin_family = AF_INET;
        address.sin_port = htons((uint16_t)port);
        address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (!setsockopt(listener, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, (char *)&exclusive, sizeof exclusive) &&
            !bind(listener, (struct sockaddr *)&address, sizeof address) && !listen(listener, SOMAXCONN)) {
            u_long on = 1;
            if (!ioctlsocket(listener, FIONBIO, &on)) return (int64_t)listener;
        }
        closesocket(listener);
    }
    WSACleanup();
    return -1;
}


typedef struct { int64_t *data; int64_t len; } Sockets;

// flags in: request write notification. Out: 1 readable, 2 writable.
int32_t tcp_poll(int64_t listener, Sockets slots, Bytes flags, int32_t wait_ms) {
    if (slots.len >= FD_SETSIZE || flags.len != slots.len) return -1;
    fd_set reads, writes;
    FD_ZERO(&reads);
    FD_ZERO(&writes);
    FD_SET((SOCKET)listener, &reads);
    for (int i = 0; i < slots.len; ++i) {
        if (slots.data[i] < 0) continue;
        FD_SET((SOCKET)slots.data[i], &reads);
        if (flags.data[i]) FD_SET((SOCKET)slots.data[i], &writes);
    }
    struct timeval interval = { 0, wait_ms * 1000 };
    int events = select(0, &reads, &writes, NULL, &interval);
    if (events < 0) return -1;
    for (int i = 0; i < slots.len; ++i) {
        SOCKET s = (SOCKET)slots.data[i];
        flags.data[i] = s == INVALID_SOCKET ? 0 :
            (FD_ISSET(s, &reads) ? 1 : 0) | (FD_ISSET(s, &writes) ? 2 : 0);
    }
    return FD_ISSET((SOCKET)listener, &reads) ? 1 : 0;
}

int64_t tcp_accept(int64_t listener) {
    SOCKET s = accept((SOCKET)listener, NULL, NULL);
    if (s == INVALID_SOCKET) return -1;
    u_long on = 1;
    if (ioctlsocket(s, FIONBIO, &on)) { closesocket(s); return -1; }
    BOOL yes = TRUE;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, (const char *)&yes, sizeof yes);
    return (int64_t)s;
}

int32_t tcp_receive(int64_t client, Bytes bytes) {
    int n = recv((SOCKET)client, (char *)bytes.data, (int)bytes.len, 0);
    return n == SOCKET_ERROR && WSAGetLastError() == WSAEWOULDBLOCK ? -2 : n;
}

int32_t tcp_send(int64_t client, Bytes bytes) {
    int n = send((SOCKET)client, (const char *)bytes.data, (int)bytes.len, 0);
    return n == SOCKET_ERROR && WSAGetLastError() == WSAEWOULDBLOCK ? 0 : n;
}

void tcp_close(int64_t client) { closesocket((SOCKET)client); }
void tcp_cleanup(void) { WSACleanup(); }
