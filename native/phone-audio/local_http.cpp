#include "local_http.h"

#include <httplib.h>
#include <openssl/rand.h>

#include <memory>
#include <thread>

namespace {
struct LocalHttpServer {
    std::unique_ptr<httplib::Server> server;
    std::thread listener;
    uint16_t port = 0;

    ~LocalHttpServer() {
        if (server) server->stop();
        if (listener.joinable()) listener.join();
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
            httplib::SSLServer::PemMemory pem;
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
        server.new_task_queue = [] { return new httplib::ThreadPool(4, 4, 16); };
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
