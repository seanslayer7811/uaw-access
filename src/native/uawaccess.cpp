// UAW Access native helper for Universe at War: Earth Assault (32-bit).
//
// Loaded as version.dll from the game folder (the game imports version.dll); every export is
// passed on to the system version.dll.
//
// The game's Lua 5.1 has no io/os and its package.loadlib is the "dynamic libraries not enabled"
// stub. At startup we find package.loadlib's entry in the game's Lua registration table
// ({"loadlib", fn}, {"seeall", fn}) and point it at our own function. The mod's Lua then talks to
// us with package.loadlib("uaw:<command>:<text>"): we read the string straight off the Lua stack
// and can push one number back. Calls that are not ours go to the original stub.
//
// Commands (the reply is a number, or nothing):
//   uaw:say:<text>    stop current speech and speak text
//   uaw:sayq:<text>   speak text after whatever is being spoken
//   uaw:stop:         stop speech
//   uaw:log:<text>    write text to the log only
//   uaw:ping:         reply 1 (the mod's Lua checks that the DLL is there)
//   uaw:key:<id>      reply the next queued key (virtual-key code + 256*modifiers), or 0; -1 when
//                     another scene owns the keys (the one that most recently started asking)
//   uaw:keyflush:     drop queued keys
//   uaw:swallow:a,b   keep these virtual keys from the game (empty: none)
//   uaw:press:<vk>    press and release a key for the game
//   uaw:move:x,y      put the mouse at x,y (0..1 across the game window, as the GUI's world bounds)
//   uaw:click:x,y     left-click there
//
// Speech goes to NVDA (nvdaControllerClient.dll in the game folder); without NVDA, to SAPI.
// Log: %LOCALAPPDATA%\UAW Access\game.log

#define WIN32_LEAN_AND_MEAN
#include <windows.h>
#include <sapi.h>
#include <shlobj.h>

#include <algorithm>
#include <condition_variable>
#include <cstdio>
#include <cstring>
#include <deque>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

namespace {

HMODULE g_self = nullptr;
HMODULE g_gameExe = nullptr;

// ---------------------------------------------------------------- log

std::mutex g_logMutex;
FILE* g_log = nullptr;

// Each start of the game gets a fresh game.log; the one before is kept in logs\ under the time
// it was last written (uawaccess-2026-11-14-170614.log), the newest 20 of them.
void KeepOldLog(const std::wstring& folder, const std::wstring& path) {
    WIN32_FILE_ATTRIBUTE_DATA a;
    if (!GetFileAttributesExW(path.c_str(), GetFileExInfoStandard, &a)) return;
    std::wstring logs = folder + L"\\logs";
    CreateDirectoryW(logs.c_str(), nullptr);
    FILETIME local;
    SYSTEMTIME t;
    FileTimeToLocalFileTime(&a.ftLastWriteTime, &local);
    FileTimeToSystemTime(&local, &t);
    wchar_t name[64];
    swprintf(name, 64, L"\\uawaccess-%04d-%02d-%02d-%02d%02d%02d.log", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
    MoveFileExW(path.c_str(), (logs + name).c_str(), MOVEFILE_REPLACE_EXISTING | MOVEFILE_COPY_ALLOWED);
    std::vector<std::wstring> old;
    WIN32_FIND_DATAW f;
    HANDLE h = FindFirstFileW((logs + L"\\uawaccess-*.log").c_str(), &f);
    if (h != INVALID_HANDLE_VALUE) {
        do { old.push_back(f.cFileName); } while (FindNextFileW(h, &f));
        FindClose(h);
    }
    std::sort(old.begin(), old.end());
    for (size_t i = 0; i + 20 < old.size(); ++i) DeleteFileW((logs + L"\\" + old[i]).c_str());
}

void OpenLog() {
    wchar_t dir[MAX_PATH];
    if (FAILED(SHGetFolderPathW(nullptr, CSIDL_LOCAL_APPDATA, nullptr, 0, dir))) return;
    std::wstring folder = std::wstring(dir) + L"\\UAW Access";
    CreateDirectoryW(folder.c_str(), nullptr);
    std::wstring path = folder + L"\\game.log";
    KeepOldLog(folder, path);
    g_log = _wfopen(path.c_str(), L"w, ccs=UTF-8");
    if (g_log) {
        SYSTEMTIME t;
        GetLocalTime(&t);
        fwprintf(g_log, L"UAW Access log, game started %04d-%02d-%02d %02d:%02d:%02d, mod built %hs %hs\n",
                 t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond, __DATE__, __TIME__);
        fflush(g_log);
    }
}

void Log(const std::wstring& text) {
    std::lock_guard<std::mutex> lock(g_logMutex);
    if (!g_log) return;
    SYSTEMTIME t;
    GetLocalTime(&t);
    fwprintf(g_log, L"%02d:%02d:%02d.%03d %s\n", t.wHour, t.wMinute, t.wSecond, t.wMilliseconds, text.c_str());
    fflush(g_log);
}

std::wstring Hex(const void* p) {
    wchar_t b[16];
    swprintf(b, 16, L"%08X", static_cast<unsigned>(reinterpret_cast<uintptr_t>(p)));
    return b;
}

// Game text reaches Lua as UTF-8 or as the ANSI code page; take UTF-8 when it is valid.
std::wstring Widen(const char* s, int len) {
    if (len <= 0) return L"";
    UINT cp = CP_UTF8;
    DWORD flags = MB_ERR_INVALID_CHARS;
    int n = MultiByteToWideChar(cp, flags, s, len, nullptr, 0);
    if (n == 0) { cp = 1252; flags = 0; n = MultiByteToWideChar(cp, flags, s, len, nullptr, 0); }
    std::wstring w(n, L'\0');
    MultiByteToWideChar(cp, flags, s, len, &w[0], n);
    return w;
}

// ---------------------------------------------------------------- speech

using NvdaSpeak_t = unsigned long(__stdcall*)(const wchar_t*);
using NvdaCancel_t = unsigned long(__stdcall*)();
using NvdaTest_t = unsigned long(__stdcall*)();
NvdaSpeak_t g_nvdaSpeak = nullptr;
NvdaCancel_t g_nvdaCancel = nullptr;
NvdaTest_t g_nvdaTest = nullptr;

struct SpeechItem {
    bool interrupt;
    bool stopOnly;
    std::wstring text;
};

std::mutex g_speechMutex;
std::condition_variable g_speechCv;
std::deque<SpeechItem> g_speechQueue;

std::wstring ModuleDir(HMODULE m) {
    wchar_t path[MAX_PATH];
    GetModuleFileNameW(m, path, MAX_PATH);
    wchar_t* slash = wcsrchr(path, L'\\');
    if (slash) *(slash + 1) = 0;
    return path;
}

void LoadNvda() {
    std::wstring dll = ModuleDir(g_self) + L"nvdaControllerClient.dll";
    HMODULE h = LoadLibraryW(dll.c_str());
    if (!h) { Log(L"nvdaControllerClient.dll not found: " + dll); return; }
    g_nvdaSpeak = reinterpret_cast<NvdaSpeak_t>(GetProcAddress(h, "nvdaController_speakText"));
    g_nvdaCancel = reinterpret_cast<NvdaCancel_t>(GetProcAddress(h, "nvdaController_cancelSpeech"));
    g_nvdaTest = reinterpret_cast<NvdaTest_t>(GetProcAddress(h, "nvdaController_testIfRunning"));
}

void SpeechThread() {
    CoInitializeEx(nullptr, COINIT_MULTITHREADED);
    ISpVoice* voice = nullptr;
    LoadNvda();
    for (;;) {
        SpeechItem item;
        {
            std::unique_lock<std::mutex> lock(g_speechMutex);
            g_speechCv.wait(lock, [] { return !g_speechQueue.empty(); });
            item = std::move(g_speechQueue.front());
            g_speechQueue.pop_front();
        }
        bool nvda = g_nvdaTest && g_nvdaTest() == 0;
        if (nvda) {
            if (item.interrupt || item.stopOnly) g_nvdaCancel();
            if (!item.stopOnly && !item.text.empty()) g_nvdaSpeak(item.text.c_str());
        } else {
            if (!voice) CoCreateInstance(CLSID_SpVoice, nullptr, CLSCTX_ALL, IID_ISpVoice, reinterpret_cast<void**>(&voice));
            if (voice) {
                DWORD flags = SPF_ASYNC | SPF_IS_NOT_XML;
                if (item.interrupt || item.stopOnly) flags |= SPF_PURGEBEFORESPEAK;
                voice->Speak(item.stopOnly ? L"" : item.text.c_str(), flags, nullptr);
            }
        }
    }
}

void Speak(std::wstring text, bool interrupt, bool stopOnly = false) {
    {
        std::lock_guard<std::mutex> lock(g_speechMutex);
        // The same words twice in a moment (one key reaching two code paths) are said once.
        static std::wstring lastText;
        static DWORD lastTime = 0;
        DWORD now = GetTickCount();
        if (!stopOnly && text == lastText && now - lastTime < 300) return;
        lastText = text;
        lastTime = now;
        if (interrupt || stopOnly) g_speechQueue.clear();
        g_speechQueue.push_back({interrupt, stopOnly, std::move(text)});
    }
    g_speechCv.notify_one();
}

// ---------------------------------------------------------------- keys

// Keys the mod's Lua handles itself. Polled from the game's own thread through uaw:key.
const int kWatchedKeys[] = {VK_UP, VK_DOWN, VK_LEFT, VK_RIGHT, VK_HOME, VK_END, VK_PRIOR, VK_NEXT,
                            VK_TAB, VK_RETURN, VK_SPACE, VK_ESCAPE, VK_BACK,
                            VK_F1, VK_F2, VK_F3, VK_F4, VK_F5, VK_F6, VK_F7, VK_F8, VK_F9, VK_F10, VK_F11, VK_F12,
                            'Z', 'R', VK_NUMPAD1};
bool g_watched[256];
// Keys the mod's Lua is using right now; the game does not see them. Per key, one bit for each
// combination of modifiers (bit 1 << mods, mods = Shift 1 + Ctrl 2 + Alt 4), so taking plain Z
// leaves Ctrl+Z, Shift+Z and Alt+Z to the game.
volatile unsigned char g_swallow[256];

int CurrentMods() {
    int mods = 0;
    if (GetAsyncKeyState(VK_SHIFT) & 0x8000) mods |= 1;
    if (GetAsyncKeyState(VK_CONTROL) & 0x8000) mods |= 2;
    if (GetAsyncKeyState(VK_MENU) & 0x8000) mods |= 4;
    return mods;
}

bool Swallowed(DWORD vk, int mods) {
    return vk < 256 && (g_swallow[vk] & (1 << mods)) != 0;
}
std::mutex g_keyMutex;
std::deque<int> g_keyQueue;
volatile DWORD g_lastPoll = 0;  // when the mod's Lua last asked for keys (it only does in menus)

bool GameHasFocus() {
    HWND fg = GetForegroundWindow();
    if (!fg) return false;
    DWORD pid = 0;
    GetWindowThreadProcessId(fg, &pid);
    return pid == GetCurrentProcessId();
}

// Every key pressed while the game has the focus goes into the log (for finding problems after a
// test): its name, the modifiers, and whether the mod took it ("mod") or the game got it ("game").
// Held keys repeating are logged once; Shift, Ctrl and Alt on their own are not logged.
bool g_keyLogged[256];  // down and already logged (until it is let go)

void LogKeyUp(DWORD vk) {
    if (vk < 256) g_keyLogged[vk] = false;
}

void LogKey(const KBDLLHOOKSTRUCT* info, bool taken) {
    bool* logged = g_keyLogged;
    DWORD vk = info->vkCode;
    if (vk >= 256) return;
    if (vk == VK_SHIFT || vk == VK_LSHIFT || vk == VK_RSHIFT || vk == VK_CONTROL || vk == VK_LCONTROL ||
        vk == VK_RCONTROL || vk == VK_MENU || vk == VK_LMENU || vk == VK_RMENU) return;
    if (logged[vk]) return;
    logged[vk] = true;
    wchar_t name[64] = L"";
    LONG lp = static_cast<LONG>(info->scanCode << 16);
    if (info->flags & LLKHF_EXTENDED) lp |= 1 << 24;
    if (!GetKeyNameTextW(lp, name, 64)) swprintf(name, 64, L"vk%u", vk);
    std::wstring s = L"key: ";
    if (GetAsyncKeyState(VK_CONTROL) & 0x8000) s += L"Ctrl+";
    if (GetAsyncKeyState(VK_SHIFT) & 0x8000) s += L"Shift+";
    if (GetAsyncKeyState(VK_MENU) & 0x8000) s += L"Alt+";
    s += name;
    s += taken ? L" (mod)" : L" (game)";
    Log(s);
}

// Remapped keys (in a match: the arrow keys become the game's own scroll keys, whatever they are set
// to). The mod's Lua sends the table ("uaw:remap:38=87,40=83") every few frames while it applies; it
// lapses a second after the Lua stops sending it (a menu opened, the match ended). The key is held
// for as long as the arrow is: the game scrolls while its key is down.
// A target above 256 is not a key but the game's edge scrolling: the mouse is held at that edge of
// the game window (257 left, 258 right, 259 top, 260 bottom) while the key is down, and goes back to
// the middle of the screen when it is let go.
const int kEdgeLeft = 257, kEdgeRight = 258, kEdgeUp = 259, kEdgeDown = 260;
// The [ and ] keys are the left and right mouse buttons (setting "bracket_clicks", on unless 0):
// the button is held for as long as the key is, so holding [ and moving drags, and Shift, Ctrl or
// Alt held with it reach the game as a Shift, Ctrl or Alt click.
const int kMouseLeft = 261, kMouseRight = 262;
volatile int g_bracketClicks = 1;
volatile int g_remap[256];
volatile DWORD g_remapStamp = 0;
int g_remapHeld[256];  // what was sent for an arrow that is down now (0: none)
std::mutex g_remapMutex;
std::condition_variable g_remapWake;
std::deque<std::pair<int, bool>> g_remapQueue;  // keys or edges to send (code, up), off the hook's thread
HWND GameWindow();
bool ToScreen(float x, float y, POINT* pt);

void RemapThread() {
    int edges = 0;  // bit per edge held: 1 left, 2 right, 4 top, 8 bottom
    for (;;) {
        std::pair<int, bool> k;
        {
            std::unique_lock<std::mutex> lock(g_remapMutex);
            g_remapWake.wait(lock, [] { return !g_remapQueue.empty(); });
            k = g_remapQueue.front();
            g_remapQueue.pop_front();
        }
        if (k.first == kMouseLeft || k.first == kMouseRight) {
            bool right = k.first == kMouseRight;
            INPUT in{};
            in.type = INPUT_MOUSE;
            in.mi.dwFlags = right ? (k.second ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_RIGHTDOWN)
                                  : (k.second ? MOUSEEVENTF_LEFTUP : MOUSEEVENTF_LEFTDOWN);
            SendInput(1, &in, sizeof in);
            continue;
        }
        if (k.first >= kEdgeLeft && k.first <= kEdgeDown) {
            int bit = 1 << (k.first - kEdgeLeft);
            if (k.second) edges &= ~bit; else edges |= bit;
            HWND h = GameWindow();
            if (!h) continue;
            if (!edges) {
                POINT c;
                if (ToScreen(0.5f, 0.5f, &c)) SetCursorPos(c.x, c.y);
                continue;
            }
            RECT r;
            GetClientRect(h, &r);
            POINT p{(r.right - r.left) / 2, (r.bottom - r.top) / 2};
            if (edges & 1) p.x = 0;
            else if (edges & 2) p.x = r.right - r.left - 1;
            if (edges & 4) p.y = 0;
            else if (edges & 8) p.y = r.bottom - r.top - 1;
            ClientToScreen(h, &p);
            SetCursorPos(p.x, p.y);
            continue;
        }
        INPUT in{};
        in.type = INPUT_KEYBOARD;
        in.ki.wVk = static_cast<WORD>(k.first);
        in.ki.wScan = static_cast<WORD>(MapVirtualKeyW(k.first, MAPVK_VK_TO_VSC));
        if (k.second) in.ki.dwFlags = KEYEVENTF_KEYUP;
        SendInput(1, &in, sizeof in);
    }
}

void QueueRemapped(int code, bool up) {
    {
        std::lock_guard<std::mutex> lock(g_remapMutex);
        if (g_remapQueue.size() < 64) g_remapQueue.push_back({code, up});
    }
    g_remapWake.notify_one();
}

// ---------------------------------------------------------------- the mod's own settings
// %LOCALAPPDATA%\UAW Access\settings.ini, "name=number" lines (the game's Lua cannot write files).
std::mutex g_settingsMutex;
std::vector<std::pair<std::string, std::string>> g_settings;
bool g_settingsLoaded = false;

std::wstring SettingsPath() {
    wchar_t dir[MAX_PATH];
    if (FAILED(SHGetFolderPathW(nullptr, CSIDL_LOCAL_APPDATA, nullptr, 0, dir))) return L"";
    return std::wstring(dir) + L"\\UAW Access\\settings.ini";
}

void LoadSettings() {
    if (g_settingsLoaded) return;
    g_settingsLoaded = true;
    FILE* f = _wfopen(SettingsPath().c_str(), L"r");
    if (!f) return;
    char line[256];
    while (fgets(line, sizeof line, f)) {
        char* eq = strchr(line, '=');
        if (!eq) continue;
        *eq = 0;
        std::string v(eq + 1);
        while (!v.empty() && (v.back() == '\n' || v.back() == '\r' || v.back() == ' ')) v.pop_back();
        g_settings.push_back({line, v});
    }
    fclose(f);
}

void SaveSettings() {
    FILE* f = _wfopen(SettingsPath().c_str(), L"w");
    if (!f) return;
    for (auto& s : g_settings) fprintf(f, "%s=%s\n", s.first.c_str(), s.second.c_str());
    fclose(f);
}

// A low-level hook sees every press, however short; polling once a frame misses quick taps.
LRESULT CALLBACK KeyboardHook(int code, WPARAM wParam, LPARAM lParam) {
    if (code == HC_ACTION) {
        auto info = reinterpret_cast<KBDLLHOOKSTRUCT*>(lParam);
        DWORD vk = info->vkCode;
        bool down = wParam == WM_KEYDOWN || wParam == WM_SYSKEYDOWN;
        // With Num Lock off, Numpad 1 arrives as End (without the extended flag the real End key has).
        // While the mod is using Numpad 1 (the campaign trainer) it counts as Numpad 1; otherwise it is
        // End as usual.
        {
            struct NumpadAlias { DWORD nav, numpad; bool held; };
            static NumpadAlias aliases[] = {{VK_END, VK_NUMPAD1, false}};
            if (!(info->flags & LLKHF_EXTENDED) && !(info->flags & LLKHF_INJECTED)) {
                for (auto& a : aliases) {
                    if (vk != a.nav) continue;
                    if (down && !a.held && GetTickCount() - g_lastPoll < 1000 && Swallowed(a.numpad, CurrentMods()))
                        a.held = true;
                    if (a.held) {
                        vk = a.numpad;
                        if (!down) a.held = false;
                    }
                    break;
                }
            }
        }
        // [ and ] as mouse buttons (real presses while the game has the focus; a button that is down
        // is let go with its key even if the focus moved meanwhile). Held keys repeating are ignored.
        if ((vk == VK_OEM_4 || vk == VK_OEM_6) && !(info->flags & LLKHF_INJECTED)) {
            static bool buttonHeld[2];
            int b = vk == VK_OEM_6 ? 1 : 0;
            if (down && g_bracketClicks && GameHasFocus()) {
                if (!buttonHeld[b]) {
                    LogKey(info, true);
                    buttonHeld[b] = true;
                    QueueRemapped(b ? kMouseRight : kMouseLeft, false);
                }
                return 1;
            }
            if (!down && buttonHeld[b]) {
                buttonHeld[b] = false;
                LogKeyUp(vk);
                QueueRemapped(b ? kMouseRight : kMouseLeft, true);
                return 1;
            }
        }
        // Remapping (only real key presses; what the mod sends itself goes straight through).
        if (vk < 256 && !(info->flags & LLKHF_INJECTED)) {
            if (!down && g_remapHeld[vk]) {
                QueueRemapped(g_remapHeld[vk], true);
                g_remapHeld[vk] = 0;
                LogKeyUp(vk);
                return 1;
            }
            bool menuHasIt = g_watched[vk] && GetTickCount() - g_lastPoll < 1000 && Swallowed(vk, CurrentMods());
            bool mods = (GetAsyncKeyState(VK_CONTROL) & 0x8000) || (GetAsyncKeyState(VK_MENU) & 0x8000);
            int to = g_remap[vk];
            if (down && to > 0 && to <= kEdgeDown && !menuHasIt && !mods && GetTickCount() - g_remapStamp < 1000 && GameHasFocus()) {
                if (!g_remapHeld[vk]) LogKey(info, false);
                g_remapHeld[vk] = to;
                QueueRemapped(to, false);
                return 1;
            }
        }
        if (!down) LogKeyUp(vk);
        else if (GameHasFocus()) {
            bool taken = vk < 256 && g_watched[vk] && GetTickCount() - g_lastPoll < 1000 && Swallowed(vk, CurrentMods());
            LogKey(info, taken);
        }
        // The game acts on some keys when they are let go: a press kept from it keeps its release too,
        // even if the mod has stopped holding that key in between.
        static bool heldDown[256];
        if (!down && vk < 256 && heldDown[vk]) { heldDown[vk] = false; return 1; }
        if (vk < 256 && g_watched[vk] && GetTickCount() - g_lastPoll < 1000 && GameHasFocus()) {
            int mods = CurrentMods();
            if (down) {
                std::lock_guard<std::mutex> lock(g_keyMutex);
                if (g_keyQueue.size() < 32) g_keyQueue.push_back(static_cast<int>(vk) + 256 * mods);
            }
            // (The front-end menus add Home to the held keys: it is XLiveLessNess's Guide hotkey,
            // whose window takes the focus and collapses the fullscreen game.)
            if (down && Swallowed(vk, mods)) { heldDown[vk] = true; return 1; }
        }
    }
    return CallNextHookEx(nullptr, code, wParam, lParam);
}

void InputThread() {
    for (int vk : kWatchedKeys) g_watched[vk] = true;
    {
        std::lock_guard<std::mutex> lock(g_settingsMutex);
        LoadSettings();
        for (auto& s : g_settings) if (s.first == "bracket_clicks") g_bracketClicks = atoi(s.second.c_str()) != 0;
    }
    std::thread(RemapThread).detach();
    HHOOK hook = SetWindowsHookExW(WH_KEYBOARD_LL, KeyboardHook, g_self, 0);
    Log(hook ? L"keyboard hook installed" : L"keyboard hook failed");
    MSG msg;
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }
}

// Several GUI scenes run the mod's Lua at once (the main menu, dialogs embedded in it, message boxes
// spawned on their own). Each asks for keys with its own id. The scene that most recently started
// asking owns the keys (a dialog that opens starts asking after the screen under it); the others
// are answered -1. A scene that stops asking (closed, or covered by its own dialog) and starts again
// counts as new.
struct Poller { std::string id; DWORD first; DWORD last; };
std::vector<Poller> g_pollers;

int NextKey(const std::string& id) {
    DWORD now = GetTickCount();
    g_lastPoll = now;
    Poller* me = nullptr;
    for (auto& p : g_pollers) if (p.id == id) me = &p;
    if (me && now - me->last > 250) me->first = now;
    if (!me) { g_pollers.push_back({id, now, now}); me = &g_pollers.back(); }
    me->last = now;
    for (auto& p : g_pollers)
        if (&p != me && now - p.last < 250 && p.first > me->first) return -1;
    std::lock_guard<std::mutex> lock(g_keyMutex);
    if (g_keyQueue.empty()) return 0;
    int k = g_keyQueue.front();
    g_keyQueue.pop_front();
    return k;
}

void FlushKeys() {
    g_lastPoll = GetTickCount();
    std::lock_guard<std::mutex> lock(g_keyMutex);
    g_keyQueue.clear();
}

// ---------------------------------------------------------------- mouse

// The game's main window: the largest visible top-level window of this process.
HWND GameWindow() {
    struct Find { DWORD pid; HWND best; LONG area; } f{GetCurrentProcessId(), nullptr, 0};
    EnumWindows([](HWND h, LPARAM p) -> BOOL {
        auto f = reinterpret_cast<Find*>(p);
        DWORD pid = 0;
        GetWindowThreadProcessId(h, &pid);
        if (pid != f->pid || !IsWindowVisible(h)) return TRUE;
        RECT r;
        GetClientRect(h, &r);
        LONG area = (r.right - r.left) * (r.bottom - r.top);
        if (area > f->area) { f->area = area; f->best = h; }
        return TRUE;
    }, reinterpret_cast<LPARAM>(&f));
    return f.best;
}

// x, y are the GUI's world coordinates (0..1 of a 4:3 layout). Dialogs keep that 4:3 area in the
// middle of a wider (or taller) window, so map into the centered 4:3 box.
bool ToScreen(float x, float y, POINT* pt) {
    HWND h = GameWindow();
    if (!h) return false;
    RECT r;
    GetClientRect(h, &r);
    float w = static_cast<float>(r.right - r.left), hgt = static_cast<float>(r.bottom - r.top);
    if (w <= 0 || hgt <= 0) return false;
    float aspect = w / hgt;
    const float layout = 4.0f / 3.0f;
    if (aspect > layout) x = 0.5f + (x - 0.5f) * (layout / aspect);
    else if (aspect < layout) y = 0.5f + (y - 0.5f) * (aspect / layout);
    pt->x = static_cast<LONG>(x * w);
    pt->y = static_cast<LONG>(y * hgt);
    return ClientToScreen(h, pt) != FALSE;
}

void SendMouse(DWORD flags) {
    INPUT in{};
    in.type = INPUT_MOUSE;
    in.mi.dwFlags = flags;
    SendInput(1, &in, sizeof in);
}

// Modifier keys held around a click or key press ("ctrl", "alt", "shift" anywhere in the text):
// the game's Attack move is Ctrl + right click, Guard Ctrl + Alt + right click.
const WORD kModifierKeys[] = {VK_CONTROL, VK_MENU, VK_SHIFT};

int ParseModifiers(const char* text) {
    int mods = 0;
    if (!text) return 0;
    std::string s(text);
    for (auto& c : s) c = static_cast<char>(tolower(static_cast<unsigned char>(c)));
    if (s.find("ctrl") != std::string::npos) mods |= 1;
    if (s.find("alt") != std::string::npos) mods |= 2;
    if (s.find("shift") != std::string::npos) mods |= 4;
    return mods;
}

void SendKey(WORD vk, bool up) {
    INPUT in{};
    in.type = INPUT_KEYBOARD;
    in.ki.wVk = vk;
    if (up) in.ki.dwFlags = KEYEVENTF_KEYUP;
    SendInput(1, &in, sizeof in);
}

void HoldModifiers(int mods, bool up) {
    for (int i = 0; i < 3; ++i)
        if (mods & (1 << i)) SendKey(kModifierKeys[i], up);
}

// Clicks run on their own thread: the game reads the button between frames, so down and up need a pause.
void ClickAt(POINT pt, bool right = false, int mods = 0) {
    std::thread([pt, right, mods] {
        SetCursorPos(pt.x, pt.y);
        if (mods) { HoldModifiers(mods, false); Sleep(40); }
        Sleep(40);
        SendMouse(right ? MOUSEEVENTF_RIGHTDOWN : MOUSEEVENTF_LEFTDOWN);
        Sleep(60);
        SendMouse(right ? MOUSEEVENTF_RIGHTUP : MOUSEEVENTF_LEFTUP);
        if (mods) { Sleep(40); HoldModifiers(mods, true); }
    }).detach();
}

// Press and release a key for the game (the mod's Backspace sends Escape or Enter this way), with
// modifiers held around it if asked.
void PressKey(WORD vk, int mods = 0) {
    std::thread([vk, mods] {
        Sleep(30);
        if (mods) { HoldModifiers(mods, false); Sleep(30); }
        SendKey(vk, false);
        Sleep(40);
        SendKey(vk, true);
        if (mods) { Sleep(30); HoldModifiers(mods, true); }
    }).detach();
}

// "x,y" or "x,y,ctrl+alt".
bool ParsePoint(const char* arg, float* x, float* y, int* mods = nullptr) {
    if (sscanf(arg, "%f,%f", x, y) != 2) return false;
    if (mods) {
        const char* comma = strchr(arg, ',');
        comma = comma ? strchr(comma + 1, ',') : nullptr;
        *mods = comma ? ParseModifiers(comma + 1) : 0;
    }
    return true;
}

// ---------------------------------------------------------------- Lua 5.1 (as built into the game)

// The game's Lua: 32-bit, lua_Number is a 4-byte float (from its bytecode header), and each stack
// slot (TValue) is 16 bytes with the type tag at offset 8 (seen in the game's memory).
struct TValue {
    void* value;
    unsigned extra;
    int tt;
    unsigned pad;
};
static_assert(sizeof(TValue) == 16, "TValue layout");
struct TStringHeader {  // union TString, padded to 16 bytes; characters follow
    void* next;
    unsigned char tt, marked, reserved, pad;
    unsigned hash;
    size_t len;
};
struct LuaState {
    void* next;
    unsigned char tt, marked, status, pad;
    TValue* top;
    TValue* base;
};
const int LUA_TNUMBER = 3, LUA_TSTRING = 4;

using lua_CFunction = int(__cdecl*)(LuaState*);
lua_CFunction g_originalLoadlib = nullptr;
int g_badStackReports = 0;

int PushNumber(LuaState* L, float n) {
    memset(L->top, 0, sizeof(TValue));
    memcpy(&L->top->value, &n, sizeof n);
    L->top->tt = LUA_TNUMBER;
    ++L->top;
    return 1;
}

bool ReadStringArg(LuaState* L, int index, const char** text, size_t* len) {
    TValue* arg = L->base + index;
    if (arg >= L->top || arg->tt != LUA_TSTRING || !arg->value) return false;
    auto ts = static_cast<TStringHeader*>(arg->value);
    const char* s = reinterpret_cast<const char*>(ts) + 16;
    if (ts->tt != LUA_TSTRING || s[ts->len] != 0) return false;
    *text = s;
    *len = ts->len;
    return true;
}

int g_callReports = 0;

int __cdecl HookLoadlib(LuaState* L) {
    const char* s = nullptr;
    size_t len = 0;
    if (!ReadStringArg(L, 0, &s, &len) || len < 4 || strncmp(s, "uaw:", 4) != 0) {
        if (L->base < L->top && L->base->tt == LUA_TSTRING && g_badStackReports < 3) {
            ++g_badStackReports;
            auto ts = static_cast<TStringHeader*>(L->base->value);
            Log(L"loadlib call not read: string header tt=" + std::to_wstring(ts->tt) + L" len=" + std::to_wstring(ts->len));
        }
        return g_originalLoadlib(L);
    }
    const char* cmd = s + 4;
    const char* colon = strchr(cmd, ':');
    std::string verb = colon ? std::string(cmd, colon - cmd) : std::string(cmd);
    const char* arg = colon ? colon + 1 : "";
    if (verb == "say") { std::wstring t = Widen(arg, (int)strlen(arg)); Log(L"say: " + t); Speak(t, true); return 0; }
    if (verb == "sayq") { std::wstring t = Widen(arg, (int)strlen(arg)); Log(L"sayq: " + t); Speak(t, false); return 0; }
    if (verb == "stop") { Speak(L"", true, true); return 0; }
    if (verb == "log") { Log(L"lua: " + Widen(arg, (int)strlen(arg))); return 0; }
    if (verb == "ping") return PushNumber(L, 1.0f);
    if (verb == "key") return PushNumber(L, static_cast<float>(NextKey(arg)));
    if (verb == "keyflush") { FlushKeys(); return 0; }
    if (verb == "swallow") {
        // "90:0,13:0+1,38": a key alone takes it with any modifiers; "vk:m+m" only with those
        // modifier combinations (0 none, 1 Shift, 2 Ctrl, 4 Alt, added up: 3 Ctrl+Shift).
        unsigned char table[256] = {0};
        for (const char* p = arg; *p;) {
            int vk = atoi(p);
            const char* end = strchr(p, ',');
            if (!end) end = p + strlen(p);
            const char* colon = static_cast<const char*>(memchr(p, ':', end - p));
            unsigned char bits = 0xFF;
            if (colon) {
                bits = 0;
                for (const char* q = colon + 1; q < end;) {
                    int m = atoi(q);
                    if (m >= 0 && m < 8) bits |= static_cast<unsigned char>(1 << m);
                    while (q < end && *q != '+') ++q;
                    if (q < end) ++q;
                }
            }
            if (vk > 0 && vk < 256) table[vk] |= bits;
            p = *end ? end + 1 : end;
        }
        for (int i = 0; i < 256; ++i) g_swallow[i] = table[i];
        return 0;
    }
    if (verb == "get") {
        // "get:name" -> its number, or -1 when it was never set
        std::lock_guard<std::mutex> lock(g_settingsMutex);
        LoadSettings();
        for (auto& s : g_settings) if (s.first == arg) return PushNumber(L, static_cast<float>(atof(s.second.c_str())));
        return PushNumber(L, -1.0f);
    }
    if (verb == "set") {
        // "set:name=number"
        const char* eq = strchr(arg, '=');
        if (!eq) return 0;
        std::string name(arg, eq - arg), value(eq + 1);
        std::lock_guard<std::mutex> lock(g_settingsMutex);
        LoadSettings();
        bool found = false;
        for (auto& s : g_settings) if (s.first == name) { s.second = value; found = true; }
        if (!found) g_settings.push_back({name, value});
        SaveSettings();
        if (name == "bracket_clicks") g_bracketClicks = atoi(value.c_str()) != 0;
        Log(L"setting " + Widen(name.c_str(), (int)name.size()) + L" = " + Widen(value.c_str(), (int)value.size()));
        return 0;
    }
    if (verb == "remap") {
        // "38=87,40=83,..." (empty: no remapping)
        int table[256] = {0};
        for (const char* p = arg; *p;) {
            int from = atoi(p);
            const char* eq = strchr(p, '=');
            const char* comma = strchr(p, ',');
            if (eq && (!comma || eq < comma)) {
                int to = atoi(eq + 1);
                if (from > 0 && from < 256 && to > 0 && to <= kEdgeDown) table[from] = to;
            }
            if (!comma) break;
            p = comma + 1;
        }
        for (int i = 0; i < 256; ++i) g_remap[i] = table[i];
        g_remapStamp = GetTickCount();
        return 0;
    }
    if (verb == "press") {
        // "vk" or "vk,ctrl+alt"
        int vk = atoi(arg);
        const char* comma = strchr(arg, ',');
        if (vk > 0 && vk < 256) PressKey(static_cast<WORD>(vk), comma ? ParseModifiers(comma + 1) : 0);
        return 0;
    }
    if (verb == "move" || verb == "click" || verb == "rclick") {
        float x, y;
        int mods = 0;
        POINT pt;
        if (!ParsePoint(arg, &x, &y, &mods) || !ToScreen(x, y, &pt)) { Log(L"bad point: " + Widen(arg, (int)strlen(arg))); return 0; }
        if (verb == "move") SetCursorPos(pt.x, pt.y);
        else ClickAt(pt, verb == "rclick", mods);
        return 0;
    }
    Log(L"unknown command: " + Widen(s, (int)len));
    return 0;
}

struct Image {
    BYTE* base;
    size_t size;
    IMAGE_SECTION_HEADER* sections;
    int sectionCount;
};

Image GetImage(HMODULE m) {
    Image img{};
    img.base = reinterpret_cast<BYTE*>(m);
    auto nt = reinterpret_cast<IMAGE_NT_HEADERS*>(img.base + reinterpret_cast<IMAGE_DOS_HEADER*>(img.base)->e_lfanew);
    img.size = nt->OptionalHeader.SizeOfImage;
    img.sections = IMAGE_FIRST_SECTION(nt);
    img.sectionCount = nt->FileHeader.NumberOfSections;
    return img;
}

// The section holding an address, or null when it is outside the image.
IMAGE_SECTION_HEADER* SectionOf(const Image& img, uintptr_t address) {
    if (address < reinterpret_cast<uintptr_t>(img.base)) return nullptr;
    uintptr_t rva = address - reinterpret_cast<uintptr_t>(img.base);
    for (int i = 0; i < img.sectionCount; ++i) {
        auto& s = img.sections[i];
        if (rva >= s.VirtualAddress && rva < s.VirtualAddress + s.Misc.VirtualSize) return &s;
    }
    return nullptr;
}

bool PointsToString(const Image& img, uintptr_t address, const char* text) {
    auto s = SectionOf(img, address);
    if (!s || (s->Characteristics & IMAGE_SCN_MEM_EXECUTE)) return false;
    size_t n = strlen(text) + 1;
    uintptr_t end = reinterpret_cast<uintptr_t>(img.base) + s->VirtualAddress + s->Misc.VirtualSize;
    return address + n <= end && memcmp(reinterpret_cast<const void*>(address), text, n) == 0;
}

bool HookPackageLoadlib() {
    Image img = GetImage(g_gameExe);
    // luaL_Reg pk_funcs[] = {{"loadlib", ll_loadlib}, {"seeall", ll_seeall}, {NULL, NULL}}
    for (int si = 0; si < img.sectionCount; ++si) {
        auto& sec = img.sections[si];
        if ((sec.Characteristics & IMAGE_SCN_MEM_EXECUTE) || !(sec.Characteristics & IMAGE_SCN_MEM_READ)) continue;
        BYTE* start = img.base + sec.VirtualAddress;
        size_t len = sec.Misc.VirtualSize;
        for (size_t i = 0; i + 16 <= len; i += 4) {
            auto words = reinterpret_cast<uintptr_t*>(start + i);
            if (!PointsToString(img, words[0], "loadlib") || !PointsToString(img, words[2], "seeall")) continue;
            auto code = SectionOf(img, words[1]);
            if (!code || !(code->Characteristics & IMAGE_SCN_MEM_EXECUTE)) continue;
            g_originalLoadlib = reinterpret_cast<lua_CFunction>(words[1]);
            DWORD old;
            VirtualProtect(&words[1], sizeof(uintptr_t), PAGE_READWRITE, &old);
            words[1] = reinterpret_cast<uintptr_t>(&HookLoadlib);
            VirtualProtect(&words[1], sizeof(uintptr_t), old, &old);
            Log(L"package.loadlib table at " + Hex(&words[0]) + L", original " + Hex(reinterpret_cast<void*>(g_originalLoadlib)));
            return true;
        }
    }
    return false;
}

void Start() {
    OpenLog();
    bool ok = HookPackageLoadlib();
    Log(ok ? L"UAW Access loaded, package.loadlib hooked" : L"UAW Access loaded, but package.loadlib was not found");
    std::thread(SpeechThread).detach();
    std::thread(InputThread).detach();
}

}  // namespace

// ---------------------------------------------------------------- version.dll proxy

extern "C" FARPROC g_versionProcs[17] = {};
static const char* const kVersionNames[17] = {
    "GetFileVersionInfoA", "GetFileVersionInfoByHandle", "GetFileVersionInfoExA", "GetFileVersionInfoExW",
    "GetFileVersionInfoSizeA", "GetFileVersionInfoSizeExA", "GetFileVersionInfoSizeExW", "GetFileVersionInfoSizeW",
    "GetFileVersionInfoW", "VerFindFileA", "VerFindFileW", "VerInstallFileA", "VerInstallFileW",
    "VerLanguageNameA", "VerLanguageNameW", "VerQueryValueA", "VerQueryValueW"};

static void LoadRealVersion() {
    wchar_t sys[MAX_PATH];
    GetSystemDirectoryW(sys, MAX_PATH);
    HMODULE real = LoadLibraryW((std::wstring(sys) + L"\\version.dll").c_str());
    for (int i = 0; i < 17; ++i) g_versionProcs[i] = real ? GetProcAddress(real, kVersionNames[i]) : nullptr;
}

#define PROXY(i, name) extern "C" __declspec(naked) void Proxy_##name() { __asm { jmp dword ptr [g_versionProcs + i * 4] } }
PROXY(0, GetFileVersionInfoA)
PROXY(1, GetFileVersionInfoByHandle)
PROXY(2, GetFileVersionInfoExA)
PROXY(3, GetFileVersionInfoExW)
PROXY(4, GetFileVersionInfoSizeA)
PROXY(5, GetFileVersionInfoSizeExA)
PROXY(6, GetFileVersionInfoSizeExW)
PROXY(7, GetFileVersionInfoSizeW)
PROXY(8, GetFileVersionInfoW)
PROXY(9, VerFindFileA)
PROXY(10, VerFindFileW)
PROXY(11, VerInstallFileA)
PROXY(12, VerInstallFileW)
PROXY(13, VerLanguageNameA)
PROXY(14, VerLanguageNameW)
PROXY(15, VerQueryValueA)
PROXY(16, VerQueryValueW)

BOOL APIENTRY DllMain(HMODULE module, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = module;
        DisableThreadLibraryCalls(module);
        LoadRealVersion();
        // Only the game itself gets the mod; the editors in the same folder just get version.dll.
        wchar_t exe[MAX_PATH];
        GetModuleFileNameW(nullptr, exe, MAX_PATH);
        const wchar_t* name = wcsrchr(exe, L'\\');
        if (name && _wcsicmp(name + 1, L"UAWEA.exe") == 0) {
            // One copy of the game at a time: a second copy (a second Play, a double-click) would fight
            // the first over the screen, the keys and the speech. It closes itself before it shows.
            HANDLE once = CreateMutexW(nullptr, FALSE, L"UAWAccess.Game.SingleCopy");
            if (once && GetLastError() == ERROR_ALREADY_EXISTS) {
                CloseHandle(once);
                // Leaving from DllMain itself is unsafe; a thread runs once the loader is done.
                CreateThread(nullptr, 0, [](LPVOID) -> DWORD { ExitProcess(0); }, nullptr, 0, nullptr);
                return TRUE;
            }
            g_gameExe = GetModuleHandleW(nullptr);
            Start();
        }
    }
    return TRUE;
}
