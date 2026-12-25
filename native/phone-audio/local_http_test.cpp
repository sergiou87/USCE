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
    std::cout << "Local HTTP transport: passed\n";
}
