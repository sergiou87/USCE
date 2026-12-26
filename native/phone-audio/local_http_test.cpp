#include "local_http.h"

#include <httplib.h>

#include <iostream>
#include <string>

namespace {
void respond(void *, const void *request, void *response) {
    const std::string path = usce_http_path(request);
    if (path == "/echo" && std::string(usce_http_method(request)) == "POST") {
        uint32_t length;
        const auto body = usce_http_body(request, &length);
        usce_http_reply(response, 200, "application/octet-stream", body, length);
    } else if (path == "/token") {
        const auto token = usce_http_header(request, "Authorization");
        usce_http_reply(response, 200, "text/plain", token,
                        static_cast<uint32_t>(std::char_traits<char>::length(token)));
    } else {
        usce_http_reply(response, 404, "text/plain", "", 0);
    }
}

bool expect(bool condition, const char *description) {
    if (!condition) std::cerr << description << '\n';
    return condition;
}
}

int main() {
    std::unique_ptr<void, decltype(&usce_http_stop)> server(
        usce_http_start("127.0.0.1", 0, nullptr, nullptr, respond, nullptr), usce_http_stop);
    if (!expect(server != nullptr, "could not bind loopback")) return 1;
    const auto port = usce_http_port(server.get());
    httplib::Client client("127.0.0.1", port);
    client.set_read_timeout(3);
    const std::string bytes("a\0b", 3);
    const auto echo = client.Post("/echo", bytes, "application/octet-stream");
    const auto missing = client.Get("/missing");
    const auto token = client.Get("/token", httplib::Headers{{"Authorization", "Bearer owner"}});
    const auto duplicate = client.Get("/token", httplib::Headers{{"Authorization", "a"},
                                                                {"Authorization", "b"}});
    const auto oversized = client.Post("/echo", std::string(2 * 1024 * 1024 + 1, 'x'),
                                       "application/octet-stream");
    std::unique_ptr<void, decltype(&usce_http_stop)> conflicting(
        usce_http_start("127.0.0.1", port, nullptr, nullptr, respond, nullptr), usce_http_stop);
    if (!expect(echo && echo->status == 200 && echo->body == bytes, "binary body round trip") ||
        !expect(missing && missing->status == 404, "callback sets status") ||
        !expect(token && token->body == "Bearer owner", "single request header") ||
        !expect(duplicate && duplicate->body.empty(), "ambiguous header is unusable") ||
        !expect(oversized && oversized->status == 413, "oversized request rejected") ||
        !expect(!conflicting, "second listener cannot bind an in-use port")) return 1;
    server.reset();
    server.reset(usce_http_start("127.0.0.1", port, nullptr, nullptr, respond, nullptr));
    if (!expect(server != nullptr, "shutdown released listening port")) return 1;

    const socket_t stalled = socket(AF_INET, SOCK_STREAM, 0);
    sockaddr_in address{};
    address.sin_family = AF_INET;
    address.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
    address.sin_port = htons(port);
    if (!expect(stalled != INVALID_SOCKET &&
                connect(stalled, reinterpret_cast<sockaddr *>(&address), sizeof(address)) == 0,
                "connect an incomplete request")) return 1;
    const char prefix[] = "POST /echo HTTP/1.1\r\nHost: 127.0.0.1\r\nContent-Length: 100\r\n\r\n";
    send(stalled, prefix, static_cast<int>(sizeof(prefix) - 1), 0);
    std::this_thread::sleep_for(std::chrono::milliseconds(50));
    const auto stop_started = std::chrono::steady_clock::now();
    server.reset();
    httplib::detail::close_socket(stalled);
#ifdef _WIN32
    // Winsock can let an in-flight read reach its two-second timeout even
    // after shutdown through a duplicate socket handle.
    constexpr auto stop_limit = std::chrono::seconds(3);
#else
    constexpr auto stop_limit = std::chrono::seconds(1);
#endif
    if (!expect(std::chrono::steady_clock::now() - stop_started < stop_limit,
                "shutdown remains bounded with an incomplete HTTP request")) return 1;

    char pem[4096];
    char fingerprint[65];
    if (!expect(usce_http_create_identity(pem, sizeof(pem)) > 0, "generate owner TLS identity") ||
        !expect(usce_http_identity_fingerprint(pem, fingerprint, sizeof(fingerprint)) == 1 &&
                std::string(fingerprint).size() == 64, "fingerprint generated certificate")) return 1;
    std::unique_ptr<void, decltype(&usce_http_stop)> tls(
        usce_http_start("127.0.0.1", 0, pem, pem, respond, nullptr), usce_http_stop);
    if (!expect(tls != nullptr, "bind owner TLS listener")) return 1;
    httplib::SSLClient trusted("127.0.0.1", usce_http_port(tls.get()));
    trusted.set_ca_cert_store(httplib::tls::create_ca_store(pem, std::char_traits<char>::length(pem)));
    trusted.enable_server_hostname_verification(false);
    const auto secure = trusted.Get("/token", httplib::Headers{{"Authorization", "Bearer owner"}});
    if (!expect(secure && secure->body == "Bearer owner", "serve requests over TLS")) return 1;
    httplib::SSLClient untrusted("127.0.0.1", usce_http_port(tls.get()));
    if (!expect(!untrusted.Get("/token"), "unpaired client does not trust the local certificate")) return 1;
    uint8_t modules[177 * 177]{};
    const auto width = usce_http_qr("http://127.0.0.1:8765/#room=TEST", modules, sizeof(modules));
    if (!expect(width >= 21 && modules[0] == 1 && modules[width + 1] == 0 &&
                modules[3 * width + 3] == 1, "QR finder pattern") ||
        !expect(usce_http_qr("not enough room", modules, 1) == 0, "QR output bounds")) return 1;
    std::cout << "Local HTTP transport: passed\n";
}
