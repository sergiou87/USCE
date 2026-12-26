/* Supplies local keys to the built-game smoke test. Never part of a release. */
#include <SDL.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef int (*poll_event)(SDL_Event *);


static void record_invitation(const char *text) {
    static const char prefix[] = "https://127.0.0.1:";
    const char *path = getenv("USCE_SMOKE_INVITATION");
    if (!path || !text || strncmp(text, prefix, sizeof(prefix) - 1) != 0) return;
    FILE *capture = fopen(path, "w");
    if (capture) {
        fputs(text, capture);
        fclose(capture);
    }
}

static int poll_test_event(SDL_Event *event, poll_event next) {
    static unsigned last_action;
    const char *path = getenv("USCE_SMOKE_INPUT");
    FILE *commands = path && event ? fopen(path, "r") : NULL;
    if (commands) {
        unsigned action;
        char name[16];
        int read = fscanf(commands, "%u %15s", &action, name);
        fclose(commands);
        if (read == 2 && action != last_action) {
            SDL_Window *window = SDL_GetKeyboardFocus();
            if (!window) window = SDL_GetWindowFromID(1);
            SDL_Keycode key = SDL_GetKeyFromName(name);
            if (window && key != SDLK_UNKNOWN) {
                memset(event, 0, sizeof(*event));
                event->key.type = SDL_KEYDOWN;
                event->key.state = SDL_PRESSED;
                event->key.windowID = SDL_GetWindowID(window);
                event->key.keysym.sym = key;
                event->key.keysym.scancode = SDL_GetScancodeFromKey(key);
                last_action = action;
                const char *ack = getenv("USCE_SMOKE_INPUT_ACK");
                FILE *receipt = ack ? fopen(ack, "w") : NULL;
                if (receipt) {
                    fprintf(receipt, "%u\n", action);
                    fclose(receipt);
                }
                return 1;
            }
        }
    }
    return next(event);
}

#ifdef __APPLE__
#ifdef USCE_SMOKE_PORTAUDIO
#include <portaudio.h>
typedef const PaDeviceInfo *(*portaudio_device)(PaDeviceIndex);
static const PaDeviceInfo *test_portaudio_device(PaDeviceIndex index) {
    static PaDeviceInfo copy;
    const PaDeviceInfo *original = Pa_GetDeviceInfo(index);
    if (!original) return NULL;
    copy = *original;
    copy.maxInputChannels = 0;
    return &copy;
}
__attribute__((used, section("__DATA,__interpose")))
static const struct { portaudio_device replacement, original; }
    interposed_portaudio = {test_portaudio_device, Pa_GetDeviceInfo};
#endif

static int test_poll(SDL_Event *event) {
    return poll_test_event(event, SDL_PollEvent);
}

static int test_clipboard(const char *text) {
    record_invitation(text);
    return 0;
}

static int test_audio_devices(int capture) {
    return capture ? 0 : SDL_GetNumAudioDevices(0);
}

/* dyld interposition is scoped to the subprocess; the game still handles SDL input. */
__attribute__((used, section("__DATA,__interpose")))
static const struct { poll_event replacement, original; } interposed = {test_poll, SDL_PollEvent};
__attribute__((used, section("__DATA,__interpose")))
static const struct { int (*replacement)(const char *), (*original)(const char *); }
    interposed_clipboard = {test_clipboard, SDL_SetClipboardText};
__attribute__((used, section("__DATA,__interpose")))
static const struct { int (*replacement)(int), (*original)(int); }
    interposed_audio_devices = {test_audio_devices, SDL_GetNumAudioDevices};
#else
#include <dlfcn.h>
int SDL_PollEvent(SDL_Event *event) {
    static poll_event next;
    if (!next) next = (poll_event)dlsym(RTLD_NEXT, "SDL_PollEvent");
    return poll_test_event(event, next);
}
int SDL_SetClipboardText(const char *text) {
    record_invitation(text);
    return 0;
}
int SDL_GetNumAudioDevices(int capture) {
    static int (*next)(int);
    if (capture) return 0;
    if (!next) next = (int (*)(int))dlsym(RTLD_NEXT, "SDL_GetNumAudioDevices");
    return next(0);
}
#endif
