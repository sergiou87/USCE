"""Drive the smoke test's own game window on an interactive Windows desktop."""

import ctypes
from ctypes import wintypes


class WindowsGameInput:
    def __init__(self, process):
        self.process = process
        self.user32 = ctypes.WinDLL('user32', use_last_error=True)
        self.kernel32 = ctypes.WinDLL('kernel32', use_last_error=True)
        self.callback = ctypes.WINFUNCTYPE(wintypes.BOOL, wintypes.HWND, wintypes.LPARAM)
        self.user32.EnumWindows.argtypes = [self.callback, wintypes.LPARAM]
        self.user32.EnumWindows.restype = wintypes.BOOL
        self.user32.IsWindowVisible.argtypes = [wintypes.HWND]
        self.user32.IsWindowVisible.restype = wintypes.BOOL
        self.user32.GetWindowThreadProcessId.argtypes = [wintypes.HWND, ctypes.POINTER(wintypes.DWORD)]
        self.user32.GetWindowThreadProcessId.restype = wintypes.DWORD
        self.user32.GetClassNameW.argtypes = [wintypes.HWND, wintypes.LPWSTR, ctypes.c_int]
        self.user32.GetClassNameW.restype = ctypes.c_int
        self.user32.PostMessageW.argtypes = [wintypes.HWND, wintypes.UINT, wintypes.WPARAM, wintypes.LPARAM]
        self.user32.PostMessageW.restype = wintypes.BOOL
        self.user32.MapVirtualKeyW.argtypes = [wintypes.UINT, wintypes.UINT]
        self.user32.MapVirtualKeyW.restype = wintypes.UINT
        self.user32.GetClipboardSequenceNumber.restype = wintypes.DWORD
        self.user32.OpenClipboard.argtypes = [wintypes.HWND]
        self.user32.OpenClipboard.restype = wintypes.BOOL
        self.user32.CloseClipboard.restype = wintypes.BOOL
        self.user32.GetClipboardData.argtypes = [wintypes.UINT]
        self.user32.GetClipboardData.restype = wintypes.HANDLE
        self.kernel32.GlobalLock.argtypes = [wintypes.HGLOBAL]
        self.kernel32.GlobalLock.restype = ctypes.c_void_p
        self.kernel32.GlobalUnlock.argtypes = [wintypes.HGLOBAL]
        self.clipboard_sequence = self.user32.GetClipboardSequenceNumber()

    def window(self):
        windows = []

        @self.callback
        def find(handle, _):
            pid = wintypes.DWORD()
            self.user32.GetWindowThreadProcessId(handle, ctypes.byref(pid))
            if pid.value == self.process.pid and self.user32.IsWindowVisible(handle):
                name = ctypes.create_unicode_buffer(128)
                self.user32.GetClassNameW(handle, name, len(name))
                if name.value == 'SDL_app':
                    windows.append(handle)
            return True

        self.user32.EnumWindows(find, 0)
        return windows[0] if windows else None

    def press(self, key):
        window = self.window()
        if not window:
            raise RuntimeError('The test game has no visible SDL window on this Windows desktop')
        vk = {'F7': 0x76, 'F8': 0x77, 'Left': 0x25, 'Return': 0x0D}[key]
        scan = self.user32.MapVirtualKeyW(vk, 0)
        flags = 1 | (scan << 16)
        if key == 'Left':
            flags |= 1 << 24
        if not self.user32.PostMessageW(window, 0x0100, vk, flags):
            raise ctypes.WinError(ctypes.get_last_error())
        if not self.user32.PostMessageW(window, 0x0101, vk, ctypes.c_int32(flags | 0xC0000000).value):
            raise ctypes.WinError(ctypes.get_last_error())

    def clipboard(self):
        if self.user32.GetClipboardSequenceNumber() == self.clipboard_sequence:
            return None
        if not self.user32.OpenClipboard(None):
            return None
        try:
            handle = self.user32.GetClipboardData(13)  # CF_UNICODETEXT
            if not handle:
                return None
            data = self.kernel32.GlobalLock(handle)
            if not data:
                return None
            try:
                return ctypes.wstring_at(data).strip()
            finally:
                self.kernel32.GlobalUnlock(handle)
        finally:
            self.user32.CloseClipboard()
