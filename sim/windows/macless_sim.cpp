// Macless Native iOS Simulator Window for Windows (Win32 + Direct2D + DirectWrite + WIC)
// Connects directly via TCP to:
//   - On-device MaclessRelay (127.0.0.1:27045, fast strided Turbo JPEG frames)
//     or fallback raw ikernel panel link (127.0.0.1:27042, IDFB RGBA8888)
//   - Dedicated zero-latency IDNP=1 input socket to ikernel (127.0.0.1:27042)
// Zero browser, zero WebView, zero HTTP server, zero external runtime dependencies.

#ifndef UNICODE
#define UNICODE
#endif
#ifndef _UNICODE
#define _UNICODE
#endif
#define WIN32_LEAN_AND_MEAN
#define NOMINMAX

#include <winsock2.h>
#include <ws2tcpip.h>
#include <windows.h>
#include <windowsx.h>
#include <dwmapi.h>
#include <d2d1.h>
#include <dwrite.h>
#include <wincodec.h>
#include <shellapi.h>
#include <shlobj.h>

#include <algorithm>
#include <atomic>
#include <cmath>
#include <cstdint>
#include <cstdio>
#include <cstring>
#include <mutex>
#include <string>
#include <thread>
#include <vector>

#pragma comment(lib, "user32.lib")
#pragma comment(lib, "gdi32.lib")
#pragma comment(lib, "d2d1.lib")
#pragma comment(lib, "dwrite.lib")
#pragma comment(lib, "windowscodecs.lib")
#pragma comment(lib, "dwmapi.lib")
#pragma comment(lib, "ws2_32.lib")
#pragma comment(lib, "ole32.lib")
#pragma comment(lib, "shell32.lib")

namespace {

// Wire protocol magic constants (little-endian)
constexpr uint32_t kMagicIdfb = 0x42464449; // 'IDFB'
constexpr uint32_t kMagicIdpw = 0x57504449; // 'IDPW'
constexpr uint32_t kMagicIdsr = 0x52534449; // 'IDSR'
constexpr uint32_t kMagicIdtc = 0x43544449; // 'IDTC'
constexpr uint32_t kMagicIdky = 0x594B4449; // 'IDKY'
constexpr uint32_t kMagicIdnp = 0x504E4449; // 'IDNP'

constexpr uint32_t kMagicMjpg = 0x47504A4D; // 'MJPG'
constexpr uint32_t kMagicMpwr = 0x5257504D; // 'MPWR'
constexpr uint32_t kMagicMcfg = 0x4746434D; // 'MCFG'

constexpr uint32_t kPageKeyboard = 0x07;
constexpr uint32_t kPageConsumer = 0x0C;
constexpr uint32_t kUsagePower = 0x30;
constexpr uint32_t kUsageVolUp = 0xE9;
constexpr uint32_t kUsageVolDown = 0xEA;

constexpr UINT WM_USER_FRAME = WM_USER + 1;
constexpr UINT WM_USER_STATUS = WM_USER + 2;
constexpr UINT_PTR kTimerFps = 1;
constexpr UINT_PTR kTimerAnim = 2;

// Context menu IDs
constexpr UINT kCmdHome = 1001;
constexpr UINT kCmdSwitcher = 1002;
constexpr UINT kCmdCC = 1003;
constexpr UINT kCmdPower = 1004;
constexpr UINT kCmdVolUp = 1005;
constexpr UINT kCmdVolDown = 1006;
constexpr UINT kCmdShot = 1007;
constexpr UINT kCmdQualityFast = 1008;
constexpr UINT kCmdQualityHd = 1009;
constexpr UINT kCmdQualityFull = 1010;
constexpr UINT kCmdTopmost = 1011;

enum class HitId {
    None,
    Screen,
    BtnHome,
    BtnSwitcher,
    BtnCC,
    BtnShot,
    BtnScale,
    BtnPin,
    HwAction,
    HwVolUp,
    HwVolDown,
    HwPower,
};

struct LayoutMetrics {
    D2D1_RECT_F toolbar{};
    D2D1_RECT_F chassis{};
    D2D1_RECT_F bezel{};
    D2D1_RECT_F screen{};
    D2D1_RECT_F btnHome{};
    D2D1_RECT_F btnSwitcher{};
    D2D1_RECT_F btnCC{};
    D2D1_RECT_F btnShot{};
    D2D1_RECT_F btnScale{};
    D2D1_RECT_F btnPin{};
    D2D1_RECT_F hwAction{};
    D2D1_RECT_F hwVolUp{};
    D2D1_RECT_F hwVolDown{};
    D2D1_RECT_F hwPower{};
    float chassisRadius = 46.0f;
    float bezelRadius = 42.0f;
    float screenRadius = 33.0f;
};

template <typename T>
void SafeRelease(T*& p) {
    if (p) {
        p->Release();
        p = nullptr;
    }
}

bool RecvExact(SOCKET s, void* buf, size_t n) {
    auto* p = static_cast<char*>(buf);
    size_t got = 0;
    while (got < n) {
        int r = recv(s, p + got, static_cast<int>(std::min<size_t>(n - got, 1 << 20)), 0);
        if (r <= 0) return false;
        got += static_cast<size_t>(r);
    }
    return true;
}

bool SendAll(SOCKET s, const void* buf, size_t n) {
    const auto* p = static_cast<const char*>(buf);
    size_t sent = 0;
    while (sent < n) {
        int w = send(s, p + sent, static_cast<int>(n - sent), 0);
        if (w <= 0) return false;
        sent += static_cast<size_t>(w);
    }
    return true;
}

SOCKET ConnectTcp(const std::string& host, int port) {
    SOCKET s = socket(AF_INET, SOCK_STREAM, IPPROTO_TCP);
    if (s == INVALID_SOCKET) return INVALID_SOCKET;

    int nodelay = 1;
    setsockopt(s, IPPROTO_TCP, TCP_NODELAY, reinterpret_cast<const char*>(&nodelay), sizeof(nodelay));
    int rcvbuf = 2 * 1024 * 1024;
    setsockopt(s, SOL_SOCKET, SO_RCVBUF, reinterpret_cast<const char*>(&rcvbuf), sizeof(rcvbuf));

    sockaddr_in addr{};
    addr.sin_family = AF_INET;
    addr.sin_port = htons(static_cast<uint16_t>(port));
    if (inet_pton(AF_INET, host.c_str(), &addr.sin_addr) != 1) {
        closesocket(s);
        return INVALID_SOCKET;
    }

    if (connect(s, reinterpret_cast<sockaddr*>(&addr), sizeof(addr)) != 0) {
        closesocket(s);
        return INVALID_SOCKET;
    }
    return s;
}

bool PointInRect(float x, float y, const D2D1_RECT_F& r) {
    return x >= r.left && x <= r.right && y >= r.top && y <= r.bottom;
}

// Map Windows VK codes to USB HID Keyboard Usage Page (0x07) codes
uint32_t VkToHidUsage(WPARAM vk, LPARAM lparam) {
    if (vk >= 'A' && vk <= 'Z') return 0x04 + static_cast<uint32_t>(vk - 'A');
    if (vk >= '1' && vk <= '9') return 0x1E + static_cast<uint32_t>(vk - '1');
    if (vk == '0') return 0x27;
    switch (vk) {
        case VK_RETURN: return 0x28;
        case VK_ESCAPE: return 0x29;
        case VK_BACK: return 0x2A;
        case VK_TAB: return 0x2B;
        case VK_SPACE: return 0x2C;
        case VK_OEM_MINUS: return 0x2D;
        case VK_OEM_PLUS: return 0x2E;
        case VK_OEM_4: return 0x2F;
        case VK_OEM_6: return 0x30;
        case VK_OEM_5: return 0x31;
        case VK_OEM_1: return 0x33;
        case VK_OEM_7: return 0x34;
        case VK_OEM_3: return 0x35;
        case VK_OEM_COMMA: return 0x36;
        case VK_OEM_PERIOD: return 0x37;
        case VK_OEM_2: return 0x38;
        case VK_RIGHT: return 0x4F;
        case VK_LEFT: return 0x50;
        case VK_DOWN: return 0x51;
        case VK_UP: return 0x52;
        case VK_SHIFT: {
            UINT sc = (static_cast<UINT>(lparam) >> 16) & 0xFF;
            return (sc == 0x36) ? 0xE5 : 0xE1;
        }
        default: return 0;
    }
}

class MaclessSimApp {
public:
    std::string host = "127.0.0.1";
    int panelPort = 27042;
    int relayPort = 27045;
    bool useTurboRelay = true;

    HWND hwnd = nullptr;
    float dpiScale = 1.0f;

    ID2D1Factory* d2dFactory = nullptr;
    IDWriteFactory* dwriteFactory = nullptr;
    ID2D1HwndRenderTarget* rt = nullptr;
    IDWriteTextFormat* fontTitle = nullptr;
    IDWriteTextFormat* fontSub = nullptr;
    IDWriteTextFormat* fontBadge = nullptr;
    IDWriteTextFormat* fontBtn = nullptr;
    IDWriteTextFormat* fontIcon = nullptr;
    IDWriteTextFormat* fontOverlay = nullptr;
    ID2D1Bitmap* screenBmp = nullptr;
    uint32_t bmpW = 0;
    uint32_t bmpH = 0;

    std::atomic<bool> running{true};
    std::atomic<bool> videoConnected{false};
    std::atomic<bool> panelOn{true};
    std::atomic<int> refreshHz{0};
    // 3 = Fast (~390x844, ~25KB), 2 = HD (~585x1266, ~55KB), 1 = Full (~1170x2532)
    std::atomic<int> scaleDiv{3};
    std::atomic<int> lastKb{0};
    std::atomic<int> framesThisSec{0};
    int currentFps = 0;

    std::mutex frameMutex;
    std::vector<uint8_t> latestBgra;
    uint32_t latestW = 0;
    uint32_t latestH = 0;
    uint64_t latestFrameId = 0;
    uint64_t uploadedFrameId = 0;

    std::mutex videoSendMutex;
    SOCKET videoSock = INVALID_SOCKET;

    std::mutex inputMutex;
    SOCKET inputSock = INVALID_SOCKET;

    std::thread videoThread;
    std::thread inputThread;

    LayoutMetrics layout{};
    HitId hoverHit = HitId::None;
    HitId pressedHit = HitId::None;
    bool draggingScreen = false;
    bool alwaysOnTop = false;
    DWORD lastMoveTick = 0;
    DWORD lastWheelTick = 0;

    float flashAlpha = 0.0f;
    std::wstring toastText;
    DWORD toastUntilTick = 0;

    float S(float dip) const { return dip * dpiScale; }

    void RecreateFonts() {
        SafeRelease(fontTitle);
        SafeRelease(fontSub);
        SafeRelease(fontBadge);
        SafeRelease(fontBtn);
        SafeRelease(fontIcon);
        SafeRelease(fontOverlay);
        if (!dwriteFactory) return;

        dwriteFactory->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_SEMI_BOLD,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(12.5f), L"en-us", &fontTitle);
        dwriteFactory->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(10.0f), L"en-us", &fontSub);
        dwriteFactory->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_BOLD,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(8.5f), L"en-us", &fontBadge);
        dwriteFactory->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_SEMI_BOLD,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(10.5f), L"en-us", &fontBtn);
        dwriteFactory->CreateTextFormat(L"Segoe UI", nullptr, DWRITE_FONT_WEIGHT_MEDIUM,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(13.0f), L"en-us", &fontOverlay);

        // Prefer Windows 11 Segoe Fluent Icons; fallback cleanly to Segoe MDL2 Assets on Win10.
        const wchar_t* iconFont = L"Segoe Fluent Icons";
        IDWriteFontCollection* sysFonts = nullptr;
        if (SUCCEEDED(dwriteFactory->GetSystemFontCollection(&sysFonts))) {
            UINT32 idx = 0;
            BOOL exists = FALSE;
            if (FAILED(sysFonts->FindFamilyName(iconFont, &idx, &exists)) || !exists) {
                iconFont = L"Segoe MDL2 Assets";
            }
            SafeRelease(sysFonts);
        }
        dwriteFactory->CreateTextFormat(iconFont, nullptr, DWRITE_FONT_WEIGHT_NORMAL,
            DWRITE_FONT_STYLE_NORMAL, DWRITE_FONT_STRETCH_NORMAL, S(13.5f), L"en-us", &fontIcon);

        for (auto* f : {fontBadge, fontBtn, fontIcon, fontOverlay}) {
            if (f) {
                f->SetTextAlignment(DWRITE_TEXT_ALIGNMENT_CENTER);
                f->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_CENTER);
            }
        }
        if (fontTitle) {
            fontTitle->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
            fontTitle->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        }
        if (fontSub) {
            fontSub->SetParagraphAlignment(DWRITE_PARAGRAPH_ALIGNMENT_NEAR);
            fontSub->SetWordWrapping(DWRITE_WORD_WRAPPING_NO_WRAP);
        }
    }

    bool InitGraphics() {
        if (FAILED(D2D1CreateFactory(D2D1_FACTORY_TYPE_SINGLE_THREADED, &d2dFactory))) return false;
        if (FAILED(DWriteCreateFactory(
                DWRITE_FACTORY_TYPE_SHARED,
                __uuidof(IDWriteFactory),
                reinterpret_cast<IUnknown**>(&dwriteFactory)))) {
            return false;
        }
        RecreateFonts();
        return true;
    }

    void DiscardDeviceResources() {
        SafeRelease(screenBmp);
        SafeRelease(rt);
        bmpW = 0;
        bmpH = 0;
        uploadedFrameId = 0;
    }

    bool EnsureRenderTarget() {
        if (rt) return true;
        RECT rc{};
        GetClientRect(hwnd, &rc);
        D2D1_SIZE_U size = D2D1::SizeU(
            static_cast<UINT32>(std::max<LONG>(1, rc.right - rc.left)),
            static_cast<UINT32>(std::max<LONG>(1, rc.bottom - rc.top)));
        HRESULT hr = d2dFactory->CreateHwndRenderTarget(
            D2D1::RenderTargetProperties(),
            D2D1::HwndRenderTargetProperties(hwnd, size, D2D1_PRESENT_OPTIONS_IMMEDIATELY),
            &rt);
        if (SUCCEEDED(hr) && rt) {
            // Lock Direct2D coordinate space to 1:1 physical pixels so mouse hit-testing
            // matches rendered button/screen bounds identically on every Windows DPI scale!
            rt->SetDpi(96.0f, 96.0f);
            return true;
        }
        return false;
    }

    void StartNetworking() {
        inputThread = std::thread([this] { InputLoop(); });
        videoThread = std::thread([this] { VideoLoop(); });
    }

    void StopNetworking() {
        running = false;
        {
            std::lock_guard<std::mutex> lk(inputMutex);
            if (inputSock != INVALID_SOCKET) {
                shutdown(inputSock, SD_BOTH);
                closesocket(inputSock);
                inputSock = INVALID_SOCKET;
            }
        }
        {
            std::lock_guard<std::mutex> lk(videoSendMutex);
            if (videoSock != INVALID_SOCKET) {
                shutdown(videoSock, SD_BOTH);
                closesocket(videoSock);
                videoSock = INVALID_SOCKET;
            }
        }
        if (videoThread.joinable()) videoThread.join();
        if (inputThread.joinable()) inputThread.join();
    }

    void InputLoop() {
        while (running) {
            SOCKET s = ConnectTcp(host, panelPort);
            if (s == INVALID_SOCKET) {
                Sleep(600);
                continue;
            }
            // Send IDNP=1 so ikernel suppresses video frames on this input-only socket.
            uint32_t idnp[5] = {kMagicIdnp, 1, 0, 0, 0};
            SendAll(s, idnp, sizeof(idnp));
            {
                std::lock_guard<std::mutex> lk(inputMutex);
                inputSock = s;
            }
            char sink[1024];
            while (running) {
                int r = recv(s, sink, sizeof(sink), 0);
                if (r <= 0) break;
            }
            {
                std::lock_guard<std::mutex> lk(inputMutex);
                if (inputSock == s) inputSock = INVALID_SOCKET;
            }
            closesocket(s);
            if (running) Sleep(500);
        }
    }

    void SendInputBytes(const void* data, size_t len) {
        std::lock_guard<std::mutex> lk(inputMutex);
        if (inputSock != INVALID_SOCKET) {
            SendAll(inputSock, data, len);
        }
    }

    void SendTouch(uint32_t phase, float x, float y, uint32_t finger = 0) {
        x = std::max(0.0f, std::min(1.0f, x));
        y = std::max(0.0f, std::min(1.0f, y));
        uint8_t pkt[20];
        uint32_t magic = kMagicIdtc;
        std::memcpy(pkt + 0, &magic, 4);
        std::memcpy(pkt + 4, &finger, 4);
        std::memcpy(pkt + 8, &phase, 4);
        std::memcpy(pkt + 12, &x, 4);
        std::memcpy(pkt + 16, &y, 4);
        SendInputBytes(pkt, sizeof(pkt));
    }

    void SendKey(uint32_t page, uint32_t usage, bool down) {
        uint32_t pkt[5] = {kMagicIdky, page, usage, down ? 1u : 0u, 0};
        SendInputBytes(pkt, sizeof(pkt));
    }

    void TapConsumerKey(uint32_t usage, const wchar_t* label) {
        if (label) ShowToast(label);
        std::thread([this, usage] {
            SendKey(kPageConsumer, usage, true);
            Sleep(60);
            SendKey(kPageConsumer, usage, false);
        }).detach();
    }

    void PerformSwipe(float x1, float y1, float x2, float y2, int durationMs, int holdEndMs = 0) {
        std::thread([this, x1, y1, x2, y2, durationMs, holdEndMs] {
            int steps = std::max(4, std::min(40, durationMs / 12));
            int delay = std::max(4, durationMs / steps);
            SendTouch(0, x1, y1);
            for (int i = 1; i <= steps; ++i) {
                Sleep(delay);
                float t = static_cast<float>(i) / static_cast<float>(steps);
                SendTouch(1, x1 + (x2 - x1) * t, y1 + (y2 - y1) * t);
            }
            if (holdEndMs > 0) {
                Sleep(holdEndMs);
            }
            SendTouch(2, x2, y2);
        }).detach();
    }

    void SendRelayConfig() {
        if (!useTurboRelay) return;
        int div = scaleDiv.load();
        uint32_t qual = (div >= 3) ? 78u : ((div == 2) ? 80u : 86u);
        uint32_t cfg[3] = {kMagicMcfg, static_cast<uint32_t>(div), qual};
        std::lock_guard<std::mutex> lk(videoSendMutex);
        if (videoSock != INVALID_SOCKET) {
            SendAll(videoSock, cfg, sizeof(cfg));
        }
    }

    bool DecodeJpegToBgra(IWICImagingFactory* wic, const uint8_t* jpegData, size_t jpegLen,
                          std::vector<uint8_t>& outBgra, uint32_t& outW, uint32_t& outH) {
        IWICStream* stream = nullptr;
        IWICBitmapDecoder* decoder = nullptr;
        IWICBitmapFrameDecode* frame = nullptr;
        IWICFormatConverter* conv = nullptr;
        bool ok = false;

        if (SUCCEEDED(wic->CreateStream(&stream)) &&
            SUCCEEDED(stream->InitializeFromMemory(const_cast<BYTE*>(jpegData), static_cast<DWORD>(jpegLen))) &&
            SUCCEEDED(wic->CreateDecoderFromStream(stream, nullptr, WICDecodeMetadataCacheOnDemand, &decoder)) &&
            SUCCEEDED(decoder->GetFrame(0, &frame)) &&
            SUCCEEDED(frame->GetSize(&outW, &outH)) &&
            outW > 0 && outH > 0 &&
            SUCCEEDED(wic->CreateFormatConverter(&conv)) &&
            SUCCEEDED(conv->Initialize(frame, GUID_WICPixelFormat32bppPBGRA, WICBitmapDitherTypeNone,
                                       nullptr, 0.0, WICBitmapPaletteTypeCustom))) {
            UINT stride = outW * 4;
            outBgra.resize(static_cast<size_t>(stride) * outH);
            if (SUCCEEDED(conv->CopyPixels(nullptr, stride, static_cast<UINT>(outBgra.size()), outBgra.data()))) {
                ok = true;
            }
        }

        SafeRelease(conv);
        SafeRelease(frame);
        SafeRelease(decoder);
        SafeRelease(stream);
        return ok;
    }

    void VideoLoop() {
        CoInitializeEx(nullptr, COINIT_MULTITHREADED);
        IWICImagingFactory* wic = nullptr;
        CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic));

        std::vector<uint8_t> rawBuf;
        std::vector<uint8_t> bgraScratch;

        const std::string targetHost = useTurboRelay ? "127.0.0.1" : host;
        const int targetPort = useTurboRelay ? relayPort : panelPort;

        while (running) {
            SOCKET s = ConnectTcp(targetHost, targetPort);
            if (s == INVALID_SOCKET) {
                videoConnected = false;
                if (hwnd) PostMessage(hwnd, WM_USER_STATUS, 0, 0);
                Sleep(600);
                continue;
            }
            {
                std::lock_guard<std::mutex> lk(videoSendMutex);
                videoSock = s;
            }
            videoConnected = true;
            SendRelayConfig();
            if (hwnd) PostMessage(hwnd, WM_USER_STATUS, 0, 0);

            uint32_t hdr[4];
            while (running) {
                if (!RecvExact(s, hdr, sizeof(hdr))) break;
                const uint32_t magic = hdr[0];
                const uint32_t a = hdr[1];
                const uint32_t b = hdr[2];
                const uint32_t c = hdr[3];

                if (useTurboRelay) {
                    if (magic == kMagicMpwr) {
                        panelOn = (a != 0);
                        if (b > 0) refreshHz = static_cast<int>(b);
                        if (hwnd) PostMessage(hwnd, WM_USER_STATUS, 0, 0);
                    } else if (magic == kMagicMjpg && a > 0 && b > 0 && c > 0 && c <= 32 * 1024 * 1024) {
                        rawBuf.resize(c);
                        if (!RecvExact(s, rawBuf.data(), c)) break;
                        lastKb = static_cast<int>((c + 512) / 1024);
                        uint32_t dw = 0, dh = 0;
                        if (wic && DecodeJpegToBgra(wic, rawBuf.data(), c, bgraScratch, dw, dh)) {
                            {
                                std::lock_guard<std::mutex> lk(frameMutex);
                                latestBgra.swap(bgraScratch);
                                latestW = dw;
                                latestH = dh;
                                latestFrameId++;
                            }
                            framesThisSec++;
                            if (hwnd) PostMessage(hwnd, WM_USER_FRAME, 0, 0);
                        }
                    } else {
                        break;
                    }
                } else {
                    if (magic == kMagicIdsr) {
                        continue;
                    } else if (magic == kMagicIdpw) {
                        panelOn = (a != 0);
                        if (b > 0) refreshHz = static_cast<int>(b);
                        if (hwnd) PostMessage(hwnd, WM_USER_STATUS, 0, 0);
                    } else if (magic == kMagicIdfb && a > 0 && b > 0 && a <= 8192 && b <= 8192) {
                        const size_t nbytes = static_cast<size_t>(a) * b * 4;
                        rawBuf.resize(nbytes);
                        if (!RecvExact(s, rawBuf.data(), nbytes)) break;
                        lastKb = static_cast<int>(nbytes / 1024);
                        bgraScratch.resize(nbytes);
                        for (size_t i = 0; i < nbytes; i += 4) {
                            bgraScratch[i + 0] = rawBuf[i + 2];
                            bgraScratch[i + 1] = rawBuf[i + 1];
                            bgraScratch[i + 2] = rawBuf[i + 0];
                            bgraScratch[i + 3] = 0xFF;
                        }
                        {
                            std::lock_guard<std::mutex> lk(frameMutex);
                            latestBgra.swap(bgraScratch);
                            latestW = a;
                            latestH = b;
                            latestFrameId++;
                        }
                        framesThisSec++;
                        if (hwnd) PostMessage(hwnd, WM_USER_FRAME, 0, 0);
                    } else {
                        break;
                    }
                }
            }

            {
                std::lock_guard<std::mutex> lk(videoSendMutex);
                if (videoSock == s) videoSock = INVALID_SOCKET;
            }
            closesocket(s);
            videoConnected = false;
            if (hwnd) PostMessage(hwnd, WM_USER_STATUS, 0, 0);
            if (running) Sleep(500);
        }

        SafeRelease(wic);
        CoUninitialize();
    }

    void SaveScreenshotPng() {
        std::vector<uint8_t> pixels;
        uint32_t w = 0, h = 0;
        {
            std::lock_guard<std::mutex> lk(frameMutex);
            if (latestBgra.empty() || latestW == 0 || latestH == 0) {
                ShowToast(L"No frame yet");
                return;
            }
            pixels = latestBgra;
            w = latestW;
            h = latestH;
        }

        flashAlpha = 0.85f;
        SetTimer(hwnd, kTimerAnim, 16, nullptr);
        InvalidateRect(hwnd, nullptr, FALSE);

        PWSTR desktopPath = nullptr;
        std::wstring dir = L".";
        if (SUCCEEDED(SHGetKnownFolderPath(FOLDERID_Desktop, 0, nullptr, &desktopPath))) {
            dir = desktopPath;
            CoTaskMemFree(desktopPath);
        }
        SYSTEMTIME st{};
        GetLocalTime(&st);
        wchar_t fname[128];
        swprintf_s(fname, L"Macless-Simulator-%04d%02d%02d-%02d%02d%02d.png",
                   st.wYear, st.wMonth, st.wDay, st.wHour, st.wMinute, st.wSecond);
        std::wstring fullPath = dir + L"\\" + fname;

        IWICImagingFactory* wic = nullptr;
        IWICStream* stream = nullptr;
        IWICBitmapEncoder* encoder = nullptr;
        IWICBitmapFrameEncode* frame = nullptr;
        bool ok = false;

        if (SUCCEEDED(CoCreateInstance(CLSID_WICImagingFactory, nullptr, CLSCTX_INPROC_SERVER, IID_PPV_ARGS(&wic))) &&
            SUCCEEDED(wic->CreateStream(&stream)) &&
            SUCCEEDED(stream->InitializeFromFilename(fullPath.c_str(), GENERIC_WRITE)) &&
            SUCCEEDED(wic->CreateEncoder(GUID_ContainerFormatPng, nullptr, &encoder)) &&
            SUCCEEDED(encoder->Initialize(stream, WICBitmapEncoderNoCache)) &&
            SUCCEEDED(encoder->CreateNewFrame(&frame, nullptr)) &&
            SUCCEEDED(frame->Initialize(nullptr)) &&
            SUCCEEDED(frame->SetSize(w, h))) {
            WICPixelFormatGUID fmt = GUID_WICPixelFormat32bppBGRA;
            if (SUCCEEDED(frame->SetPixelFormat(&fmt)) &&
                SUCCEEDED(frame->WritePixels(h, w * 4, static_cast<UINT>(pixels.size()), pixels.data())) &&
                SUCCEEDED(frame->Commit()) &&
                SUCCEEDED(encoder->Commit())) {
                ok = true;
            }
        }
        SafeRelease(frame);
        SafeRelease(encoder);
        SafeRelease(stream);
        SafeRelease(wic);

        ShowToast(ok ? (std::wstring(L"Saved: ") + fname) : L"Screenshot failed");
    }

    void ShowToast(const std::wstring& msg) {
        toastText = msg;
        toastUntilTick = GetTickCount() + 1800;
        SetTimer(hwnd, kTimerAnim, 16, nullptr);
        InvalidateRect(hwnd, nullptr, FALSE);
    }

    void ToggleTopmost() {
        alwaysOnTop = !alwaysOnTop;
        SetWindowPos(hwnd, alwaysOnTop ? HWND_TOPMOST : HWND_NOTOPMOST,
                     0, 0, 0, 0, SWP_NOMOVE | SWP_NOSIZE);
        ShowToast(alwaysOnTop ? L"Pinned Always on Top" : L"Unpinned");
    }

    void SetQualityDiv(int div) {
        scaleDiv = div;
        SendRelayConfig();
        ShowToast(div >= 3 ? L"Fast Mode (390p)" : (div == 2 ? L"HD Mode (585p)" : L"Full Native (1170p)"));
    }

    void CycleQuality() {
        int cur = scaleDiv.load();
        int next = (cur == 3) ? 2 : ((cur == 2) ? 1 : 3);
        SetQualityDiv(next);
    }

    const wchar_t* QualityLabel() const {
        int cur = scaleDiv.load();
        return (cur >= 3) ? L"Fast" : ((cur == 2) ? L"HD" : L"Full");
    }

    void ComputeLayout(float cw, float ch) {
        const float tbH = S(40.0f);
        layout.toolbar = D2D1::RectF(0, 0, cw, tbH);

        // Sleek macOS-style icon toolbar aligned cleanly on the right
        const float btnH = S(26.0f);
        const float btnW = S(26.0f);
        const float btnY = (tbH - btnH) * 0.5f;
        const float gap = S(3.0f);
        float rx = cw - S(8.0f);

        auto placeBtn = [&](float w) -> D2D1_RECT_F {
            D2D1_RECT_F r = D2D1::RectF(rx - w, btnY, rx, btnY + btnH);
            rx -= (w + gap);
            return r;
        };
        layout.btnPin = placeBtn(btnW);
        layout.btnScale = placeBtn(S(36.0f));
        layout.btnShot = placeBtn(btnW);
        layout.btnCC = placeBtn(btnW);
        layout.btnSwitcher = placeBtn(btnW);
        layout.btnHome = placeBtn(btnW);

        // Tight Xcode-Simulator padding around titanium iPhone chassis
        float aspect = (latestW > 0 && latestH > 0)
            ? static_cast<float>(latestW) / static_cast<float>(latestH)
            : (1170.0f / 2532.0f);

        const float padX = S(8.0f);
        const float padTop = S(6.0f);
        const float padBot = S(8.0f);
        const float btnProtrude = S(4.5f);

        float maxChassisW = std::max(S(140.0f), cw - (padX + btnProtrude) * 2.0f);
        float maxChassisH = std::max(S(280.0f), ch - tbH - padTop - padBot);

        // Derive bezel & rim proportionally from screen size
        float bezelRatio = 0.025f;
        float rimRatio = 0.010f;
        float totalPadRatio = (bezelRatio + rimRatio) * 2.0f;

        float scrW = maxChassisW / (1.0f + totalPadRatio);
        float scrH = scrW / aspect;
        float neededH = scrH + scrW * totalPadRatio;
        if (neededH > maxChassisH) {
            scrH = maxChassisH / (1.0f + totalPadRatio * aspect);
            scrW = scrH * aspect;
        }

        float bezelPad = std::max(S(5.0f), scrW * bezelRatio);
        float rimPad = std::max(S(2.5f), scrW * rimRatio);

        float cx = cw * 0.5f;
        float cy = tbH + padTop + (ch - tbH - padTop - padBot) * 0.5f;

        layout.screen = D2D1::RectF(cx - scrW * 0.5f, cy - scrH * 0.5f, cx + scrW * 0.5f, cy + scrH * 0.5f);
        layout.bezel = D2D1::RectF(
            layout.screen.left - bezelPad, layout.screen.top - bezelPad,
            layout.screen.right + bezelPad, layout.screen.bottom + bezelPad);
        layout.chassis = D2D1::RectF(
            layout.bezel.left - rimPad, layout.bezel.top - rimPad,
            layout.bezel.right + rimPad, layout.bezel.bottom + rimPad);

        layout.screenRadius = std::max(S(18.0f), scrW * 0.118f);
        layout.bezelRadius = layout.screenRadius + bezelPad * 0.85f;
        layout.chassisRadius = layout.bezelRadius + rimPad;

        // Physical side hardware buttons attached flush to titanium edges
        float chH = layout.chassis.bottom - layout.chassis.top;
        layout.hwAction = D2D1::RectF(
            layout.chassis.left - btnProtrude, layout.chassis.top + chH * 0.165f,
            layout.chassis.left + S(0.5f), layout.chassis.top + chH * 0.165f + chH * 0.038f);
        layout.hwVolUp = D2D1::RectF(
            layout.chassis.left - btnProtrude, layout.chassis.top + chH * 0.235f,
            layout.chassis.left + S(0.5f), layout.chassis.top + chH * 0.235f + chH * 0.068f);
        layout.hwVolDown = D2D1::RectF(
            layout.chassis.left - btnProtrude, layout.chassis.top + chH * 0.320f,
            layout.chassis.left + S(0.5f), layout.chassis.top + chH * 0.320f + chH * 0.068f);
        layout.hwPower = D2D1::RectF(
            layout.chassis.right - S(0.5f), layout.chassis.top + chH * 0.255f,
            layout.chassis.right + btnProtrude, layout.chassis.top + chH * 0.255f + chH * 0.095f);
    }

    HitId HitTest(float x, float y) const {
        if (PointInRect(x, y, layout.screen)) return HitId::Screen;
        if (PointInRect(x, y, layout.btnHome)) return HitId::BtnHome;
        if (PointInRect(x, y, layout.btnSwitcher)) return HitId::BtnSwitcher;
        if (PointInRect(x, y, layout.btnCC)) return HitId::BtnCC;
        if (PointInRect(x, y, layout.btnShot)) return HitId::BtnShot;
        if (PointInRect(x, y, layout.btnScale)) return HitId::BtnScale;
        if (PointInRect(x, y, layout.btnPin)) return HitId::BtnPin;
        // Generous clickable hitboxes for side hardware buttons
        float pad = S(6.0f);
        auto inflate = [pad](const D2D1_RECT_F& r) {
            return D2D1::RectF(r.left - pad, r.top - pad * 0.5f, r.right + pad, r.bottom + pad * 0.5f);
        };
        if (PointInRect(x, y, inflate(layout.hwAction))) return HitId::HwAction;
        if (PointInRect(x, y, inflate(layout.hwVolUp))) return HitId::HwVolUp;
        if (PointInRect(x, y, inflate(layout.hwVolDown))) return HitId::HwVolDown;
        if (PointInRect(x, y, inflate(layout.hwPower))) return HitId::HwPower;
        return HitId::None;
    }

    void Render() {
        if (!EnsureRenderTarget()) return;

        // Upload newest frame to Direct2D GPU bitmap
        {
            std::lock_guard<std::mutex> lk(frameMutex);
            if (latestFrameId != uploadedFrameId && latestW > 0 && latestH > 0 && !latestBgra.empty()) {
                if (!screenBmp || bmpW != latestW || bmpH != latestH) {
                    SafeRelease(screenBmp);
                    D2D1_BITMAP_PROPERTIES props = D2D1::BitmapProperties(
                        D2D1::PixelFormat(DXGI_FORMAT_B8G8R8A8_UNORM, D2D1_ALPHA_MODE_PREMULTIPLIED));
                    if (SUCCEEDED(rt->CreateBitmap(D2D1::SizeU(latestW, latestH), latestBgra.data(),
                                                   latestW * 4, props, &screenBmp))) {
                        bmpW = latestW;
                        bmpH = latestH;
                    }
                } else {
                    D2D1_RECT_U dst = D2D1::RectU(0, 0, latestW, latestH);
                    screenBmp->CopyFromMemory(&dst, latestBgra.data(), latestW * 4);
                }
                uploadedFrameId = latestFrameId;
            }
        }

        D2D1_SIZE_F sz = rt->GetSize();
        ComputeLayout(sz.width, sz.height);

        rt->BeginDraw();

        ID2D1SolidColorBrush* brush = nullptr;
        rt->CreateSolidColorBrush(D2D1::ColorF(0x141519), &brush);
        rt->Clear(D2D1::ColorF(0x141519));

        // 1. Sleek macOS-style top bar
        brush->SetColor(D2D1::ColorF(0x1F2128));
        rt->FillRectangle(layout.toolbar, brush);
        brush->SetColor(D2D1::ColorF(0xFFFFFF, 0.07f));
        rt->DrawLine(D2D1::Point2F(0, layout.toolbar.bottom),
                     D2D1::Point2F(sz.width, layout.toolbar.bottom), brush, 1.0f);

        // Live status indicator dot
        D2D1_COLOR_F dotColor = !videoConnected.load()
            ? D2D1::ColorF(0xFF453A)
            : (screenBmp ? D2D1::ColorF(0x30D158) : D2D1::ColorF(0xFF9F0A));
        brush->SetColor(dotColor);
        rt->FillEllipse(D2D1::Ellipse(D2D1::Point2F(S(12.0f), S(20.0f)), S(3.6f), S(3.6f)), brush);

        // Title + clean TURBO badge (hidden automatically on very narrow windows to prevent overlap)
        brush->SetColor(D2D1::ColorF(0xF3F4F6));
        if (fontTitle) {
            rt->DrawText(L"iPhone", 6, fontTitle, D2D1::RectF(S(21), S(4.5f), layout.btnHome.left - S(4), S(22)), brush);
        }
        if (useTurboRelay && layout.btnHome.left >= S(118.0f)) {
            D2D1_RECT_F pill = D2D1::RectF(S(68), S(6.5f), S(108), S(19.0f));
            brush->SetColor(D2D1::ColorF(0x30D158, 0.16f));
            rt->FillRoundedRectangle(D2D1::RoundedRect(pill, S(6), S(6)), brush);
            brush->SetColor(D2D1::ColorF(0x30D158, 0.42f));
            rt->DrawRoundedRectangle(D2D1::RoundedRect(pill, S(6), S(6)), brush, 1.0f);
            brush->SetColor(D2D1::ColorF(0x5CE67D));
            if (fontBadge) rt->DrawText(L"TURBO", 5, fontBadge, pill, brush);
        }

        // Subtitle telemetry (clean Unicode middle dot \u00B7, concise to fit snug windows)
        wchar_t sub[128];
        if (!videoConnected.load()) {
            wcscpy_s(sub, L"Connecting...");
        } else if (bmpW > 0) {
            if (layout.btnHome.left >= S(156.0f)) {
                swprintf_s(sub, L"%ux%u \u00B7 %d fps \u00B7 %d KB",
                           bmpW, bmpH, currentFps, lastKb.load());
            } else {
                swprintf_s(sub, L"%up \u00B7 %d fps \u00B7 %d KB",
                           bmpW, currentFps, lastKb.load());
            }
        } else {
            wcscpy_s(sub, L"Waiting...");
        }
        brush->SetColor(D2D1::ColorF(0x9CA3AF));
        if (fontSub) {
            rt->DrawText(sub, static_cast<UINT32>(wcslen(sub)), fontSub,
                         D2D1::RectF(S(21), S(21.5f), layout.btnHome.left - S(4), S(37)), brush);
        }

        // Sleek Segoe Fluent Icons toolbar buttons (no ugly hand-drawn lines!)
        auto drawToolBtn = [&](HitId id, const D2D1_RECT_F& r, bool active, const wchar_t* glyphOrText, bool isIcon) {
            bool hov = (hoverHit == id);
            bool prs = (pressedHit == id);
            float rad = S(6.5f);
            if (active) {
                brush->SetColor(D2D1::ColorF(0x0A84FF, prs ? 0.36f : (hov ? 0.28f : 0.20f)));
                rt->FillRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush);
                brush->SetColor(D2D1::ColorF(0x0A84FF, 0.50f));
                rt->DrawRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush, 1.0f);
                brush->SetColor(D2D1::ColorF(0x70B8FF));
            } else if (!isIcon) {
                // Subtle pill for quality selector
                brush->SetColor(D2D1::ColorF(0xFFFFFF, prs ? 0.18f : (hov ? 0.13f : 0.07f)));
                rt->FillRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush);
                brush->SetColor(D2D1::ColorF(0xFFFFFF, 0.12f));
                rt->DrawRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush, 1.0f);
                brush->SetColor(hov ? D2D1::ColorF(0xFFFFFF) : D2D1::ColorF(0xD1D5DB));
            } else {
                if (hov || prs) {
                    brush->SetColor(D2D1::ColorF(0xFFFFFF, prs ? 0.18f : 0.10f));
                    rt->FillRoundedRectangle(D2D1::RoundedRect(r, rad, rad), brush);
                }
                brush->SetColor(hov ? D2D1::ColorF(0xFFFFFF) : D2D1::ColorF(0xC5CBD6));
            }
            IDWriteTextFormat* fmt = isIcon ? fontIcon : fontBtn;
            if (fmt && glyphOrText) {
                rt->DrawText(glyphOrText, static_cast<UINT32>(wcslen(glyphOrText)), fmt, r, brush);
            }
        };

        drawToolBtn(HitId::BtnHome, layout.btnHome, false, L"\uE80F", true);
        drawToolBtn(HitId::BtnSwitcher, layout.btnSwitcher, false, L"\uE7C4", true);
        drawToolBtn(HitId::BtnCC, layout.btnCC, false, L"\uE9E9", true);
        drawToolBtn(HitId::BtnShot, layout.btnShot, false, L"\uE722", true);
        drawToolBtn(HitId::BtnScale, layout.btnScale, false, QualityLabel(), false);
        drawToolBtn(HitId::BtnPin, layout.btnPin, alwaysOnTop, alwaysOnTop ? L"\uE840" : L"\uE718", true);

        // 2. Soft drop shadow beneath chassis
        for (int i = 3; i >= 1; --i) {
            float sp = S(static_cast<float>(i) * 3.2f);
            D2D1_RECT_F sh = D2D1::RectF(
                layout.chassis.left - sp * 0.5f, layout.chassis.top + sp * 0.5f,
                layout.chassis.right + sp * 0.5f, layout.chassis.bottom + sp * 0.9f);
            brush->SetColor(D2D1::ColorF(0x000000, 0.15f));
            rt->FillRoundedRectangle(D2D1::RoundedRect(sh, layout.chassisRadius + sp * 0.3f, layout.chassisRadius + sp * 0.3f), brush);
        }

        // 3. Clickable Physical Side Hardware Buttons
        auto drawSideBtn = [&](HitId id, const D2D1_RECT_F& baseRect, bool isRight) {
            bool hov = (hoverHit == id);
            bool prs = (pressedHit == id);
            float dx = prs ? (isRight ? -S(1.8f) : S(1.8f)) : 0.0f;
            D2D1_RECT_F r = D2D1::RectF(baseRect.left + dx, baseRect.top, baseRect.right + dx, baseRect.bottom);
            brush->SetColor(prs ? D2D1::ColorF(0x0A84FF) : (hov ? D2D1::ColorF(0x9BA1B0) : D2D1::ColorF(0x555965)));
            rt->FillRoundedRectangle(D2D1::RoundedRect(r, S(2.0f), S(2.0f)), brush);
        };
        drawSideBtn(HitId::HwAction, layout.hwAction, false);
        drawSideBtn(HitId::HwVolUp, layout.hwVolUp, false);
        drawSideBtn(HitId::HwVolDown, layout.hwVolDown, false);
        drawSideBtn(HitId::HwPower, layout.hwPower, true);

        // 4. Brushed Titanium Outer Frame
        ID2D1GradientStopCollection* stops = nullptr;
        ID2D1LinearGradientBrush* titaniumBrush = nullptr;
        D2D1_GRADIENT_STOP gradStops[4] = {
            {0.00f, D2D1::ColorF(0x767A86)},
            {0.25f, D2D1::ColorF(0x353842)},
            {0.72f, D2D1::ColorF(0x23252C)},
            {1.00f, D2D1::ColorF(0x696D78)},
        };
        if (SUCCEEDED(rt->CreateGradientStopCollection(gradStops, 4, &stops))) {
            rt->CreateLinearGradientBrush(
                D2D1::LinearGradientBrushProperties(
                    D2D1::Point2F(layout.chassis.left, layout.chassis.top),
                    D2D1::Point2F(layout.chassis.right, layout.chassis.bottom)),
                stops, &titaniumBrush);
        }
        if (titaniumBrush) {
            rt->FillRoundedRectangle(D2D1::RoundedRect(layout.chassis, layout.chassisRadius, layout.chassisRadius), titaniumBrush);
        } else {
            brush->SetColor(D2D1::ColorF(0x464952));
            rt->FillRoundedRectangle(D2D1::RoundedRect(layout.chassis, layout.chassisRadius, layout.chassisRadius), brush);
        }
        SafeRelease(titaniumBrush);
        SafeRelease(stops);

        // Subtle outer rim highlight & antenna lines
        brush->SetColor(D2D1::ColorF(0xFFFFFF, 0.18f));
        rt->DrawRoundedRectangle(D2D1::RoundedRect(layout.chassis, layout.chassisRadius, layout.chassisRadius), brush, 1.0f);
        brush->SetColor(D2D1::ColorF(0x101114, 0.72f));
        float antTop = layout.chassis.top + S(58.0f);
        float antBot = layout.chassis.bottom - S(58.0f);
        rt->FillRectangle(D2D1::RectF(layout.chassis.left, antTop, layout.bezel.left, antTop + S(2.5f)), brush);
        rt->FillRectangle(D2D1::RectF(layout.bezel.right, antTop, layout.chassis.right, antTop + S(2.5f)), brush);
        rt->FillRectangle(D2D1::RectF(layout.chassis.left, antBot, layout.bezel.left, antBot + S(2.5f)), brush);
        rt->FillRectangle(D2D1::RectF(layout.bezel.right, antBot, layout.chassis.right, antBot + S(2.5f)), brush);

        // 5. Glossy black inner glass bezel + ear speaker slit
        brush->SetColor(D2D1::ColorF(0x050507));
        rt->FillRoundedRectangle(D2D1::RoundedRect(layout.bezel, layout.bezelRadius, layout.bezelRadius), brush);
        float spkCx = (layout.bezel.left + layout.bezel.right) * 0.5f;
        float spkY = layout.bezel.top + (layout.screen.top - layout.bezel.top) * 0.42f;
        brush->SetColor(D2D1::ColorF(0x1D1E24));
        rt->FillRoundedRectangle(D2D1::RoundedRect(D2D1::RectF(spkCx - S(20), spkY - S(1.4f), spkCx + S(20), spkY + S(1.4f)), S(1.4f), S(1.4f)), brush);

        // 6. Clipped Rounded iPhone Screen
        ID2D1RoundedRectangleGeometry* clipGeo = nullptr;
        ID2D1Layer* clipLayer = nullptr;
        bool clipped = false;
        if (SUCCEEDED(d2dFactory->CreateRoundedRectangleGeometry(
                D2D1::RoundedRect(layout.screen, layout.screenRadius, layout.screenRadius), &clipGeo)) &&
            SUCCEEDED(rt->CreateLayer(nullptr, &clipLayer))) {
            rt->PushLayer(D2D1::LayerParameters(layout.screen, clipGeo), clipLayer);
            clipped = true;
        }

        brush->SetColor(D2D1::ColorF(0x000000));
        rt->FillRectangle(layout.screen, brush);

        if (screenBmp) {
            rt->DrawBitmap(screenBmp, layout.screen, 1.0f, D2D1_BITMAP_INTERPOLATION_MODE_LINEAR);
        }

        if (!screenBmp || !panelOn.load() || !videoConnected.load()) {
            brush->SetColor(D2D1::ColorF(0x0B0D12, screenBmp ? 0.78f : 1.0f));
            rt->FillRectangle(layout.screen, brush);
            brush->SetColor(D2D1::ColorF(0x9CA3AF));
            const wchar_t* msg = !videoConnected.load()
                ? L"Waiting for iDroid link..."
                : (!panelOn.load() ? L"Display Asleep\nPress Side Button (Ctrl+L)"
                                   : L"Waiting for iOS framebuffer...");
            if (fontOverlay) {
                rt->DrawText(msg, static_cast<UINT32>(wcslen(msg)), fontOverlay, layout.screen, brush);
            }
        }

        if (flashAlpha > 0.01f) {
            brush->SetColor(D2D1::ColorF(0xFFFFFF, flashAlpha));
            rt->FillRectangle(layout.screen, brush);
        }

        if (clipped) rt->PopLayer();
        SafeRelease(clipLayer);
        SafeRelease(clipGeo);

        // 7. Floating macOS-style toast
        if (!toastText.empty() && GetTickCount() < toastUntilTick) {
            float tw = std::min(sz.width - S(32.0f), std::max(S(120.0f), static_cast<float>(toastText.size()) * S(6.8f) + S(24.0f)));
            D2D1_RECT_F tr = D2D1::RectF((sz.width - tw) * 0.5f, sz.height - S(42.0f), (sz.width + tw) * 0.5f, sz.height - S(16.0f));
            brush->SetColor(D2D1::ColorF(0x1E2028, 0.94f));
            rt->FillRoundedRectangle(D2D1::RoundedRect(tr, S(13), S(13)), brush);
            brush->SetColor(D2D1::ColorF(0xFFFFFF, 0.16f));
            rt->DrawRoundedRectangle(D2D1::RoundedRect(tr, S(13), S(13)), brush, 1.0f);
            brush->SetColor(D2D1::ColorF(0xF3F4F6));
            if (fontBtn) {
                rt->DrawText(toastText.c_str(), static_cast<UINT32>(toastText.size()), fontBtn, tr, brush);
            }
        }

        SafeRelease(brush);

        HRESULT hr = rt->EndDraw();
        if (hr == D2DERR_RECREATE_TARGET) {
            DiscardDeviceResources();
        }
    }

    void ScreenCoords(float px, float py, float& nx, float& ny) const {
        float w = std::max(1.0f, layout.screen.right - layout.screen.left);
        float h = std::max(1.0f, layout.screen.bottom - layout.screen.top);
        nx = std::max(0.0f, std::min(1.0f, (px - layout.screen.left) / w));
        ny = std::max(0.0f, std::min(1.0f, (py - layout.screen.top) / h));
    }

    void ExecuteButton(HitId id) {
        switch (id) {
            case HitId::BtnHome:
            case HitId::HwAction:
                ShowToast(L"Home");
                PerformSwipe(0.5f, 0.985f, 0.5f, 0.40f, 200);
                break;
            case HitId::BtnSwitcher:
                ShowToast(L"App Switcher");
                PerformSwipe(0.5f, 0.985f, 0.5f, 0.62f, 240, 240);
                break;
            case HitId::BtnCC:
                ShowToast(L"Control Center");
                PerformSwipe(0.88f, 0.015f, 0.88f, 0.45f, 200);
                break;
            case HitId::BtnShot:
                SaveScreenshotPng();
                break;
            case HitId::BtnScale:
                CycleQuality();
                break;
            case HitId::BtnPin:
                ToggleTopmost();
                break;
            case HitId::HwPower:
                TapConsumerKey(kUsagePower, L"Side Button");
                break;
            case HitId::HwVolUp:
                TapConsumerKey(kUsageVolUp, L"Volume Up");
                break;
            case HitId::HwVolDown:
                TapConsumerKey(kUsageVolDown, L"Volume Down");
                break;
            default:
                break;
        }
    }

    void ShowContextMenu(int screenX, int screenY) {
        HMENU menu = CreatePopupMenu();
        AppendMenuW(menu, MF_STRING, kCmdHome, L"Home\tCtrl+Shift+H");
        AppendMenuW(menu, MF_STRING, kCmdSwitcher, L"App Switcher");
        AppendMenuW(menu, MF_STRING, kCmdCC, L"Control Center");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, kCmdPower, L"Side / Power Button\tCtrl+L");
        AppendMenuW(menu, MF_STRING, kCmdVolUp, L"Volume Up\tCtrl+Up");
        AppendMenuW(menu, MF_STRING, kCmdVolDown, L"Volume Down\tCtrl+Down");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING, kCmdShot, L"Save Screenshot (PNG)\tCtrl+S");
        int d = scaleDiv.load();
        AppendMenuW(menu, MF_STRING | (d >= 3 ? MF_CHECKED : 0), kCmdQualityFast, L"Stream: Fast (390p)");
        AppendMenuW(menu, MF_STRING | (d == 2 ? MF_CHECKED : 0), kCmdQualityHd, L"Stream: HD (585p)");
        AppendMenuW(menu, MF_STRING | (d == 1 ? MF_CHECKED : 0), kCmdQualityFull, L"Stream: Full Native (1170p)");
        AppendMenuW(menu, MF_SEPARATOR, 0, nullptr);
        AppendMenuW(menu, MF_STRING | (alwaysOnTop ? MF_CHECKED : 0), kCmdTopmost, L"Always on Top");

        UINT cmd = TrackPopupMenu(menu, TPM_RETURNCMD | TPM_RIGHTBUTTON, screenX, screenY, 0, hwnd, nullptr);
        DestroyMenu(menu);
        switch (cmd) {
            case kCmdHome: ExecuteButton(HitId::BtnHome); break;
            case kCmdSwitcher: ExecuteButton(HitId::BtnSwitcher); break;
            case kCmdCC: ExecuteButton(HitId::BtnCC); break;
            case kCmdPower: ExecuteButton(HitId::HwPower); break;
            case kCmdVolUp: ExecuteButton(HitId::HwVolUp); break;
            case kCmdVolDown: ExecuteButton(HitId::HwVolDown); break;
            case kCmdShot: ExecuteButton(HitId::BtnShot); break;
            case kCmdQualityFast: SetQualityDiv(3); break;
            case kCmdQualityHd: SetQualityDiv(2); break;
            case kCmdQualityFull: SetQualityDiv(1); break;
            case kCmdTopmost: ExecuteButton(HitId::BtnPin); break;
            default: break;
        }
    }

    LRESULT HandleMessage(UINT msg, WPARAM wp, LPARAM lp) {
        switch (msg) {
            case WM_DPICHANGED: {
                UINT newDpi = HIWORD(wp);
                dpiScale = static_cast<float>(newDpi) / 96.0f;
                RecreateFonts();
                auto* suggested = reinterpret_cast<const RECT*>(lp);
                SetWindowPos(hwnd, nullptr, suggested->left, suggested->top,
                             suggested->right - suggested->left, suggested->bottom - suggested->top,
                             SWP_NOZORDER | SWP_NOACTIVATE);
                InvalidateRect(hwnd, nullptr, FALSE);
                return 0;
            }

            case WM_SIZING: {
                // Keep window snug to iPhone aspect ratio when dragging corners/edges
                auto* rc = reinterpret_cast<RECT*>(lp);
                RECT wr{}, cr{};
                GetWindowRect(hwnd, &wr);
                GetClientRect(hwnd, &cr);
                int chromeW = (wr.right - wr.left) - (cr.right - cr.left);
                int chromeH = (wr.bottom - wr.top) - (cr.bottom - cr.top);
                float aspect = (latestW > 0 && latestH > 0)
                    ? static_cast<float>(latestW) / static_cast<float>(latestH)
                    : (1170.0f / 2532.0f);
                // Exact outer chassis aspect ratio including proportional bezel (2.5%) + titanium rim (1%)
                float chassisAspect = (1.07f * aspect) / (1.0f + 0.07f * aspect);
                float extraW = S(25.0f) + chromeW;
                float extraH = S(54.0f) + chromeH;

                int w = rc->right - rc->left;
                int h = rc->bottom - rc->top;
                if (wp == WMSZ_LEFT || wp == WMSZ_RIGHT) {
                    int targetH = static_cast<int>((w - extraW) / chassisAspect + extraH);
                    rc->bottom = rc->top + std::max(static_cast<int>(S(540)), targetH);
                } else {
                    int targetW = static_cast<int>((h - extraH) * chassisAspect + extraW);
                    targetW = std::max(static_cast<int>(S(310)), targetW);
                    if (wp == WMSZ_TOPLEFT || wp == WMSZ_BOTTOMLEFT) {
                        rc->left = rc->right - targetW;
                    } else {
                        rc->right = rc->left + targetW;
                    }
                }
                return TRUE;
            }

            case WM_SIZE:
                if (rt) {
                    rt->Resize(D2D1::SizeU(LOWORD(lp), HIWORD(lp)));
                }
                InvalidateRect(hwnd, nullptr, FALSE);
                return 0;

            case WM_GETMINMAXINFO: {
                auto* mmi = reinterpret_cast<MINMAXINFO*>(lp);
                mmi->ptMinTrackSize.x = static_cast<LONG>(S(300));
                mmi->ptMinTrackSize.y = static_cast<LONG>(S(540));
                return 0;
            }

            case WM_PAINT:
                Render();
                ValidateRect(hwnd, nullptr);
                return 0;

            case WM_ERASEBKGND:
                return 1;

            case WM_USER_FRAME:
            case WM_USER_STATUS:
                InvalidateRect(hwnd, nullptr, FALSE);
                return 0;

            case WM_TIMER:
                if (wp == kTimerFps) {
                    currentFps = framesThisSec.exchange(0);
                    InvalidateRect(hwnd, nullptr, FALSE);
                } else if (wp == kTimerAnim) {
                    bool needMore = false;
                    if (flashAlpha > 0.01f) {
                        flashAlpha *= 0.78f;
                        if (flashAlpha < 0.01f) flashAlpha = 0.0f;
                        else needMore = true;
                    }
                    if (!toastText.empty() && GetTickCount() < toastUntilTick) {
                        needMore = true;
                    } else if (!toastText.empty()) {
                        toastText.clear();
                    }
                    InvalidateRect(hwnd, nullptr, FALSE);
                    if (!needMore) KillTimer(hwnd, kTimerAnim);
                }
                return 0;

            case WM_MOUSEMOVE: {
                float x = static_cast<float>(GET_X_LPARAM(lp));
                float y = static_cast<float>(GET_Y_LPARAM(lp));
                if (draggingScreen) {
                    DWORD now = GetTickCount();
                    if (now - lastMoveTick >= 10) {
                        lastMoveTick = now;
                        float nx, ny;
                        ScreenCoords(x, y, nx, ny);
                        SendTouch(1, nx, ny);
                    }
                    return 0;
                }
                HitId h = HitTest(x, y);
                if (h != hoverHit) {
                    hoverHit = h;
                    InvalidateRect(hwnd, nullptr, FALSE);
                }
                return 0;
            }

            case WM_SETCURSOR:
                if (LOWORD(lp) == HTCLIENT) {
                    SetCursor(LoadCursor(nullptr, hoverHit != HitId::None ? IDC_HAND : IDC_ARROW));
                    return TRUE;
                }
                break;

            case WM_LBUTTONDOWN: {
                float x = static_cast<float>(GET_X_LPARAM(lp));
                float y = static_cast<float>(GET_Y_LPARAM(lp));
                HitId h = HitTest(x, y);
                SetCapture(hwnd);
                if (h == HitId::Screen) {
                    draggingScreen = true;
                    float nx, ny;
                    ScreenCoords(x, y, nx, ny);
                    SendTouch(0, nx, ny);
                } else if (h != HitId::None) {
                    pressedHit = h;
                    InvalidateRect(hwnd, nullptr, FALSE);
                }
                return 0;
            }

            case WM_LBUTTONUP: {
                float x = static_cast<float>(GET_X_LPARAM(lp));
                float y = static_cast<float>(GET_Y_LPARAM(lp));
                if (GetCapture() == hwnd) ReleaseCapture();
                if (draggingScreen) {
                    draggingScreen = false;
                    float nx, ny;
                    ScreenCoords(x, y, nx, ny);
                    SendTouch(2, nx, ny);
                } else if (pressedHit != HitId::None) {
                    HitId target = pressedHit;
                    pressedHit = HitId::None;
                    InvalidateRect(hwnd, nullptr, FALSE);
                    if (HitTest(x, y) == target) {
                        ExecuteButton(target);
                    }
                }
                return 0;
            }

            case WM_CAPTURECHANGED:
                if (draggingScreen) {
                    draggingScreen = false;
                    SendTouch(3, 0.5f, 0.5f);
                }
                pressedHit = HitId::None;
                return 0;

            case WM_MOUSEWHEEL: {
                DWORD now = GetTickCount();
                if (now - lastWheelTick < 100) return 0;
                POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
                ScreenToClient(hwnd, &pt);
                if (PointInRect(static_cast<float>(pt.x), static_cast<float>(pt.y), layout.screen)) {
                    lastWheelTick = now;
                    float nx, ny;
                    ScreenCoords(static_cast<float>(pt.x), static_cast<float>(pt.y), nx, ny);
                    short delta = GET_WHEEL_DELTA_WPARAM(wp);
                    float dy = (delta < 0) ? -0.15f : 0.15f;
                    float ny2 = std::max(0.05f, std::min(0.95f, ny + dy));
                    PerformSwipe(nx, ny, nx, ny2, 100);
                }
                return 0;
            }

            case WM_RBUTTONUP: {
                POINT pt{GET_X_LPARAM(lp), GET_Y_LPARAM(lp)};
                ClientToScreen(hwnd, &pt);
                ShowContextMenu(pt.x, pt.y);
                return 0;
            }

            case WM_KEYDOWN: {
                bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                bool shift = (GetKeyState(VK_SHIFT) & 0x8000) != 0;
                if (ctrl) {
                    if (shift && wp == 'H') { ExecuteButton(HitId::BtnHome); return 0; }
                    if (!shift && wp == 'L') { ExecuteButton(HitId::HwPower); return 0; }
                    if (!shift && wp == 'S') { ExecuteButton(HitId::BtnShot); return 0; }
                    if (wp == VK_UP) { ExecuteButton(HitId::HwVolUp); return 0; }
                    if (wp == VK_DOWN) { ExecuteButton(HitId::HwVolDown); return 0; }
                    return 0;
                }
                uint32_t usage = VkToHidUsage(wp, lp);
                if (usage) {
                    SendKey(kPageKeyboard, usage, true);
                    return 0;
                }
                break;
            }

            case WM_KEYUP: {
                bool ctrl = (GetKeyState(VK_CONTROL) & 0x8000) != 0;
                if (ctrl) return 0;
                uint32_t usage = VkToHidUsage(wp, lp);
                if (usage) {
                    SendKey(kPageKeyboard, usage, false);
                    return 0;
                }
                break;
            }

            case WM_DESTROY:
                KillTimer(hwnd, kTimerFps);
                KillTimer(hwnd, kTimerAnim);
                StopNetworking();
                DiscardDeviceResources();
                PostQuitMessage(0);
                return 0;
        }
        return DefWindowProcW(hwnd, msg, wp, lp);
    }
};

LRESULT CALLBACK WndProc(HWND hwnd, UINT msg, WPARAM wp, LPARAM lp) {
    MaclessSimApp* app = nullptr;
    if (msg == WM_NCCREATE) {
        auto* cs = reinterpret_cast<CREATESTRUCTW*>(lp);
        app = static_cast<MaclessSimApp*>(cs->lpCreateParams);
        SetWindowLongPtrW(hwnd, GWLP_USERDATA, reinterpret_cast<LONG_PTR>(app));
        app->hwnd = hwnd;
        UINT dpi = GetDpiForWindow(hwnd);
        if (dpi > 0) app->dpiScale = static_cast<float>(dpi) / 96.0f;
    } else {
        app = reinterpret_cast<MaclessSimApp*>(GetWindowLongPtrW(hwnd, GWLP_USERDATA));
    }
    return app ? app->HandleMessage(msg, wp, lp) : DefWindowProcW(hwnd, msg, wp, lp);
}

} // namespace

int WINAPI wWinMain(HINSTANCE hInstance, HINSTANCE, PWSTR, int) {
    SetProcessDpiAwarenessContext(DPI_AWARENESS_CONTEXT_PER_MONITOR_AWARE_V2);
    CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED);

    WSADATA wsa{};
    WSAStartup(MAKEWORD(2, 2), &wsa);

    MaclessSimApp app;
    int argc = 0;
    LPWSTR* argv = CommandLineToArgvW(GetCommandLineW(), &argc);
    if (argv) {
        for (int i = 1; i < argc; ++i) {
            std::wstring arg = argv[i];
            if (arg == L"--raw") {
                app.useTurboRelay = false;
            } else if (arg == L"--relay-port" && i + 1 < argc) {
                app.relayPort = _wtoi(argv[++i]);
                app.useTurboRelay = true;
            } else if (arg == L"--panel-port" && i + 1 < argc) {
                app.panelPort = _wtoi(argv[++i]);
            } else if (arg == L"--host" && i + 1 < argc) {
                std::wstring wh = argv[++i];
                app.host.clear();
                for (wchar_t ch : wh) app.host.push_back(static_cast<char>(ch));
            }
        }
        LocalFree(argv);
    }

    if (!app.InitGraphics()) {
        MessageBoxW(nullptr, L"Failed to initialize Direct2D / DirectWrite.", L"Macless Simulator", MB_ICONERROR);
        return 1;
    }

    const wchar_t* kClassName = L"MaclessSimulatorWindow";
    WNDCLASSEXW wc{};
    wc.cbSize = sizeof(wc);
    wc.style = CS_HREDRAW | CS_VREDRAW;
    wc.lpfnWndProc = WndProc;
    wc.hInstance = hInstance;
    wc.hCursor = LoadCursor(nullptr, IDC_ARROW);
    wc.lpszClassName = kClassName;
    RegisterClassExW(&wc);

    // Compute snug initial window size matching iPhone aspect ratio + minimal side padding
    RECT work{};
    SystemParametersInfoW(SPI_GETWORKAREA, 0, &work, 0);
    HDC hdc = GetDC(nullptr);
    float sysScale = hdc ? static_cast<float>(GetDeviceCaps(hdc, LOGPIXELSX)) / 96.0f : 1.0f;
    if (hdc) ReleaseDC(nullptr, hdc);
    app.dpiScale = sysScale;
    app.RecreateFonts();

    int workH = work.bottom - work.top;
    int clientH = std::min(static_cast<int>(860 * sysScale), static_cast<int>(workH * 0.88));
    double innerH = clientH - 54.0 * sysScale;
    double scrAspect = 1170.0 / 2532.0;
    double chassisAspect = (1.07 * scrAspect) / (1.0 + 0.07 * scrAspect);
    int clientW = std::max(static_cast<int>(310 * sysScale),
                           static_cast<int>(innerH * chassisAspect + 25.0 * sysScale));

    RECT adj{0, 0, clientW, clientH};
    AdjustWindowRectExForDpi(&adj, WS_OVERLAPPEDWINDOW, FALSE, 0, static_cast<UINT>(sysScale * 96.0f));
    int winW = adj.right - adj.left;
    int winH = adj.bottom - adj.top;
    int posX = work.left + ((work.right - work.left) - winW) / 2;
    int posY = work.top + ((work.bottom - work.top) - winH) / 2;

    HWND hwnd = CreateWindowExW(
        0, kClassName, L"iPhone \u2014 iOS 27 (Macless Simulator)",
        WS_OVERLAPPEDWINDOW,
        posX, posY, winW, winH,
        nullptr, nullptr, hInstance, &app);

    if (!hwnd) return 1;

    // Enable native Windows 11 dark title bar matching our macOS toolbar
    BOOL darkMode = TRUE;
    DwmSetWindowAttribute(hwnd, 20 /* DWMWA_USE_IMMERSIVE_DARK_MODE */, &darkMode, sizeof(darkMode));
    COLORREF captionColor = RGB(0x1F, 0x21, 0x28);
    DwmSetWindowAttribute(hwnd, 35 /* DWMWA_CAPTION_COLOR */, &captionColor, sizeof(captionColor));

    SetTimer(hwnd, kTimerFps, 1000, nullptr);
    app.StartNetworking();

    ShowWindow(hwnd, SW_SHOWNORMAL);
    UpdateWindow(hwnd);
    SetForegroundWindow(hwnd);

    MSG msg{};
    while (GetMessageW(&msg, nullptr, 0, 0) > 0) {
        TranslateMessage(&msg);
        DispatchMessageW(&msg);
    }

    SafeRelease(app.fontOverlay);
    SafeRelease(app.fontIcon);
    SafeRelease(app.fontBtn);
    SafeRelease(app.fontBadge);
    SafeRelease(app.fontSub);
    SafeRelease(app.fontTitle);
    SafeRelease(app.dwriteFactory);
    SafeRelease(app.d2dFactory);
    WSACleanup();
    CoUninitialize();
    return 0;
}
