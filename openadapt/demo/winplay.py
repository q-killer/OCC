"""winplay.py - seeing and pressing keys in a Windows program, for the demo. Windows only; no admin needed.

Safety, always on:
  - press Esc, or push the mouse into the top-left corner of the screen: the demo stops at once
  - keys are only ever sent while the game's own window is in front; if you click another window, it stops
    (so it can never type into your email or anything else)
"""
import ctypes
import ctypes.wintypes as wt
import os
import time

user32 = ctypes.WinDLL('user32', use_last_error=True)
kernel32 = ctypes.WinDLL('kernel32')
user32.GetForegroundWindow.restype = wt.HWND                 # handles are pointer-sized on 64-bit Windows
user32.GetWindowThreadProcessId.restype = wt.DWORD
user32.GetWindowThreadProcessId.argtypes = [wt.HWND, ctypes.c_void_p]
try:                                                   # real pixels even with display scaling at 125% / 150%
    ctypes.WinDLL('shcore').SetProcessDpiAwareness(2)
except Exception:
    try:
        user32.SetProcessDPIAware()
    except Exception:
        pass

VK = {'left': 0x25, 'up': 0x26, 'right': 0x27, 'down': 0x28, 'f2': 0x71, 'f3': 0x72, 'enter': 0x0D, 'space': 0x20, 'esc': 0x1B}
EXTENDED = {'left', 'up', 'right', 'down'}


class Stop(Exception):
    """The person stopped the demo, or the game window lost focus."""


# ---- windows -------------------------------------------------------------------------------------------------
EnumWindowsProc = ctypes.WINFUNCTYPE(wt.BOOL, wt.HWND, wt.LPARAM)


def find_windows(title_part):
    found = []

    def cb(hwnd, _):
        if user32.IsWindowVisible(hwnd):
            n = user32.GetWindowTextLengthW(hwnd)
            if n:
                buf = ctypes.create_unicode_buffer(n + 1)
                user32.GetWindowTextW(hwnd, buf, n + 1)
                if title_part.lower() in buf.value.lower():
                    found.append((hwnd, buf.value))
        return True
    user32.EnumWindows(EnumWindowsProc(cb), 0)
    return found


def wait_window(title_part, seconds=20):
    end = time.time() + seconds
    while time.time() < end:
        w = find_windows(title_part)
        if w:
            return w[0][0]
        time.sleep(0.25)
    return None


def bring_front(hwnd):
    """Put the game in front. No Alt-key trick: in old programs a tap of Alt opens the menu bar, and the arrow
    keys would then walk the menu instead of steering."""
    user32.ShowWindow(hwnd, 9)                          # SW_RESTORE
    if user32.GetForegroundWindow() != hwnd:
        fg = user32.GetForegroundWindow()
        a, b = kernel32.GetCurrentThreadId(), user32.GetWindowThreadProcessId(fg, None)
        joined = bool(b and a != b and user32.AttachThreadInput(a, b, True))   # share input with the front window briefly
        user32.SetForegroundWindow(hwnd); user32.BringWindowToTop(hwnd)
        if joined:
            user32.AttachThreadInput(a, b, False)
    time.sleep(0.3)
    return user32.GetForegroundWindow() == hwnd


def park_mouse(hwnd):
    """SkiFree also steers toward the mouse pointer when it's over the slope: keep it on the title bar."""
    l, t, r, b = window_box(hwnd)
    cl, ct, cr, cb = client_box(hwnd)
    user32.SetCursorPos((l + r) // 2, t + max(4, (ct - t) // 2))


def client_box(hwnd):
    r = wt.RECT()
    user32.GetClientRect(hwnd, ctypes.byref(r))
    p = wt.POINT(0, 0)
    user32.ClientToScreen(hwnd, ctypes.byref(p))
    return p.x, p.y, p.x + r.right, p.y + r.bottom


def window_box(hwnd):
    r = wt.RECT()
    user32.GetWindowRect(hwnd, ctypes.byref(r))
    return r.left, r.top, r.right, r.bottom


def close(hwnd):
    user32.PostMessageW(hwnd, 0x0010, 0, 0)           # WM_CLOSE


# ---- safety ---------------------------------------------------------------------------------------------------
def check_stop(hwnd=None):
    if user32.GetAsyncKeyState(0x1B) & 0x8000:
        raise Stop('Esc pressed')
    p = wt.POINT()
    user32.GetCursorPos(ctypes.byref(p))
    if p.x <= 2 and p.y <= 2:
        raise Stop('mouse in the top-left corner')
    if hwnd and user32.GetForegroundWindow() != hwnd:
        raise Stop('another window came to the front')


# ---- keys (SendInput with scan codes: works for old programs and Store apps) ------------------------------------
class KEYBDINPUT(ctypes.Structure):
    _fields_ = [('wVk', wt.WORD), ('wScan', wt.WORD), ('dwFlags', wt.DWORD), ('time', wt.DWORD), ('dwExtraInfo', ctypes.c_size_t)]


class MOUSEINPUT(ctypes.Structure):
    _fields_ = [('dx', wt.LONG), ('dy', wt.LONG), ('mouseData', wt.DWORD), ('dwFlags', wt.DWORD), ('time', wt.DWORD), ('dwExtraInfo', ctypes.c_size_t)]


class _U(ctypes.Union):
    _fields_ = [('ki', KEYBDINPUT), ('mi', MOUSEINPUT)]


class INPUT(ctypes.Structure):
    _fields_ = [('type', wt.DWORD), ('u', _U)]


def _send(*inputs):
    arr = (INPUT * len(inputs))(*inputs)
    user32.SendInput(len(inputs), arr, ctypes.sizeof(INPUT))


def key(name, hwnd, hold=0.03):
    check_stop(hwnd)
    vk = VK[name]
    scan = user32.MapVirtualKeyW(vk, 0)
    flags = 0x0008 | (0x0001 if name in EXTENDED else 0)        # KEYEVENTF_SCANCODE (+ EXTENDEDKEY for arrows)
    down = INPUT(type=1, u=_U(ki=KEYBDINPUT(vk, scan, flags, 0, 0)))
    up = INPUT(type=1, u=_U(ki=KEYBDINPUT(vk, scan, flags | 0x0002, 0, 0)))
    _send(down); time.sleep(hold); _send(up)


# ---- pictures ---------------------------------------------------------------------------------------------------
def grab(box):
    from PIL import ImageGrab                                     # Pillow: installed by tools/demo/setup-demo.ps1
    return ImageGrab.grab(bbox=box, all_screens=True)


def save_shots(hwnd, folder, count=3, every=1.0, prefix='shot'):
    os.makedirs(folder, exist_ok=True)
    paths = []
    for i in range(count):
        check_stop()
        img = grab(window_box(hwnd))
        p = os.path.join(folder, f'{prefix}-{time.strftime("%Y%m%d-%H%M%S")}-{i + 1}.png')
        img.save(p); paths.append(p)
        time.sleep(every)
    return paths


# ---- SkiFree --------------------------------------------------------------------------------------------------
def play_skifree(exe, seconds=30, fps=30):
    import numpy as np
    from skifree import SkiBrain
    os.startfile(exe)
    hwnd = wait_window('SkiFree', 15)
    if not hwnd:
        return {'result': 'failed', 'note': "SkiFree's window didn't appear (Smart App Control or antivirus may have blocked ski32.exe)"}
    time.sleep(0.8)
    if not bring_front(hwnd):
        return {'result': 'failed', 'note': "couldn't bring SkiFree to the front (click its window and run the demo again)"}
    park_mouse(hwnd)
    brain, t0, frames = SkiBrain(), time.time(), 0
    try:
        key('f2', hwnd); time.sleep(0.4)                         # new game
        key('down', hwnd)                                        # and go
        while time.time() - t0 < seconds:
            tick = time.time()
            check_stop(hwnd)
            frame = np.asarray(grab(client_box(hwnd)).convert('RGB'))
            for k in brain.step(frame):
                key(k, hwnd, hold=0.02)
            frames += 1
            time.sleep(max(0.0, 1.0 / fps - (time.time() - tick)))
        key('f3', hwnd)                                          # pause, so the score stays on screen
        out = {'result': 'done', 'seconds': round(time.time() - t0, 1), 'dodges': brain.dodges, 'crashes': brain.crashes,
               'frames': frames, 'note': 'skier found' if brain.skier else "never found the skier on screen - send a screenshot"}
    except Stop as e:
        out = {'result': 'stopped', 'note': str(e), 'seconds': round(time.time() - t0, 1), 'dodges': brain.dodges, 'crashes': brain.crashes}
    return out


# ---- Store apps: start them and take pictures (the screen reading is tuned from these) -------------------------
def capture_app(aumid, title_part, folder, wait=12):
    os.startfile(f'shell:AppsFolder\\{aumid}')
    hwnd = wait_window(title_part, 30)
    if not hwnd:
        return {'result': 'failed', 'note': f"the '{title_part}' window didn't appear"}
    time.sleep(wait)                                             # let its splash screen and any ads finish
    bring_front(hwnd)
    shots = save_shots(hwnd, folder, 3, 1.0, title_part.replace(' ', '-').lower())
    box = list(window_box(hwnd))
    close(hwnd)                                                  # don't leave it open behind the game that's played
    return {'result': 'captured', 'shots': shots, 'window': box}
