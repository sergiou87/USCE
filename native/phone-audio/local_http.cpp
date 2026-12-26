#include "local_http.h"

#include <httplib.h>
#include <openssl/pem.h>
#include <openssl/rand.h>
#include <qrcodegen.hpp>

#include <memory>
#include <mutex>
#include <condition_variable>
#include <map>
#include <thread>
#include <functional>

namespace {
struct ActiveConnections {
    std::mutex lock;
    std::condition_variable wake;
    using Clock = std::chrono::steady_clock;
    struct Entry { socket_t socket; Clock::time_point deadline; };
    std::map<uint64_t, Entry> deadlines;
    uint64_t next_id = 0;
    bool stopping = false;
    uint64_t pending = 0;

    void close_expired() {
        std::unique_lock<std::mutex> guard(lock);
        while (!stopping) {
            wake.wait_for(guard, std::chrono::milliseconds(100));
            const auto now = Clock::now();
            for (auto it = deadlines.begin(); it != deadlines.end();) {
                if (now < it->second.deadline) {
                    ++it;
                    continue;
                }
                httplib::detail::shutdown_socket(it->second.socket);
                httplib::detail::close_socket(it->second.socket);
                if (pending == it->first) pending = 0;
                it = deadlines.erase(it);
            }
        }
    }

    void stop() {
        std::lock_guard<std::mutex> guard(lock);
        stopping = true;
        for (const auto &entry : deadlines) {
            httplib::detail::shutdown_socket(entry.second.socket);
            httplib::detail::close_socket(entry.second.socket);
        }
        deadlines.clear();
        pending = 0;
        wake.notify_all();
    }

    bool admit(socket_t socket) {
        // Keep an owned alias for the watchdog. The HTTP library closes the
        // original descriptor before returning, and its number can be reused.
#ifdef _WIN32
        WSAPROTOCOL_INFO info{};
        socket_t watch_socket = INVALID_SOCKET;
        if (WSADuplicateSocket(socket, GetCurrentProcessId(), &info) == 0) {
            watch_socket = WSASocket(FROM_PROTOCOL_INFO, FROM_PROTOCOL_INFO,
                                     FROM_PROTOCOL_INFO, &info, 0, WSA_FLAG_OVERLAPPED);
        }
#else
        const socket_t watch_socket = fcntl(socket, F_DUPFD_CLOEXEC, 0);
#endif
        if (watch_socket == INVALID_SOCKET) return false;
        std::lock_guard<std::mutex> guard(lock);
        if (stopping) {
            httplib::detail::close_socket(watch_socket);
            return false;
        }
        const auto id = ++next_id;
        deadlines.emplace(id, Entry{watch_socket, Clock::now() + std::chrono::seconds(8)});
        pending = id;
        return true;
    }

    uint64_t take_pending() {
        std::lock_guard<std::mutex> guard(lock);
        return std::exchange(pending, 0);
    }

    void finished(uint64_t id) {
        std::lock_guard<std::mutex> guard(lock);
        const auto entry = deadlines.find(id);
        if (entry == deadlines.end()) return;
        httplib::detail::close_socket(entry->second.socket);
        deadlines.erase(entry);
    }
};

// The accept loop calls enqueue immediately after admit, on the same thread.
// HTTP parsing and TLS remain entirely inside the upstream library.
class BoundedTaskQueue final : public httplib::TaskQueue {
public:
    explicit BoundedTaskQueue(ActiveConnections &connections) : connections_(connections) {}

    bool enqueue(std::function<void()> task) override {
        auto &connections = connections_;
        const auto id = connections.take_pending();
        const bool accepted = pool_.enqueue([id, &connections, task = std::move(task)] {
            const auto finish = httplib::detail::scope_exit([&] { connections.finished(id); });
            task();
        });
        if (!accepted) connections.finished(id);
        return accepted;
    }

    void shutdown() override { pool_.shutdown(); }

private:
    ActiveConnections &connections_;
    httplib::ThreadPool pool_{4, 4, 16};
};

struct LocalHttpServer {
    ActiveConnections connections;
    std::unique_ptr<httplib::Server> server;
    std::thread listener, watchdog;
    uint16_t port = 0;

    ~LocalHttpServer() {
        if (server) server->stop();
        connections.stop();
        if (listener.joinable()) listener.join();
        if (watchdog.joinable()) watchdog.join();
    }
};
}

void *usce_http_start(const char *address, uint16_t port, const char *certificate,
                     const char *private_key, usce_http_handler handler, void *user) {
    if (!address || !handler || ((certificate == nullptr) != (private_key == nullptr))) {
        return nullptr;
    }
    try {
        auto local = std::make_unique<LocalHttpServer>();
        if (certificate) {
            httplib::SSLServer::PemMemory pem{};
            pem.cert_pem = certificate;
            pem.key_pem = private_key;
            local->server = std::make_unique<httplib::SSLServer>(pem);
        } else {
            local->server = std::make_unique<httplib::Server>();
        }

        auto &server = *local->server;
        if (!server.is_valid()) return nullptr;
        server.set_socket_options([](socket_t socket) {
#ifdef _WIN32
            httplib::set_socket_opt(socket, SOL_SOCKET, SO_EXCLUSIVEADDRUSE, 1);
#else
            httplib::set_socket_opt(socket, SOL_SOCKET, SO_REUSEADDR, 1);
#endif
        });
        auto &connections = local->connections;
        server.set_keep_alive_parking(false);
        server.set_accept_handler([&connections](socket_t socket) { return connections.admit(socket); });
        server.new_task_queue = [&connections] { return new BoundedTaskQueue(connections); };
        server.set_read_timeout(2);
        server.set_write_timeout(2);
        server.set_keep_alive_max_count(1);
        server.set_payload_max_length(2 * 1024 * 1024);
        server.set_default_headers({{"Cache-Control", "no-store"},
                                    {"X-Content-Type-Options", "nosniff"},
                                    {"Referrer-Policy", "no-referrer"}});
        auto dispatch = [handler, user](const httplib::Request &request, httplib::Response &response) {
            response.status = 500;
            handler(user, &request, &response);
        };
        server.Get(R"(/.*)", dispatch);
        server.Post(R"(/.*)", dispatch);
        server.Delete(R"(/.*)", dispatch);

        const int bound_port = port ? (server.bind_to_port(address, port) ? port : -1)
                                    : server.bind_to_any_port(address);
        if (bound_port <= 0) return nullptr;
        local->port = static_cast<uint16_t>(bound_port);
        local->watchdog = std::thread([&connections] { connections.close_expired(); });
        local->listener = std::thread([&server] {
            try {
                server.listen_after_bind();
            } catch (...) {
                server.stop();
            }
        });
        return local.release();
    } catch (...) {
        return nullptr;
    }
}

void usce_http_stop(void *server) {
    delete static_cast<LocalHttpServer *>(server);
}

uint16_t usce_http_port(const void *server) {
    return server ? static_cast<const LocalHttpServer *>(server)->port : 0;
}

int32_t usce_http_running(const void *server) {
    return server && static_cast<const LocalHttpServer *>(server)->server->is_running();
}

const char *usce_http_method(const void *request) {
    return static_cast<const httplib::Request *>(request)->method.c_str();
}

const char *usce_http_path(const void *request) {
    return static_cast<const httplib::Request *>(request)->path.c_str();
}

const char *usce_http_header(const void *request, const char *name) {
    const auto &headers = static_cast<const httplib::Request *>(request)->headers;
    try {
        const auto header = headers.equal_range(name);
        if (header.first == header.second || std::next(header.first) != header.second) return "";
        return header.first->second.c_str();
    } catch (...) {
        return "";
    }
}

const char *usce_http_body(const void *request, uint32_t *length) {
    const auto &body = static_cast<const httplib::Request *>(request)->body;
    *length = static_cast<uint32_t>(body.size());
    return body.data();
}

int32_t usce_http_reply(void *response, int32_t status, const char *content_type,
                       const char *body, uint32_t length) {
    try {
        auto &result = *static_cast<httplib::Response *>(response);
        result.set_content(body, length, content_type);
        result.status = status;
        return 1;
    } catch (...) {
        return 0;
    }
}

int32_t usce_http_random(uint8_t *buffer, uint32_t length) {
    if (!buffer || length == 0 || length > 256) return 0;
    return RAND_bytes(buffer, static_cast<int>(length)) == 1;
}

uint32_t usce_http_create_identity(char *pem, uint32_t capacity) {
    if (!pem || capacity == 0) return 0;
    std::unique_ptr<EVP_PKEY, decltype(&EVP_PKEY_free)> key(
        EVP_PKEY_Q_keygen(nullptr, nullptr, "EC", "prime256v1"), EVP_PKEY_free);
    std::unique_ptr<X509, decltype(&X509_free)> cert(X509_new(), X509_free);
    std::unique_ptr<BIO, decltype(&BIO_free)> output(BIO_new(BIO_s_mem()), BIO_free);
    std::unique_ptr<BIGNUM, decltype(&BN_free)> serial(BN_new(), BN_free);
    if (!key || !cert || !output || !serial) return 0;

    std::unique_ptr<X509_NAME, decltype(&X509_NAME_free)> name(X509_NAME_new(), X509_NAME_free);
    const unsigned char common_name[] = "USCE Local Remote";
    constexpr long validity = 60L * 60 * 24 * 365 * 5;
    if (X509_set_version(cert.get(), 2) != 1 ||
        BN_rand(serial.get(), 128, BN_RAND_TOP_ONE, BN_RAND_BOTTOM_ANY) != 1 ||
        !BN_to_ASN1_INTEGER(serial.get(), X509_get_serialNumber(cert.get())) ||
        !X509_gmtime_adj(X509_getm_notBefore(cert.get()), -86400) ||
        !X509_gmtime_adj(X509_getm_notAfter(cert.get()), validity) ||
        X509_set_pubkey(cert.get(), key.get()) != 1 || !name ||
        X509_NAME_add_entry_by_txt(name.get(), "CN", MBSTRING_ASC, common_name, -1, -1, 0) != 1 ||
        X509_set_subject_name(cert.get(), name.get()) != 1 ||
        X509_set_issuer_name(cert.get(), name.get()) != 1 ||
        X509_sign(cert.get(), key.get(), EVP_sha256()) <= 0 ||
        PEM_write_bio_X509(output.get(), cert.get()) != 1 ||
        PEM_write_bio_PrivateKey(output.get(), key.get(), nullptr, nullptr, 0, nullptr, nullptr) != 1) {
        return 0;
    }

    char *bytes = nullptr;
    const long length = BIO_get_mem_data(output.get(), &bytes);
    if (length <= 0 || static_cast<unsigned long>(length) >= capacity) return 0;
    std::memcpy(pem, bytes, static_cast<size_t>(length));
    pem[length] = '\0';
    return static_cast<uint32_t>(length);
}

int32_t usce_http_identity_fingerprint(const char *pem, char *fingerprint, uint32_t capacity) {
    if (!pem || !fingerprint || capacity < 65) return 0;
    std::unique_ptr<BIO, decltype(&BIO_free)> input(BIO_new_mem_buf(pem, -1), BIO_free);
    if (!input) return 0;
    std::unique_ptr<X509, decltype(&X509_free)> cert(
        PEM_read_bio_X509(input.get(), nullptr, nullptr, nullptr), X509_free);
    unsigned char digest[32];
    unsigned length = 0;
    if (!cert || X509_digest(cert.get(), EVP_sha256(), digest, &length) != 1 ||
        length != sizeof(digest)) return 0;
    const char hex[] = "0123456789abcdef";
    for (unsigned i = 0; i < length; ++i) {
        fingerprint[i * 2] = hex[digest[i] >> 4];
        fingerprint[i * 2 + 1] = hex[digest[i] & 15];
    }
    fingerprint[64] = '\0';
    return 1;
}

int32_t usce_http_qr(const char *text, uint8_t *modules, uint32_t capacity) {
    if (!text || !*text || !modules || std::strlen(text) > 512) return 0;
    try {
        const auto qr = qrcodegen::QrCode::encodeText(text, qrcodegen::QrCode::Ecc::MEDIUM);
        const int width = qr.getSize();
        if (static_cast<uint32_t>(width * width) > capacity) return 0;
        for (int y = 0; y < width; ++y) {
            for (int x = 0; x < width; ++x) modules[y * width + x] = qr.getModule(x, y);
        }
        return width;
    } catch (...) {
        return 0;
    }
}
