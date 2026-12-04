#ifndef C_HEELER_SSH_SUPPORT_H
#define C_HEELER_SSH_SUPPORT_H

#include <CLibSSH2/libssh2.h>

int heeler_libssh2_abandon_session(LIBSSH2_SESSION *session);
void heeler_libssh2_prepare_session_abandonment(LIBSSH2_SESSION *session);

typedef ssize_t (*heeler_libssh2_receive_callback)(
    libssh2_socket_t socket,
    void *buffer,
    size_t length,
    int flags,
    void **abstract
);

typedef ssize_t (*heeler_libssh2_send_callback)(
    libssh2_socket_t socket,
    const void *buffer,
    size_t length,
    int flags,
    void **abstract
);

void heeler_libssh2_set_receive_callback(
    LIBSSH2_SESSION *session,
    heeler_libssh2_receive_callback callback
);

void heeler_libssh2_set_send_callback(
    LIBSSH2_SESSION *session,
    heeler_libssh2_send_callback callback
);

int heeler_socket_readable_bytes(int fd);

#endif
