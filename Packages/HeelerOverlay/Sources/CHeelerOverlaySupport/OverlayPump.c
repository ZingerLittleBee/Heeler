#include "CHeelerOverlaySupport.h"

#include <CZeroTier/ZeroTierSockets.h>
#include <CZeroTier/heeler_zerotier.h>

#include <errno.h>
#include <fcntl.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

#define PUMP_BUFFER_SIZE (64 * 1024)
#define PUMP_WAIT_SLICE_MAX_MS 25
#define PUMP_STALL_BUDGET_MS 90000
#define PUMP_DRAIN_BUDGET_MS 2000
#define CONNECT_SLICE_MS 50

static long long monotonic_ms(void) {
    struct timespec now;
    clock_gettime(CLOCK_MONOTONIC, &now);
    return (long long)now.tv_sec * 1000 + now.tv_nsec / 1000000;
}

enum {
    READY_READ = 1,
    READY_WRITE = 2,
    READY_ERROR = 4,
};

enum {
    IO_WOULD_BLOCK = -1,
    IO_FAILED = -2,
};

typedef struct {
    ssize_t (*recv)(int fd, void *buffer, size_t length);
    ssize_t (*send)(int fd, const void *buffer, size_t length);
    int (*wait)(int fd, int want_read, int want_write, int timeout_ms);
    void (*shutdown_write)(int fd);
    void (*close)(int fd);
} endpoint_ops;

struct heeler_overlay_pump {
    atomic_int references;
    atomic_int stop;
    atomic_int zt_down_done;
    int local_fd;
    int remote_fd;
    int wake_read_fd;
    int wake_write_fd;
    int is_zt;
    const endpoint_ops *remote_ops;
    pthread_mutex_t zt_lock;
    long long remote_send_blocked_until_ms;
};

struct heeler_overlay_cancel {
    atomic_int flag;
};

static atomic_int live_pumps;

heeler_overlay_cancel *heeler_overlay_cancel_create(void) {
    heeler_overlay_cancel *cancel = calloc(1, sizeof(*cancel));
    if (cancel != NULL) {
        atomic_init(&cancel->flag, 0);
    }
    return cancel;
}

void heeler_overlay_cancel_set(heeler_overlay_cancel *cancel) {
    if (cancel != NULL) {
        atomic_store(&cancel->flag, 1);
    }
}

int heeler_overlay_cancel_is_set(const heeler_overlay_cancel *cancel) {
    return cancel != NULL && atomic_load(&((heeler_overlay_cancel *)cancel)->flag) != 0;
}

void heeler_overlay_cancel_destroy(heeler_overlay_cancel *cancel) {
    free(cancel);
}

static ssize_t posix_recv(int fd, void *buffer, size_t length) {
    for (;;) {
        ssize_t received = recv(fd, buffer, length, MSG_DONTWAIT);
        if (received >= 0) {
            return received;
        }
        if (errno == EINTR) {
            continue;
        }
        return (errno == EAGAIN || errno == EWOULDBLOCK) ? IO_WOULD_BLOCK : IO_FAILED;
    }
}

static ssize_t posix_send(int fd, const void *buffer, size_t length) {
    for (;;) {
        ssize_t sent = send(fd, buffer, length, MSG_DONTWAIT);
        if (sent >= 0) {
            return sent;
        }
        if (errno == EINTR) {
            continue;
        }
        return (errno == EAGAIN || errno == EWOULDBLOCK) ? IO_WOULD_BLOCK : IO_FAILED;
    }
}

static int posix_revents_to_ready(short revents, int want_read) {
    int ready = 0;
    if (revents & POLLIN) {
        ready |= READY_READ;
    }
    if (revents & POLLOUT) {
        ready |= READY_WRITE;
    }
    if (revents & (POLLERR | POLLNVAL)) {
        ready |= READY_ERROR;
    }
    if (revents & POLLHUP) {
        ready |= want_read ? READY_READ : READY_ERROR;
    }
    return ready;
}

static int posix_wait(int fd, int want_read, int want_write, int timeout_ms) {
    struct pollfd descriptor = {
        .fd = fd,
        .events = (short)((want_read ? POLLIN : 0) | (want_write ? POLLOUT : 0)),
        .revents = 0,
    };
    int result = poll(&descriptor, 1, timeout_ms);
    if (result < 0) {
        return errno == EINTR ? 0 : READY_ERROR;
    }
    if (result == 0) {
        return 0;
    }
    return posix_revents_to_ready(descriptor.revents, want_read);
}

static void posix_shutdown_write(int fd) {
    shutdown(fd, SHUT_WR);
}

static void posix_close(int fd) {
    close(fd);
}

static const endpoint_ops posix_ops = {
    .recv = posix_recv,
    .send = posix_send,
    .wait = posix_wait,
    .shutdown_write = posix_shutdown_write,
    .close = posix_close,
};

static ssize_t zt_recv(int fd, void *buffer, size_t length) {
    ssize_t received = zts_bsd_recv(fd, buffer, length, ZTS_MSG_DONTWAIT);
    if (received >= 0) {
        return received;
    }
    return received == -1 ? IO_WOULD_BLOCK : IO_FAILED;
}

static ssize_t zt_send(int fd, const void *buffer, size_t length) {
    ssize_t sent = zts_bsd_send(fd, buffer, length, ZTS_MSG_DONTWAIT);
    if (sent >= 0) {
        return sent;
    }
    return sent == -1 ? IO_WOULD_BLOCK : IO_FAILED;
}

static int zt_wait(int fd, int want_read, int want_write, int timeout_ms) {
    struct zts_pollfd descriptor = {
        .fd = fd,
        .events = (short)((want_read ? ZTS_POLLIN : 0) | (want_write ? ZTS_POLLOUT : 0)),
        .revents = 0,
    };
    int result = zts_bsd_poll(&descriptor, 1, timeout_ms);
    if (result < 0) {
        return READY_ERROR;
    }
    if (result == 0) {
        return 0;
    }
    int ready = 0;
    if (descriptor.revents & ZTS_POLLIN) {
        ready |= READY_READ;
    }
    if (descriptor.revents & ZTS_POLLOUT) {
        ready |= READY_WRITE;
    }
    if (descriptor.revents & (ZTS_POLLERR | ZTS_POLLNVAL | ZTS_POLLHUP)) {
        ready |= READY_ERROR;
    }
    return ready;
}

static void zt_shutdown_write(int fd) {
    zts_bsd_shutdown(fd, ZTS_SHUT_WR);
}

static void zt_close(int fd) {
    zts_bsd_close(fd);
}

static const endpoint_ops zt_ops = {
    .recv = zt_recv,
    .send = zt_send,
    .wait = zt_wait,
    .shutdown_write = zt_shutdown_write,
    .close = zt_close,
};

typedef struct {
    unsigned char data[PUMP_BUFFER_SIZE];
    size_t start;
    size_t end;
} pump_buffer;

typedef struct {
    const endpoint_ops *ops;
    int fd;
    int read_eof;
    int write_shut;
    long long send_blocked_until_ms;
} pump_endpoint;

static size_t buffer_pending(const pump_buffer *buffer) {
    return buffer->end - buffer->start;
}

static size_t buffer_space(pump_buffer *buffer) {
    if (buffer->start == buffer->end) {
        buffer->start = 0;
        buffer->end = 0;
    } else if (buffer->end == PUMP_BUFFER_SIZE && buffer->start > 0) {
        memmove(buffer->data, buffer->data + buffer->start, buffer->end - buffer->start);
        buffer->end -= buffer->start;
        buffer->start = 0;
    }
    return PUMP_BUFFER_SIZE - buffer->end;
}

static void pump_wake(heeler_overlay_pump *pump) {
    if (pump->wake_write_fd >= 0) {
        unsigned char byte = 1;
        ssize_t ignored = write(pump->wake_write_fd, &byte, 1);
        (void)ignored;
    }
}

static void pump_drain_wake(int fd) {
    unsigned char sink[64];
    while (read(fd, sink, sizeof(sink)) > 0) {
    }
}

static void pump_drop_reference(heeler_overlay_pump *pump) {
    if (atomic_fetch_sub(&pump->references, 1) == 1) {
        if (pump->wake_read_fd >= 0) {
            close(pump->wake_read_fd);
        }
        if (pump->wake_write_fd >= 0) {
            close(pump->wake_write_fd);
        }
        pthread_mutex_destroy(&pump->zt_lock);
        free(pump);
    }
}

static ssize_t endpoint_send(pump_endpoint *end, const void *buffer, size_t length) {
    if (end->send_blocked_until_ms > 0 && monotonic_ms() < end->send_blocked_until_ms) {
        return IO_WOULD_BLOCK;
    }
    return end->ops->send(end->fd, buffer, length);
}

static void posix_pump_drain(heeler_overlay_pump *pump, pump_endpoint *destination, pump_buffer *buffer) {
    long long deadline = monotonic_ms() + PUMP_DRAIN_BUDGET_MS;
    while (!destination->write_shut && buffer_pending(buffer) > 0 && !atomic_load(&pump->stop)) {
        long long remaining = deadline - monotonic_ms();
        if (remaining <= 0) {
            break;
        }
        struct pollfd fds[2] = {
            {.fd = destination->fd, .events = POLLOUT, .revents = 0},
            {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0},
        };
        int timeout_ms = remaining > PUMP_DRAIN_BUDGET_MS ? PUMP_DRAIN_BUDGET_MS : (int)remaining;
        int waited = poll(fds, 2, timeout_ms);
        if (waited < 0) {
            if (errno == EINTR) {
                continue;
            }
            return;
        }
        if (waited == 0 || (fds[1].revents & POLLIN && atomic_load(&pump->stop))) {
            continue;
        }
        int ready = posix_revents_to_ready(fds[0].revents, 0);
        if (ready & READY_ERROR) {
            return;
        }
        if (!(ready & READY_WRITE)) {
            continue;
        }
        ssize_t sent = endpoint_send(destination, buffer->data + buffer->start, buffer_pending(buffer));
        if (sent > 0) {
            buffer->start += (size_t)sent;
        } else if (sent == IO_FAILED) {
            return;
        } else {
            struct pollfd wake_pfd = {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0};
            long long pause_ms = deadline - monotonic_ms();
            if (pause_ms > PUMP_WAIT_SLICE_MAX_MS) {
                pause_ms = PUMP_WAIT_SLICE_MAX_MS;
            }
            if (pause_ms > 0) {
                poll(&wake_pfd, 1, (int)pause_ms);
            }
        }
    }
    if (!destination->write_shut && buffer_pending(buffer) == 0) {
        destination->ops->shutdown_write(destination->fd);
        destination->write_shut = 1;
    }
}

static void posix_pump_run(heeler_overlay_pump *pump, pump_endpoint ends[2], pump_buffer buffers[2]) {
    long long stalled_since = 0;
    int stalled_write[2] = {0, 0};

    while (!atomic_load(&pump->stop)) {
        int want_read[2];
        int want_write[2];
        for (int i = 0; i < 2; i++) {
            want_read[i] = !ends[i].read_eof && buffer_space(&buffers[i]) > 0;
            want_write[i] = !ends[i].write_shut && buffer_pending(&buffers[1 - i]) > 0;
        }

        int finished = 1;
        for (int i = 0; i < 2; i++) {
            if (!(ends[i].read_eof && buffer_pending(&buffers[i]) == 0 && ends[1 - i].write_shut)) {
                finished = 0;
            }
        }
        if (finished) {
            return;
        }

        int any_stalled_write = (stalled_write[0] && want_write[0]) || (stalled_write[1] && want_write[1]);
        struct pollfd fds[3];
        for (int i = 0; i < 2; i++) {
            short events = 0;
            if (want_read[i]) {
                events |= POLLIN;
            }
            if (want_write[i] && !stalled_write[i]) {
                events |= POLLOUT;
            }
            fds[i].fd = events != 0 ? ends[i].fd : -1;
            fds[i].events = events;
            fds[i].revents = 0;
        }
        fds[2].fd = pump->wake_read_fd;
        fds[2].events = POLLIN;
        fds[2].revents = 0;

        int timeout_ms = any_stalled_write ? PUMP_WAIT_SLICE_MAX_MS : -1;
        int waited = poll(fds, 3, timeout_ms);
        if (waited < 0) {
            if (errno == EINTR) {
                continue;
            }
            return;
        }
        if (fds[2].revents & POLLIN) {
            if (!atomic_load(&pump->stop)) {
                pump_drain_wake(pump->wake_read_fd);
            } else {
                return;
            }
        }
        if (waited == 0) {
            stalled_write[0] = 0;
            stalled_write[1] = 0;
            if (stalled_since > 0 && monotonic_ms() - stalled_since > PUMP_STALL_BUDGET_MS) {
                return;
            }
            continue;
        }

        int ready[2] = {
            fds[0].fd >= 0 ? posix_revents_to_ready(fds[0].revents, want_read[0]) : 0,
            fds[1].fd >= 0 ? posix_revents_to_ready(fds[1].revents, want_read[1]) : 0,
        };

        int progressed = 0;
        int failed = -1;

        for (int i = 0; i < 2; i++) {
            if ((ready[i] & READY_READ) && want_read[i]) {
                pump_buffer *buffer = &buffers[i];
                size_t space = buffer_space(buffer);
                ssize_t received = ends[i].ops->recv(ends[i].fd, buffer->data + buffer->end, space);
                if (received > 0) {
                    buffer->end += (size_t)received;
                    progressed = 1;
                } else if (received == 0) {
                    ends[i].read_eof = 1;
                    progressed = 1;
                } else if (received == IO_FAILED && failed < 0) {
                    failed = i;
                }
            }
            if ((ready[i] & READY_ERROR) && failed < 0) {
                failed = i;
            }
        }

        for (int i = 0; i < 2; i++) {
            pump_buffer *buffer = &buffers[1 - i];
            if (i == failed) {
                continue;
            }
            if ((ready[i] & READY_WRITE) && !ends[i].write_shut && buffer_pending(buffer) > 0) {
                ssize_t sent = endpoint_send(&ends[i], buffer->data + buffer->start, buffer_pending(buffer));
                if (sent > 0) {
                    buffer->start += (size_t)sent;
                    stalled_write[i] = 0;
                    progressed = 1;
                } else if (sent == IO_FAILED && failed < 0) {
                    failed = i;
                } else if (sent == IO_WOULD_BLOCK) {
                    stalled_write[i] = 1;
                }
            }
        }

        if (failed >= 0) {
            posix_pump_drain(pump, &ends[1 - failed], &buffers[failed]);
            return;
        }

        for (int i = 0; i < 2; i++) {
            if (ends[i].read_eof && buffer_pending(&buffers[i]) == 0 && !ends[1 - i].write_shut) {
                ends[1 - i].ops->shutdown_write(ends[1 - i].fd);
                ends[1 - i].write_shut = 1;
                progressed = 1;
            }
        }

        if (progressed) {
            stalled_since = 0;
        } else if (stalled_write[0] || stalled_write[1]) {
            long long now = monotonic_ms();
            if (stalled_since == 0) {
                stalled_since = now;
            } else if (now - stalled_since > PUMP_STALL_BUDGET_MS) {
                return;
            }
        }
    }
}

static ssize_t zt_locked_recv(heeler_overlay_pump *pump, void *buffer, size_t length) {
    pthread_mutex_lock(&pump->zt_lock);
    ssize_t result = zt_recv(pump->remote_fd, buffer, length);
    pthread_mutex_unlock(&pump->zt_lock);
    return result;
}

static ssize_t zt_locked_send(heeler_overlay_pump *pump, const void *buffer, size_t length) {
    pthread_mutex_lock(&pump->zt_lock);
    ssize_t result = zt_send(pump->remote_fd, buffer, length);
    pthread_mutex_unlock(&pump->zt_lock);
    return result;
}

static void zt_locked_shutdown(heeler_overlay_pump *pump, int how) {
    pthread_mutex_lock(&pump->zt_lock);
    zts_bsd_shutdown(pump->remote_fd, how);
    pthread_mutex_unlock(&pump->zt_lock);
}

static void *zt_down_thread(void *argument) {
    heeler_overlay_pump *pump = argument;
    pthread_setname_np("dev.bybee.heeler.overlay-pump-zt-rx");

    pump_buffer *buffer = calloc(1, sizeof(pump_buffer));
    if (buffer == NULL) {
        atomic_store(&pump->stop, 1);
        atomic_store(&pump->zt_down_done, 1);
        pump_wake(pump);
        return NULL;
    }

    int zt_eof = 0;
    int zt_error_after_drain = 0;
    int local_write_shut = 0;
    long long stalled_since = 0;

    while (!atomic_load(&pump->stop)) {
        if (buffer_pending(buffer) > 0) {
            ssize_t sent = posix_send(pump->local_fd, buffer->data + buffer->start, buffer_pending(buffer));
            if (sent > 0) {
                buffer->start += (size_t)sent;
                stalled_since = 0;
                continue;
            }
            if (sent == IO_FAILED) {
                atomic_store(&pump->stop, 1);
                break;
            }
            struct pollfd fds[2] = {
                {.fd = pump->local_fd, .events = POLLOUT, .revents = 0},
                {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0},
            };
            int waited = poll(fds, 2, -1);
            if (waited < 0) {
                if (errno == EINTR) {
                    continue;
                }
                atomic_store(&pump->stop, 1);
                break;
            }
            if ((fds[1].revents & POLLIN) && atomic_load(&pump->stop)) {
                break;
            }
            if (fds[0].revents & (POLLERR | POLLNVAL | POLLHUP)) {
                atomic_store(&pump->stop, 1);
                break;
            }
            continue;
        }

        if (zt_error_after_drain) {
            if (!local_write_shut) {
                posix_shutdown_write(pump->local_fd);
                local_write_shut = 1;
            }
            atomic_store(&pump->stop, 1);
            break;
        }

        if (zt_eof) {
            if (!local_write_shut) {
                posix_shutdown_write(pump->local_fd);
                local_write_shut = 1;
            }
            break;
        }

        int ready = zt_wait(pump->remote_fd, 1, 0, -1);
        if (atomic_load(&pump->stop)) {
            break;
        }
        if (ready == 0) {
            continue;
        }

        int zt_failed = (ready & READY_ERROR) != 0;
        if (ready & READY_READ) {
            size_t space = buffer_space(buffer);
            ssize_t received = zt_locked_recv(pump, buffer->data + buffer->end, space);
            if (received > 0) {
                buffer->end += (size_t)received;
                stalled_since = 0;
                if (zt_failed) {
                    zt_error_after_drain = 1;
                }
                continue;
            }
            if (received == 0) {
                zt_eof = 1;
                stalled_since = 0;
                continue;
            }
            if (received == IO_FAILED) {
                zt_failed = 1;
            } else if (!zt_failed) {
                long long now = monotonic_ms();
                if (stalled_since == 0) {
                    stalled_since = now;
                } else if (now - stalled_since > PUMP_STALL_BUDGET_MS) {
                    atomic_store(&pump->stop, 1);
                    break;
                }
                usleep(PUMP_WAIT_SLICE_MAX_MS * 1000);
                continue;
            }
        }

        if (zt_failed) {
            if (buffer_pending(buffer) > 0) {
                pump_endpoint local_end = {
                    .ops = &posix_ops,
                    .fd = pump->local_fd,
                    .read_eof = 0,
                    .write_shut = local_write_shut,
                    .send_blocked_until_ms = 0,
                };
                posix_pump_drain(pump, &local_end, buffer);
            }
            atomic_store(&pump->stop, 1);
            break;
        }
    }

    free(buffer);
    atomic_store(&pump->zt_down_done, 1);
    pump_wake(pump);
    return NULL;
}

static void zt_pump_run(heeler_overlay_pump *pump) {
    pump_buffer *buffer = calloc(1, sizeof(pump_buffer));
    if (buffer == NULL) {
        return;
    }

    pthread_t down_thread;
    if (pthread_create(&down_thread, NULL, zt_down_thread, pump) != 0) {
        free(buffer);
        return;
    }

    int local_eof = 0;
    int zt_write_shut = 0;
    long long stalled_since = 0;

    while (!atomic_load(&pump->stop)) {
        if (buffer_pending(buffer) > 0) {
            ssize_t sent = zt_locked_send(pump, buffer->data + buffer->start, buffer_pending(buffer));
            if (sent > 0) {
                buffer->start += (size_t)sent;
                stalled_since = 0;
                continue;
            }
            if (sent == IO_FAILED) {
                atomic_store(&pump->stop, 1);
                break;
            }
            int ready = zt_wait(pump->remote_fd, 0, 1, PUMP_WAIT_SLICE_MAX_MS);
            if (atomic_load(&pump->stop)) {
                break;
            }
            if (ready & READY_ERROR) {
                atomic_store(&pump->stop, 1);
                break;
            }
            if (ready & READY_WRITE) {
                ssize_t retry = zt_locked_send(pump, buffer->data + buffer->start, buffer_pending(buffer));
                if (retry > 0) {
                    buffer->start += (size_t)retry;
                    stalled_since = 0;
                    continue;
                }
                if (retry == IO_FAILED) {
                    atomic_store(&pump->stop, 1);
                    break;
                }
                long long now = monotonic_ms();
                if (stalled_since == 0) {
                    stalled_since = now;
                } else if (now - stalled_since > PUMP_STALL_BUDGET_MS) {
                    atomic_store(&pump->stop, 1);
                    break;
                }
                struct pollfd wake_pfd = {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0};
                poll(&wake_pfd, 1, PUMP_WAIT_SLICE_MAX_MS);
            }
            continue;
        }

        if (local_eof) {
            if (!zt_write_shut) {
                zt_locked_shutdown(pump, ZTS_SHUT_WR);
                zt_write_shut = 1;
            }
            if (atomic_load(&pump->zt_down_done)) {
                break;
            }
            struct pollfd wake_pfd = {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0};
            poll(&wake_pfd, 1, -1);
            if (!atomic_load(&pump->stop)) {
                pump_drain_wake(pump->wake_read_fd);
            }
            continue;
        }

        struct pollfd fds[2] = {
            {.fd = pump->local_fd, .events = POLLIN, .revents = 0},
            {.fd = pump->wake_read_fd, .events = POLLIN, .revents = 0},
        };
        int waited = poll(fds, 2, -1);
        if (waited < 0) {
            if (errno == EINTR) {
                continue;
            }
            atomic_store(&pump->stop, 1);
            break;
        }
        if (fds[1].revents & POLLIN) {
            if (atomic_load(&pump->stop)) {
                break;
            }
            pump_drain_wake(pump->wake_read_fd);
        }
        int ready = posix_revents_to_ready(fds[0].revents, 1);
        if (ready & READY_READ) {
            size_t space = buffer_space(buffer);
            ssize_t received = posix_recv(pump->local_fd, buffer->data + buffer->end, space);
            if (received > 0) {
                buffer->end += (size_t)received;
                stalled_since = 0;
                continue;
            }
            if (received == 0) {
                local_eof = 1;
                stalled_since = 0;
                continue;
            }
            if (received == IO_FAILED) {
                atomic_store(&pump->stop, 1);
                break;
            }
        }
        if (ready & READY_ERROR) {
            atomic_store(&pump->stop, 1);
            break;
        }
    }

    if (!atomic_load(&pump->zt_down_done)) {
        atomic_store(&pump->stop, 1);
        zt_locked_shutdown(pump, ZTS_SHUT_RDWR);
    }
    pthread_join(down_thread, NULL);
    free(buffer);
}

static void *pump_thread(void *argument) {
    heeler_overlay_pump *pump = argument;
    pthread_setname_np("dev.bybee.heeler.overlay-pump");

    if (pump->is_zt) {
        zt_pump_run(pump);
    } else {
        pump_buffer *buffers = calloc(2, sizeof(pump_buffer));
        if (buffers != NULL) {
            pump_endpoint ends[2] = {
                {.ops = &posix_ops, .fd = pump->local_fd, .read_eof = 0, .write_shut = 0,
                 .send_blocked_until_ms = 0},
                {.ops = pump->remote_ops, .fd = pump->remote_fd, .read_eof = 0, .write_shut = 0,
                 .send_blocked_until_ms = pump->remote_send_blocked_until_ms},
            };
            posix_pump_run(pump, ends, buffers);
            free(buffers);
        }
    }

    pump->remote_ops->close(pump->remote_fd);
    close(pump->local_fd);
    atomic_fetch_sub(&live_pumps, 1);
    pump_drop_reference(pump);
    return NULL;
}

static int set_no_sigpipe(int fd) {
    int enabled = 1;
    return setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &enabled, sizeof(enabled));
}

static int set_cloexec(int fd) {
    int flags = fcntl(fd, F_GETFD, 0);
    return flags < 0 ? -1 : fcntl(fd, F_SETFD, flags | FD_CLOEXEC);
}

static int set_nonblocking(int fd) {
    int flags = fcntl(fd, F_GETFL, 0);
    return flags < 0 ? -1 : fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

static int pump_start(
    int remote_fd,
    const endpoint_ops *remote_ops,
    int is_zt,
    long long remote_send_blocked_until_ms,
    heeler_overlay_pump **pump_out) {
    int pair[2];
    if (socketpair(AF_UNIX, SOCK_STREAM, 0, pair) != 0) {
        remote_ops->close(remote_fd);
        return HEELER_OVERLAY_ERR_RESOURCES;
    }
    if (set_no_sigpipe(pair[0]) != 0 || set_no_sigpipe(pair[1]) != 0
        || set_cloexec(pair[0]) != 0 || set_cloexec(pair[1]) != 0
        || set_nonblocking(pair[1]) != 0) {
        close(pair[0]);
        close(pair[1]);
        remote_ops->close(remote_fd);
        return HEELER_OVERLAY_ERR_SOCKET;
    }

    int wake_pipe[2] = {-1, -1};
    if (pipe(wake_pipe) != 0
        || set_cloexec(wake_pipe[0]) != 0 || set_cloexec(wake_pipe[1]) != 0
        || set_nonblocking(wake_pipe[0]) != 0 || set_nonblocking(wake_pipe[1]) != 0) {
        if (wake_pipe[0] >= 0) {
            close(wake_pipe[0]);
        }
        if (wake_pipe[1] >= 0) {
            close(wake_pipe[1]);
        }
        close(pair[0]);
        close(pair[1]);
        remote_ops->close(remote_fd);
        return HEELER_OVERLAY_ERR_RESOURCES;
    }

    heeler_overlay_pump *pump = calloc(1, sizeof(*pump));
    if (pump == NULL) {
        close(wake_pipe[0]);
        close(wake_pipe[1]);
        close(pair[0]);
        close(pair[1]);
        remote_ops->close(remote_fd);
        return HEELER_OVERLAY_ERR_RESOURCES;
    }
    atomic_init(&pump->references, 2);
    atomic_init(&pump->stop, 0);
    atomic_init(&pump->zt_down_done, 0);
    pump->local_fd = pair[1];
    pump->remote_fd = remote_fd;
    pump->wake_read_fd = wake_pipe[0];
    pump->wake_write_fd = wake_pipe[1];
    pump->is_zt = is_zt;
    pump->remote_ops = remote_ops;
    pthread_mutex_init(&pump->zt_lock, NULL);
    pump->remote_send_blocked_until_ms = remote_send_blocked_until_ms;

    pthread_attr_t attributes;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    atomic_fetch_add(&live_pumps, 1);
    pthread_t thread;
    int created = pthread_create(&thread, &attributes, pump_thread, pump);
    pthread_attr_destroy(&attributes);
    if (created != 0) {
        atomic_fetch_sub(&live_pumps, 1);
        close(pair[0]);
        close(pair[1]);
        remote_ops->close(remote_fd);
        close(wake_pipe[0]);
        close(wake_pipe[1]);
        pthread_mutex_destroy(&pump->zt_lock);
        free(pump);
        return HEELER_OVERLAY_ERR_RESOURCES;
    }

    *pump_out = pump;
    return pair[0];
}

int heeler_posix_pump_start(int remote_fd, heeler_overlay_pump **pump_out) {
    if (remote_fd < 0 || pump_out == NULL) {
        return HEELER_OVERLAY_ERR_ARGUMENT;
    }
    if (set_no_sigpipe(remote_fd) != 0 || set_nonblocking(remote_fd) != 0) {
        close(remote_fd);
        return HEELER_OVERLAY_ERR_SOCKET;
    }
    return pump_start(remote_fd, &posix_ops, 0, 0, pump_out);
}

int heeler_posix_pump_start_stalling_sends(
    int remote_fd,
    int stall_ms,
    heeler_overlay_pump **pump_out) {
    if (remote_fd < 0 || pump_out == NULL || stall_ms < 0) {
        return HEELER_OVERLAY_ERR_ARGUMENT;
    }
    if (set_no_sigpipe(remote_fd) != 0 || set_nonblocking(remote_fd) != 0) {
        close(remote_fd);
        return HEELER_OVERLAY_ERR_SOCKET;
    }
    return pump_start(remote_fd, &posix_ops, 0, monotonic_ms() + stall_ms, pump_out);
}

int heeler_zt_pump_start(int zts_fd, heeler_overlay_pump **pump_out) {
    if (zts_fd < 0 || pump_out == NULL) {
        return HEELER_OVERLAY_ERR_ARGUMENT;
    }
    if (zts_bsd_fcntl(zts_fd, ZTS_F_SETFL, ZTS_O_NONBLOCK) < 0) {
        zts_bsd_close(zts_fd);
        return HEELER_OVERLAY_ERR_SOCKET;
    }
    return pump_start(zts_fd, &zt_ops, 1, 0, pump_out);
}

void heeler_overlay_pump_release(heeler_overlay_pump *pump) {
    if (pump == NULL) {
        return;
    }
    atomic_store(&pump->stop, 1);
    pump_wake(pump);
    pump_drop_reference(pump);
}

int heeler_overlay_pump_live_count(void) {
    return atomic_load(&live_pumps);
}

// MARK: - libzt connect

/* The socket's own pending error (SO_ERROR), read through lwIP rather than
 * the process-wide zts_errno. 0 while a connect is still in progress or
 * after it succeeded. */
static int zt_socket_error(int fd) {
    int error = 0;
    zts_socklen_t length = sizeof(error);
    if (zts_bsd_getsockopt(fd, ZTS_SOL_SOCKET, ZTS_SO_ERROR, &error, &length) != 0) {
        return ZTS_EBADF;
    }
    return (error == ZTS_EINPROGRESS || error == ZTS_EALREADY) ? 0 : error;
}

/* The node's own address on `net_id` in `family`, port 0, ready for bind.
 * libzt keeps a managed address's netmask bits in its port field. */
static int zt_network_source(
    uint64_t net_id,
    zts_sa_family_t family,
    struct zts_sockaddr_storage *source,
    zts_socklen_t *source_length) {
    memset(source, 0, sizeof(*source));
    if (zts_addr_get(net_id, family, source) != ZTS_ERR_OK) {
        return HEELER_OVERLAY_ERR_NO_SOURCE;
    }
    if (family == ZTS_AF_INET) {
        struct zts_sockaddr_in *in4 = (struct zts_sockaddr_in *)source;
        if (in4->sin_family != ZTS_AF_INET) {
            return HEELER_OVERLAY_ERR_NO_SOURCE;
        }
        in4->sin_port = 0;
        *source_length = sizeof(struct zts_sockaddr_in);
    } else {
        struct zts_sockaddr_in6 *in6 = (struct zts_sockaddr_in6 *)source;
        if (in6->sin6_family != ZTS_AF_INET6) {
            return HEELER_OVERLAY_ERR_NO_SOURCE;
        }
        in6->sin6_port = 0;
        *source_length = sizeof(struct zts_sockaddr_in6);
    }
    return HEELER_OVERLAY_OK;
}

int heeler_zt_connect(
    const char *ip,
    uint16_t port,
    uint64_t net_id,
    int timeout_ms,
    const heeler_overlay_cancel *cancel,
    int *zts_fd_out) {
    if (ip == NULL || zts_fd_out == NULL || timeout_ms < 0) {
        return HEELER_OVERLAY_ERR_ARGUMENT;
    }

    struct zts_sockaddr_storage storage;
    memset(&storage, 0, sizeof(storage));
    zts_socklen_t address_length = sizeof(storage);
    struct zts_sockaddr *address = (struct zts_sockaddr *)&storage;
    if (zts_util_ipstr_to_saddr(ip, port, address, &address_length) != ZTS_ERR_OK) {
        return HEELER_OVERLAY_ERR_ARGUMENT;
    }

    /* The connection leaves from the node's address on `net_id` and is
     * bound to that network's interface (heeler_zt_bind_network, like
     * SO_BINDTODEVICE). Two joined networks can assign this node the same
     * address and overlapping subnets, so the source address alone does not
     * name the network; the interface does. A bound socket bypasses lwIP's
     * routing table, so it never takes a route another network's controller
     * pushed, and a destination its own network cannot reach would go
     * unanswered until the timeout: heeler_zt_network_reaches refuses that
     * at once (IPv4 only; the network's subnet, or one of its managed routes
     * through a gateway on that subnet). */
    struct zts_sockaddr_storage source_storage;
    zts_socklen_t source_length = 0;
    if (net_id != 0) {
        int source = zt_network_source(net_id, address->sa_family, &source_storage, &source_length);
        if (source != HEELER_OVERLAY_OK) {
            return source;
        }
        const void *destination = address->sa_family == ZTS_AF_INET
            ? (const void *)&((struct zts_sockaddr_in *)address)->sin_addr
            : (const void *)&((struct zts_sockaddr_in6 *)address)->sin6_addr;
        int reaches = heeler_zt_network_reaches(net_id, address->sa_family, destination);
        if (reaches == HEELER_ZT_ERR_NO_ROUTE) {
            return HEELER_OVERLAY_ERR_NO_ROUTE;
        }
        if (reaches == ZTS_ERR_NO_RESULT) {
            return HEELER_OVERLAY_ERR_NO_SOURCE;
        }
        if (reaches != ZTS_ERR_OK) {
            return HEELER_OVERLAY_ERR_SOCKET;
        }
    }

    int fd = zts_bsd_socket(address->sa_family, ZTS_SOCK_STREAM, 0);
    if (fd < 0) {
        return HEELER_OVERLAY_ERR_SOCKET;
    }
    if (net_id != 0) {
        if (zts_bsd_bind(fd, (struct zts_sockaddr *)&source_storage, source_length) < 0) {
            zts_bsd_close(fd);
            return HEELER_OVERLAY_ERR_SOCKET;
        }
        int bound = heeler_zt_bind_network(fd, net_id, address->sa_family);
        if (bound != ZTS_ERR_OK) {
            zts_bsd_close(fd);
            return bound == ZTS_ERR_NO_RESULT ? HEELER_OVERLAY_ERR_NO_SOURCE : HEELER_OVERLAY_ERR_SOCKET;
        }
    }
    if (zts_bsd_fcntl(fd, ZTS_F_SETFL, ZTS_O_NONBLOCK) < 0) {
        zts_bsd_close(fd);
        return HEELER_OVERLAY_ERR_SOCKET;
    }
    int enabled = 1;
    zts_bsd_setsockopt(fd, ZTS_IPPROTO_TCP, ZTS_TCP_NODELAY, &enabled, sizeof(enabled));

    if (zts_bsd_connect(fd, address, address_length) == 0) {
        *zts_fd_out = fd;
        return HEELER_OVERLAY_OK;
    }
    /* Never zts_errno: it is process-wide and other streams' pumps write
     * it concurrently. The socket's own SO_ERROR reports an immediate
     * failure; otherwise the connect is in progress. */
    if (zt_socket_error(fd) != 0) {
        zts_bsd_close(fd);
        return HEELER_OVERLAY_ERR_REFUSED;
    }

    long long deadline = monotonic_ms() + timeout_ms;
    for (;;) {
        if (heeler_overlay_cancel_is_set(cancel)) {
            zts_bsd_close(fd);
            return HEELER_OVERLAY_ERR_CANCELLED;
        }
        long long remaining = deadline - monotonic_ms();
        if (remaining <= 0) {
            zts_bsd_close(fd);
            return HEELER_OVERLAY_ERR_TIMEOUT;
        }
        int slice = remaining < CONNECT_SLICE_MS ? (int)remaining : CONNECT_SLICE_MS;
        struct zts_pollfd descriptor = {.fd = fd, .events = ZTS_POLLOUT, .revents = 0};
        int result = zts_bsd_poll(&descriptor, 1, slice);
        if (result < 0) {
            zts_bsd_close(fd);
            return HEELER_OVERLAY_ERR_SOCKET;
        }
        if (result == 0) {
            if (zt_socket_error(fd) != 0) {
                zts_bsd_close(fd);
                return HEELER_OVERLAY_ERR_REFUSED;
            }
            continue;
        }
        if (descriptor.revents & (ZTS_POLLERR | ZTS_POLLNVAL | ZTS_POLLHUP)) {
            zts_bsd_close(fd);
            return HEELER_OVERLAY_ERR_REFUSED;
        }
        if (descriptor.revents & ZTS_POLLOUT) {
            if (zt_socket_error(fd) != 0) {
                zts_bsd_close(fd);
                return HEELER_OVERLAY_ERR_REFUSED;
            }
            *zts_fd_out = fd;
            return HEELER_OVERLAY_OK;
        }
    }
}
