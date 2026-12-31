;
; win.inc - what the interface uses of Windows: numbers and functions
;
%ifndef WIN_INC
%define WIN_INC 1

WM_DESTROY          equ 0x02
WM_SIZE             equ 0x05
WM_ACTIVATE         equ 0x06
WM_PAINT            equ 0x0f
WM_CLOSE            equ 0x10
WM_ERASEBKGND       equ 0x14
WM_SETTINGCHANGE    equ 0x1a
WM_SETCURSOR        equ 0x20
WM_GETMINMAXINFO    equ 0x24
WM_NCCREATE         equ 0x81
WM_NCDESTROY        equ 0x82
WM_NCCALCSIZE       equ 0x83
WM_NCHITTEST        equ 0x84
WM_NCMOUSEMOVE      equ 0xa0
WM_NCLBUTTONDOWN    equ 0xa1
WM_NCLBUTTONUP      equ 0xa2
WM_NCLBUTTONDBLCLK  equ 0xa3
WM_KEYDOWN          equ 0x100
WM_CHAR             equ 0x102
WM_SYSKEYDOWN       equ 0x104
WM_SYSCOMMAND       equ 0x112
WM_TIMER            equ 0x113
WM_MOUSEMOVE        equ 0x200
WM_LBUTTONDOWN      equ 0x201
WM_LBUTTONUP        equ 0x202
WM_LBUTTONDBLCLK    equ 0x203
WM_RBUTTONUP        equ 0x205
WM_MOUSEWHEEL       equ 0x20a
WM_CAPTURECHANGED   equ 0x215
WM_MOVING           equ 0x216
WM_ENTERSIZEMOVE    equ 0x231
WM_EXITSIZEMOVE     equ 0x232
WM_DROPFILES        equ 0x233
WM_NCMOUSELEAVE     equ 0x2a2
WM_MOUSELEAVE       equ 0x2a3
WM_SETICON          equ 0x80
WM_DPICHANGED       equ 0x2e0
WM_DWMCOLORIZATIONCOLORCHANGED equ 0x320
WM_APP              equ 0x8000

WS_POPUP            equ 0x80000000
WS_CHILD            equ 0x40000000
WS_VISIBLE          equ 0x10000000
WS_CLIPCHILDREN     equ 0x02000000
WS_CAPTION          equ 0x00c00000
WS_SYSMENU          equ 0x00080000
WS_OVERLAPPEDWINDOW equ 0x00cf0000
WS_EX_TOPMOST       equ 0x00000008
WS_EX_ACCEPTFILES   equ 0x00000010
WS_EX_TRANSPARENT   equ 0x00000020
WS_EX_TOOLWINDOW    equ 0x00000080
WS_EX_APPWINDOW     equ 0x00040000
WS_EX_LAYERED       equ 0x00080000
WS_EX_NOACTIVATE    equ 0x08000000
CS_DBLCLKS          equ 8
GWLP_USERDATA       equ -21

HTCLIENT            equ 1
HTCAPTION           equ 2
HTMAXBUTTON         equ 9
HTTOP               equ 12
TME_LEAVE           equ 2
TME_NONCLIENT       equ 0x10
SIZE_MINIMIZED      equ 1
SIZE_MAXIMIZED      equ 2
SW_HIDE             equ 0
SW_SHOWMAXIMIZED    equ 3
SW_SHOWNOACTIVATE   equ 4
SW_MINIMIZE         equ 6
SW_RESTORE          equ 9
SWP_NOSIZE          equ 1
SWP_NOMOVE          equ 2
SWP_NOZORDER        equ 4
SWP_NOACTIVATE      equ 0x10
SWP_FRAMECHANGED    equ 0x20
SWP_SHOWWINDOW      equ 0x40
SM_CXICON           equ 11
SM_CYSIZEFRAME      equ 33
SM_CXSMICON         equ 49
SM_CXPADDEDBORDER   equ 92
VK_BACK             equ 0x08
VK_TAB              equ 0x09
VK_RETURN           equ 0x0d
VK_SHIFT            equ 0x10
VK_CONTROL          equ 0x11
VK_MENU             equ 0x12
VK_ESCAPE           equ 0x1b
VK_SPACE            equ 0x20
VK_END              equ 0x23
VK_HOME             equ 0x24
VK_LEFT             equ 0x25
VK_UP               equ 0x26
VK_RIGHT            equ 0x27
VK_DOWN             equ 0x28
VK_INSERT           equ 0x2d
VK_DELETE           equ 0x2e
HKEY_CURRENT_USER   equ 0xffffffff80000001

extern GetModuleHandleW, LoadCursorW, LoadIconW, RegisterClassExW, CreateWindowExW, DestroyWindow, DefWindowProcW
extern GetWindowLongPtrW, SetWindowLongPtrW, ShowWindow, IsWindowVisible, IsIconic, IsZoomed, SetForegroundWindow, SetActiveWindow
extern InvalidateRect, ValidateRect, ScreenToClient, ClientToScreen, TrackMouseEvent, SetCapture, ReleaseCapture, SetCursor
extern GetFocus, SetFocus, GetKeyState, GetDpiForWindow, GetSystemMetricsForDpi, SetWindowPos, PostMessageW, SendMessageW, GetMessageW
extern TranslateMessage, DispatchMessageW, PostQuitMessage, SetTimer, KillTimer, GetWindowRect, GetClientRect, MessageBoxW
extern SetProcessDpiAwarenessContext, MonitorFromRect, MonitorFromWindow, GetMonitorInfoW, EnableWindow, GetCursorPos
extern OpenClipboard, CloseClipboard, EmptyClipboard, SetClipboardData, GetClipboardData, SetWindowTextW
extern SetLayeredWindowAttributes
extern DwmSetWindowAttribute
extern RegGetValueW
extern GetEnvironmentVariableA, LoadLibraryA, GetProcAddress, GetCommandLineW, ExitProcess, GetLastError, GetTickCount64
extern CreateFileW, ReadFile, WriteFile, CloseHandle, GetFileSizeEx, CreateDirectoryW, FindFirstFileW, FindNextFileW, FindClose
extern MoveFileExW, DeleteFileW, GetFileAttributesW, GetFileAttributesExW, GetCompressedFileSizeW, MultiByteToWideChar, WideCharToMultiByte
extern GetModuleFileNameW, CreateProcessW, GetExitCodeProcess, WaitForSingleObject, TerminateProcess, GetFullPathNameW
extern GlobalAlloc, GlobalLock, GlobalUnlock, GetLocalTime, FileTimeToSystemTime, SystemTimeToTzSpecificLocalTime

%endif
