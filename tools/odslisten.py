"""Capture OutputDebugString text from all processes (like DebugView) for N seconds."""
import ctypes
import ctypes.wintypes as wt
import sys
import time

k32 = ctypes.WinDLL('kernel32', use_last_error=True)
k32.CreateEventW.restype = wt.HANDLE
k32.CreateFileMappingW.restype = wt.HANDLE
k32.MapViewOfFile.restype = ctypes.c_void_p
k32.MapViewOfFile.argtypes = [wt.HANDLE, wt.DWORD, wt.DWORD, wt.DWORD, ctypes.c_size_t]

seconds = float(sys.argv[1]) if len(sys.argv) > 1 else 20
out = open(sys.argv[2], 'w', encoding='utf-8') if len(sys.argv) > 2 else sys.stdout

buf_ready = k32.CreateEventW(None, False, False, 'DBWIN_BUFFER_READY')
data_ready = k32.CreateEventW(None, False, False, 'DBWIN_DATA_READY')
mapping = k32.CreateFileMappingW(wt.HANDLE(-1), None, 4, 0, 4096, 'DBWIN_BUFFER')
view = k32.MapViewOfFile(mapping, 4, 0, 0, 4096)
end = time.time() + seconds
k32.SetEvent(buf_ready)
while time.time() < end:
    if k32.WaitForSingleObject(data_ready, 200) == 0:
        pid = ctypes.c_uint32.from_address(view).value
        text = ctypes.string_at(view + 4).decode('latin1', 'replace')
        out.write(f'{pid}: {text.rstrip()}\n')
        out.flush()
        k32.SetEvent(buf_ready)
