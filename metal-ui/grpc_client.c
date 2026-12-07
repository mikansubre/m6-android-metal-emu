#include "grpc_client.h"

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <nghttp2/nghttp2.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <unistd.h>

// ---------- Minimal Protobuf encoder/decoder ----------

typedef struct {
    uint8_t *buf;
    size_t len;
    size_t cap;
} PbBuf;

static void pb_init(PbBuf *b, size_t cap) {
    b->buf = (uint8_t *)malloc(cap);
    b->len = 0;
    b->cap = cap;
}

static void pb_ensure(PbBuf *b, size_t extra) {
    if (b->len + extra <= b->cap) return;
    size_t ncap = b->cap ? b->cap * 2 : 256;
    while (ncap < b->len + extra) ncap *= 2;
    b->buf = (uint8_t *)realloc(b->buf, ncap);
    b->cap = ncap;
}

static void pb_put_varint(PbBuf *b, uint64_t v) {
    pb_ensure(b, 10);
    while (v >= 0x80) {
        b->buf[b->len++] = (uint8_t)((v & 0x7f) | 0x80);
        v >>= 7;
    }
    b->buf[b->len++] = (uint8_t)v;
}

static void pb_put_field_varint(PbBuf *b, uint32_t field, uint64_t v) {
    pb_put_varint(b, ((uint64_t)field << 3) | 0);
    pb_put_varint(b, v);
}

static void pb_put_field_bytes(PbBuf *b, uint32_t field, const void *data, size_t len) {
    pb_put_varint(b, ((uint64_t)field << 3) | 2);
    pb_put_varint(b, len);
    pb_ensure(b, len);
    if (len > 0) {
        memcpy(b->buf + b->len, data, len);
        b->len += len;
    }
}

static bool pb_read_varint(const uint8_t *p, size_t len, size_t *pos, uint64_t *out) {
    uint64_t result = 0;
    int shift = 0;
    while (*pos < len && shift < 64) {
        uint8_t byte = p[(*pos)++];
        result |= (uint64_t)(byte & 0x7f) << shift;
        if ((byte & 0x80) == 0) {
            *out = result;
            return true;
        }
        shift += 7;
    }
    return false;
}

static bool pb_skip_field(const uint8_t *p, size_t len, size_t *pos, uint32_t wire_type) {
    uint64_t v = 0;
    switch (wire_type) {
        case 0: return pb_read_varint(p, len, pos, &v);
        case 1: if (*pos + 8 > len) return false; *pos += 8; return true;
        case 2:
            if (!pb_read_varint(p, len, pos, &v)) return false;
            if (*pos + v > len) return false;
            *pos += (size_t)v;
            return true;
        case 5: if (*pos + 4 > len) return false; *pos += 4; return true;
        default: return false;
    }
}

static void parse_rotation(const uint8_t *p, size_t len, uint32_t *rot_out) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pb_read_varint(p, len, &pos, &tag)) break;
        uint32_t fn = (uint32_t)(tag >> 3);
        uint32_t wt = (uint32_t)(tag & 7);
        if (fn == 1 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v)) *rot_out = (uint32_t)v;
        } else {
            if (!pb_skip_field(p, len, &pos, wt)) break;
        }
    }
}

static void parse_image_format(const uint8_t *p, size_t len, EmuFrameInfo *info) {
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pb_read_varint(p, len, &pos, &tag)) break;
        uint32_t fn = (uint32_t)(tag >> 3);
        uint32_t wt = (uint32_t)(tag & 7);
        if (fn == 2 && wt == 2) {
            uint64_t slen = 0;
            if (!pb_read_varint(p, len, &pos, &slen) || pos + slen > len) break;
            parse_rotation(p + pos, (size_t)slen, &info->rotation);
            pos += (size_t)slen;
        } else if (fn == 3 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v)) info->width = (uint32_t)v;
        } else if (fn == 4 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v)) info->height = (uint32_t)v;
        } else {
            if (!pb_skip_field(p, len, &pos, wt)) break;
        }
    }
}

static void parse_image_msg(const uint8_t *p, size_t len, EmuFrameInfo *info,
                            void *mmap_ptr, size_t mmap_size) {
    memset(info, 0, sizeof(*info));
    size_t pos = 0;
    while (pos < len) {
        uint64_t tag = 0;
        if (!pb_read_varint(p, len, &pos, &tag)) break;
        uint32_t fn = (uint32_t)(tag >> 3);
        uint32_t wt = (uint32_t)(tag & 7);
        if (fn == 1 && wt == 2) {
            uint64_t slen = 0;
            if (!pb_read_varint(p, len, &pos, &slen) || pos + slen > len) break;
            parse_image_format(p + pos, (size_t)slen, info);
            pos += (size_t)slen;
        } else if (fn == 2 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v) && info->width == 0) info->width = (uint32_t)v;
        } else if (fn == 3 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v) && info->height == 0) info->height = (uint32_t)v;
        } else if (fn == 4 && wt == 2) {
            // Fallback: if emulator sent inline pixels instead of MMAP, copy into mmap buffer.
            uint64_t slen = 0;
            if (!pb_read_varint(p, len, &pos, &slen) || pos + slen > len) break;
            if (slen > 0 && mmap_ptr && slen <= mmap_size) {
                memcpy(mmap_ptr, p + pos, (size_t)slen);
            }
            pos += (size_t)slen;
        } else if (fn == 5 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v)) info->seq = (uint32_t)v;
        } else if (fn == 6 && wt == 0) {
            uint64_t v = 0;
            if (pb_read_varint(p, len, &pos, &v)) info->timestamp_us = v;
        } else {
            if (!pb_skip_field(p, len, &pos, wt)) break;
        }
    }
}

// ---------- Low-level TCP + nghttp2 helpers ----------

static int connect_tcp(const char *host, int port) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    int one = 1;
    setsockopt(fd, IPPROTO_TCP, TCP_NODELAY, &one, sizeof(one));
    struct sockaddr_in addr;
    memset(&addr, 0, sizeof(addr));
    addr.sin_family = AF_INET;
    addr.sin_port = htons((uint16_t)port);
    inet_pton(AF_INET, host, &addr.sin_addr);
    if (connect(fd, (struct sockaddr *)&addr, sizeof(addr)) != 0) {
        close(fd);
        return -1;
    }
    int flags = fcntl(fd, F_GETFL, 0);
    fcntl(fd, F_SETFL, flags | O_NONBLOCK);
    return fd;
}

typedef struct {
    uint8_t *data;
    size_t len;
    size_t offset;
} GrpcPayload;

static ssize_t grpc_data_read_cb(nghttp2_session *session, int32_t stream_id,
                                 uint8_t *buf, size_t length, uint32_t *data_flags,
                                 nghttp2_data_source *source, void *user_data) {
    (void)session; (void)stream_id; (void)user_data;
    GrpcPayload *p = (GrpcPayload *)source->ptr;
    size_t rem = p->len - p->offset;
    size_t to_copy = rem < length ? rem : length;
    if (to_copy > 0) {
        memcpy(buf, p->data + p->offset, to_copy);
        p->offset += to_copy;
    }
    if (p->offset >= p->len) {
        *data_flags |= NGHTTP2_DATA_FLAG_EOF;
    }
    return (ssize_t)to_copy;
}

static GrpcPayload *make_grpc_frame(const uint8_t *pb, size_t pb_len) {
    GrpcPayload *p = (GrpcPayload *)malloc(sizeof(GrpcPayload));
    p->len = 5 + pb_len;
    p->offset = 0;
    p->data = (uint8_t *)malloc(p->len);
    p->data[0] = 0; // uncompressed
    p->data[1] = (uint8_t)((pb_len >> 24) & 0xff);
    p->data[2] = (uint8_t)((pb_len >> 16) & 0xff);
    p->data[3] = (uint8_t)((pb_len >> 8) & 0xff);
    p->data[4] = (uint8_t)(pb_len & 0xff);
    if (pb_len > 0) memcpy(p->data + 5, pb, pb_len);
    return p;
}

// ---------- Client Struct ----------

struct EmuClient {
    char host[64];
    int port;
    char authority[96];
    char mmap_path[256];
    int mmap_fd;
    void *mmap_ptr;
    size_t mmap_size;

    EmuFrameCallback on_frame;
    void *user_data;

    atomic_bool stop;
    pthread_t stream_thread;

    // Frame accumulator for streamScreenshot
    uint8_t *rx_buf;
    size_t rx_len;
    size_t rx_cap;

    // Dedicated input HTTP/2 connection
    pthread_mutex_t input_mu;
    int input_fd;
    nghttp2_session *input_sess;
};

static int flush_nghttp2_send(int fd, nghttp2_session *sess) {
    for (;;) {
        const uint8_t *data = NULL;
        ssize_t n = nghttp2_session_mem_send(sess, &data);
        if (n < 0) return -1;
        if (n == 0) return 0;
        size_t sent = 0;
        while (sent < (size_t)n) {
            ssize_t w = send(fd, data + sent, (size_t)n - sent, MSG_NOSIGNAL);
            if (w > 0) {
                sent += (size_t)w;
            } else if (w < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
                struct pollfd pfd = { .fd = fd, .events = POLLOUT };
                if (poll(&pfd, 1, 200) <= 0) return -1;
            } else {
                return -1;
            }
        }
    }
}

// ---------- Screenshot stream callbacks ----------

static int on_stream_data_chunk(nghttp2_session *session, uint8_t flags, int32_t stream_id,
                                const uint8_t *data, size_t len, void *user_data) {
    (void)session; (void)flags; (void)stream_id;
    EmuClient *c = (EmuClient *)user_data;
    if (c->rx_len + len > c->rx_cap) {
        size_t ncap = c->rx_cap ? c->rx_cap * 2 : 65536;
        while (ncap < c->rx_len + len) ncap *= 2;
        c->rx_buf = (uint8_t *)realloc(c->rx_buf, ncap);
        c->rx_cap = ncap;
    }
    memcpy(c->rx_buf + c->rx_len, data, len);
    c->rx_len += len;

    size_t off = 0;
    while (c->rx_len - off >= 5) {
        uint32_t mlen = ((uint32_t)c->rx_buf[off + 1] << 24) |
                        ((uint32_t)c->rx_buf[off + 2] << 16) |
                        ((uint32_t)c->rx_buf[off + 3] << 8)  |
                        ((uint32_t)c->rx_buf[off + 4]);
        if (c->rx_len - off < 5 + (size_t)mlen) break;

        EmuFrameInfo info;
        parse_image_msg(c->rx_buf + off + 5, mlen, &info, c->mmap_ptr, c->mmap_size);
        if (info.width > 0 && info.height > 0 && c->on_frame) {
            c->on_frame(&info, c->user_data);
        }
        off += 5 + (size_t)mlen;
    }
    if (off > 0) {
        size_t rem = c->rx_len - off;
        if (rem > 0) memmove(c->rx_buf, c->rx_buf + off, rem);
        c->rx_len = rem;
    }
    return 0;
}

static int on_stream_close(nghttp2_session *session, int32_t stream_id, uint32_t error_code, void *user_data) {
    (void)error_code; (void)user_data;
    GrpcPayload *p = (GrpcPayload *)nghttp2_session_get_stream_user_data(session, stream_id);
    if (p) {
        free(p->data);
        free(p);
    }
    return 0;
}

static void *stream_thread_main(void *arg) {
    EmuClient *c = (EmuClient *)arg;

    while (!atomic_load(&c->stop)) {
        int fd = connect_tcp(c->host, c->port);
        if (fd < 0) {
            usleep(200000);
            continue;
        }

        nghttp2_session_callbacks *cbs = NULL;
        nghttp2_session_callbacks_new(&cbs);
        nghttp2_session_callbacks_set_on_data_chunk_recv_callback(cbs, on_stream_data_chunk);
        nghttp2_session_callbacks_set_on_stream_close_callback(cbs, on_stream_close);

        nghttp2_session *sess = NULL;
        nghttp2_session_client_new(&sess, cbs, c);
        nghttp2_session_callbacks_del(cbs);

        nghttp2_settings_entry iv[2] = {
            { NGHTTP2_SETTINGS_ENABLE_PUSH, 0 },
            { NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, 16 * 1024 * 1024 }
        };
        nghttp2_submit_settings(sess, NGHTTP2_FLAG_NONE, iv, 2);
        nghttp2_session_set_local_window_size(sess, NGHTTP2_FLAG_NONE, 0, 32 * 1024 * 1024);

        // Build ImageFormat { format=RGBA8888(1), transport={ channel=MMAP(1), handle="file://..." } }
        PbBuf transport;
        pb_init(&transport, 300);
        pb_put_field_varint(&transport, 1, 1); // MMAP
        char handle_uri[300];
        snprintf(handle_uri, sizeof(handle_uri), "file://%s", c->mmap_path);
        pb_put_field_bytes(&transport, 2, handle_uri, strlen(handle_uri));

        PbBuf req;
        pb_init(&req, 320);
        pb_put_field_varint(&req, 1, 1); // RGBA8888
        pb_put_field_bytes(&req, 6, transport.buf, transport.len);
        free(transport.buf);

        GrpcPayload *payload = make_grpc_frame(req.buf, req.len);
        free(req.buf);

        nghttp2_nv hdrs[] = {
            { (uint8_t *)":method", (uint8_t *)"POST", 7, 4, NGHTTP2_NV_FLAG_NONE },
            { (uint8_t *)":scheme", (uint8_t *)"http", 7, 4, NGHTTP2_NV_FLAG_NONE },
            { (uint8_t *)":path", (uint8_t *)"/android.emulation.control.EmulatorController/streamScreenshot", 5, 62, NGHTTP2_NV_FLAG_NONE },
            { (uint8_t *)":authority", (uint8_t *)c->authority, 10, strlen(c->authority), NGHTTP2_NV_FLAG_NONE },
            { (uint8_t *)"content-type", (uint8_t *)"application/grpc", 12, 16, NGHTTP2_NV_FLAG_NONE },
            { (uint8_t *)"te", (uint8_t *)"trailers", 2, 8, NGHTTP2_NV_FLAG_NONE },
        };

        nghttp2_data_provider dp;
        dp.source.ptr = payload;
        dp.read_callback = grpc_data_read_cb;

        c->rx_len = 0;
        int32_t sid = nghttp2_submit_request(sess, NULL, hdrs, 6, &dp, payload);
        if (sid < 0 || flush_nghttp2_send(fd, sess) != 0) {
            nghttp2_session_del(sess);
            close(fd);
            usleep(200000);
            continue;
        }

        uint8_t buf[65536];
        while (!atomic_load(&c->stop)) {
            struct pollfd pfd = { .fd = fd, .events = POLLIN };
            if (nghttp2_session_want_write(sess)) pfd.events |= POLLOUT;
            int pr = poll(&pfd, 1, 100);
            if (pr < 0) {
                if (errno == EINTR) continue;
                break;
            }
            if (pr == 0) continue;

            if (pfd.revents & POLLIN) {
                ssize_t r = recv(fd, buf, sizeof(buf), 0);
                if (r <= 0) break;
                ssize_t rv = nghttp2_session_mem_recv(sess, buf, (size_t)r);
                if (rv < 0) break;
            }
            if (flush_nghttp2_send(fd, sess) != 0) break;
            if (!nghttp2_session_want_read(sess) && !nghttp2_session_want_write(sess)) break;
        }

        nghttp2_session_del(sess);
        close(fd);
        if (!atomic_load(&c->stop)) usleep(300000);
    }
    return NULL;
}

// ---------- Input HTTP/2 helper ----------

static bool ensure_input_conn_locked(EmuClient *c) {
    if (c->input_fd >= 0 && c->input_sess) return true;
    if (c->input_sess) { nghttp2_session_del(c->input_sess); c->input_sess = NULL; }
    if (c->input_fd >= 0) { close(c->input_fd); c->input_fd = -1; }

    int fd = connect_tcp(c->host, c->port);
    if (fd < 0) return false;

    nghttp2_session_callbacks *cbs = NULL;
    nghttp2_session_callbacks_new(&cbs);
    nghttp2_session_callbacks_set_on_stream_close_callback(cbs, on_stream_close);

    nghttp2_session *sess = NULL;
    nghttp2_session_client_new(&sess, cbs, c);
    nghttp2_session_callbacks_del(cbs);

    nghttp2_settings_entry iv[1] = { { NGHTTP2_SETTINGS_ENABLE_PUSH, 0 } };
    nghttp2_submit_settings(sess, NGHTTP2_FLAG_NONE, iv, 1);
    if (flush_nghttp2_send(fd, sess) != 0) {
        nghttp2_session_del(sess);
        close(fd);
        return false;
    }

    c->input_fd = fd;
    c->input_sess = sess;
    return true;
}

static void drain_input_rx_locked(EmuClient *c) {
    if (c->input_fd < 0 || !c->input_sess) return;
    uint8_t buf[8192];
    for (;;) {
        ssize_t r = recv(c->input_fd, buf, sizeof(buf), 0);
        if (r > 0) {
            if (nghttp2_session_mem_recv(c->input_sess, buf, (size_t)r) < 0) {
                nghttp2_session_del(c->input_sess); c->input_sess = NULL;
                close(c->input_fd); c->input_fd = -1;
                return;
            }
        } else if (r == 0 || (errno != EAGAIN && errno != EWOULDBLOCK)) {
            nghttp2_session_del(c->input_sess); c->input_sess = NULL;
            close(c->input_fd); c->input_fd = -1;
            return;
        } else {
            break;
        }
    }
}

static void send_unary_rpc(EmuClient *c, const char *path, const uint8_t *pb, size_t pb_len) {
    pthread_mutex_lock(&c->input_mu);
    drain_input_rx_locked(c);
    if (!ensure_input_conn_locked(c)) {
        pthread_mutex_unlock(&c->input_mu);
        return;
    }

    GrpcPayload *payload = make_grpc_frame(pb, pb_len);
    nghttp2_nv hdrs[] = {
        { (uint8_t *)":method", (uint8_t *)"POST", 7, 4, NGHTTP2_NV_FLAG_NONE },
        { (uint8_t *)":scheme", (uint8_t *)"http", 7, 4, NGHTTP2_NV_FLAG_NONE },
        { (uint8_t *)":path", (uint8_t *)path, 5, strlen(path), NGHTTP2_NV_FLAG_NONE },
        { (uint8_t *)":authority", (uint8_t *)c->authority, 10, strlen(c->authority), NGHTTP2_NV_FLAG_NONE },
        { (uint8_t *)"content-type", (uint8_t *)"application/grpc", 12, 16, NGHTTP2_NV_FLAG_NONE },
        { (uint8_t *)"te", (uint8_t *)"trailers", 2, 8, NGHTTP2_NV_FLAG_NONE },
    };
    nghttp2_data_provider dp;
    dp.source.ptr = payload;
    dp.read_callback = grpc_data_read_cb;

    int32_t sid = nghttp2_submit_request(c->input_sess, NULL, hdrs, 6, &dp, payload);
    if (sid < 0 || flush_nghttp2_send(c->input_fd, c->input_sess) != 0) {
        nghttp2_session_del(c->input_sess); c->input_sess = NULL;
        close(c->input_fd); c->input_fd = -1;
    } else {
        drain_input_rx_locked(c);
    }
    pthread_mutex_unlock(&c->input_mu);
}

// ---------- Public API ----------

EmuClient *emu_client_create(const char *host, int port, const char *mmap_path, size_t mmap_size,
                             EmuFrameCallback on_frame, void *user_data) {
    EmuClient *c = (EmuClient *)calloc(1, sizeof(EmuClient));
    snprintf(c->host, sizeof(c->host), "%s", host);
    c->port = port;
    snprintf(c->authority, sizeof(c->authority), "%s:%d", host, port);
    snprintf(c->mmap_path, sizeof(c->mmap_path), "%s", mmap_path);
    c->mmap_size = mmap_size;
    c->on_frame = on_frame;
    c->user_data = user_data;
    c->input_fd = -1;
    atomic_init(&c->stop, false);
    pthread_mutex_init(&c->input_mu, NULL);

    c->mmap_fd = open(mmap_path, O_RDWR | O_CREAT, 0666);
    if (c->mmap_fd < 0) {
        perror("open mmap_path");
        free(c);
        return NULL;
    }
    if (ftruncate(c->mmap_fd, (off_t)mmap_size) != 0) {
        perror("ftruncate mmap_path");
        close(c->mmap_fd);
        free(c);
        return NULL;
    }
    c->mmap_ptr = mmap(NULL, mmap_size, PROT_READ | PROT_WRITE, MAP_SHARED, c->mmap_fd, 0);
    if (c->mmap_ptr == MAP_FAILED) {
        perror("mmap");
        close(c->mmap_fd);
        free(c);
        return NULL;
    }

    pthread_create(&c->stream_thread, NULL, stream_thread_main, c);
    return c;
}

void *emu_client_get_mmap_ptr(EmuClient *client) {
    return client ? client->mmap_ptr : NULL;
}

size_t emu_client_get_mmap_size(EmuClient *client) {
    return client ? client->mmap_size : 0;
}

void emu_client_send_touch(EmuClient *client, int32_t x, int32_t y, int32_t identifier, int32_t pressure) {
    if (!client) return;
    PbBuf touch;
    pb_init(&touch, 64);
    if (x != 0) pb_put_field_varint(&touch, 1, (uint64_t)(uint32_t)x);
    if (y != 0) pb_put_field_varint(&touch, 2, (uint64_t)(uint32_t)y);
    if (identifier != 0) pb_put_field_varint(&touch, 3, (uint64_t)(uint32_t)identifier);
    if (pressure > 0) {
        pb_put_field_varint(&touch, 4, (uint64_t)(uint32_t)pressure);
        pb_put_field_varint(&touch, 5, 20); // touch_major
    }

    PbBuf ev;
    pb_init(&ev, 80);
    pb_put_field_bytes(&ev, 1, touch.buf, touch.len);
    free(touch.buf);

    send_unary_rpc(client, "/android.emulation.control.EmulatorController/sendTouch", ev.buf, ev.len);
    free(ev.buf);
}

void emu_client_send_key(EmuClient *client, const char *key_name) {
    if (!client || !key_name) return;
    PbBuf ev;
    pb_init(&ev, 64);
    pb_put_field_varint(&ev, 2, 2); // eventType = keypress
    pb_put_field_bytes(&ev, 4, key_name, strlen(key_name));
    send_unary_rpc(client, "/android.emulation.control.EmulatorController/sendKey", ev.buf, ev.len);
    free(ev.buf);
}

void emu_client_send_text(EmuClient *client, const char *text) {
    if (!client || !text) return;
    PbBuf ev;
    pb_init(&ev, 64);
    pb_put_field_bytes(&ev, 5, text, strlen(text));
    send_unary_rpc(client, "/android.emulation.control.EmulatorController/sendKey", ev.buf, ev.len);
    free(ev.buf);
}

void emu_client_set_rotation(EmuClient *client, float z_degrees) {
    if (!client) return;
    float vals[3] = { 0.0f, 0.0f, z_degrees };
    PbBuf param;
    pb_init(&param, 32);
    pb_put_field_bytes(&param, 1, vals, sizeof(vals)); // packed repeated float data = 1

    PbBuf phys;
    pb_init(&phys, 64);
    pb_put_field_varint(&phys, 1, 1); // target = ROTATION (1)
    pb_put_field_bytes(&phys, 3, param.buf, param.len); // value
    pb_put_field_varint(&phys, 4, 1); // interpolation = STEP (1)
    free(param.buf);

    send_unary_rpc(client, "/android.emulation.control.EmulatorController/setPhysicalModel", phys.buf, phys.len);
    free(phys.buf);
}

void emu_client_destroy(EmuClient *c) {
    if (!c) return;
    atomic_store(&c->stop, true);
    pthread_join(c->stream_thread, NULL);

    pthread_mutex_lock(&c->input_mu);
    if (c->input_sess) nghttp2_session_del(c->input_sess);
    if (c->input_fd >= 0) close(c->input_fd);
    pthread_mutex_unlock(&c->input_mu);
    pthread_mutex_destroy(&c->input_mu);

    free(c->rx_buf);
    if (c->mmap_ptr && c->mmap_ptr != MAP_FAILED) munmap(c->mmap_ptr, c->mmap_size);
    if (c->mmap_fd >= 0) close(c->mmap_fd);
    free(c);
}
