#define WIN32_LEAN_AND_MEAN
#include <winsock2.h>
#include <windows.h>
#include <powrprof.h>
#include <iphlpapi.h>
#include <cstdint>
#include <atomic>
#include <thread>
#include <future>
#include <vector>
#include <string>

// ProcessorInformation 的 Win32 固定 ABI；Windows SDK 的用户态头文件保留信息级别枚举。
struct ProcessorPowerInformation {
    ULONG Number, MaxMhz, CurrentMhz, MhzLimit, MaxIdleState, CurrentIdleState;
};
static_assert(sizeof(ProcessorPowerInformation) == 24);

using Callback = int32_t (*)(const void *, uint32_t, int32_t, int32_t, uint32_t);
struct DesktopEvents {
    HWND main = nullptr;
    HWND events = nullptr;
    const void *context = nullptr;
    Callback callback = nullptr;
    std::atomic<bool> capture{false};
    std::thread thread;
    HPOWERNOTIFY power = nullptr;
    std::atomic<uint8_t> buttons{0};
    std::string network;
    bool networkSeeded = false;
    DWORD lastNetwork = 0;
    int lastSaver = -1;
    int lastComputePressure = -1;
    bool absoluteSeeded = false;
    LONG absoluteX = 0, absoluteY = 0;
};

static std::string networkIdentity() {
    ULONG bytes = 16384;
    std::vector<unsigned char> buffer(bytes);
    auto adapters = reinterpret_cast<IP_ADAPTER_ADDRESSES *>(buffer.data());
    ULONG result = GetAdaptersAddresses(AF_UNSPEC, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, adapters, &bytes);
    if (result == ERROR_BUFFER_OVERFLOW) { buffer.resize(bytes); adapters = reinterpret_cast<IP_ADAPTER_ADDRESSES *>(buffer.data()); result = GetAdaptersAddresses(AF_UNSPEC, GAA_FLAG_SKIP_ANYCAST | GAA_FLAG_SKIP_MULTICAST | GAA_FLAG_SKIP_DNS_SERVER, nullptr, adapters, &bytes); }
    if (result != NO_ERROR) return {};
    std::string identity;
    for (auto adapter = adapters; adapter; adapter = adapter->Next) {
        if (adapter->OperStatus != IfOperStatusUp || adapter->IfType == IF_TYPE_SOFTWARE_LOOPBACK) continue;
        identity += adapter->AdapterName;
        identity += std::to_string(adapter->Ipv4Metric) + ":" + std::to_string(adapter->Ipv6Metric);
        for (auto address = adapter->FirstUnicastAddress; address; address = address->Next) {
            identity.append(reinterpret_cast<const char *>(address->Address.lpSockaddr), address->Address.iSockaddrLength);
        }
    }
    return identity;
}

static LRESULT CALLBACK windowProc(HWND window, UINT message, WPARAM wparam, LPARAM lparam) {
    auto host = reinterpret_cast<DesktopEvents *>(GetWindowLongPtrW(window, GWLP_USERDATA));
    if (message == WM_NCCREATE) {
        host = reinterpret_cast<DesktopEvents *>(reinterpret_cast<CREATESTRUCTW *>(lparam)->lpCreateParams);
        SetWindowLongPtrW(window, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(host));
    }
    if (!host) return DefWindowProcW(window, message, wparam, lparam);
    if (message == WM_HOTKEY) { host->callback(host->context, 1, 0, 0, 0); return 0; }
    if (message == WM_POWERBROADCAST) {
        if (wparam == PBT_APMSUSPEND) host->callback(host->context, 2, 0, 0, 0);
        if (wparam == PBT_APMRESUMEAUTOMATIC || wparam == PBT_APMRESUMESUSPEND) host->callback(host->context, 3, 0, 0, 0);
        if (wparam == PBT_POWERSETTINGCHANGE) {
            auto setting = reinterpret_cast<POWERBROADCAST_SETTING *>(lparam);
            if (setting->PowerSetting == GUID_POWER_SAVING_STATUS && setting->DataLength == sizeof(DWORD)) {
                host->callback(host->context, 6, *reinterpret_cast<DWORD *>(setting->Data) != 0, 0, 0);
            }
        }
        return TRUE;
    }
    if (message == WM_INPUT && GetForegroundWindow() == host->main) {
        UINT size = 0;
        GetRawInputData(reinterpret_cast<HRAWINPUT>(lparam), RID_INPUT, nullptr, &size, sizeof(RAWINPUTHEADER));
        std::vector<unsigned char> buffer(size);
        if (GetRawInputData(reinterpret_cast<HRAWINPUT>(lparam), RID_INPUT, buffer.data(), &size, sizeof(RAWINPUTHEADER)) == size) {
            auto raw = reinterpret_cast<RAWINPUT *>(buffer.data());
            if (raw->header.dwType == RIM_TYPEKEYBOARD) {
                auto key = raw->data.keyboard;
                if (key.VKey < 255) host->callback(host->context, (key.Flags & RI_KEY_BREAK) ? 11 : 10, key.VKey, ((GetAsyncKeyState(VK_CONTROL) | GetAsyncKeyState(VK_MENU) | GetAsyncKeyState(VK_LWIN) | GetAsyncKeyState(VK_RWIN)) & 0x8000) != 0, 0);
            } else if (raw->header.dwType == RIM_TYPEMOUSE) {
                auto mouse = raw->data.mouse;
                USHORT flags = mouse.usButtonFlags;
                for (int button = 0; button < 5; ++button) {
                    if (flags & (1 << (button * 2))) host->buttons.fetch_or(1 << button);
                    if (flags & (2 << (button * 2))) host->buttons.fetch_and(~(1 << button));
                }
                LONG dx = mouse.lLastX, dy = mouse.lLastY;
                if (mouse.usFlags & MOUSE_MOVE_ABSOLUTE) {
                    LONG x = MulDiv(mouse.lLastX, GetSystemMetrics(SM_CXVIRTUALSCREEN), 65535);
                    LONG y = MulDiv(mouse.lLastY, GetSystemMetrics(SM_CYVIRTUALSCREEN), 65535);
                    dx = host->absoluteSeeded ? x - host->absoluteX : 0;
                    dy = host->absoluteSeeded ? y - host->absoluteY : 0;
                    host->absoluteX = x; host->absoluteY = y; host->absoluteSeeded = true;
                }
                host->callback(host->context, 12, dx, dy, host->buttons);
                if (flags & RI_MOUSE_WHEEL) host->callback(host->context, 13, 0, -static_cast<SHORT>(mouse.usButtonData), host->buttons);
                if (flags & RI_MOUSE_HWHEEL) host->callback(host->context, 13, static_cast<SHORT>(mouse.usButtonData), 0, host->buttons);
            }
        }
    }
    if (message == WM_TIMER) {
        host->callback(host->context, 20, 0, 0, 0);
        DWORD now = GetTickCount();
        if (now - host->lastNetwork >= 1000) {
            host->lastNetwork = now;
            auto identity = networkIdentity();
            if (host->networkSeeded && identity != host->network) host->callback(host->context, 4, 0, 0, 0);
            host->network = identity; host->networkSeeded = true;
            // 采用系统频率上限判断功耗/温控压力，空闲时的瞬时频率保持独立。
            DWORD count = GetActiveProcessorCount(ALL_PROCESSOR_GROUPS);
            std::vector<ProcessorPowerInformation> processors(count <= 4096 ? count : 0);
            if (!processors.empty() && CallNtPowerInformation(ProcessorInformation, nullptr, 0, processors.data(), static_cast<ULONG>(processors.size() * sizeof(ProcessorPowerInformation))) == 0) {
                int pressure = 0;
                for (const auto &processor : processors) {
                    if (processor.MaxMhz > 0 && processor.MhzLimit > 0 && processor.MhzLimit < processor.MaxMhz * 3 / 4) pressure = 2;
                }
                if (pressure != host->lastComputePressure) host->callback(host->context, 5, pressure, 0, 0);
                host->lastComputePressure = pressure;
            }
            SYSTEM_POWER_STATUS power{};
            if (GetSystemPowerStatus(&power)) {
                int saver = power.SystemStatusFlag != 0;
                if (saver != host->lastSaver) host->callback(host->context, 6, saver, 0, 0);
                host->lastSaver = saver;
            }
        }
        return 0;
    }
    if (message == WM_CLOSE) { DestroyWindow(window); return 0; }
    if (message == WM_DESTROY) { PostQuitMessage(0); return 0; }
    return DefWindowProcW(window, message, wparam, lparam);
}

extern "C" void *xbx_desktop_start(void *main, const void *context, Callback callback) {
    auto host = new DesktopEvents;
    host->main = reinterpret_cast<HWND>(main); host->context = context; host->callback = callback;
    std::promise<bool> started;
    auto ready = started.get_future();
    host->thread = std::thread([host, &started]() {
        WNDCLASSW type{};
        type.lpfnWndProc = windowProc; type.hInstance = GetModuleHandleW(nullptr); type.lpszClassName = L"XbxStreamingDesktopEvents";
        RegisterClassW(&type);
        host->events = CreateWindowExW(0, type.lpszClassName, L"", WS_OVERLAPPED, 0, 0, 0, 0, nullptr, nullptr, type.hInstance, host);
        if (!host->events || !RegisterHotKey(host->events, 1, MOD_CONTROL | MOD_SHIFT | MOD_NOREPEAT, 'M')) {
            if (host->events) DestroyWindow(host->events);
            started.set_value(false); return;
        }
        RAWINPUTDEVICE devices[] = {{1, 2, RIDEV_INPUTSINK, host->events}, {1, 6, RIDEV_INPUTSINK, host->events}};
        if (!RegisterRawInputDevices(devices, 2, sizeof(RAWINPUTDEVICE))) {
            UnregisterHotKey(host->events, 1); DestroyWindow(host->events); started.set_value(false); return;
        }
        host->power = RegisterPowerSettingNotification(host->events, &GUID_POWER_SAVING_STATUS, DEVICE_NOTIFY_WINDOW_HANDLE);
        SetTimer(host->events, 1, 1000, nullptr);
        started.set_value(true);
        MSG message;
        while (GetMessageW(&message, nullptr, 0, 0) > 0) { TranslateMessage(&message); DispatchMessageW(&message); }
        KillTimer(host->events, 1);
        UnregisterHotKey(host->events, 1);
        if (host->power) UnregisterPowerSettingNotification(host->power);
        RAWINPUTDEVICE remove[] = {{1, 2, RIDEV_REMOVE, nullptr}, {1, 6, RIDEV_REMOVE, nullptr}};
        RegisterRawInputDevices(remove, 2, sizeof(RAWINPUTDEVICE));
    });
    if (!ready.get()) { host->thread.join(); delete host; return nullptr; }
    return host;
}
extern "C" void xbx_desktop_active(void *token, int32_t active) {
    auto host = static_cast<DesktopEvents *>(token);
    SetTimer(host->events, 1, active ? 8 : 1000, nullptr);
}
extern "C" void xbx_desktop_capture(void *token, int32_t capture) {
    auto host = static_cast<DesktopEvents *>(token);
    host->capture = capture != 0;
    if (capture) {
        RECT rect; GetClientRect(host->main, &rect);
        MapWindowPoints(host->main, nullptr, reinterpret_cast<POINT *>(&rect), 2);
        ClipCursor(&rect);
    } else { ClipCursor(nullptr); host->buttons = 0; host->absoluteSeeded = false; }
}
extern "C" void xbx_desktop_stop(void *token) {
    auto host = static_cast<DesktopEvents *>(token);
    xbx_desktop_capture(token, 0);
    PostMessageW(host->events, WM_CLOSE, 0, 0);
    host->thread.join(); delete host;
}
