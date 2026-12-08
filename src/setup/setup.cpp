// UAW Access Setup: one program that installs (or removes) both parts of UAW Access:
//   the game:          version.dll, nvdaControllerClient.dll and Data\UAWAccess.meg next to UAWEA.exe,
//                      plus one line in Data\MegaFiles.xml (the original kept as MegaFiles.xml.uaw-backup)
//   the UAW Launcher   in _internal and in Important Files\Settings App\_internal: the VCRUNTIME140.dll
//   and its Settings   proxy (the original renamed vcruntime140_uaw.dll), and uaw_access\ (the Python
//   window:            scripts and the 64-bit NVDA client)
// The same steps as install.ps1 and install-launcher.ps1; the files are inside this program (setup.rc).
// Plain Windows dialogs only, so a screen reader reads every step.
//
// Command line (for testing): /S installs without dialogs, /U removes without dialogs, /dir=<the UAW
// Launcher folder>. A log of every step goes to %LOCALAPPDATA%\UAW Access\setup.log.
#ifndef UNICODE
#define UNICODE
#endif
#include <windows.h>
#include <commctrl.h>
#include <shobjidl.h>
#include <tlhelp32.h>
#include <string>
#include <vector>
#include "setup_res.h"

static const wchar_t* kTitle = L"UAW Access Setup";
static const wchar_t* kGameSub = L"\\Game\\Universe At War Earth Assault";
static const char* kMegLine = "<File> Data\\UAWAccess.meg </File>";

static std::wstring g_log;
static int g_errors = 0;

static void Log(const std::wstring& s) { g_log += s + L"\r\n"; }
static void Fail(const std::wstring& s) { Log(L"ERROR: " + s); ++g_errors; }

static bool Exists(const std::wstring& p) { return GetFileAttributesW(p.c_str()) != INVALID_FILE_ATTRIBUTES; }
static bool IsDir(const std::wstring& p) {
    DWORD a = GetFileAttributesW(p.c_str());
    return a != INVALID_FILE_ATTRIBUTES && (a & FILE_ATTRIBUTE_DIRECTORY);
}
static std::wstring Stamp() {
    SYSTEMTIME t;
    GetLocalTime(&t);
    wchar_t b[32];
    wsprintfW(b, L"%04d%02d%02d%02d%02d%02d", t.wYear, t.wMonth, t.wDay, t.wHour, t.wMinute, t.wSecond);
    return b;
}

struct Blob { const BYTE* p = nullptr; DWORD n = 0; };
static Blob Res(int id) {
    Blob b;
    HRSRC r = FindResourceW(nullptr, MAKEINTRESOURCEW(id), RT_RCDATA);
    if (!r) return b;
    HGLOBAL g = LoadResource(nullptr, r);
    if (!g) return b;
    b.p = static_cast<const BYTE*>(LockResource(g));
    b.n = SizeofResource(nullptr, r);
    return b;
}

static bool ReadAll(const std::wstring& path, std::string& out) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_READ, FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                           nullptr, OPEN_EXISTING, 0, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    LARGE_INTEGER size;
    if (!GetFileSizeEx(f, &size) || size.QuadPart > 0x40000000) { CloseHandle(f); return false; }
    out.resize(static_cast<size_t>(size.QuadPart));
    DWORD got = 0;
    bool ok = out.empty() || (ReadFile(f, &out[0], static_cast<DWORD>(out.size()), &got, nullptr) && got == out.size());
    CloseHandle(f);
    return ok;
}

static bool WriteRaw(const std::wstring& path, const void* data, DWORD n) {
    HANDLE f = CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr, CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
    if (f == INVALID_HANDLE_VALUE) return false;
    DWORD w = 0;
    bool ok = n == 0 || (WriteFile(f, data, n, &w, nullptr) && w == n);
    CloseHandle(f);
    return ok;
}

static bool SameAs(const std::wstring& path, const Blob& b) {
    std::string s;
    return ReadAll(path, s) && s.size() == b.n && memcmp(s.data(), b.p, b.n) == 0;
}

// Writes a file from the program and checks it. A file that is in use (a program has it loaded) is
// moved aside first: Windows lets a loaded file be renamed, not overwritten.
static bool Put(const std::wstring& path, int id, const std::wstring& name) {
    Blob b = Res(id);
    if (!b.p) { Fail(name + L": missing from this setup program"); return false; }
    if (SameAs(path, b)) { Log(name + L": already up to date"); return true; }
    if (!WriteRaw(path, b.p, b.n)) {
        std::wstring aside = path + L".uaw-old-" + Stamp();
        if (!Exists(path) || !MoveFileW(path.c_str(), aside.c_str()) || !WriteRaw(path, b.p, b.n)) {
            Fail(name + L": could not write " + path);
            return false;
        }
        Log(name + L": the old one was in use, moved aside");
    }
    if (!SameAs(path, b)) { Fail(name + L": did not copy completely"); return false; }
    Log(name + L": installed");
    return true;
}

static void DeleteMatching(const std::wstring& dir, const std::wstring& pattern) {
    WIN32_FIND_DATAW fd;
    HANDLE h = FindFirstFileW((dir + L"\\" + pattern).c_str(), &fd);
    if (h == INVALID_HANDLE_VALUE) return;
    do {
        if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) DeleteFileW((dir + L"\\" + fd.cFileName).c_str());
    } while (FindNextFileW(h, &fd));
    FindClose(h);
}

// ------------------------------------------------------------------ finding the UAW Launcher

static bool IsLauncherDir(const std::wstring& d) {
    return !d.empty() && Exists(d + kGameSub + L"\\UAWEA.exe");
}

static std::wstring Normalize(std::wstring d) {
    while (!d.empty() && (d.back() == L'\\' || d.back() == L'/' || d.back() == L'"' || d.back() == L' ')) d.pop_back();
    while (!d.empty() && (d.front() == L'"' || d.front() == L' ')) d.erase(0, 1);
    // The game's own folder picked instead: go up to the launcher's.
    if (Exists(d + L"\\UAWEA.exe")) {
        for (int i = 0; i < 2; ++i) {
            size_t s = d.find_last_of(L'\\');
            if (s != std::wstring::npos) d.resize(s);
        }
    }
    return d;
}

static std::wstring FromRegistry(HKEY root, REGSAM view) {
    HKEY key;
    if (RegOpenKeyExW(root, L"Software\\Microsoft\\Windows\\CurrentVersion\\Uninstall", 0, KEY_READ | view, &key) != ERROR_SUCCESS)
        return L"";
    std::wstring found;
    wchar_t name[256];
    for (DWORD i = 0; found.empty(); ++i) {
        DWORD len = 256;
        if (RegEnumKeyExW(key, i, name, &len, nullptr, nullptr, nullptr, nullptr) != ERROR_SUCCESS) break;
        wchar_t display[256] = L"", location[MAX_PATH] = L"";
        DWORD dl = sizeof display, ll = sizeof location;
        if (RegGetValueW(key, name, L"DisplayName", RRF_RT_REG_SZ, nullptr, display, &dl) != ERROR_SUCCESS) continue;
        if (wcsncmp(display, L"UAW Launcher", 12) != 0) continue;
        if (RegGetValueW(key, name, L"InstallLocation", RRF_RT_REG_SZ, nullptr, location, &ll) != ERROR_SUCCESS) continue;
        std::wstring d = Normalize(location);
        if (IsLauncherDir(d)) found = d;
    }
    RegCloseKey(key);
    return found;
}

static std::wstring FindLauncher() {
    std::wstring d = FromRegistry(HKEY_CURRENT_USER, 0);
    if (d.empty()) d = FromRegistry(HKEY_LOCAL_MACHINE, KEY_WOW64_64KEY);
    if (d.empty()) d = FromRegistry(HKEY_LOCAL_MACHINE, KEY_WOW64_32KEY);
    if (d.empty()) {
        wchar_t local[MAX_PATH];
        if (GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH)) {
            std::wstring guess = std::wstring(local) + L"\\Programs\\UAW Launcher";
            if (IsLauncherDir(guess)) d = guess;
        }
    }
    return d;
}

static std::wstring PickFolder(HWND owner) {
    std::wstring result;
    IFileOpenDialog* dlg = nullptr;
    if (FAILED(CoCreateInstance(CLSID_FileOpenDialog, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&dlg)))) return result;
    DWORD opts = 0;
    dlg->GetOptions(&opts);
    dlg->SetOptions(opts | FOS_PICKFOLDERS | FOS_FORCEFILESYSTEM);
    dlg->SetTitle(L"Choose the UAW Launcher folder (the one with UAW Launcher.exe in it)");
    if (SUCCEEDED(dlg->Show(owner))) {
        IShellItem* item = nullptr;
        if (SUCCEEDED(dlg->GetResult(&item))) {
            PWSTR p = nullptr;
            if (SUCCEEDED(item->GetDisplayName(SIGDN_FILESYSPATH, &p))) { result = p; CoTaskMemFree(p); }
            item->Release();
        }
    }
    dlg->Release();
    return result;
}

static bool GameRunning() {
    HANDLE snap = CreateToolhelp32Snapshot(TH32CS_SNAPPROCESS, 0);
    if (snap == INVALID_HANDLE_VALUE) return false;
    PROCESSENTRY32W pe{sizeof pe};
    bool found = false;
    for (BOOL ok = Process32FirstW(snap, &pe); ok && !found; ok = Process32NextW(snap, &pe))
        if (_wcsicmp(pe.szExeFile, L"UAWEA.exe") == 0) found = true;
    CloseHandle(snap);
    return found;
}

// ------------------------------------------------------------------ the game

static void InstallGame(const std::wstring& launcher) {
    std::wstring game = launcher + kGameSub;
    Log(L"Game folder: " + game);
    Put(game + L"\\version.dll", IDR_VERSION_DLL, L"version.dll");
    Put(game + L"\\nvdaControllerClient.dll", IDR_NVDA32, L"nvdaControllerClient.dll");
    Put(game + L"\\Data\\UAWAccess.meg", IDR_MEG, L"Data\\UAWAccess.meg");

    std::wstring mf = game + L"\\Data\\MegaFiles.xml";
    std::string text;
    if (!ReadAll(mf, text)) { Fail(L"could not read Data\\MegaFiles.xml"); return; }
    if (text.find("Data\\UAWAccess.meg") != std::string::npos) { Log(L"Data\\MegaFiles.xml already lists UAWAccess.meg"); return; }
    std::wstring backup = mf + L".uaw-backup";
    if (!Exists(backup)) CopyFileW(mf.c_str(), backup.c_str(), TRUE);
    // Last in the list, so its scripts replace the game's own.
    size_t at = text.rfind("</Mega_Files>");
    if (at == std::string::npos) { Fail(L"Data\\MegaFiles.xml has no </Mega_Files>"); return; }
    text.insert(at, std::string(kMegLine) + "\r\n");
    if (!WriteRaw(mf, text.data(), static_cast<DWORD>(text.size()))) { Fail(L"could not write Data\\MegaFiles.xml"); return; }
    Log(L"Added Data\\UAWAccess.meg to Data\\MegaFiles.xml");
}

static void UninstallGame(const std::wstring& launcher) {
    std::wstring game = launcher + kGameSub;
    const wchar_t* files[] = {L"version.dll", L"nvdaControllerClient.dll", L"Data\\UAWAccess.meg"};
    for (auto f : files) {
        std::wstring p = game + L"\\" + f;
        if (!Exists(p)) continue;
        if (DeleteFileW(p.c_str())) Log(std::wstring(L"Removed ") + f);
        else Fail(std::wstring(L"could not remove ") + f);
    }
    std::wstring mf = game + L"\\Data\\MegaFiles.xml";
    std::string text;
    if (!ReadAll(mf, text)) return;
    size_t at = text.find(kMegLine);
    if (at == std::string::npos) return;
    size_t end = at + strlen(kMegLine);
    if (text.compare(end, 2, "\r\n") == 0) end += 2;
    else if (text.compare(end, 1, "\n") == 0) end += 1;
    text.erase(at, end - at);
    if (WriteRaw(mf, text.data(), static_cast<DWORD>(text.size()))) Log(L"Removed the UAW Access line from Data\\MegaFiles.xml");
    else Fail(L"could not write Data\\MegaFiles.xml");
}

// ------------------------------------------------------------------ the launcher and its Settings window

struct Target { const wchar_t* name; const wchar_t* sub; };
static const Target kTargets[] = {
    {L"UAW Launcher", L"\\_internal"},
    {L"Settings window", L"\\Important Files\\Settings App\\_internal"},
};

static bool IsProxy(const std::wstring& path) {
    std::string s;
    // Only the proxy names the renamed original (it forwards every function to it).
    return ReadAll(path, s) && s.find("vcruntime140_uaw") != std::string::npos;
}

static void InstallLauncher(const std::wstring& launcher) {
    for (auto& t : kTargets) {
        std::wstring in = launcher + t.sub;
        std::wstring name = t.name;
        if (!IsDir(in)) { Log(name + L": skipped, " + in + L" not found"); continue; }
        std::wstring proxy = in + L"\\VCRUNTIME140.dll", real = in + L"\\vcruntime140_uaw.dll";
        if (!Exists(real)) {
            if (!Exists(proxy)) { Fail(name + L": VCRUNTIME140.dll is missing"); continue; }
            if (IsProxy(proxy)) { Fail(name + L": VCRUNTIME140.dll is UAW Access's but the original is missing"); continue; }
            if (!MoveFileW(proxy.c_str(), real.c_str())) { Fail(name + L": could not rename VCRUNTIME140.dll"); continue; }
            Log(name + L": kept the original as vcruntime140_uaw.dll");
        }
        Put(proxy, IDR_PROXY, name + L" VCRUNTIME140.dll");
        std::wstring dir = in + L"\\uaw_access";
        CreateDirectoryW(dir.c_str(), nullptr);
        Put(dir + L"\\uaw_launcher_access.py", IDR_PY_LAUNCHER, name + L" uaw_launcher_access.py");
        Put(dir + L"\\uaw_settings_access.py", IDR_PY_SETTINGS, name + L" uaw_settings_access.py");
        Put(dir + L"\\nvdaControllerClient.dll", IDR_NVDA64, name + L" nvdaControllerClient.dll");
        DeleteMatching(in, L"VCRUNTIME140.uaw-old-*");  // older proxies no longer in use
    }
}

static void UninstallLauncher(const std::wstring& launcher) {
    for (auto& t : kTargets) {
        std::wstring in = launcher + t.sub;
        std::wstring name = t.name;
        std::wstring proxy = in + L"\\VCRUNTIME140.dll", real = in + L"\\vcruntime140_uaw.dll";
        if (!Exists(real)) continue;
        if (Exists(proxy) && !MoveFileW(proxy.c_str(), (in + L"\\VCRUNTIME140.uaw-old-" + Stamp()).c_str())) {
            Fail(name + L": could not move VCRUNTIME140.dll aside");
            continue;
        }
        if (!MoveFileW(real.c_str(), proxy.c_str())) { Fail(name + L": could not put the original VCRUNTIME140.dll back"); continue; }
        Log(name + L": put the original VCRUNTIME140.dll back");
        std::wstring dir = in + L"\\uaw_access";
        DeleteMatching(dir + L"\\__pycache__", L"*");
        RemoveDirectoryW((dir + L"\\__pycache__").c_str());
        DeleteMatching(dir, L"*");  // the NVDA client stays if the program is open and has it loaded
        RemoveDirectoryW(dir.c_str());
        DeleteMatching(in, L"VCRUNTIME140.uaw-old-*");  // the one in use stays until next time
    }
}

static bool Installed(const std::wstring& launcher) {
    return Exists(launcher + kGameSub + L"\\Data\\UAWAccess.meg") || Exists(launcher + L"\\_internal\\vcruntime140_uaw.dll");
}

// ------------------------------------------------------------------ running it

static void SaveLog() {
    wchar_t local[MAX_PATH];
    if (!GetEnvironmentVariableW(L"LOCALAPPDATA", local, MAX_PATH)) return;
    std::wstring dir = std::wstring(local) + L"\\UAW Access";
    CreateDirectoryW(dir.c_str(), nullptr);
    std::wstring path = dir + L"\\setup.log";
    int n = WideCharToMultiByte(CP_UTF8, 0, g_log.c_str(), static_cast<int>(g_log.size()), nullptr, 0, nullptr, nullptr);
    std::string s(n, '\0');
    WideCharToMultiByte(CP_UTF8, 0, g_log.c_str(), static_cast<int>(g_log.size()), &s[0], n, nullptr, nullptr);
    WriteRaw(path, s.data(), static_cast<DWORD>(s.size()));
}

static void Run(bool uninstall, const std::wstring& launcher) {
    g_log.clear();
    g_errors = 0;
    Log(std::wstring(uninstall ? L"Uninstall" : L"Install") + L", " + Stamp());
    Log(L"UAW Launcher folder: " + launcher);
    if (uninstall) { UninstallGame(launcher); UninstallLauncher(launcher); }
    else { InstallGame(launcher); InstallLauncher(launcher); }
    Log(g_errors ? L"Finished with errors" : L"Done");
    SaveLog();
}

enum { kInstall = 101, kUninstall = 102, kOther = 103 };

static int Ask(const std::wstring& launcher, bool installed) {
    std::wstring content = L"UAW Access makes Universe at War: Earth Assault and the UAW Launcher talk through NVDA.\n\n"
                           L"UAW Launcher folder: " + launcher + L"\n\n";
    content += installed ? L"UAW Access is installed there now. Install puts this version in."
                         : L"Install adds UAW Access to the game and to the UAW Launcher.";
    TASKDIALOG_BUTTON buttons[3];
    int n = 0;
    buttons[n++] = {kInstall, installed ? L"Install this version" : L"Install"};
    if (installed) buttons[n++] = {kUninstall, L"Uninstall"};
    buttons[n++] = {kOther, L"Choose another folder"};
    TASKDIALOGCONFIG c{sizeof c};
    c.dwFlags = TDF_ALLOW_DIALOG_CANCELLATION;
    c.dwCommonButtons = TDCBF_CANCEL_BUTTON;
    c.pszWindowTitle = kTitle;
    c.pszMainInstruction = installed ? L"UAW Access is installed" : L"Install UAW Access";
    c.pszContent = content.c_str();
    c.cButtons = n;
    c.pButtons = buttons;
    c.nDefaultButton = kInstall;
    int pressed = IDCANCEL;
    if (FAILED(TaskDialogIndirect(&c, &pressed, nullptr, nullptr))) {
        // No task dialog: Yes installs, No cancels.
        pressed = MessageBoxW(nullptr, (content + L"\n\nInstall now?").c_str(), kTitle, MB_YESNO | MB_ICONQUESTION) == IDYES ? kInstall : IDCANCEL;
    }
    return pressed;
}

int WINAPI wWinMain(HINSTANCE, HINSTANCE, PWSTR, int) {
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);
    bool silentInstall = false, silentUninstall = false, noGameCheck = false;
    std::wstring dir;
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    for (int i = 1; argv && i < argc; ++i) {
        if (_wcsicmp(argv[i], L"/S") == 0) silentInstall = true;
        else if (_wcsicmp(argv[i], L"/U") == 0) silentUninstall = true;
        else if (_wcsnicmp(argv[i], L"/dir=", 5) == 0) dir = Normalize(argv[i] + 5);
        else if (_wcsicmp(argv[i], L"/nogamecheck") == 0) noGameCheck = true;  // tests on a copy of the folders
    }
    if (argv) LocalFree(argv);

    if (silentInstall || silentUninstall) {
        if (dir.empty()) dir = FindLauncher();
        if (!IsLauncherDir(dir)) { Log(L"ERROR: UAW Launcher not found"); SaveLog(); return 2; }
        if (!noGameCheck && GameRunning()) { Log(L"ERROR: Universe at War is running"); SaveLog(); return 3; }
        Run(silentUninstall, dir);
        return g_errors ? 1 : 0;
    }

    if (dir.empty()) dir = FindLauncher();
    for (;;) {
        if (!IsLauncherDir(dir)) {
            std::wstring msg = dir.empty()
                ? L"The UAW Launcher was not found. Install the UAW Launcher first, or choose its folder now."
                : L"That folder is not the UAW Launcher's (it has no Game\\Universe At War Earth Assault\\UAWEA.exe). Choose the UAW Launcher folder.";
            if (MessageBoxW(nullptr, msg.c_str(), kTitle, MB_OKCANCEL | MB_ICONWARNING) != IDOK) return 1;
            std::wstring picked = PickFolder(nullptr);
            if (picked.empty()) return 1;
            dir = Normalize(picked);
            continue;
        }
        bool installed = Installed(dir);
        int choice = Ask(dir, installed);
        if (choice == kOther) {
            std::wstring picked = PickFolder(nullptr);
            if (!picked.empty()) dir = Normalize(picked);
            continue;
        }
        if (choice != kInstall && choice != kUninstall) return 1;
        bool uninstall = choice == kUninstall;
        while (GameRunning()) {
            if (MessageBoxW(nullptr, L"Universe at War is running. Close the game, then press Retry.", kTitle,
                            MB_RETRYCANCEL | MB_ICONWARNING) != IDRETRY) return 1;
        }
        Run(uninstall, dir);
        std::wstring msg;
        if (g_errors) {
            msg = L"Something went wrong. What happened:\n\n" + g_log;
        } else if (uninstall) {
            msg = L"UAW Access is uninstalled. If the UAW Launcher or its Settings window is open, close it and open it again.";
        } else {
            msg = L"UAW Access is installed. Start the game from the UAW Launcher as usual. If the UAW Launcher or its "
                  L"Settings window is open now, close it and open it again to hear it.";
        }
        MessageBoxW(nullptr, msg.c_str(), kTitle, MB_OK | (g_errors ? MB_ICONERROR : MB_ICONINFORMATION));
        return g_errors ? 1 : 0;
    }
}
