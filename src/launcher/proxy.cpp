// UAW Launcher Access: a VCRUNTIME140.dll placed in the _internal folder of the launcher and of its
// Settings helper. Every VCRUNTIME140 function is forwarded to the real one (renamed
// vcruntime140_uaw.dll, see proxy.def). On load it starts a thread that waits for the program's Python
// and its first window (Tk in the launcher, Qt in the helper), then runs uaw_launcher_access.py or
// uaw_settings_access.py (next to this DLL, in uaw_access\) inside it.
#include <windows.h>

static HMODULE g_self;

typedef int (*PyIsInit)(void);
typedef int (*PyGILEnsure)(void);
typedef void (*PyGILRelease)(int);
typedef int (*PyRunSimple)(const char*);

static void Log(const char* s) {
    char path[MAX_PATH];
    DWORD n = GetEnvironmentVariableA("LOCALAPPDATA", path, MAX_PATH);
    if (!n || n > MAX_PATH - 64) return;
    lstrcatA(path, "\\UAW Access");
    CreateDirectoryA(path, nullptr);
    lstrcatA(path, "\\launcher.log");
    HANDLE f = CreateFileA(path, FILE_APPEND_DATA, FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr, OPEN_ALWAYS, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) return;
    DWORD w;
    WriteFile(f, "proxy: ", 7, &w, nullptr);
    WriteFile(f, s, lstrlenA(s), &w, nullptr);
    WriteFile(f, "\r\n", 2, &w, nullptr);
    CloseHandle(f);
}

// The window that shows the program's GUI is up: a visible Tk toplevel (the launcher), or any Qt
// window (the PyQt helpers, whose main window may still be hidden).
static bool g_qt;
static BOOL CALLBACK FindGui(HWND h, LPARAM l) {
    DWORD pid = 0;
    GetWindowThreadProcessId(h, &pid);
    if (pid != GetCurrentProcessId()) return TRUE;
    char cls[64];
    GetClassNameA(h, cls, sizeof cls);
    if (g_qt ? (cls[0] == 'Q' && cls[1] == 't' && cls[2] == '5')
             : (IsWindowVisible(h) && lstrcmpA(cls, "TkTopLevel") == 0)) { *(bool*)l = true; return FALSE; }
    return TRUE;
}

static DWORD WINAPI Worker(LPVOID) {
    // Our folder, as UTF-8 for Python.
    wchar_t wdir[MAX_PATH];
    GetModuleFileNameW(g_self, wdir, MAX_PATH);
    for (int i = lstrlenW(wdir); i > 0; --i) if (wdir[i] == L'\\') { wdir[i] = 0; break; }
    char dir[MAX_PATH * 3];
    WideCharToMultiByte(CP_UTF8, 0, wdir, -1, dir, sizeof dir, nullptr, nullptr);

    // Only the launcher and its Settings helper (other programs could load this folder's DLLs too).
    wchar_t exe[MAX_PATH];
    GetModuleFileNameW(nullptr, exe, MAX_PATH);
    const char* module;
    if (wcsstr(exe, L"UAW Launcher.exe")) module = "uaw_launcher_access";
    else if (wcsstr(exe, L"UAW Settings Helper.exe")) { module = "uaw_settings_access"; g_qt = true; }
    else return 0;

    // Wait (up to ten minutes) for Python and the launcher's window.
    HMODULE py = nullptr;
    for (int i = 0; i < 2400; ++i) {
        Sleep(250);
        if (!py) py = GetModuleHandleW(L"python38.dll");
        if (!py) continue;
        PyIsInit isInit = (PyIsInit)GetProcAddress(py, "Py_IsInitialized");
        if (!isInit || !isInit()) continue;
        bool gui = false;
        EnumWindows(FindGui, (LPARAM)&gui);
        if (gui) break;
    }
    if (!py) { Log("python38.dll never loaded"); return 0; }
    Sleep(500);
    PyGILEnsure ensure = (PyGILEnsure)GetProcAddress(py, "PyGILState_Ensure");
    PyGILRelease release = (PyGILRelease)GetProcAddress(py, "PyGILState_Release");
    PyRunSimple run = (PyRunSimple)GetProcAddress(py, "PyRun_SimpleString");
    if (!ensure || !release || !run) { Log("python functions missing"); return 0; }
    static char code[MAX_PATH * 3 + 512];
    wsprintfA(code,
        "import sys\n"
        "_uaw_dir = r'%s\\uaw_access'\n"
        "if _uaw_dir not in sys.path: sys.path.insert(0, _uaw_dir)\n"
        "try:\n"
        "    import %s as _uaw_mod\n"
        "    _uaw_mod.start()\n"
        "except Exception:\n"
        "    import traceback, os\n"
        "    p = os.path.join(os.environ.get('LOCALAPPDATA', '.'), 'UAW Access', 'launcher.log')\n"
        "    open(p, 'a', encoding='utf-8').write(traceback.format_exc())\n",
        dir, module);
    int g = ensure();
    int r = run(code);
    release(g);
    Log(r == 0 ? "script started" : "script failed");
    return 0;
}

BOOL WINAPI DllMain(HINSTANCE h, DWORD reason, LPVOID) {
    if (reason == DLL_PROCESS_ATTACH) {
        g_self = h;
        DisableThreadLibraryCalls(h);
        HANDLE t = CreateThread(nullptr, 0, Worker, nullptr, 0, nullptr);
        if (t) CloseHandle(t);
    }
    return TRUE;
}
