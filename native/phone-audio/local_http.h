#pragma once
#include "phone_audio.h"

#ifdef __cplusplus
extern "C" {
#endif

// Request, response and their strings stay valid only during the call.
typedef void (*usce_http_handler)(void *user, const void *request, void *response);
// Both PEM strings must be supplied for HTTPS; both must be null for HTTP.
// Port 0 requests an available port. Bind failure returns null.
USCE_PA void *usce_http_start(const char *address, uint16_t port, const char *certificate,
                            const char *private_key, usce_http_handler handler, void *user);
// Stops accepting connections and joins all request callbacks before returning.
USCE_PA void usce_http_stop(void *server);
USCE_PA uint16_t usce_http_port(const void *server);
USCE_PA int32_t usce_http_running(const void *server);
USCE_PA const char *usce_http_method(const void *request);
USCE_PA const char *usce_http_path(const void *request);
USCE_PA const char *usce_http_header(const void *request, const char *name);
USCE_PA const char *usce_http_body(const void *request, uint32_t *length);
USCE_PA int32_t usce_http_reply(void *response, int32_t status, const char *content_type,
                               const char *body, uint32_t length);
USCE_PA int32_t usce_http_random(uint8_t *buffer, uint32_t length);

#ifdef __cplusplus
}
#endif
