-- referenz.pics: вход в аккаунт и F8 на сайт.
-- Скопировать в moonloader/referenz.pics.lua и нажать Ctrl+R.
-- /referenz — окно. /referenz update или /refupdate — проверка обновления.
-- Форумы — внутриигровой WebView2; HWND определяется без чтения памяти GTA.

script_name('referenz.pics')
script_author('referenz.pics')
script_version('2.86')
local SCRIPT_VERSION = tostring(thisScript().version or '')

local ffi = require 'ffi'
local inicfg = require 'inicfg'

local encoding_ok, encoding = pcall(require, 'encoding')
if encoding_ok then
  encoding.default = 'CP1251'
end

function ru(text)
  if encoding_ok then
    return encoding.UTF8:decode(text)
  end
  return text
end

local SITE = 'https://referenz.pics'

local cfg = inicfg.load({
  referenz = {
    username = '',
    password = '',
    token = '',
    host = 'referenz',
    imgbb = '',
    cefW = 720,
    cefH = 420,
    cefX = -1,
    cefY = -1,
    autoUpdate = '1',
    shotKey = 119,
  }
}, 'referenz')

if (cfg.referenz.host or '') == 'pixsafe' then
  cfg.referenz.host = 'referenz'
end

pcall(function()
  local old = inicfg.load({ lumina = {} }, 'lumina')
  if old.lumina and (not cfg.referenz.token or cfg.referenz.token == '') then
    cfg.referenz.username = old.lumina.username or ''
    cfg.referenz.password = old.lumina.password or ''
    cfg.referenz.token = old.lumina.token or ''
  end
end)

local thumbThread
local hub -- Shared by auth callbacks defined before the hub UI.
local authBusy = false
local activeUpload = nil
local httpJobs = {}
local ownedShots = {}
local shotSerial = 0
local busy = false
local hubWant = false
local dropHub = false
local f8Wait = false
local f8Clock = 0
local needClose = false
local authPending = { mode = '', user = '' }
local DLG_USER = 27531
local DLG_PASS = 27532
local WM_KEYDOWN = 0x0100
local VK_F8 = 0x77

local mim_ok, imgui = pcall(require, 'mimgui')
local old_imgui_ok, old_imgui = pcall(require, 'imgui')
if not mim_ok then imgui = nil end
if not old_imgui_ok then old_imgui = nil end

local ui = { ready = false, showClassic = false, msg = '' }
local uiDrawing = false
local uiActions = {}
local pendingUploads = {}
local PENDING_DIR = getWorkingDirectory() .. '\\referenz-pending'

function deferUiAction(fn, ...)
  if not uiDrawing then return false end
  if #uiActions < 64 then
    uiActions[#uiActions + 1] = {fn = fn, args = {...}, count = select('#', ...)}
  end
  return true
end

function flushUiActions()
  if uiDrawing then return end
  local pending = uiActions
  uiActions = {}
  for _, action in ipairs(pending) do
    local ok, err = pcall(action.fn, unpack(action.args, 1, action.count))
    if not ok then
      ui.renderError = tostring(err)
      print('[referenz.pics] UI action error: ' .. tostring(err))
    end
  end
end

if imgui then
  ui.show = imgui.new.bool(false)
  ui.user = imgui.new.char[64]()
  ui.pass = imgui.new.char[64]()
  ui.imgbb = imgui.new.char[80]()
  ui.albumTitle = imgui.new.char[81]()
  ui.albumDesc = imgui.new.char[281]()
  ui.hub = imgui.new.bool(false)
  ui.cefBar = imgui.new.bool(true)
  ui.rail = imgui.new.bool(true)
  ui.side = imgui.new.bool(true)
  ui.autoUpdate = imgui.new.bool(tostring(cfg.referenz.autoUpdate or '1') ~= '0')
  pcall(ffi.fill, ui.imgbb, 80)
  ui.ready = 'mimgui'
elseif old_imgui then
  ui.userC = old_imgui.ImBuffer(64)
  ui.passC = old_imgui.ImBuffer(64)
  ui.imgbbC = old_imgui.ImBuffer(80)
  ui.ready = 'imgui'
end

ffi.cdef[[
typedef unsigned long DWORD;
typedef unsigned int UINT;
typedef unsigned long ULONG;

typedef struct _FILETIME { DWORD dwLowDateTime; DWORD dwHighDateTime; } FILETIME;
typedef struct _WIN32_FIND_DATAA {
  DWORD dwFileAttributes;
  FILETIME ftCreationTime;
  FILETIME ftLastWriteTime;
  FILETIME ftLastAccessTime;
  DWORD nFileSizeHigh;
  DWORD nFileSizeLow;
  DWORD dwReserved0;
  DWORD dwReserved1;
  char cFileName[260];
  char cAlternateFileName[14];
} WIN32_FIND_DATAA;
void* FindFirstFileA(const char*, WIN32_FIND_DATAA*);
int FindNextFileA(void*, WIN32_FIND_DATAA*);
int FindClose(void*);

typedef struct tagRECT { long left; long top; long right; long bottom; } RECT;
typedef struct tagBITMAPINFOHEADER {
  DWORD biSize;
  long biWidth;
  long biHeight;
  unsigned short biPlanes;
  unsigned short biBitCount;
  DWORD biCompression;
  DWORD biSizeImage;
  long biXPelsPerMeter;
  long biYPelsPerMeter;
  DWORD biClrUsed;
  DWORD biClrImportant;
} BITMAPINFOHEADER;
void* GetForegroundWindow();
void* FindWindowA(const char*, const char*);
void* GetDC(void*);
int ReleaseDC(void*, void*);
int GetClientRect(void*, RECT*);
void* CreateCompatibleDC(void*);
void* CreateCompatibleBitmap(void*, int, int);
void* SelectObject(void*, void*);
int BitBlt(void*, int, int, int, int, void*, int, int, unsigned long);
int DeleteObject(void*);
int DeleteDC(void*);
int GetDIBits(void*, void*, unsigned int, unsigned int, void*, BITMAPINFOHEADER*, unsigned int);
void GetSystemTimeAsFileTime(FILETIME*);
unsigned long long GetTickCount64(void);
int MultiByteToWideChar(unsigned int, DWORD, const char*, int, unsigned short*, int);
int MoveFileExW(const unsigned short*, const unsigned short*, DWORD);
int IsIconic(void*);
void GdiplusShutdown(void*);

typedef struct {
  unsigned int GdiplusVersion;
  void* DebugEventCallback;
  int SuppressBackgroundThread;
  int SuppressExternalCodecs;
} GdiplusStartupInput;
int GdiplusStartup(void** token, const GdiplusStartupInput* input, void* output);
int GdipCreateBitmapFromHBITMAP(void* hbm, void* hpal, void** bitmap);
int GdipSaveImageToFile(void* image, const unsigned short* filename, const unsigned char* clsidEncoder, void* encoderParams);
int GdipDisposeImage(void* image);

typedef void* HINTERNET;
HINTERNET InternetOpenA(const char*, DWORD, const char*, const char*, DWORD);
HINTERNET InternetConnectA(HINTERNET, const char*, unsigned short, const char*, const char*, DWORD, DWORD, DWORD);
HINTERNET HttpOpenRequestA(HINTERNET, const char*, const char*, const char*, const char*, const char**, DWORD, DWORD);
int HttpSendRequestA(HINTERNET, const char*, DWORD, void*, DWORD);
int InternetReadFile(HINTERNET, void*, DWORD, DWORD*);
int InternetCloseHandle(HINTERNET);
int InternetSetOptionA(HINTERNET, DWORD, void*, DWORD);
DWORD GetLastError();

HINTERNET WinHttpOpen(const unsigned short*, DWORD, const unsigned short*, const unsigned short*, DWORD);
HINTERNET WinHttpConnect(HINTERNET, const unsigned short*, unsigned short, DWORD);
HINTERNET WinHttpOpenRequest(HINTERNET, const unsigned short*, const unsigned short*, const unsigned short*, const unsigned short*, const unsigned short**, DWORD);
int WinHttpSetOption(HINTERNET, DWORD, void*, DWORD);
int WinHttpSendRequest(HINTERNET, const unsigned short*, DWORD, void*, DWORD, DWORD, DWORD);
int WinHttpReceiveResponse(HINTERNET, void*);
int WinHttpQueryHeaders(HINTERNET, DWORD, const unsigned short*, void*, DWORD*, DWORD*);
int HttpQueryInfoA(HINTERNET, DWORD, void*, DWORD*, DWORD*);
int WinHttpReadData(HINTERNET, void*, DWORD, DWORD*);
int WinHttpCloseHandle(HINTERNET);
]]

local wininet = ffi.load('wininet')
local kernel32 = ffi.load('kernel32')
local user32 = ffi.load('user32')
local gdi32 = ffi.load('gdi32')
local gdiplus = nil
local gdipToken = ffi.new('void*[1]')
local jpegClsid = ffi.new('unsigned char[16]', {
  0x01, 0xF4, 0x7C, 0x55, 0x04, 0x1A, 0xD3, 0x11,
  0x9A, 0x73, 0x00, 0x00, 0xF8, 0x1E, 0xF3, 0x2E
})
pcall(function()
  gdiplus = ffi.load('gdiplus')
  local input = ffi.new('GdiplusStartupInput')
  input.GdiplusVersion = 1
  if gdiplus.GdiplusStartup(gdipToken, input, nil) ~= 0 then
    gdiplus = nil
  end
end)
local winhttp = nil
pcall(function()
  winhttp = ffi.load('winhttp')
end)

local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'

function b64encode(data)
  local out = {}
  for i = 1, #data, 3 do
    local a, b, c = data:byte(i, i + 2)
    b = b or 0
    c = c or 0
    local n = a * 65536 + b * 256 + c
    local c1 = math.floor(n / 262144) % 64 + 1
    local c2 = math.floor(n / 4096) % 64 + 1
    local c3 = math.floor(n / 64) % 64 + 1
    local c4 = n % 64 + 1
    if not data:byte(i + 1) then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. '=='
    elseif not data:byte(i + 2) then
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. '='
    else
      out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. B64:sub(c4, c4)
    end
  end
  return table.concat(out)
end

function chat(text)
  if deferUiAction(chat, text) then return end
  pcall(function()
    if sampAddChatMessage then
      sampAddChatMessage(ru('[referenz.pics] ' .. tostring(text or '')), 0xFFE4C15A)
    end
  end)
end

function wide(str)
  str = tostring(str or '')
  local cp, flags = 65001, 8 -- UTF-8, reject invalid bytes before falling back to Windows ANSI.
  local n = kernel32.MultiByteToWideChar(cp, flags, str, #str, nil, 0)
  if n == 0 and #str > 0 then
    cp, flags = 0, 0
    n = kernel32.MultiByteToWideChar(cp, flags, str, #str, nil, 0)
  end
  local buf = ffi.new('unsigned short[?]', n + 1)
  if n > 0 then kernel32.MultiByteToWideChar(cp, flags, str, #str, buf, n) end
  return buf
end

function monotime()
  return tonumber(kernel32.GetTickCount64()) / 1000
end

function lastErr()
  return tonumber(kernel32.GetLastError()) or 0
end

function parseUrl(url)
  local scheme, rest = url:match('^(https?)://(.+)$')
  if not scheme then return nil end
  local hostport, path = rest:match('^([^/]+)(/.*)$')
  if not hostport then
    hostport, path = rest, '/'
  end
  local host, port = hostport:match('^([^:]+):(%d+)$')
  if not host then
    host, port = hostport, (scheme == 'https' and 443 or 80)
  end
  return scheme, host, tonumber(port), path
end

function httpWinHttp(method, scheme, host, port, path, headers, body)
  if not winhttp then return nil, 'winhttp' end
  body = body or ''
  headers = headers or ''
  local hOpen = winhttp.WinHttpOpen(wide('referenz.pics'), 0, nil, nil, 0)
  if hOpen == nil then return nil, 'open ' .. lastErr() end
  local proto = ffi.new('DWORD[1]', 0x00000080 + 0x00000200 + 0x00000800)
  winhttp.WinHttpSetOption(hOpen, 84, proto, 4)
  local timeout = ffi.new('DWORD[1]', 20000)
  winhttp.WinHttpSetOption(hOpen, 3, timeout, 4)
  winhttp.WinHttpSetOption(hOpen, 5, timeout, 4)
  winhttp.WinHttpSetOption(hOpen, 6, timeout, 4)
  local hConn = winhttp.WinHttpConnect(hOpen, wide(host), port, 0)
  if hConn == nil then
    winhttp.WinHttpCloseHandle(hOpen)
    return nil, 'connect ' .. lastErr()
  end
  local reqFlags = 0
  if scheme == 'https' then reqFlags = 0x00800000 end
  local hReq = winhttp.WinHttpOpenRequest(hConn, wide(method), wide(path), nil, nil, nil, reqFlags)
  if hReq == nil then
    winhttp.WinHttpCloseHandle(hConn)
    winhttp.WinHttpCloseHandle(hOpen)
    return nil, 'request ' .. lastErr()
  end
  local blen = #body
  local payload = nil
  if blen > 0 then
    payload = ffi.new('char[?]', blen)
    ffi.copy(payload, body)
  end
  local hdr = nil
  local hdrLen = 0
  if headers ~= '' then
    hdr = wide(headers .. '\r\n')
    hdrLen = -1
  end
  local ok = winhttp.WinHttpSendRequest(hReq, hdr, hdrLen, payload, blen, blen, 0)
  if ok == 0 then
    local err = lastErr()
    winhttp.WinHttpCloseHandle(hReq)
    winhttp.WinHttpCloseHandle(hConn)
    winhttp.WinHttpCloseHandle(hOpen)
    return nil, 'send ' .. tostring(err)
  end
  ok = winhttp.WinHttpReceiveResponse(hReq, nil)
  if ok == 0 then
    local err = lastErr()
    winhttp.WinHttpCloseHandle(hReq)
    winhttp.WinHttpCloseHandle(hConn)
    winhttp.WinHttpCloseHandle(hOpen)
    return nil, 'recv ' .. tostring(err)
  end
  local status = ffi.new('DWORD[1]')
  local statusLen = ffi.new('DWORD[1]', 4)
  winhttp.WinHttpQueryHeaders(hReq, 0x20000000 + 19, nil, status, statusLen, nil)
  local chunks, size, readError = {}, 0, nil
  local buf = ffi.new('char[8192]')
  local read = ffi.new('DWORD[1]')
  while true do
    if winhttp.WinHttpReadData(hReq, buf, 8192, read) == 0 then
      readError = 'read ' .. lastErr()
      break
    end
    if read[0] == 0 then break end
    size = size + tonumber(read[0])
    if size > 20 * 1024 * 1024 then readError = 'response too large'; break end
    chunks[#chunks + 1] = ffi.string(buf, read[0])
    if #chunks % 4 == 0 and coroutine.running() then wait(0) end
  end
  winhttp.WinHttpCloseHandle(hReq)
  winhttp.WinHttpCloseHandle(hConn)
  winhttp.WinHttpCloseHandle(hOpen)
  if readError then return nil, readError, tonumber(status[0]) end
  return table.concat(chunks), nil, tonumber(status[0])
end

function httpWininet(method, scheme, host, port, path, headers, body)
  body = body or ''
  headers = headers or ''
  local flags = 0x80000000 + 0x04000000 + 0x00400000
  if scheme == 'https' then flags = flags + 0x00800000 end
  local hOpen = wininet.InternetOpenA('Mozilla/5.0', 1, nil, nil, 0)
  if hOpen == nil then return nil, 'InternetOpen ' .. lastErr() end
  local timeout = ffi.new('DWORD[1]', 20000)
  wininet.InternetSetOptionA(hOpen, 2, timeout, 4)
  wininet.InternetSetOptionA(hOpen, 5, timeout, 4)
  wininet.InternetSetOptionA(hOpen, 6, timeout, 4)
  local hConn = wininet.InternetConnectA(hOpen, host, port, nil, nil, 3, 0, 0)
  if hConn == nil then
    wininet.InternetCloseHandle(hOpen)
    return nil, 'InternetConnect ' .. lastErr()
  end
  local hReq = wininet.HttpOpenRequestA(hConn, method, path, 'HTTP/1.1', nil, nil, flags, 0)
  if hReq == nil then
    wininet.InternetCloseHandle(hConn)
    wininet.InternetCloseHandle(hOpen)
    return nil, 'HttpOpenRequest ' .. lastErr()
  end
  local blen = #body
  local payload = nil
  if blen > 0 then
    payload = ffi.new('char[?]', blen)
    ffi.copy(payload, body)
  end
  local hdr = headers ~= '' and (headers .. '\r\n') or ''
  local ok = wininet.HttpSendRequestA(hReq, hdr, #hdr, payload, blen)
  local status = ffi.new('DWORD[1]')
  local statusLen = ffi.new('DWORD[1]', 4)
  if ok ~= 0 then wininet.HttpQueryInfoA(hReq, 0x20000000 + 19, status, statusLen, nil) end
  local chunks, size, readError = {}, 0, nil
  if ok ~= 0 then
    local buf = ffi.new('char[4096]')
    local read = ffi.new('DWORD[1]')
    while true do
      if wininet.InternetReadFile(hReq, buf, 4096, read) == 0 then readError = 'read ' .. lastErr(); break end
      if read[0] == 0 then break end
      size = size + tonumber(read[0])
      if size > 20 * 1024 * 1024 then readError = 'response too large'; break end
      chunks[#chunks + 1] = ffi.string(buf, read[0])
    end
  end
  local err = lastErr()
  wininet.InternetCloseHandle(hReq)
  wininet.InternetCloseHandle(hConn)
  wininet.InternetCloseHandle(hOpen)
  if ok == 0 then return nil, 'HttpSendRequest ' .. tostring(err) end
  if readError then return nil, readError, tonumber(status[0]) end
  return table.concat(chunks), nil, tonumber(status[0])
end

function httpPost(url, headers, body)
  local handled, response, err, code = httpAsync('POST', url, headers, body)
  if handled then return response, err, code end
  local scheme, host, port, path = parseUrl(url)
  if not host then return nil, 'bad url' end
  -- A failed POST may already have been processed. Retrying it can create duplicates.
  if winhttp then return httpWinHttp('POST', scheme, host, port, path, headers, body) end
  return httpWininet('POST', scheme, host, port, path, headers, body)
end

function httpGet(url, headers)
  local handled, response, err, code = httpAsync('GET', url, headers, '')
  if handled then return response, err, code end
  local scheme, host, port, path = parseUrl(url)
  if not host then return nil, 'bad url' end
  if winhttp then
    local body, err, status = httpWinHttp('GET', scheme, host, port, path, headers, '')
    if body ~= nil then return body, err, status end
  end
  return httpWininet('GET', scheme, host, port, path, headers, '')
end

function jsonEscape(s)
  local escapes = { ['"'] = '\\"', ['\\'] = '\\\\', ['\b'] = '\\b', ['\f'] = '\\f', ['\n'] = '\\n', ['\r'] = '\\r', ['\t'] = '\\t' }
  return (tostring(s or ''):gsub('[%z\1-\31\\"]', function(c)
    return escapes[c] or string.format('\\u%04x', c:byte())
  end))
end

function parseJson(text)
  if type(text) ~= 'string' or text == '' then return nil end
  if type(decodeJson) == 'function' then
    local ok, data = pcall(decodeJson, text)
    if ok and type(data) == 'table' then return data end
    return nil
  end
  local ok, json = pcall(require, 'dkjson')
  if ok and type(json) == 'table' and type(json.decode) == 'function' then
    local parsed, data = pcall(json.decode, text)
    if parsed and type(data) == 'table' then return data end
  end
  return nil
end

function setBuf(buf, str, cap)
  ffi.fill(buf, cap)
  str = tostring(str or '')
  if #str > cap - 1 then str = str:sub(1, cap - 1) end
  ffi.copy(buf, str)
end

function saveCfg()
  if deferUiAction(saveCfg) then return end
  pcall(inicfg.save, cfg, 'referenz')
end

function loggedIn()
  return cfg.referenz.token and cfg.referenz.token ~= ''
end

function useImgbb()
  return (cfg.referenz.host or '') == 'imgbb'
end

function imgbbKey()
  return tostring(cfg.referenz.imgbb or ''):gsub('%s+', '')
end

function remoteName()
  if useImgbb() then return 'ImgBB' end
  return 'сайт'
end

function validShotKey(vk)
  return type(vk) == 'number' and vk == math.floor(vk) and vk >= 8 and vk <= 255
    and vk ~= 16 and vk ~= 17 and vk ~= 18 and vk ~= 91 and vk ~= 92
    and not (vk >= 160 and vk <= 165)
end

function shotKey()
  local vk = tonumber(cfg.referenz.shotKey)
  return validShotKey(vk) and vk or VK_F8
end

function shotKeyLabel(vk)
  vk = vk or shotKey()
  if vk >= 112 and vk <= 135 then return 'F' .. tostring(vk - 111) end
  if vk >= 48 and vk <= 90 and (vk <= 57 or vk >= 65) then return string.char(vk) end
  if vk >= 96 and vk <= 105 then return 'Num ' .. tostring(vk - 96) end
  local names = {[8]='Backspace',[9]='Tab',[13]='Enter',[19]='Pause',[20]='Caps Lock',[27]='Esc',[32]='Пробел',[33]='Page Up',[34]='Page Down',[35]='End',[36]='Home',[37]='Left',[38]='Up',[39]='Right',[40]='Down',[45]='Insert',[46]='Delete',[106]='Num *',[107]='Num +',[109]='Num -',[110]='Num .',[111]='Num /'}
  return names[vk] or ('Клавиша ' .. tostring(vk))
end

function applyShotKey()
  if not ui.pendingShotKey then return end
  cfg.referenz.shotKey = ui.pendingShotKey
  ui.pendingShotKey = nil
  saveCfg()
end

function shotInputBlocked()
  if ui.textInputActive then return true end
  if keyDown(0x10) or keyDown(0x11) or keyDown(0x12) then return true end
  for _, check in ipairs({sampIsChatInputActive or false, sampIsDialogActive or false}) do
    if type(check) == 'function' then
      local ok, active = pcall(check)
      if ok and (active == true or active == 1) then return true end
    end
  end
  return false
end

function syncSettings()
  if deferUiAction(syncSettings) then return end
  if not loggedIn() then return end
  local host = useImgbb() and 'imgbb' or 'referenz'
  local imgbb = imgbbKey()
  if host == 'imgbb' and imgbb == '' then return end
  lua_thread.create(function()
    httpPost(
      SITE .. '/api/settings',
      'Content-Type: application/json\r\nAuthorization: Bearer ' .. tostring(cfg.referenz.token),
      '{"uploadHost":"' .. host .. '","imgbbKey":"' .. jsonEscape(imgbb) .. '"}'
    )
  end)
end

function setHost(name)
  if deferUiAction(setHost, name) then return end
  if name == 'imgbb' then
    cfg.referenz.host = 'imgbb'
  else
    cfg.referenz.host = 'referenz'
  end
  saveCfg()
  syncSettings()
  if ui.hub and ui.hub[0] then loadHub() end
end

function grabImgbb()
  pcall(function()
    if ui.ready == 'mimgui' and ui.imgbb then
      cfg.referenz.imgbb = ffi.string(ui.imgbb):gsub('%s+', '')
    elseif ui.ready == 'imgui' and ui.imgbbC then
      cfg.referenz.imgbb = tostring(ui.imgbbC.v or ''):gsub('%s+', '')
    end
  end)
  saveCfg()
  return imgbbKey()
end

function fillAuthFields()
  if ui.ready == 'mimgui' then
    setBuf(ui.user, cfg.referenz.username, 64)
    setBuf(ui.pass, cfg.referenz.password, 64)
    setBuf(ui.imgbb, cfg.referenz.imgbb, 80)
  elseif ui.ready == 'imgui' then
    ui.userC.v = cfg.referenz.username or ''
    ui.passC.v = cfg.referenz.password or ''
    ui.imgbbC.v = cfg.referenz.imgbb or ''
  end
end

function readAuthFields()
  if ui.ready == 'mimgui' then
    return ffi.string(ui.user), ffi.string(ui.pass)
  end
  if ui.ready == 'imgui' then
    return ui.userC.v, ui.passC.v
  end
  return '', ''
end

local mouseHold = false
local setUiMouse
local loginJob = nil
local wantCefClose = false
local texFlag = ffi.new('int[1]')
local texLen = ffi.new('int[1]')
local texBuf = ffi.new('uint8_t[?]', 4 * 1024 * 1024)

function closeWindow()
  if deferUiAction(closeWindow) then return end
  ui.keyCapture = false
  grabImgbb()
  syncSettings()
  if ui.ready == 'mimgui' then
    ui.show[0] = false
    mouseHold = false
  else
    ui.showClassic = false
  end
end

function windowOpen()
  if authPending.dialog then return true end
  if ui.ready == 'mimgui' and ui.show then
    return ui.show[0] and true or false
  end
  return ui.showClassic and true or false
end

function finishAuth(resp, kind, username, password, quiet)
  local data = parseJson(resp)
  if not data then ui.msg = resp and 'Некорректный ответ сайта' or 'Нет связи с сайтом'; return false end
  if type(data.error) == 'string' then ui.msg = data.error; return false end
  local tok = data.apiToken
  if type(tok) ~= 'string' or not tok:match('^%w+$') then ui.msg = 'Не удалось войти'; return false end
  local account = type(data.user) == 'table' and data.user or data
  cfg.referenz.username = type(account.username) == 'string' and account.username or username
  cfg.referenz.password = password
  cfg.referenz.token = tok
  if account.uploadHost == 'imgbb' or account.uploadHost == 'referenz' then cfg.referenz.host = account.uploadHost end
  if type(account.imgbbKey) == 'string' then cfg.referenz.imgbb = account.imgbbKey end
  saveCfg()
  fillAuthFields()
  ui.msg = kind == 'register' and 'Аккаунт создан' or ('Вход: ' .. cfg.referenz.username)
  closeWindow()
  if not quiet then
    chat(ui.msg)
    hubWant = true
  end
  return true
end

function doAuth(kind, username, password, quiet)
  username = tostring(username or ''):gsub('^%s+', ''):gsub('%s+$', '')
  password = tostring(password or '')
  if username == '' or password == '' then
    ui.msg = 'Введите логин и пароль'
    return false
  end
  local payload = '{"username":"' .. jsonEscape(username) .. '","password":"' .. jsonEscape(password) .. '"}'
  local path = kind == 'register' and '/api/register' or '/api/login'
  local gen = hub.loginGen or 0
  local resp, err = httpPost(SITE .. path, 'Content-Type: application/json', payload)
  if gen ~= (hub.loginGen or 0) then return false end
  if not resp then
    ui.msg = 'Нет связи с сайтом' .. (err and (' (' .. err .. ')') or '')
    return false
  end
  return finishAuth(resp, kind, username, password, quiet)
end

function submitAuth(kind, user, pass)
  if authBusy then return end
  authBusy = true
  hub.loginGen = (hub.loginGen or 0) + 1
  if loginJob then pcall(function() loginJob.th:cancel(0) end); loginJob = nil end
  local gen = hub.loginGen or 0
  lua_thread.create(function()
    local ok = pcall(doAuth, kind, user, pass)
    if gen == (hub.loginGen or 0) then authBusy = false end
    if not ok and gen == (hub.loginGen or 0) then ui.msg = 'Не удалось выполнить вход' end
  end)
end

function startAuth(kind)
  if deferUiAction(startAuth, kind) then return end
  local user, pass = readAuthFields()
  submitAuth(kind, user, pass)
end

function openLoginWindow()
  if deferUiAction(openLoginWindow) then return end
  ui.msg = ''
  fillAuthFields()
  if ui.ready == 'mimgui' then
    ui.show[0] = true
    mouseHold = true
    return
  end
  if ui.ready == 'imgui' then
    ui.showClassic = true
    return
  end
  authPending.mode = 'login'
  authPending.user = ''
  authPending.dialog = DLG_USER
  sampShowDialog(DLG_USER, ru('referenz.pics'), ru('Введите логин'), ru('Далее'), ru('Отмена'), 1)
end

function doLogout()
  if deferUiAction(doLogout) then return end
  if thumbThread then pcall(function() thumbThread.th:cancel(0) end); thumbThread = nil end
  if loginJob then pcall(function() loginJob.th:cancel(0) end) end
  authBusy = false
  cfg.referenz.username = ''
  cfg.referenz.password = ''
  cfg.referenz.token = ''
  saveCfg()
  fillAuthFields()
  ui.msg = ''
  hub.loginGen = (hub.loginGen or 0) + 1
  loginJob = nil
  hub.shots, hub.albums, hub.sideShots, hub.albumShots = {}, {}, {}, {}
  hub.raw, hub.miss, hub.tex, hub.mem = {}, {}, {}, {}
  hub.texUsed, hub.texClock, hub.thumbWanted = {}, 0, nil
  hub.pendingId = nil
  texFlag[0] = 0
  hub.pick, hub.openAlbum, hub.sideAlbum = nil, nil, nil
  hub.loading, hub.albumBusy = false, false
  hub.photoBusy, hub.photoMsg, hub.newAlbumVis = false, '', 'private'
  dropHub = true
  hub.openLogin = true
  chat('Вы вышли')
end

local WIN_W = 400
local WIN_H = 560

local PAL = {
  gold = { 0.894, 0.757, 0.353, 1 },
  gold2 = { 0.953, 0.851, 0.541, 1 },
  ink = { 0.102, 0.078, 0.024, 1 },
  text = { 0.957, 0.937, 0.894, 1 },
  muted = { 0.608, 0.576, 0.525, 1 },
  bg = { 0.047, 0.047, 0.055, 0.97 },
  frame = { 0.082, 0.082, 0.094, 1 },
  hover = { 0.141, 0.129, 0.094, 1 },
  border = { 1, 1, 1, 0.08 },
  btn = { 0.894, 0.757, 0.353, 1 },
  btnH = { 0.957, 0.851, 0.541, 1 },
  btnA = { 0.72, 0.58, 0.20, 1 },
  ghost = { 0.141, 0.129, 0.094, 1 },
  err = { 1, 0.545, 0.545, 1 },
  ok = { 0.55, 0.86, 0.55, 1 },
}

function v4(lib, c)
  return lib.ImVec4(c[1], c[2], c[3], c[4] or 1)
end

function pushStyleMetric(lib, name, a, b)
  local id = lib.StyleVar and lib.StyleVar[name]
  if id == nil then return false end
  -- mimgui exposes two typed functions; old imgui uses PushStyleVar.
  local push = b ~= nil and lib.PushStyleVarVec2 or lib.PushStyleVarFloat
  push = push or lib.PushStyleVar
  if not push then return false end
  local value = b ~= nil and lib.ImVec2(a, b) or a
  return pcall(push, id, value)
end

function pushHardStyle(lib)
  local nCol, nVar = 0, 0
  local function col(name, c)
    if lib.Col and lib.Col[name] ~= nil then
      if pcall(lib.PushStyleColor, lib.Col[name], v4(lib, c)) then
        nCol = nCol + 1
      end
    end
  end
  local function var(name, a, b)
    if pushStyleMetric(lib, name, a, b) then nVar = nVar + 1 end
  end
  col('Text', PAL.text)
  col('TextDisabled', PAL.muted)
  col('WindowBg', PAL.bg)
  col('ChildBg', PAL.frame)
  col('PopupBg', PAL.bg)
  col('Border', PAL.border)
  col('FrameBg', PAL.frame)
  col('FrameBgHovered', PAL.hover)
  col('FrameBgActive', PAL.hover)
  col('TitleBg', PAL.bg)
  col('TitleBgActive', PAL.bg)
  col('Button', PAL.ghost)
  col('ButtonHovered', PAL.hover)
  col('ButtonActive', PAL.btnA)
  col('Header', PAL.ghost)
  col('HeaderHovered', PAL.hover)
  col('HeaderActive', PAL.hover)
  col('TextSelectedBg', { 0.894, 0.757, 0.353, 0.25 })
  col('Separator', PAL.border)
  col('CheckMark', PAL.gold)
  col('SliderGrab', PAL.gold)
  col('ScrollbarBg', PAL.bg)
  col('ScrollbarGrab', { 0.24, 0.23, 0.21, 1 })
  col('ScrollbarGrabHovered', PAL.muted)
  var('WindowRounding', 16)
  var('FrameRounding', 10)
  var('ChildRounding', 12)
  var('GrabRounding', 8)
  var('WindowBorderSize', 1)
  var('FrameBorderSize', 1)
  var('WindowPadding', 0, 0)
  var('FramePadding', 12, 8)
  var('ItemSpacing', 10, 8)
  var('ScrollbarSize', 10)
  return nCol, nVar
end

function popHardStyle(lib, nCol, nVar)
  if nCol > 0 then pcall(lib.PopStyleColor, nCol) end
  if nVar > 0 then pcall(lib.PopStyleVar, nVar) end
end

function windowFlags(lib)
  local f = 1 + 2 + 32
  if not mouseHold then f = f + 512 end
  pcall(function()
    local W = lib.WindowFlags
    if W then
      f = (W.NoTitleBar or 1) + (W.NoResize or 2) + (W.NoCollapse or 32)
      if not mouseHold then f = f + (W.NoMouseInputs or 512) end
    end
  end)
  return f
end

function goldBtn(lib, label, w, h)
  local n = 0
  if lib.PushStyleColor and lib.Col then
    if pcall(lib.PushStyleColor, lib.Col.Button, v4(lib, PAL.btn)) then n = n + 1 end
    if pcall(lib.PushStyleColor, lib.Col.ButtonHovered, v4(lib, PAL.btnH)) then n = n + 1 end
    if pcall(lib.PushStyleColor, lib.Col.ButtonActive, v4(lib, PAL.btnA)) then n = n + 1 end
    if pcall(lib.PushStyleColor, lib.Col.Text, v4(lib, PAL.ink)) then n = n + 1 end
  end
  local clicked = lib.Button(label, lib.ImVec2(w, h))
  if n > 0 then pcall(lib.PopStyleColor, n) end
  return clicked
end

function drawHostSwitch(lib, w, h)
  local cur = cfg.referenz.host or 'referenz'
  local function one(id, label)
    if cur == id then
      goldBtn(lib, label, w, h)
    elseif lib.Button(label, lib.ImVec2(w, h)) then
      grabImgbb()
      setHost(id)
      if id == 'imgbb' and imgbbKey() == '' then
        ui.msg = 'Вставьте ключ ImgBB'
        openLoginWindow()
      end
    end
  end
  one('referenz', 'referenz')
  if lib.SameLine then lib.SameLine(0, 6) end
  one('imgbb', 'ImgBB')
end

local LOGO_URL = 'https://raw.githubusercontent.com/andergr0ynd/referenz.pics/refs/heads/main/images/logo-256.png'
local LOGO_URL_CDN = 'https://cdn.jsdelivr.net/gh/andergr0ynd/referenz.pics@main/images/logo-256.png'
local LOGO_PATH = getWorkingDirectory() .. '\\images\\referenz-logo.png'
local FORUM_URL = 'https://www.blast.hk/threads/257840/#post-1696751'
local logo = {
  tex = nil,
  kick = false,
  fetched = false,
  busy = false,
  job = nil,
}

function ensureDir(path)
  if type(doesDirectoryExist) == 'function' and doesDirectoryExist(path) then return end
  if type(createDirectory) == 'function' then
    pcall(createDirectory, path)
    return
  end
  pcall(function() kernel32.CreateDirectoryA(path, nil) end)
end

function logoIsPng(path)
  local f = io.open(path, 'rb')
  if not f then return false end
  local head = f:read(8)
  local size = f:seek('end') or 0
  f:close()
  if not head or #head < 4 then return false end
  return head:byte(1) == 137 and head:byte(2) == 80 and head:byte(3) == 78 and head:byte(4) == 71 and size > 1500
end

function loadLogoTex()
  if logo.tex or not imgui then return end
  if not logoIsPng(LOGO_PATH) then return end
  local ok, tex = pcall(imgui.CreateTextureFromFile, LOGO_PATH)
  if ok and tex then logo.tex = tex end
end

function applyLogoPart()
  local part = LOGO_PATH .. '.part'
  if not logoIsPng(part) then
    pcall(os.remove, part)
    logo.busy = false
    return
  end
  pcall(os.remove, LOGO_PATH)
  if not os.rename(part, LOGO_PATH) then
    pcall(function()
      local src = io.open(part, 'rb')
      local dst = io.open(LOGO_PATH, 'wb')
      if src and dst then dst:write(src:read('*a')) end
      if src then src:close() end
      if dst then dst:close() end
      os.remove(part)
    end)
  else
    pcall(os.remove, part)
  end
  logo.busy = false
  logo.tex = nil
  loadLogoTex()
end

function fetchLogo()
  if logo.busy or logo.fetched then return end
  logo.fetched = true
  logo.busy = true
  ensureDir(getWorkingDirectory() .. '\\images')
  local part = LOGO_PATH .. '.part'
  pcall(os.remove, part)
  if type(downloadUrlToFile) == 'function' then
    local ml = require('moonloader')
    local ds = ml and ml.download_status
    logo.job = { done = false, ok = false, t0 = monotime(), url = 1 }
    local job = logo.job
    local urls = { LOGO_URL, LOGO_URL_CDN }
    pcall(downloadUrlToFile, urls[1] .. '?t=' .. tostring(os.time()), part, function(_, status)
      if not ds or not job then return end
      if status == ds.STATUS_ENDDOWNLOADDATA or status == ds.STATUSEX_ENDDOWNLOAD then
        job.done = true
        job.ok = true
      end
    end)
    return
  end
  lua_thread.create(function()
    local body = updateFetch and updateFetch({ LOGO_URL, LOGO_URL_CDN }, 1500) or nil
    if type(body) ~= 'string' or #body < 1500
      or body:byte(1) ~= 137 or body:byte(2) ~= 80 or body:byte(3) ~= 78 or body:byte(4) ~= 71 then
      logo.busy = false
      return
    end
    pcall(function()
      local f = io.open(part, 'wb')
      if f then
        f:write(body)
        f:close()
      end
    end)
    applyLogoPart()
  end)
end

function pumpLogo()
  local job = logo.job
  if not job then return end
  if job.done then
    logo.job = nil
    if job.ok then
      applyLogoPart()
    else
      pcall(os.remove, LOGO_PATH .. '.part')
      logo.busy = false
    end
    return
  end
  if monotime() - (job.t0 or 0) > 25 then
    logo.job = nil
    pcall(os.remove, LOGO_PATH .. '.part')
    logo.busy = false
  end
end

function kickLogo()
  if deferUiAction(kickLogo) then return end
  if logo.kick then return end
  logo.kick = true
  loadLogoTex()
  if not logo.tex then fetchLogo() end
end

function openForumTopic()
  return openReferenzCef(FORUM_URL)
end

function drawBrandHeader(lib, width, withVersion)
  kickLogo()
  width = width or 120
  local h = 0
  if lib.TextColored then
    lib.TextColored(v4(lib, PAL.text), 'referenz')
    lib.SameLine(0, 0)
    lib.TextColored(v4(lib, PAL.gold), '.pics')
  else
    lib.Text('referenz.pics')
  end
  if withVersion then
    lib.SameLine()
    lib.TextDisabled('v' .. SCRIPT_VERSION)
  end
  return h + 22
end

function drawUpdatePanel(lib, compact)
  if lib.Dummy then lib.Dummy(lib.ImVec2(0, compact and 6 or 10)) end
  lib.TextDisabled(compact and 'обновление' or 'автообновление GitHub')
  if ui.autoUpdate and lib.Checkbox and not compact then
    if lib.Checkbox('Проверять через 45 сек после спавна', ui.autoUpdate) then
      cfg.referenz.autoUpdate = ui.autoUpdate[0] and '1' or '0'
      saveCfg()
    end
  end
  local label = updateBusy and 'Проверяю…' or (compact and 'Проверить' or 'Проверить сейчас')
  if goldBtn(lib, label, -1, compact and 28 or 32) then
    checkUpdate(true)
  end
  if lib.Dummy then lib.Dummy(lib.ImVec2(0, 4)) end
  if lib.Button(compact and 'blast.hk' or 'Тема на blast.hk', lib.ImVec2(-1, compact and 26 or 28)) then
    openForumTopic()
  end
end

function drawLoginWindow(lib)
  lib = lib or imgui or old_imgui
  if not lib then return end
  local nCol, nVar = pushHardStyle(lib)
  if lib.SetNextWindowSize then
    lib.SetNextWindowSize(lib.ImVec2(WIN_W, WIN_H), 4)
  end
  pcall(function()
    local sw, sh = getScreenResolution()
    lib.SetNextWindowPos(lib.ImVec2(sw / 2, sh / 2), 2, lib.ImVec2(0.5, 0.5))
  end)
  local visible = true
  if ui.ready == 'mimgui' then
    visible = lib.Begin('##referenz', ui.show, windowFlags(lib))
  else
    visible = lib.Begin('referenz.pics')
    old_imgui.ShowCursor = true
  end
  if visible then
    pcall(function()
      local dl = lib.GetWindowDrawList()
      local min = lib.GetWindowPos()
      local sz = lib.GetWindowSize()
      local gold = lib.ColorConvertFloat4ToU32(v4(lib, PAL.gold))
      dl:AddRectFilled(min, lib.ImVec2(min.x + 4, min.y + sz.y), gold, 2)
    end)

    if lib.SetCursorPos then lib.SetCursorPos(lib.ImVec2(WIN_W - 50, 12)) end
    if lib.Button('X', lib.ImVec2(28, 28)) then closeWindow() end

    if lib.SetCursorPos then lib.SetCursorPos(lib.ImVec2(22, 16)) end
    local brandH = drawBrandHeader(lib, WIN_W - 56, true)

    if lib.SetCursorPos then lib.SetCursorPos(lib.ImVec2(22, 16 + brandH)) end
    if lib.BeginChild then
      lib.BeginChild('##body', lib.ImVec2(WIN_W - 44, WIN_H - 38 - brandH), false)
    end

    lib.Text(loggedIn() and 'Настройки аккаунта' or 'Добро пожаловать')
    lib.TextDisabled('Куда сохранять снимки по ' .. shotKeyLabel())
    drawHostSwitch(lib, 173, 32)
    if useImgbb() then
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 6)) end
      lib.TextDisabled('API-ключ с api.imgbb.com')
      if lib.PushItemWidth then lib.PushItemWidth(-1) end
      if ui.ready == 'mimgui' then
        if lib.InputTextWithHint then
          lib.InputTextWithHint('##imgbb', 'ключ ImgBB', ui.imgbb, 80)
        else
          lib.InputText('ImgBB', ui.imgbb, 80)
        end
      else
        lib.InputText('ImgBB', ui.imgbbC)
      end
      if lib.PopItemWidth then lib.PopItemWidth() end
    end
    if lib.Dummy then lib.Dummy(lib.ImVec2(0, 8)) end
    lib.TextDisabled('Клавиша снимка')
    if lib.Button(ui.keyCapture and 'Нажмите нужную клавишу…' or (shotKeyLabel() .. ' · изменить'), lib.ImVec2(-1, 32)) then
      ui.keyCapture = true
    end
    if ui.keyCapture and lib.Button('Отмена назначения', lib.ImVec2(-1, 28)) then ui.keyCapture = false end

    if loggedIn() then
      lib.TextDisabled('аккаунт')
      if lib.TextColored then
        lib.TextColored(v4(lib, PAL.gold), tostring(cfg.referenz.username))
      else
        lib.Text(tostring(cfg.referenz.username))
      end
      if useImgbb() then
        lib.TextDisabled(shotKeyLabel() .. ' отдаёт ссылку ' .. remoteName())
      else
        lib.TextDisabled(shotKeyLabel() .. ' снимает кадр и грузит на сайт')
      end
      if ui.msg ~= '' then
        lib.TextColored(v4(lib, PAL.ok), ui.msg)
      end
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 10)) end
      if goldBtn(lib, 'Закрыть', -1, 36) then closeWindow() end
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 6)) end
      if lib.Button('Выйти из аккаунта', lib.ImVec2(-1, 32)) then
        doLogout()
      end
    else
      if useImgbb() then
        lib.TextDisabled('аккаунт сайта не обязателен')
      else
      lib.TextDisabled('Войдите в аккаунт referenz.pics')
      end
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 8)) end
      if lib.PushItemWidth then lib.PushItemWidth(-1) end
      local passFlags = lib.InputTextFlags and lib.InputTextFlags.Password or 0
      if ui.ready == 'mimgui' then
        if lib.InputTextWithHint then
          lib.InputTextWithHint('##user', 'логин', ui.user, 64)
          if lib.Dummy then lib.Dummy(lib.ImVec2(0, 4)) end
          lib.InputTextWithHint('##pass', 'пароль', ui.pass, 64, passFlags)
        else
          lib.InputText('Логин', ui.user, 64)
          lib.InputText('Пароль', ui.pass, 64, passFlags)
        end
      else
        lib.InputText('Логин', ui.userC)
        lib.InputText('Пароль', ui.passC, passFlags)
      end
      if lib.PopItemWidth then lib.PopItemWidth() end
      if ui.msg ~= '' then
        if lib.Dummy then lib.Dummy(lib.ImVec2(0, 6)) end
        lib.TextColored(v4(lib, PAL.err), ui.msg)
      end
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 12)) end
      if goldBtn(lib, 'Войти', -1, 36) then
        startAuth('login')
      end
      if lib.Dummy then lib.Dummy(lib.ImVec2(0, 6)) end
      if lib.Button('Регистрация', lib.ImVec2(-1, 32)) then
        startAuth('register')
      end
    end
    drawUpdatePanel(lib)

    if lib.EndChild then lib.EndChild() end
  end
  lib.End()
  popHardStyle(lib, nCol, nVar)
end

local FORUMS = {
  { name = 'Arizona', url = 'https://forum.arizona-rp.com/' },
  { name = 'Blast', url = 'https://www.blast.hk/' },
  { name = 'Rodina', url = 'https://forum.rodina-rp.com/' },
  { name = 'Radmir', url = 'https://forum.radmir.games/' },
}

local CEF_W, CEF_H = 720, 420
local CEF_MIN_W, CEF_MIN_H = 560, 340
local CEF_MAX_W, CEF_MAX_H = 960, 540
local cefOpen = false
local cursorTold = false
local cefView = { x = 40, y = 80, w = CEF_W, h = CEF_H, placed = false }
local barDragX, barDragY
local barSizeX, barSizeY
local sizeHeld = false
local sizeApply = false
local dragHeld = false
local typingOn = false
local barMouse = false
local altWas = false
local cefCommitW, cefCommitH = CEF_W, CEF_H
hub = {
  tab = 'shots',
  shots = {},
  albums = {},
  tex = {},
  mem = {},
  raw = {},
  loading = false,
  note = '',
  forum = '',
  openAlbum = nil,
  albumShots = {},
  albumMsg = '',
  albumBusy = false,
  photoBusy = false,
  photoMsg = '',
  newAlbumVis = 'private',
  moveOpen = false,
  confirmDel = false,
  side = 'shots',
  sideAlbum = nil,
  sideShots = {},
  sideNote = '',
  miss = {},
  shotLimit = 20,
  albumShotLimit = 20,
  albumLimit = 20,
  sideShotLimit = 20,
  albumCursor = 0,
  thumbWanted = nil,
  texUsed = {},
  texClock = 0,
}

pcall(function()
ffi.cdef[[
typedef struct { long x; long y; } POINT;
int GdipLoadImageFromFile(const unsigned short* filename, void** image);
int GdipGetImageWidth(void* image, unsigned int* width);
int GdipGetImageHeight(void* image, unsigned int* height);
int GdipGetImageThumbnail(void* image, unsigned int thumbWidth, unsigned int thumbHeight, void** thumbImage, void* callback, void* callbackData);
int CreateDirectoryA(const char* path, void* sec);
int IsWindowVisible(void* hwnd);
int GetWindowRect(void* hwnd, RECT* rect);
int ClientToScreen(void* hwnd, POINT* pt);
int ScreenToClient(void* hwnd, POINT* pt);
unsigned long GetWindowThreadProcessId(void* hwnd, unsigned long* pid);
unsigned long GetCurrentProcessId();
void* GetModuleHandleA(const char* name);
int IsWindow(void* h);
short GetAsyncKeyState(int vk);
int ReleaseCapture(void);
int CloseHandle(void* h);
int TerminateProcess(void* h, unsigned int code);
typedef struct { unsigned long cb; char* lpReserved; char* lpDesktop; char* lpTitle; unsigned long dwX, dwY, dwXSize, dwYSize, dwXCountChars, dwYCountChars, dwFillAttribute, dwFlags; unsigned short wShowWindow, cbReserved2; unsigned char* lpReserved2; void* hStdInput; void* hStdOutput; void* hStdError; } AZ_SI;
typedef struct { void* hProcess; void* hThread; unsigned long dwProcessId; unsigned long dwThreadId; } AZ_PI;
int CreateProcessA(const char* app, char* cmd, void* pa, void* ta, int inherit, unsigned long flags, void* env, const char* cwd, AZ_SI* si, AZ_PI* pi);
]]
end)
pcall(ffi.cdef, 'int ScreenToClient(void* hwnd, POINT* pt);')
pcall(ffi.cdef, 'void* GetParent(void* hwnd);')
pcall(ffi.cdef, 'void* __stdcall GetActiveWindow(void);')
pcall(ffi.cdef, 'short __stdcall GetAsyncKeyState(int vKey);')
pcall(ffi.cdef, 'int __stdcall IsWindowUnicode(void* hwnd);')


-- WebView2 helper (AZChrome), embedded.
AZ_BLOBS = {
setup = [=====[

param([string]$Dir)
$ErrorActionPreference = 'Stop'
$st = Join-Path $Dir 'setup_status.txt'
$enc = New-Object System.Text.UTF8Encoding($false)
try {
    [IO.File]::WriteAllText($st, 'working', $enc)
    [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
    $version = '1.0.4370.26'
    $bin = Join-Path $Dir 'bin'
    New-Item -ItemType Directory -Force -Path (Join-Path $bin 'x64') | Out-Null
    New-Item -ItemType Directory -Force -Path (Join-Path $bin 'x86') | Out-Null
    $pkg = Join-Path $Dir ('webview2-' + $version + '.nupkg')
    $urls = @(
        ('https://api.nuget.org/v3-flatcontainer/microsoft.web.webview2/' + $version + '/microsoft.web.webview2.' + $version + '.nupkg')
        ('https://www.nuget.org/api/v2/package/Microsoft.Web.WebView2/' + $version)
    )
    $downloaded = $false
    foreach ($url in $urls) {
        $response = $null; $inputStream = $null; $outputStream = $null
        try {
            $request = [Net.WebRequest]::Create($url)
            $request.Timeout = 30000; $request.ReadWriteTimeout = 30000
            $response = $request.GetResponse()
            $inputStream = $response.GetResponseStream()
            $outputStream = [IO.File]::Create($pkg)
            $inputStream.CopyTo($outputStream)
            $downloaded = $true
            break
        } catch { $downloadError = $_.Exception.Message }
        finally { if ($outputStream) { $outputStream.Dispose() }; if ($inputStream) { $inputStream.Dispose() }; if ($response) { $response.Dispose() } }
    }
    if (-not $downloaded) { throw ('WebView2 download failed: ' + $downloadError) }
    Add-Type -AssemblyName System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::OpenRead($pkg)
    try {
        $map = @(
            @('^lib/net462/Microsoft\.Web\.WebView2\.Core\.dll$', 'Microsoft.Web.WebView2.Core.dll'),
            @('^lib/net462/Microsoft\.Web\.WebView2\.WinForms\.dll$', 'Microsoft.Web.WebView2.WinForms.dll'),
            @('^runtimes/win-x64/native/WebView2Loader\.dll$', 'x64\WebView2Loader.dll'),
            @('^runtimes/win-x86/native/WebView2Loader\.dll$', 'x86\WebView2Loader.dll')
        )
        foreach ($m in $map) {
            $e = $zip.Entries | Where-Object { $_.FullName -match $m[0] } | Select-Object -First 1
            if ($null -eq $e) { throw ('entry not found: ' + $m[0]) }
            [IO.Compression.ZipFileExtensions]::ExtractToFile($e, (Join-Path $bin $m[1]), $true)
        }
    } finally { $zip.Dispose() }
    [IO.File]::WriteAllText((Join-Path $bin 'sdk-version.txt'), $version, $enc)
    [IO.File]::WriteAllText($st, 'ok', $enc)
} catch {
    $msg = ($_.Exception.Message -replace '[\r\n]+', ' ')
    [IO.File]::WriteAllText($st, ('error ' + $msg), $enc)
}

]=====],
  helper_ps = [=====[

param([string]$Dir, [long]$OwnerHwnd, [int]$GamePid, [string]$Sid, [int]$Gm = 0)
$ErrorActionPreference = 'Stop'
$statePath = Join-Path $Dir ('state_' + $Sid + '.txt')
try {
    $bin = Join-Path $Dir 'bin'
    $arch = if ([Environment]::Is64BitProcess) { 'x64' } else { 'x86' }
    Add-Type -TypeDefinition 'using System; using System.Runtime.InteropServices; public static class AzLoad { [DllImport("kernel32.dll", CharSet = CharSet.Unicode, SetLastError = true)] public static extern IntPtr LoadLibraryW(string p); }'
    $lib = [AzLoad]::LoadLibraryW((Join-Path (Join-Path $bin $arch) 'WebView2Loader.dll'))
    if ($lib -eq [IntPtr]::Zero) { throw 'WebView2Loader.dll was not loaded' }
    $core = Join-Path $bin 'Microsoft.Web.WebView2.Core.dll'
    $wf = Join-Path $bin 'Microsoft.Web.WebView2.WinForms.dll'
    Add-Type -Path $core
    Add-Type -Path $wf
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $src = [IO.File]::ReadAllText((Join-Path $Dir 'helper.cs'), [Text.Encoding]::UTF8)
    Add-Type -ReferencedAssemblies @($core, $wf, 'System.Windows.Forms.dll', 'System.Drawing.dll') -TypeDefinition $src -Language CSharp
    [AzApp]::Run($Dir, [IntPtr]$OwnerHwnd, $GamePid, $Sid, $Gm)
} catch {
    $full = ($_ | Out-String)
    try { Add-Content -Path (Join-Path $Dir 'helper.log') -Value $full } catch { }
    $msg = ($_.Exception.Message -replace '[\r\n]+', ' ')
    [IO.File]::WriteAllText($statePath, ('fatal ' + $msg + "`nready 0`n"), (New-Object Text.UTF8Encoding($false)))
}

]=====],
  helper_cs = [=====[

using System;
using System.Diagnostics;
using System.Drawing;
using System.Drawing.Drawing2D;
using System.Globalization;
using System.IO;
using System.Runtime.InteropServices;
using System.Text;
using System.Threading.Tasks;
using System.Windows.Forms;
using Microsoft.Web.WebView2.Core;
using Microsoft.Web.WebView2.WinForms;

public static class AzApp
{
    public static void Run(string dir, IntPtr owner, int gamePid, string sid, int gm)
    {
        try { Application.SetUnhandledExceptionMode(UnhandledExceptionMode.CatchException); } catch (Exception) { }
        try { System.Runtime.GCSettings.LatencyMode = System.Runtime.GCLatencyMode.SustainedLowLatency; } catch (Exception) { }
        AppDomain.CurrentDomain.UnhandledException += delegate(object s0, UnhandledExceptionEventArgs e0)
        {
            try { File.AppendAllText(Path.Combine(dir, "helper.log"), DateTime.Now.ToString() + " FATAL " + e0.ExceptionObject + "\r\n"); }
            catch (Exception) { }
        };
        Application.ThreadException += delegate(object s, System.Threading.ThreadExceptionEventArgs e)
        {
            try { File.AppendAllText(Path.Combine(dir, "helper.log"), DateTime.Now.ToString() + " " + e.Exception.ToString() + "\r\n"); }
            catch (Exception) { }
        };
        Application.EnableVisualStyles();
        AzForm f = new AzForm(dir, owner, gamePid, sid, gm != 0);
        f.Boot();
        Application.Run(f);
    }
}

public class AzForm : Form
{
    [StructLayout(LayoutKind.Sequential)] struct RECT { public int L, T, R, B; }
    [StructLayout(LayoutKind.Sequential)] struct POINT { public int X, Y; }

    [DllImport("user32.dll")] static extern bool GetClientRect(IntPtr h, out RECT r);
    [DllImport("user32.dll")] static extern bool ClientToScreen(IntPtr h, ref POINT p);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsWindow(IntPtr h);
    [DllImport("user32.dll", EntryPoint = "SetWindowLong")] static extern int SetWindowLong32(IntPtr h, int i, int v);
    [DllImport("user32.dll", EntryPoint = "SetWindowLongPtr")] static extern IntPtr SetWindowLongPtr64(IntPtr h, int i, IntPtr v);
    [DllImport("user32.dll")] static extern bool ReleaseCapture();
    [DllImport("user32.dll")] static extern bool SetLayeredWindowAttributes(IntPtr h, uint key, byte alpha, uint flags);

    const string JS_TOGGLE = "(function(){var m=document.querySelectorAll('video,audio'),p=[],i;for(i=0;i<m.length;i++){if(!m[i].paused)p.push(m[i]);}"
        + "if(p.length){for(i=0;i<p.length;i++)p[i].pause();return;}"
        + "var t=null;for(i=0;i<m.length;i++){if(m[i].readyState>0){t=m[i];break;}}if(!t&&m.length)t=m[0];if(t)t.play();})()";
    const string JS_PAUSE = "(function(){var m=document.querySelectorAll('video,audio');for(var i=0;i<m.length;i++)m[i].pause();})()";
    const string JS_PROBE = "(function(){var m=document.querySelectorAll('video,audio');if(!m.length)return '';var p=0,t=0,d=0;"
        + "for(var i=0;i<m.length;i++){if(!m[i].paused){p=1;t=m[i].currentTime;d=isFinite(m[i].duration)?m[i].duration:0;break;}}"
        + "return p+','+t+','+d;})()";
    const string JS_FRAME = "(function(){if(window.__azfr)return 1;if(!window.__azfq){window.__azfq=1;requestAnimationFrame(function(){window.__azfr=1;});}return 0;})()";

    WebView2 wv;
    IntPtr owner;
    int gamePid;
    string dir, cmdPath, statePath;
    FileStream cmdFs;
    MemoryStream acc = new MemoryStream();
    Timer tCmd = new Timer();
    Timer tSlow = new Timer();

    string mode = "hide";
    bool inter = true, locked = false, landscape = false, ready = false, busy = false, mute = false;
    string fKind = "none";
    float fTop, fBottom, fSide, fRadius, fRimW;
    Color fBody = Color.Black, fRim = Color.Gray;
    int resX = 1920, resY = 1080;
    double vol = 60;
    string startUrl = "https://www.google.com";
    string scriptId = null;
    bool volDirty = false, regBusy = false;
    Rectangle webRect = new Rectangle(0, 0, 10, 10);
    int posN = 0, posX = 0, posY = 0;
    long tickN = 0;
    string fatal = null, lastProbe = "", regionKey = "";
    double scX = 1.0, scY = 1.0;
    float fZoom = 1f;
    double zoomNow = 1.0;

    bool gm, loaded, frameSeen;
    int btnMask = 0;
    string heldBtn = "none";
    string recover = null;
    bool browserFocused;
    int pendingSurrogate;
    Task inputQueue = Task.FromResult(0);
    public Func<string> ReadClipboardText = delegate { return Clipboard.ContainsText() ? Clipboard.GetText() : ""; };

    public AzForm(string dir, IntPtr owner, int gamePid, string sid, bool gm)
    {
        this.dir = dir; this.owner = owner; this.gamePid = gamePid; this.gm = gm;
        cmdPath = Path.Combine(dir, "cmd_" + sid + ".txt");
        statePath = Path.Combine(dir, "state_" + sid + ".txt");
        AutoScaleMode = AutoScaleMode.None;
        FormBorderStyle = FormBorderStyle.None;
        ShowInTaskbar = false;
        StartPosition = FormStartPosition.Manual;
        BackColor = Color.FromArgb(18, 18, 20);
        SetStyle(ControlStyles.AllPaintingInWmPaint | ControlStyles.OptimizedDoubleBuffer | ControlStyles.UserPaint, true);
        POINT initial = new POINT();
        ClientToScreen(owner, ref initial);
        Bounds = new Rectangle(initial.X + 40, initial.Y + 80, 720, 420);
        wv = new WebView2();
        wv.Bounds = ClientRectangle;
        wv.DefaultBackgroundColor = BackColor;
        Controls.Add(wv);
        tCmd.Interval = 20;
        tCmd.Tick += delegate { PollCmd(); };
        tSlow.Interval = 500;
        tSlow.Tick += delegate { Slow(); };
    }

    protected override bool ShowWithoutActivation { get { return true; } }

    protected override CreateParams CreateParams
    {
        get
        {
            CreateParams cp = base.CreateParams;
            cp.ExStyle |= 0x80; // TOOLWINDOW
            if (gm) cp.ExStyle |= 0x08000000 | 0x80000 | 0x20; // NOACTIVATE | LAYERED | TRANSPARENT
            return cp;
        }
    }

    protected override void OnHandleCreated(EventArgs e)
    {
        base.OnHandleCreated(e);
        if (gm)
        {
            try { SetLayeredWindowAttributes(Handle, 0, 255, 2); } catch (Exception) { }
        }
    }

    static void SetOwner(IntPtr h, IntPtr o)
    {
        if (IntPtr.Size == 8) SetWindowLongPtr64(h, -8, o);
        else SetWindowLong32(h, -8, o.ToInt32());
    }

    public void Boot()
    {
        IntPtr h = this.Handle;
        SetOwner(h, owner);
        wv.CoreWebView2InitializationCompleted += OnInit;
        Shown += delegate { Log("host shown; initializing WebView2 on UI thread"); PollCmd(); BootWeb(); };
        tCmd.Start();
        tSlow.Start();
        WriteState();
        IntPtr wh = wv.Handle;
    }

    async void BootWeb()
    {
        try
        {
            CoreWebView2EnvironmentOptions opt = new CoreWebView2EnvironmentOptions();
            opt.AdditionalBrowserArguments = gm
                ? "--autoplay-policy=no-user-gesture-required --disable-features=CalculateNativeWinOcclusion --disable-backgrounding-occluded-windows --disable-renderer-backgrounding --disable-background-timer-throttling"
                : "--autoplay-policy=no-user-gesture-required";
            CoreWebView2Environment env = await CoreWebView2Environment.CreateAsync(null, Path.Combine(dir, "profile"), opt);
            await wv.EnsureCoreWebView2Async(env);
        }
        catch (Exception ex)
        {
            fatal = "WebView2: " + ex.Message;
            WriteState();
        }
    }

    void Log(string t)
    {
        try { File.AppendAllText(Path.Combine(dir, "helper.log"), DateTime.Now.ToString("HH:mm:ss.fff") + " " + t + "\r\n"); }
        catch (Exception) { }
    }

    static string Num(double d) { return d.ToString("0.###", CultureInfo.InvariantCulture); }
    static double D(string s)
    {
        double d;
        if (!double.TryParse(s, NumberStyles.Float, CultureInfo.InvariantCulture, out d)) d = 0;
        return d;
    }
    static Color Col(string s)
    {
        uint v;
        if (!uint.TryParse(s, NumberStyles.Integer, CultureInfo.InvariantCulture, out v)) v = 0xFF000000;
        return Color.FromArgb(unchecked((int)v));
    }
    static string Clean(string s)
    {
        if (s == null) return "";
        return s.Replace("\r", " ").Replace("\n", " ");
    }

    static double VolFactor(double v) { return Math.Max(0.0, Math.Min(4.0, v / 100.0)); }

    string InjectJs()
    {
        return "(function(){if(window.__az)return;"
             + "var S=window.__az={v:" + Num(VolFactor(vol)) + ",ctx:null};"
             + "var AC=window.AudioContext||window.webkitAudioContext;"
             + "function safe(v){var s=v.currentSrc||v.src||'';if(!s||s.indexOf('blob:')===0||s.indexOf('data:')===0)return true;"
             + "try{if(new URL(s,location.href).origin===location.origin)return true;}catch(e){return false;}"
             + "return v.crossOrigin!==null;}"
             + "function graph(v){try{"
             + "if(!AC)return null;"
             + "if(!S.ctx)S.ctx=new AC();"
             + "if(S.ctx.state!=='running'){S.ctx.resume();return null;}"
             + "var g=v.__azg;"
             + "if(!g){var src=S.ctx.createMediaElementSource(v),gain=S.ctx.createGain(),comp=S.ctx.createDynamicsCompressor();"
             + "comp.threshold.value=-8;comp.knee.value=10;comp.ratio.value=10;comp.attack.value=0.004;comp.release.value=0.15;"
             + "src.connect(gain);gain.connect(S.ctx.destination);g=v.__azg={gain:gain,comp:comp,amp:false};}"
             + "return g;}catch(e){v.__azf=1;return null;}}"
             + "function route(g,on){if(g.amp===on)return;g.gain.disconnect();g.comp.disconnect();"
             + "if(on){g.gain.connect(g.comp);g.comp.connect(S.ctx.destination);}else{g.gain.connect(S.ctx.destination);}g.amp=on;}"
             + "function apply(v){var t=S.v,base=Math.min(t,1),amp=Math.max(t,1);"
             + "if(Math.abs(v.volume-base)>0.004)v.volume=base;"
             + "if(v.__azf)return;"
             + "if(v.__azg||(amp>1.001&&safe(v))){var g=graph(v);if(g){g.gain.gain.value=amp;route(g,amp>1.001);}}}"
             + "function setv(x){S.v=x;try{for(var i=0;i<window.frames.length;i++){window.frames[i].postMessage({__az:x},'*');}}catch(e){}}"
             + "window.__azSet=setv;"
             + "window.addEventListener('message',function(e){var d=e.data;if(!d||typeof d!=='object')return;"
             + "if(typeof d.__az==='number'&&e.source===window.parent)setv(d.__az);"
             + "else if(d.__azq===1&&e.source)e.source.postMessage({__az:S.v},'*');});"
             + "if(window.parent!==window){try{window.parent.postMessage({__azq:1},'*');}catch(e){}}"
             + "setInterval(function(){var m=document.querySelectorAll('video,audio');for(var i=0;i<m.length;i++)apply(m[i]);},400);"
             + "})();";
    }

    void OnInit(object sender, CoreWebView2InitializationCompletedEventArgs e)
    {
        if (!e.IsSuccess)
        {
            fatal = "WebView2: " + (e.InitializationException != null ? e.InitializationException.Message : "init failed");
            WriteState();
            return;
        }
        CoreWebView2 c = wv.CoreWebView2;
        try
        {
            c.Settings.IsStatusBarEnabled = false;
            c.Settings.AreDevToolsEnabled = false;
            c.Settings.IsZoomControlEnabled = false;
            if (gm) c.Settings.AreDefaultContextMenusEnabled = false;
            c.IsMuted = mute;
            c.NewWindowRequested += (s2, a) => { a.Handled = true; try { c.Navigate(a.Uri); } catch (Exception) { } };
            c.ContentLoading += (s2, a) => { MarkLoaded(); };
            c.DOMContentLoaded += (s2, a) => { MarkLoaded(); PushVol(); };
            c.NavigationCompleted += (s2, a) => { MarkLoaded(); PushVol(); ApplyZoom(); };
            RegScript();
            try
            {
                c.Settings.AreDefaultScriptDialogsEnabled = false;
                c.ScriptDialogOpening += (s2, a) =>
                {
                    try
                    {
                        Log("dialog " + a.Kind + ": " + Clean(a.Message));
                        if (a.Kind == CoreWebView2ScriptDialogKind.Alert || a.Kind == CoreWebView2ScriptDialogKind.Beforeunload) a.Accept();
                    }
                    catch (Exception) { }
                };
                c.ProcessFailed += (s2, a) =>
                {
                    try
                    {
                        Log("process failed " + a.ProcessFailedKind);
                        if (a.ProcessFailedKind == CoreWebView2ProcessFailedKind.BrowserProcessExited)
                        {
                            recover = "процесс браузера завершился";
                            WriteState();
                        }
                        else if (a.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessExited
                            || a.ProcessFailedKind == CoreWebView2ProcessFailedKind.RenderProcessUnresponsive)
                        {
                            c.Reload();
                        }
                    }
                    catch (Exception) { }
                };
            }
            catch (Exception) { }
            ready = true;
            fatal = null;
            Cdp("Emulation.setFocusEmulationEnabled", "{\"enabled\":" + (browserFocused ? "true" : "false") + "}");
            Log("WebView2 initialized");
            ApplyZoom();
            c.Navigate(startUrl);
        }
        catch (Exception ex)
        {
            fatal = "WebView2 setup: " + ex.Message;
        }
        WriteState();
    }

    void MarkLoaded()
    {
        if (loaded) return;
        loaded = true;
        WriteState();
    }

    void Js(string code)
    {
        CoreWebView2 c = wv.CoreWebView2;
        if (c == null) return;
        try { c.ExecuteScriptAsync(code); } catch (Exception) { }
    }

    void PushVol()
    {
        Js("if(window.__azSet){window.__azSet(" + Num(VolFactor(vol)) + ");}");
    }

    async void RegScript()
    {
        CoreWebView2 c = wv.CoreWebView2;
        if (c == null || regBusy) return;
        regBusy = true;
        try
        {
            string old = scriptId;
            scriptId = await c.AddScriptToExecuteOnDocumentCreatedAsync(InjectJs());
            if (old != null) c.RemoveScriptToExecuteOnDocumentCreated(old);
        }
        catch (Exception) { }
        finally { regBusy = false; }
    }

    void PollCmd()
    {
        try
        {
            if (cmdFs == null)
            {
                if (!File.Exists(cmdPath)) return;
                cmdFs = new FileStream(cmdPath, FileMode.Open, FileAccess.Read, FileShare.ReadWrite);
            }
            byte[] buf = new byte[4096];
            int n;
            while ((n = cmdFs.Read(buf, 0, buf.Length)) > 0)
            {
                for (int i = 0; i < n; i++)
                {
                    if (buf[i] == 10)
                    {
                        string line = Encoding.UTF8.GetString(acc.ToArray()).Trim('\r');
                        acc.SetLength(0);
                        try { Exec(line); } catch (Exception) { }
                    }
                    else acc.WriteByte(buf[i]);
                }
            }
        }
        catch (Exception) { }
    }

    void Exec(string line)
    {
        if (line.Length == 0) return;
        int sp = line.IndexOf(' ');
        string cmd = sp < 0 ? line : line.Substring(0, sp);
        string arg = sp < 0 ? "" : line.Substring(sp + 1);
        string[] a = arg.Split(' ');
        CoreWebView2 c = wv.CoreWebView2;
        switch (cmd)
        {
            case "view": SetView(a); break;
            case "frame":
                fKind = a[0];
                fTop = (float)D(a[1]); fBottom = (float)D(a[2]); fSide = (float)D(a[3]); fRadius = (float)D(a[4]);
                fBody = Col(a[5]); fRim = Col(a[6]); fRimW = (float)D(a[7]);
                landscape = a[8] == "1";
                fZoom = a.Length > 9 ? (float)D(a[9]) : 1f;
                if (mode == "float") { regionKey = ""; Relayout(); }
                break;
            case "inter": inter = a[0] == "1"; UpdateInteractive(); break;
            case "focus": browserFocused = a[0] == "1"; Cdp("Emulation.setFocusEmulationEnabled", "{\"enabled\":" + (browserFocused ? "true" : "false") + "}"); break;
            case "blur": if (Form.ActiveForm == this) SetForegroundWindow(owner); break;
            case "vol": vol = D(a[0]); PushVol(); volDirty = true; break;
            case "mute": mute = a[0] == "1"; if (c != null) c.IsMuted = mute; break;
            case "lock": locked = a[0] == "1"; break;
            case "start": startUrl = arg; break;
            case "nav": if (c != null) { try { c.Navigate(arg); } catch (Exception) { } } break;
            case "back": if (c != null && c.CanGoBack) c.GoBack(); break;
            case "fwd": if (c != null && c.CanGoForward) c.GoForward(); break;
            case "reload": if (c != null) c.Reload(); break;
            case "home": if (c != null) c.Navigate(startUrl); break;
            case "play": Js(JS_TOGGLE); break;
            case "pause": Js(JS_PAUSE); break;
            case "clear": if (c != null) { try { c.CookieManager.DeleteAllCookies(); c.Reload(); } catch (Exception) { } } break;
            case "mm": Mouse("mouseMoved", PX(a[0]), PY(a[1]), heldBtn, 0, 0, 0, 0); break;
            case "ml": Mouse("mouseMoved", -1, -1, "none", 0, 0, 0, 0); break;
            case "md":
                {
                    btnMask |= BtnBit(a[2]);
                    heldBtn = BtnName(a[2]);
                    Mouse("mousePressed", PX(a[0]), PY(a[1]), BtnName(a[2]), I(a[4]), I(a[3]), 0, 0);
                }
                break;
            case "mu":
                {
                    btnMask &= ~BtnBit(a[2]);
                    Mouse("mouseReleased", PX(a[0]), PY(a[1]), BtnName(a[2]), I(a[4]), I(a[3]), 0, 0);
                    if (btnMask == 0) heldBtn = "none";
                }
                break;
            case "mw": Mouse("mouseWheel", PX(a[0]), PY(a[1]), "none", 0, I(a[3]), 0, I(a[2])); break;
            case "kd": DispatchKeyDown(I(a[0]), I(a[1]), I(a[2]), a[3], a[4]); break;
            case "ku": DispatchKeyUp(I(a[0]), I(a[1]), a[2]); break;
            case "kc": KeyChar(I(a[0]), I(a[1]), I(a[2])); break;
            case "quit": Application.Exit(); break;
        }
    }

    static int I(string s) { return (int)D(s); }
    static string BtnName(string b) { return b == "l" || b == "left" ? "left" : (b == "r" || b == "right" ? "right" : "middle"); }
    static int BtnBit(string b) { return b == "l" || b == "left" ? 1 : (b == "r" || b == "right" ? 2 : 4); }

    void Cdp(string method, string json)
    {
        inputQueue = Dispatch(inputQueue, method, json);
    }
    async Task Dispatch(Task previous, string method, string json)
    {
        try { await previous; if (wv.CoreWebView2 != null) await wv.CoreWebView2.CallDevToolsProtocolMethodAsync(method, json); }
        catch (Exception ex) { Log("CDP " + method + " failed: " + ex.GetType().Name); }
    }

    void Mouse(string type, double x, double y, string btn, int clicks, int mods, int dx, int dy)
    {
        string j = "{\"type\":\"" + type + "\",\"x\":" + Num(x) + ",\"y\":" + Num(y) + ",\"button\":\"" + btn + "\",\"buttons\":" + btnMask
            + ",\"modifiers\":" + mods + ",\"clickCount\":" + clicks;
        if (type == "mouseWheel") j += ",\"deltaX\":" + dx + ",\"deltaY\":" + dy;
        Cdp("Input.dispatchMouseEvent", j + "}");
    }

    double PX(string f) { return D(f) / 10000.0 * Math.Max(1, wv.Width) / zoomNow; }
    double PY(string f) { return D(f) / 10000.0 * Math.Max(1, wv.Height) / zoomNow; }

    static string KeyCode(string name)
    {
        if (name.Length == 1 && char.IsLetter(name[0])) return "Key" + name.ToUpperInvariant();
        return name;
    }
    static string KeyValue(string name, int mods)
    {
        if (name == "Space") return " ";
        if (name.StartsWith("Digit") && name.Length == 6) return name.Substring(5);
        if (name.Length == 1 && char.IsLetter(name[0])) return (mods & 8) != 0 ? name.ToUpperInvariant() : name.ToLowerInvariant();
        return name;
    }

    void DispatchKeyDown(int vk, int mods, int rep, string name, string cmd)
    {
        if (cmd == "paste") { InsertText(ReadClipboardText()); return; }
        bool enter = name == "Enter";
        string j = "{\"type\":\"" + (enter ? "keyDown" : "rawKeyDown") + "\",\"modifiers\":" + mods
            + ",\"windowsVirtualKeyCode\":" + vk + ",\"nativeVirtualKeyCode\":" + vk
            + ",\"key\":\"" + JsonText(KeyValue(name, mods)) + "\",\"code\":\"" + JsonText(KeyCode(name)) + "\",\"autoRepeat\":" + (rep != 0 ? "true" : "false");
        if (enter) j += ",\"text\":\"\\r\",\"unmodifiedText\":\"\\r\"";
        if (cmd != "-") j += ",\"commands\":[\"" + cmd + "\"]";
        Cdp("Input.dispatchKeyEvent", j + "}");
    }

    void DispatchKeyUp(int vk, int mods, string name)
    {
        string j = "{\"type\":\"keyUp\",\"modifiers\":" + mods + ",\"windowsVirtualKeyCode\":" + vk + ",\"nativeVirtualKeyCode\":" + vk;
        if (name != "-") j += ",\"key\":\"" + JsonText(KeyValue(name, mods)) + "\",\"code\":\"" + JsonText(KeyCode(name)) + "\"";
        Cdp("Input.dispatchKeyEvent", j + "}");
    }

    void KeyChar(int cp, int vk, int mods)
    {
        if (cp >= 0xD800 && cp <= 0xDBFF) { pendingSurrogate = cp; return; }
        if (cp >= 0xDC00 && cp <= 0xDFFF) {
            if (pendingSurrogate != 0) InsertText(new string(new char[]{(char)pendingSurrogate, (char)cp}));
            pendingSurrogate = 0; return;
        }
        pendingSurrogate = 0;
        if (cp < 32 || cp == 127 || cp > 0x10FFFF || ((mods & 2) != 0 && (mods & 1) == 0)) return;
        InsertText(char.ConvertFromUtf32(cp));
    }
    static string JsonText(string value)
    {
        StringBuilder text = new StringBuilder();
        foreach (char ch in value ?? "") text.Append("\\u").Append(((int)ch).ToString("x4"));
        return text.ToString();
    }
    void InsertText(string value)
    {
        if (!string.IsNullOrEmpty(value)) Cdp("Input.insertText", "{\"text\":\"" + JsonText(value) + "\"}");
    }

    void SetView(string[] a)
    {
        string m = a[0];
        if (m == "hide")
        {
            mode = "hide";
            browserFocused = false;
            Cdp("Emulation.setFocusEmulationEnabled", "{\"enabled\":false}");
            if (Visible) Hide();
            return;
        }
        double x = D(a[1]), y = D(a[2]), w = D(a[3]), h = D(a[4]);
        resX = (int)D(a[5]); resY = (int)D(a[6]);
        if (mode != m)
        {
            ReleaseCapture();
            mode = m;
            regionKey = "";
            if (Enabled) { Enabled = false; Enabled = true; }
        }
        ApplyBounds(x, y, w, h);
        if (!Visible) Show();
        UpdateInteractive();
    }

    void ApplyBounds(double x, double y, double w, double h)
    {
        if (!IsWindow(owner)) return;
        RECT cr;
        POINT o = new POINT();
        GetClientRect(owner, out cr);
        ClientToScreen(owner, ref o);
        double cw = cr.R - cr.L, ch = cr.B - cr.T;
        scX = (resX > 0 && cw > 0) ? cw / resX : 1.0;
        scY = (resY > 0 && ch > 0) ? ch / resY : 1.0;
        Rectangle r = new Rectangle(
            o.X + (int)Math.Round(x * scX), o.Y + (int)Math.Round(y * scY),
            Math.Max(40, (int)Math.Round(w * scX)), Math.Max(40, (int)Math.Round(h * scY)));
        if (Bounds != r) Bounds = r;
        Relayout();
    }

    void UpdateInteractive()
    {
        if (gm) return;
        bool want = (mode == "main") || (mode == "float" && inter);
        if (Enabled != want)
        {
            if (!want && Form.ActiveForm == this) SetForegroundWindow(owner);
            Enabled = want;
        }
    }

    void Relayout()
    {
        int W = ClientSize.Width, H = ClientSize.Height;
        if (mode == "float" && fKind != "none")
        {
            int t = (int)Math.Round(fTop * scX), b = (int)Math.Round(fBottom * scX), s = (int)Math.Round(fSide * scX);
            if (!landscape) webRect = new Rectangle(s, t, Math.Max(10, W - 2 * s), Math.Max(10, H - t - b));
            else webRect = new Rectangle(t, s, Math.Max(10, W - t - b), Math.Max(10, H - 2 * s));
        }
        else webRect = new Rectangle(0, 0, W, H);
        if (wv.Bounds != webRect) wv.Bounds = webRect;
        string key = mode + "|" + W + "x" + H + "|" + fRadius + "|" + fKind + "|" + landscape;
        if (key != regionKey)
        {
            regionKey = key;
            if (mode == "float" && fKind != "none" && fRadius > 0.5f)
            {
                using (GraphicsPath gp = RoundRect(new RectangleF(0, 0, W, H), (float)(fRadius * scX)))
                {
                    Region = new Region(gp);
                }
            }
            else Region = null;
            Invalidate();
        }
        ApplyZoom();
    }

    void ApplyZoom()
    {
        if (wv.CoreWebView2 == null) return;
        double z = (mode == "float") ? fZoom * scX : 1.0;
        z = Math.Max(0.25, Math.Min(5.0, z));
        try { if (Math.Abs(wv.ZoomFactor - z) > 0.002) wv.ZoomFactor = z; zoomNow = z; }
        catch (Exception) { }
    }

    static GraphicsPath RoundRect(RectangleF r, float rad)
    {
        GraphicsPath p = new GraphicsPath();
        float d = Math.Min(rad * 2f, Math.Min(r.Width, r.Height));
        if (d < 1f) { p.AddRectangle(r); return p; }
        p.AddArc(r.X, r.Y, d, d, 180, 90);
        p.AddArc(r.Right - d, r.Y, d, d, 270, 90);
        p.AddArc(r.Right - d, r.Bottom - d, d, d, 0, 90);
        p.AddArc(r.X, r.Bottom - d, d, d, 90, 90);
        p.CloseFigure();
        return p;
    }

    static void FillRound(Graphics g, Color c, RectangleF r, float rad)
    {
        using (GraphicsPath p = RoundRect(r, rad))
        using (SolidBrush br = new SolidBrush(c)) g.FillPath(br, p);
    }

    protected override void OnActivated(EventArgs e)
    {
        base.OnActivated(e);
        if (wv.CoreWebView2 != null && Enabled) wv.Focus();
    }

    protected override void OnPaint(PaintEventArgs e)
    {
        Graphics g = e.Graphics;
        int W = ClientSize.Width, H = ClientSize.Height;
        using (SolidBrush bg = new SolidBrush(BackColor)) g.FillRectangle(bg, 0, 0, W, H);
        if (mode != "float" || fKind == "none") return;
        g.SmoothingMode = SmoothingMode.AntiAlias;
        float k = (float)scX;
        using (GraphicsPath gp = RoundRect(new RectangleF(0.5f, 0.5f, W - 1, H - 1), fRadius * k))
        {
            using (SolidBrush body = new SolidBrush(fBody)) g.FillPath(body, gp);
            using (Pen rim = new Pen(fRim, Math.Max(1f, fRimW * k))) g.DrawPath(rim, gp);
        }
        GraphicsState st = g.Save();
        float pw = W, ph = H;
        if (landscape)
        {
            g.TranslateTransform(0, H);
            g.RotateTransform(-90f);
            pw = H; ph = W;
        }
        DrawDeco(g, pw, ph, fTop * k, fBottom * k, k);
        g.Restore(st);
    }

    void DrawDeco(Graphics g, float pw, float ph, float t, float bt, float k)
    {
        Color dark = Color.FromArgb(255, 5, 5, 6);
        Color light = Color.FromArgb(170, 205, 205, 210);
        if (fKind == "pill")
        {
            float w = pw * 0.30f, h = t * 0.46f;
            FillRound(g, dark, new RectangleF((pw - w) / 2f, (t - h) / 2f, w, h), h / 2f);
            float cd = h * 0.5f;
            using (SolidBrush lb = new SolidBrush(Color.FromArgb(255, 22, 26, 44)))
                g.FillEllipse(lb, (pw + w) / 2f - h * 0.9f, (t - cd) / 2f, cd, cd);
            float bw = pw * 0.34f, bh = Math.Max(2f, bt * 0.14f);
            FillRound(g, light, new RectangleF((pw - bw) / 2f, ph - bt / 2f - bh / 2f, bw, bh), bh / 2f);
        }
        else if (fKind == "punch")
        {
            float d = t * 0.46f;
            using (SolidBrush db = new SolidBrush(dark)) g.FillEllipse(db, (pw - d) / 2f, (t - d) / 2f, d, d);
            using (Pen rp = new Pen(Color.FromArgb(255, 34, 38, 58), Math.Max(1f, k)))
                g.DrawEllipse(rp, (pw - d) / 2f + d * 0.28f, (t - d) / 2f + d * 0.28f, d * 0.44f, d * 0.44f);
        }
        else if (fKind == "classic")
        {
            float sw = pw * 0.28f, sh = Math.Max(3f, t * 0.09f);
            FillRound(g, dark, new RectangleF((pw - sw) / 2f, t * 0.5f - sh / 2f, sw, sh), sh / 2f);
            float cd = Math.Max(4f, t * 0.12f);
            using (SolidBrush cb = new SolidBrush(Color.FromArgb(255, 18, 22, 36)))
                g.FillEllipse(cb, (pw - sw) / 2f - cd * 2.2f, t * 0.5f - cd / 2f, cd, cd);
            float hd = bt * 0.52f;
            using (Pen hp = new Pen(Color.FromArgb(255, 96, 98, 104), Math.Max(1.5f, 2f * k)))
                g.DrawEllipse(hp, (pw - hd) / 2f, ph - bt / 2f - hd / 2f, hd, hd);
        }
    }

    protected override void WndProc(ref Message m)
    {
        if (m.Msg == 0x21 && gm) { m.Result = (IntPtr)3; return; }
        if (m.Msg == 0x84 && mode == "float" && !locked && inter)
        {
            long lp = m.LParam.ToInt64();
            int px = (short)(lp & 0xFFFF);
            int py = (short)((lp >> 16) & 0xFFFF);
            Point cp = PointToClient(new Point(px, py));
            if (!webRect.Contains(cp)) { m.Result = (IntPtr)2; return; }
        }
        base.WndProc(ref m);
        if (m.Msg == 0x232) ReportPos();
    }

    void ReportPos()
    {
        if (mode != "float" || !IsWindow(owner)) return;
        POINT o = new POINT();
        ClientToScreen(owner, ref o);
        posX = (int)Math.Round((Left - o.X) / (scX > 0 ? scX : 1.0));
        posY = (int)Math.Round((Top - o.Y) / (scY > 0 ? scY : 1.0));
        posN++;
        WriteState();
    }

    async void Slow()
    {
        tickN++;
        try
        {
            if (!IsWindow(owner)) { Application.Exit(); return; }
            if (gamePid > 0)
            {
                try { if (Process.GetProcessById(gamePid).HasExited) { Application.Exit(); return; } }
                catch (Exception) { Application.Exit(); return; }
            }
            if (volDirty && !regBusy) { volDirty = false; RegScript(); }
            CoreWebView2 c = wv.CoreWebView2;
            if (c != null && !busy)
            {
                busy = true;
                try
                {
                    lastProbe = (await c.ExecuteScriptAsync(JS_PROBE) ?? "").Trim('"');
                    if (loaded && !frameSeen && Visible && mode != "hide")
                    {
                        string fr = (await c.ExecuteScriptAsync(JS_FRAME) ?? "").Trim('"');
                        if (fr == "1") frameSeen = true;
                    }
                }
                catch (Exception) { }
                finally { busy = false; }
            }
            WriteState();
        }
        catch (Exception) { }
    }

    void WriteState()
    {
        try
        {
            CoreWebView2 c = wv.CoreWebView2;
            StringBuilder sb = new StringBuilder();
            sb.Append("tick ").Append(tickN).Append('\n');
            if (fatal != null) sb.Append("fatal ").Append(Clean(fatal)).Append('\n');
            if (recover != null) sb.Append("recover ").Append(Clean(recover)).Append('\n');
            sb.Append("ready ").Append(ready ? 1 : 0).Append('\n');
            sb.Append("loaded ").Append(loaded ? 1 : 0).Append('\n');
            sb.Append("frame ").Append(frameSeen ? 1 : 0).Append('\n');
            if (c != null)
            {
                Uri page;
                sb.Append("url ").Append(Uri.TryCreate(c.Source, UriKind.Absolute, out page) ? page.GetLeftPart(UriPartial.Path) : "").Append('\n');
                sb.Append("title ").Append(Clean(c.DocumentTitle)).Append('\n');
            }
            sb.Append("vid ").Append(lastProbe).Append('\n');
            sb.Append("pos ").Append(posX).Append(' ').Append(posY).Append(' ').Append(posN).Append('\n');
            string temp = statePath + ".tmp";
            File.WriteAllText(temp, sb.ToString(), new UTF8Encoding(false));
            if (File.Exists(statePath)) File.Replace(temp, statePath, null); else File.Move(temp, statePath);
        }
        catch (Exception) { }
    }
}

]=====],
}

local AZ_DIR = getWorkingDirectory() .. '\\config\\referenz_browser'
local AZ_BTN = { [0] = 'left', [1] = 'right', [2] = 'middle' }
local az = {
  status = 'idle',
  err = '',
  sid = '',
  pid = nil,
  cmd = nil,
  state = nil,
  sent = {},
  title = '',
  tick = nil,
  tick_t = 0,
  started_at = 0,
  setup_at = 0,
  gm = true,
  hproc = nil,
  old_proc = nil,
  old_kill = 0,
  hold = 0,
  pending = false,
  tries = 1,
  loaded = false,
  frame = false,
  shown = false,
  gave_up = false,
  wait = 0,
  want_url = '',
  ready_nav = false,
  cap = {},
  mx = -1,
  my = -1,
  was_hov = false,
  clk = nil,
  web_hit = false,
  kb = false,
  keys = {},
  setup_proc = nil,
}
local azPid = tonumber(kernel32.GetCurrentProcessId())
local azBlobs = nil

function azLoadBlobs()
  if azBlobs then return azBlobs end
  if type(AZ_BLOBS) == 'table' and AZ_BLOBS.setup and AZ_BLOBS.helper_ps and AZ_BLOBS.helper_cs then
    azBlobs = AZ_BLOBS
    return azBlobs
  end
  az.err = 'внутри скрипта нет данных браузера'
  return nil
end

function azWrite(path, s)
  local f = io.open(path, 'wb')
  if not f then return false end
  f:write(s)
  f:close()
  return true
end

function azRead(path)
  local f = io.open(path, 'rb')
  if not f then return nil end
  local ok, s = pcall(function() return f:read('*a') end)
  f:close()
  if not ok or type(s) ~= 'string' or s == '' then return nil end
  return s
end

function azParseState(s)
  local st = {}
  s = tostring(s or '')
  local pos = 1
  while true do
    local a, b = s:find('[^\r\n]+', pos)
    if not a then break end
    local line = s:sub(a, b)
    pos = b + 1
    local k, v = line:match('^(%S+) ?(.*)$')
    if k then st[k] = v end
  end
  return st
end

function azAppend(path, s)
  local f = io.open(path, 'ab')
  if not f then return false end
  f:write(s, '\n')
  f:close()
  return true
end

function azLog(text)
  pcall(function()
    kernel32.CreateDirectoryA(AZ_DIR, nil)
    local f = io.open(AZ_DIR .. '\\helper.log', 'ab')
    if f then
      f:write(os.date('%H:%M:%S') .. ' [lua] ' .. tostring(text) .. '\r\n')
      f:close()
    end
  end)
end

function azSend(line)
  if az.cmd then azAppend(az.cmd, line) end
end

function azSendK(key, line)
  if az.sent[key] ~= line then
    az.sent[key] = line
    azSend(line)
  end
end

function azPageReady()
  return az.status == 'ready' and (az.loaded or az.gave_up)
end

function azGameHwnd()
  -- Resolve HWND through Win32 only. A fixed GTA memory address is unsafe on
  -- other executable builds; pcall cannot catch a native access violation.
  local function mine(h)
    if h == nil or user32.IsWindow(h) == 0 then return false end
    local pid = ffi.new('unsigned long[1]')
    user32.GetWindowThreadProcessId(h, pid)
    return tonumber(pid[0]) == azPid
  end
  local foreground = user32.GetForegroundWindow()
  if mine(foreground) then return foreground end
  local found = user32.FindWindowA('Grand theft auto San Andreas', nil)
  if mine(found) then return found end
  local ok, active = pcall(function() return user32.GetActiveWindow() end)
  if ok and mine(active) then return active end
  return nil
end

function azSpawn(cmdline, keep)
  local si = ffi.new('AZ_SI')
  si.cb = ffi.sizeof('AZ_SI')
  si.dwFlags = 1
  si.wShowWindow = 0
  local pi = ffi.new('AZ_PI')
  local buf = ffi.new('char[?]', #cmdline + 1)
  ffi.copy(buf, cmdline)
  local ok = kernel32.CreateProcessA(nil, buf, nil, nil, 0, 0x08000000, nil, nil, si, pi) ~= 0
  if not ok then return nil end
  local pid = tonumber(pi.dwProcessId)
  kernel32.CloseHandle(pi.hThread)
  if keep then return pid, pi.hProcess end
  kernel32.CloseHandle(pi.hProcess)
  return pid
end

function azCloseProc(h, kill)
  if h == nil then return end
  pcall(function()
    if kill then kernel32.TerminateProcess(h, 0) end
    kernel32.CloseHandle(h)
  end)
end

function azKillHelper()
  azCloseProc(az.hproc, true)
  az.hproc = nil
end

function azPsPath()
  local root = os.getenv('SystemRoot') or 'C:\\Windows'
  local sn = root .. '\\Sysnative\\WindowsPowerShell\\v1.0\\powershell.exe'
  if doesFileExist(sn) then return sn end
  return root .. '\\System32\\WindowsPowerShell\\v1.0\\powershell.exe'
end

function azFilesOk()
  local b = AZ_DIR .. '\\bin\\'
  return doesFileExist(b .. 'Microsoft.Web.WebView2.Core.dll')
    and doesFileExist(b .. 'Microsoft.Web.WebView2.WinForms.dll')
    and doesFileExist(b .. 'x64\\WebView2Loader.dll')
    and doesFileExist(b .. 'x86\\WebView2Loader.dll')
end

function azCleanupOld()
  pcall(function()
    local invalid = ffi.cast('void*', -1)
    for _, mask in ipairs({ 'cmd_*.txt', 'state_*.txt' }) do
      local data = ffi.new('WIN32_FIND_DATAA')
      local h = kernel32.FindFirstFileA(AZ_DIR .. '\\' .. mask, data)
      if h ~= nil and h ~= invalid then
        repeat
          local name = ffi.string(data.cFileName)
          if name ~= '.' and name ~= '..' then
            pcall(os.remove, AZ_DIR .. '\\' .. name)
          end
        until kernel32.FindNextFileA(h, data) == 0
        kernel32.FindClose(h)
      end
    end
  end)
end

function azFail(msg)
  azLog('ошибка: ' .. tostring(msg))
  azKillHelper()
  azCloseProc(az.setup_proc, true)
  az.setup_proc = nil
  az.status = 'fatal'
  az.err = msg
  az.shown = false
end

function azStartSetup()
  local blobs = azLoadBlobs()
  if not blobs then return azFail(az.err ~= '' and az.err or 'данные браузера повреждены') end
  kernel32.CreateDirectoryA(AZ_DIR, nil)
  azCloseProc(az.old_proc, true)
  az.old_proc = nil
  az.status = 'setup'
  az.err = ''
  az.setup_at = monotime()
  azWrite(AZ_DIR .. '\\setup.ps1', blobs.setup)
  os.remove(AZ_DIR .. '\\setup_status.txt')
  local cmd = string.format('"%s" -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%s\\setup.ps1" "%s"', azPsPath(), AZ_DIR, AZ_DIR)
  local pid
  pid, az.setup_proc = azSpawn(cmd, true)
  if not pid then azFail('не удалось запустить PowerShell') end
end

function azStartHelper()
  local blobs = azLoadBlobs()
  if not blobs then return azFail(az.err ~= '' and az.err or 'данные браузера повреждены') end
  azLog('browser start: resolving game window without GTA memory reads')
  local hwnd = azGameHwnd()
  if not hwnd then return azFail('не найдено окно игры') end
  local unicodeOk, unicode = pcall(function() return user32.IsWindowUnicode(hwnd) ~= 0 end)
  az.unicode = unicodeOk and unicode or false
  kernel32.CreateDirectoryA(AZ_DIR, nil)
  azKillHelper()
  azCleanupOld()
  -- Без DirectX/COM: в MoonLoader это даёт cannot resume non-suspended coroutine.
  az.gm = true
  az.loaded, az.frame, az.shown, az.wait = false, false, false, 0
  az.ready_nav = false
  az.sid = tostring(os.time()) .. '_' .. tostring(math.floor(monotime() * 1000)) .. '_' .. tostring(math.random(100, 999))
  az.cmd = AZ_DIR .. '\\cmd_' .. az.sid .. '.txt'
  az.state = AZ_DIR .. '\\state_' .. az.sid .. '.txt'
  az.sent, az.tick, az.title = {}, nil, ''
  azWrite(az.cmd, az.want_url ~= '' and ('start ' .. az.want_url .. '\n') or '')
  azLog('запуск WebView2: отдельный процесс, окно поверх игры')
  azWrite(AZ_DIR .. '\\helper.ps1', blobs.helper_ps)
  azWrite(AZ_DIR .. '\\helper.cs', blobs.helper_cs)
  local cmd = string.format('"%s" -NoProfile -NonInteractive -ExecutionPolicy Bypass -STA -File "%s\\helper.ps1" "%s" %.0f %d %s %d',
    azPsPath(), AZ_DIR, AZ_DIR, tonumber(ffi.cast('intptr_t', hwnd)), azPid, az.sid, az.gm and 1 or 0)
  az.pid, az.hproc = azSpawn(cmd, true)
  if not az.pid then return azFail('не удалось запустить PowerShell') end
  az.status = 'starting'
  az.err = ''
  az.started_at = monotime()
  az.tick_t = monotime()
end

function azEnsure()
  if az.status ~= 'idle' or monotime() < az.hold then return end
  if azFilesOk() and not az.force_setup then azStartHelper() else azStartSetup() end
end

function azRestart()
  if deferUiAction(azRestart) then return end
  if az.cmd then azSend('quit') end
  if az.old_proc ~= nil then azCloseProc(az.old_proc, true) end
  az.old_proc, az.old_kill = az.hproc, monotime() + 3
  az.hproc = nil
  az.status = 'idle'
  az.shown = false
  az.pending, az.hold = true, monotime() + 1.2
  az.tries = 1
  az.gave_up = false
end

function azPollState()
  if az.old_proc ~= nil and monotime() >= az.old_kill then
    azCloseProc(az.old_proc, true)
    az.old_proc = nil
  end
  if az.pending and az.status == 'idle' and monotime() >= az.hold then
    az.pending = false
    azEnsure()
  end
  if az.status == 'setup' then
    local s = azRead(AZ_DIR .. '\\setup_status.txt')
    if s and s:find('^ok') then
      azCloseProc(az.setup_proc, false)
      az.setup_proc = nil
      az.force_setup = false
      if azFilesOk() then azStartHelper() else azFail('компоненты не найдены после загрузки') end
    elseif s and s:find('^error') then
      azFail('загрузка компонентов: ' .. s:gsub('^error%s*', ''))
    elseif monotime() - az.setup_at > 180 then
      azFail('загрузка компонентов заняла слишком много времени')
    end
    return
  end
  if az.status ~= 'starting' and az.status ~= 'ready' then return end
  local s = azRead(az.state)
  if not s then
    if az.status == 'starting' and monotime() - az.started_at > 60 then azFail('помощник не запустился') end
    return
  end
  local st = azParseState(s)
  if st.fatal then return azFail(st.fatal) end
  if az.status == 'starting' and monotime() - az.started_at > 60 then
    return azFail('WebView2 не завершил запуск. Проверьте Runtime и helper.log')
  end
  if st.recover then
    azLog('recover: ' .. tostring(st.recover))
    azKillHelper()
    az.status = 'idle'
    az.pending, az.hold = true, monotime() + 1.2
    return
  end
  if st.tick and st.tick ~= az.tick then
    az.tick = st.tick
    az.tick_t = monotime()
  end
  if st.ready == '1' and az.status ~= 'ready' then az.status = 'ready' end
  if st.loaded == '1' and not az.loaded then az.loaded = true end
  if st.frame == '1' then az.frame = true end
  if st.title then az.title = st.title end
  if az.status == 'ready' and az.want_url ~= '' and not az.ready_nav then
    az.ready_nav = true
    azSend('nav ' .. az.want_url)
  end
  if monotime() - az.tick_t > 12 and az.status == 'ready' then
    azLog('браузер не отвечает, перезапуск')
    azRestart()
  end
end

function azClamp(v, a, b)
  return math.max(a, math.min(b, v))
end

function azKeyMods()
  local m = 0
  if user32.GetAsyncKeyState(0x10) < 0 then m = m + 8 end
  if user32.GetAsyncKeyState(0x11) < 0 then m = m + 2 end
  if user32.GetAsyncKeyState(0x12) < 0 then m = m + 1 end
  return m
end

function azKeyName(vk)
  local names = { [8]='Backspace', [9]='Tab', [13]='Enter', [16]='Shift', [17]='Control', [18]='Alt', [27]='Escape', [32]='Space', [33]='PageUp', [34]='PageDown', [35]='End', [36]='Home', [37]='ArrowLeft', [38]='ArrowUp', [39]='ArrowRight', [40]='ArrowDown', [45]='Insert', [46]='Delete' }
  if names[vk] then return names[vk] end
  if vk >= 65 and vk <= 90 then return string.char(vk) end
  if vk >= 48 and vk <= 57 then return 'Digit' .. tostring(vk - 48) end
  if vk >= 112 and vk <= 135 then return 'F' .. tostring(vk - 111) end
  return '-'
end

function azReleaseKeyboard()
  for vk, name in pairs(az.keys) do azSend(string.format('ku %d 0 %s', vk, name)) end
  az.keys = {}
  az.kb = false
  azSend('focus 0')
end

function azKeyboardActive()
  if not cefOpen or not mouseHold or az.status ~= 'ready' or not az.kb then return false end
  return not ui.textInputActive
end

function azRelayKeyboard(msg, wparam, lparam)
  if not azKeyboardActive() then return false end
  local vk = tonumber(wparam) or 0
  local mods = azKeyMods()
  if msg == 0x0102 or msg == 0x0106 or msg == 0x0109 then
    if msg == 0x0109 and vk == 0xFFFF then return true end
    if vk >= 32 and vk ~= 127 then
      if az.unicode == false and vk >= 128 and vk <= 255 then
        local text = string.char(vk)
        local wideChar = ffi.new('unsigned short[2]')
        if kernel32.MultiByteToWideChar(0, 0, text, 1, wideChar, 2) > 0 then vk = tonumber(wideChar[0]) end
      end
      azSend(string.format('kc %d 0 %d', vk, mods))
    end
    return true
  end
  if msg ~= 0x100 and msg ~= 0x104 and msg ~= 0x101 and msg ~= 0x105 then return false end
  -- Alt remains the switch between the browser and game controls.
  if vk == 18 or vk == 164 or vk == 165 then return false end
  local name = azKeyName(vk)
  if msg == 0x101 or msg == 0x105 then
    az.keys[vk] = nil
    azSend(string.format('ku %d %d %s', vk, mods, name))
  else
    local command = '-'
    if mods % 4 >= 2 then
      command = ({[65]='selectAll', [67]='copy', [86]='paste', [88]='cut', [90]='undo', [89]='redo'})[vk] or '-'
    end
    local repeatKey = math.floor((tonumber(lparam) or 0) / 1073741824) % 2
    az.keys[vk] = name
    azSend(string.format('kd %d %d %d %s %s', vk, mods, repeatKey, name, command))
  end
  return true
end

function azFeedWeb(px, py, sw, sh, hov)
  if not az.gm or not mouseHold or az.status ~= 'ready' or sw < 1 or sh < 1 then return end
  local lib = imgui
  if not lib then return end
  local mp = lib.GetMousePos()
  local lx = azClamp(mp.x - px, 0, sw - 1)
  local ly = azClamp(mp.y - py, 0, sh - 1)
  local bx, by = math.floor(lx), math.floor(ly)
  local fx = azClamp(math.floor(lx / sw * 10000 + 0.5), 0, 10000)
  local fy = azClamp(math.floor(ly / sh * 10000 + 0.5), 0, 10000)
  local m = azKeyMods()
  local held = false
  for b = 0, 2 do
    if hov and lib.IsMouseClicked(b) then
      az.cap[b] = true
      az.kb = true
      azSend('focus 1')
      az.web_hit = true
      local t, c = monotime(), az.clk
      if c and c.b == b and t - c.t < 0.4 and math.abs(bx - c.x) < 6 and math.abs(by - c.y) < 6 then
        c.n = math.min(c.n + 1, 3)
      else
        c = { n = 1, b = b }
        az.clk = c
      end
      c.t, c.x, c.y = t, bx, by
      azSend(string.format('md %d %d %s %d %d', fx, fy, AZ_BTN[b], m, c.n))
    elseif az.cap[b] and not lib.IsMouseDown(b) then
      az.cap[b] = nil
      azSend(string.format('mu %d %d %s %d %d', fx, fy, AZ_BTN[b], m, az.clk and az.clk.n or 1))
    end
    if az.cap[b] then held = true end
  end
  if hov or held then
    if bx ~= az.mx or by ~= az.my then
      az.mx, az.my = bx, by
      azSend(string.format('mm %d %d', fx, fy))
    end
    local wheel = lib.GetIO().MouseWheel
    if hov and wheel ~= 0 then
      azSend(string.format('mw %d %d %d %d', fx, fy, math.floor(-wheel * 100), m))
    end
  elseif az.was_hov then
    azSend('ml')
    az.mx, az.my = -1, -1
  end
  az.was_hov = hov or held
  if not hov and not held and lib.IsMouseClicked(0) then azReleaseKeyboard() end
end

function azSyncView()
  if az.status ~= 'starting' and az.status ~= 'ready' then return end
  azSendK('frame', 'frame none 0 0 0 0 0 0 0 0 1.0000')
  azSendK('lock', 'lock 0')
  azSendK('vol', 'vol 60')
  azSendK('mute', 'mute 0')
  if not cefOpen then
    azSendK('view', 'view hide')
    azSendK('inter', 'inter 0')
    az.shown = false
    return
  end
  local rx, ry = getScreenResolution()
  local x = math.floor(cefView.x or 40)
  local y = math.floor(cefView.y or 80)
  local w = math.floor(cefView.w or CEF_W)
  local h = math.floor(cefView.h or CEF_H)
  azSendK('view', string.format('view float %d %d %d %d %d %d', x, y, w, h, rx, ry))
  az.shown = true
  if az.gm then
    azSendK('inter', 'inter 1')
  else
    azSendK('inter', 'inter ' .. (mouseHold and 1 or 0))
  end
end

function imguiScale(lib)
  local sw, sh = getScreenResolution()
  local io = lib.GetIO and lib.GetIO() or nil
  if not io or not io.DisplaySize or not sw or sw < 1 or not sh or sh < 1 then
    return 1, 1
  end
  local sx = io.DisplaySize.x / sw
  local sy = io.DisplaySize.y / sh
  if sx ~= sx or sy ~= sy or sx < 0.5 or sx > 3 or sy < 0.5 or sy > 3 then
    return 1, 1
  end
  if math.abs(sx - 1) < 0.04 then sx = 1 end
  if math.abs(sy - 1) < 0.04 then sy = 1 end
  return sx, sy
end

function browserOrigin(w, h)
  local sw, sh = getScreenResolution()
  w = w or CEF_W
  h = h or CEF_H
  local x = math.floor(sw / 2 + 64)
  local y = math.floor((sh - h) / 2)
  if x < 0 then x = 0 end
  if y < 0 then y = 0 end
  if x + w > sw then x = math.max(0, sw - w) end
  if y + h > sh then y = math.max(0, sh - h) end
  return x, y
end

function clampSize(w, h)
  local sw, sh = getScreenResolution()
  local maxW = math.max(1, math.min(CEF_MAX_W, sw - 8))
  local maxH = math.max(1, math.min(CEF_MAX_H, sh - 40))
  w = math.floor(tonumber(w) or CEF_W)
  h = math.floor(tonumber(h) or CEF_H)
  return math.max(math.min(CEF_MIN_W, maxW), math.min(w, maxW)), math.max(math.min(CEF_MIN_H, maxH), math.min(h, maxH))
end

function savedBrowserSize()
  local w = tonumber(cfg.referenz.cefW) or CEF_W
  local h = tonumber(cfg.referenz.cefH) or CEF_H
  local cw, ch = clampSize(w, h)
  if cw ~= w or ch ~= h then
    cfg.referenz.cefW = cw
    cfg.referenz.cefH = ch
    saveCfg()
  end
  return cw, ch
end

function clampBrowser(x, y, w, h)
  local sw, sh = getScreenResolution()
  w = w or cefView.w or CEF_W
  h = h or cefView.h or CEF_H
  x = math.floor(x)
  y = math.floor(y)
  if x < 0 then x = 0 end
  if y < 32 then y = 32 end
  if x > sw - w then x = math.max(0, sw - w) end
  if y > sh - h then y = math.max(32, sh - h) end
  return x, y
end

function commitBrowserSize()
  local w, h = clampSize(cefView.w or CEF_W, cefView.h or CEF_H)
  cefView.w, cefView.h = w, h
  cefCommitW, cefCommitH = w, h
  cfg.referenz.cefW = w
  cfg.referenz.cefH = h
  saveCfg()
  az.sent.view = nil
end

function browseNav(url)
  az.want_url = tostring(url or '')
  az.ready_nav = false
  if az.status == 'ready' and az.want_url ~= '' then
    az.ready_nav = true
    azSend('nav ' .. az.want_url)
  end
end

function openReferenzCef(url)
  if deferUiAction(openReferenzCef, url) then return end
  local blobs = azLoadBlobs()
  if not blobs then
    chat(az.err ~= '' and az.err or 'данные браузера повреждены')
    return
  end
  az.want_url = tostring(url or '')
  local spawn = not cefOpen
  if spawn then
    local bw, bh = savedBrowserSize()
    cefOpen = true
    cefView.w, cefView.h = bw, bh
    cefCommitW, cefCommitH = bw, bh
    local ox, oy = browserOrigin(bw, bh)
    local sx, sy = tonumber(cfg.referenz.cefX), tonumber(cfg.referenz.cefY)
    if sx and sy and sx >= 0 and sy >= 0 then
      ox, oy = clampBrowser(sx, sy, bw, bh)
    end
    cefView.x, cefView.y = ox, oy
    az.sent = {}
    if az.status == 'idle' or az.status == 'fatal' then
      az.status = 'idle'
      az.hold = 0
      azEnsure()
    elseif az.status == 'ready' then
      az.sent.view = nil
    end
  end
  browseNav(url)
  cefView.placed = true
  barMouse = mouseHold
  if spawn and not cursorTold then
    cursorTold = true
    chat('Браузер WebView2. Мышь у скрипта, Alt отдаёт её игре')
  end
  if az.status == 'setup' then
    chat('Первый запуск браузера: скачиваю компоненты (~10 МБ)')
  end
end

function closeReferenzCef()
  if not cefOpen then return end
  azReleaseKeyboard()
  barMouse = false
  cefOpen = false
  barDragX, barDragY = nil, nil
  dragHeld = false
  barSizeX, barSizeY = nil, nil
  sizeHeld = false
  sizeApply = false
  hub.forum = ''
  az.want_url = ''
  az.ready_nav = false
  az.sent.view = nil
  azSendK('view', 'view hide')
  azSendK('inter', 'inter 0')
  az.shown = false
  for b = 0, 2 do az.cap[b] = nil end
end

function killBrowseHelper()
  azCloseProc(az.setup_proc, true)
  az.setup_proc = nil
  if az.cmd then azSend('quit') end
  azKillHelper()
  if az.old_proc ~= nil then azCloseProc(az.old_proc, true) end
  az.old_proc = nil
  az.status = 'idle'
  az.cmd, az.state = nil, nil
end

function pumpBrowse()
  if az.pumping then return end
  az.pumping = true
  local now = monotime()
  if now - (az.poll_at or 0) >= 0.3 then
    az.poll_at = now
    local ok, err = pcall(azPollState)
    if not ok then azLog('poll: ' .. tostring(err)) end
  end
  local ok2, err2 = pcall(azSyncView)
  if not ok2 then azLog('sync: ' .. tostring(err2)) end
  az.pumping = false
end

function authHead()
  return 'Authorization: Bearer ' .. tostring(cfg.referenz.token or '')
end

function absSite(url)
  url = tostring(url or ''):gsub('\\/', '/')
  if url:find('^https?://') then return url end
  if url:sub(1, 1) ~= '/' then url = '/' .. url end
  return SITE .. url
end

function parseShots(body)
  local data = parseJson(body)
  if not data then return {} end
  local rows = data.items or data.photos or data
  local list = {}
  if type(rows) ~= 'table' then return list end
  for _, row in ipairs(rows) do
    if type(row) == 'table' and type(row.id) == 'string' and row.id:match('^[%w_-]+$') and type(row.url) == 'string' then
      list[#list + 1] = {
        id = row.id, url = absSite(row.url), review = row.review == true, kind = row.kind,
        vis = row.visibility or 'private', status = row.status or '',
        albumId = type(row.albumId) == 'string' and row.albumId or nil,
        name = row.originalName or '', canPublic = row.canPublic == true,
      }
    end
  end
  return list
end

function parseAlbums(body)
  local data = parseJson(body)
  if not data then return {} end
  local rows = data.items or data.albums or data
  local list = {}
  if type(rows) ~= 'table' then return list end
  for _, row in ipairs(rows) do
    if type(row) == 'table' and type(row.id) == 'string' and row.id:match('^%w+$') and type(row.title) == 'string' then
      list[#list + 1] = { id = row.id, title = row.title, count = tostring(row.count or 0), vis = row.visibility or 'private', desc = row.description or '' }
    end
  end
  return list
end

thumbThread = nil
local effilLib = nil
local shrinkShot
pcall(function() effilLib = require('effil') end)

function httpAsync(method, url, headers, body)
  if not effilLib or not coroutine.running() then return false end
  local okStart, runner = pcall(function()
    return effilLib.thread(function(method, url, rawHeaders, body)
      local okReq, requests = pcall(require, 'requests')
      if not okReq or not requests then return false, 'no requests' end
      local fields = {}
      for line in tostring(rawHeaders or ''):gmatch('[^\r\n]+') do
        local key, value = line:match('^([^:]+):%s*(.*)$')
        if key then fields[key] = value end
      end
      local options = { headers = fields, timeout = 20 }
      if method ~= 'GET' then options.data = body or '' end
      local ok, response = pcall(method == 'GET' and requests.get or requests.post, url, options)
      if not ok or not response or type(response.text) ~= 'string' then return false, 'request failed' end
      return true, response.text, tonumber(response.status_code)
    end)(method, url, headers or '', body or '')
  end)
  if not okStart or not runner then return false end
  httpJobs[runner] = true
  local deadline = monotime() + 30
  while monotime() < deadline do
    local okStatus, status, err = pcall(function() return runner:status() end)
    if not okStatus or err or status == 'failed' or status == 'cancelled' or status == 'canceled' then
      httpJobs[runner] = nil
      return true, nil, 'request worker failed'
    end
    if status == 'completed' then
      httpJobs[runner] = nil
      local ok, success, response, code = pcall(function() return runner:get(0) end)
      if ok and not success and response == 'no requests' then return false end
      if not ok or not success then return true, nil, 'request failed' end
      return true, response, nil, code
    end
    wait(0)
  end
  pcall(function() runner:cancel(0) end)
  httpJobs[runner] = nil
  return true, nil, 'request timeout'
end

function looksImage(bin)
  if type(bin) ~= 'string' or #bin < 32 then return false end
  if bin:sub(1, 2) == '\255\216' or bin:sub(1, 2) == 'BM' or bin:sub(1, 4) == 'GIF8' then return true end
  if bin:sub(1, 8) == '\137PNG\r\n\26\n' then return true end
  if bin:sub(1, 4) == 'RIFF' and bin:sub(9, 12) == 'WEBP' then return true end
  return false
end

function finishThumb(item, id, bin)
  if not (ui.hub and ui.hub[0]) or not looksImage(bin) then
    item.miss = true
    return
  end
  local small = shrinkShot(id, bin)
  if small and looksImage(small) then
    if not stageThumbBytes(id, small) then item.miss = true end
  elseif #bin < 4000000 then
    if not stageThumbBytes(id, bin) then item.miss = true end
  else
    item.miss = true
  end
end

function stageThumbBytes(id, bytes)
  if type(id) ~= 'string' or type(bytes) ~= 'string' then return false end
  if #id == 0 or #id > 39 or #bytes < 32 or #bytes > 4000000 then return false end
  if texFlag[0] ~= 0 then
    hub.raw[id] = bytes
    return true
  end
  ffi.copy(texBuf, bytes, #bytes)
  texLen[0] = #bytes
  hub.pendingId = id
  texFlag[0] = 1
  return true
end

function pumpThumbs()
  local flag = texFlag[0]
  if flag == 2 or flag == 3 then
    if flag == 3 and hub.pendingId then hub.miss[hub.pendingId] = true end
    hub.pendingId = nil
    texFlag[0] = 0
    flag = 0
  end
  if flag ~= 0 then return end
  local id, bytes = nil, nil
  for key, value in pairs(hub.raw) do
    id, bytes = key, value
    break
  end
  if not id then return end
  hub.raw[id] = nil
  if not stageThumbBytes(id, bytes) then hub.miss[id] = true end
end

function bakePendingTex()
  if texFlag[0] ~= 1 or not imgui or not hub.pendingId then return end
  local n = tonumber(texLen[0]) or 0
  local id = hub.pendingId
  local count, oldest, age = 0, nil, math.huge
  for key in pairs(hub.tex) do
    count = count + 1
    if key ~= hub.pick and not (hub.thumbWanted and hub.thumbWanted[key]) and (hub.texUsed[key] or 0) < age then
      oldest, age = key, hub.texUsed[key] or 0
    end
  end
  if count >= 64 and not oldest then
    for key in pairs(hub.tex) do if key ~= hub.pick then oldest = key; break end end
  end
  if count >= 64 and oldest then
    if imgui.ReleaseTexture then pcall(imgui.ReleaseTexture, hub.tex[oldest]) end
    hub.tex[oldest], hub.texUsed[oldest] = nil, nil
  end
  local ok, tex = pcall(imgui.CreateTextureFromFileInMemory, texBuf, n)
  if ok and tex ~= nil then
    hub.tex[id] = tex
    hub.texClock = hub.texClock + 1
    hub.texUsed[id] = hub.texClock
    texFlag[0] = 2
  else
    texFlag[0] = 3
  end
end

function thumbnailList()
  if cefOpen then
    if hub.side == 'albums' then return hub.sideShots, hub.sideShotLimit or 20 end
    return hub.shots, hub.shotLimit or 20
  end
  if hub.tab == 'albums' and hub.openAlbum then return hub.albumShots, hub.albumShotLimit or 20 end
  if hub.tab == 'shots' then return hub.shots, hub.shotLimit or 20 end
  return {}, 0
end

function nextThumbnail()
  local list, limit = thumbnailList()
  local function needed(shot)
    return not hub.tex[shot.id] and not hub.raw[shot.id] and not shot.miss and not hub.miss[shot.id]
  end
  for i, shot in ipairs(list) do
    if i > limit then break end
    if shot.id == hub.pick and needed(shot) then return shot end
  end
  for i, shot in ipairs(list) do
    if i > limit then break end
    if needed(shot) and (not hub.thumbWanted or hub.thumbWanted[shot.id]) then return shot end
  end
end

function wantThumbnail(lib, id)
  if hub.thumbWanted and (not lib.IsItemVisible or lib.IsItemVisible()) then hub.thumbWanted[id] = true end
end

function takeThumb()
  if not ui.hub or not ui.hub[0] then return end
  if thumbThread then
    if thumbThread.gen ~= (hub.loginGen or 0) then
      pcall(function() thumbThread.th:cancel(0) end)
      thumbThread = nil
      return
    end
    if monotime() >= thumbThread.deadline then
      pcall(function() thumbThread.th:cancel(0) end)
      thumbThread.item.miss = true
      thumbThread = nil
      return
    end
    local st, err = nil, nil
    pcall(function()
      st, err = thumbThread.th:status()
    end)
    if err or st == 'failed' or (st == 'canceled' or st == 'cancelled') then
      thumbThread.item.miss = true
      thumbThread = nil
      return
    end
    if st ~= 'completed' then return end
    local okFlag, info = false, nil
    pcall(function()
      okFlag, info = thumbThread.th:get()
    end)
    local bin = nil
    if okFlag and type(info) == 'string' then
      local f = io.open(info, 'rb')
      if f then
        bin = f:read('*a')
        f:close()
        pcall(os.remove, info)
      end
    end
    finishThumb(thumbThread.item, thumbThread.id, bin)
    thumbThread = nil
    return
  end
  local item = nextThumbnail()
  if not item then return end
  if not effilLib then
    item.miss = true
    return
  end
  local url, id = item.url, item.id
  local token = not item.pub and url:sub(1, #SITE + 1) == SITE .. '/' and tostring(cfg.referenz.token or '') or ''
  local dir = getWorkingDirectory() .. '\\referenz-cache'
  pcall(function() kernel32.CreateDirectoryA(dir, nil) end)
  local path = dir .. '\\' .. id .. '.bin'
  local ok, th = pcall(function()
    return effilLib.thread(function(photoUrl, photoToken, photoPath)
      local okReq, requests = pcall(require, 'requests')
      if not okReq or not requests then return false, 'no requests' end
      local okHttp, resp = pcall(requests.get, photoUrl, {
        headers = photoToken ~= '' and { ['Authorization'] = 'Bearer ' .. photoToken } or {},
        timeout = 30,
      })
      if not okHttp or not resp or tonumber(resp.status_code) ~= 200 or type(resp.text) ~= 'string' or #resp.text < 32 then
        return false, 'empty'
      end
      local f = io.open(photoPath, 'wb')
      if not f then return false, 'file' end
      f:write(resp.text)
      f:close()
      return true, photoPath
    end)(url, token, path)
  end)
  if not ok or th == nil then
    item.miss = true
    return
  end
  thumbThread = { th = th, item = item, id = id, gen = hub.loginGen or 0, deadline = monotime() + 40 }
end

function addShots(body)
  local seen = {}
  for _, shot in ipairs(hub.shots) do seen[shot.id] = true end
  for _, shot in ipairs(parseShots(body or '')) do
    local url = shot.url:lower()
    if not seen[shot.id] and shot.kind ~= 'video' and not url:match('%.mp4[%?#]?') and not url:match('%.webm[%?#]?') then
      hub.shots[#hub.shots + 1] = shot
      seen[shot.id] = true
    end
  end
  local keep = false
  for _, shot in ipairs(hub.shots) do
    if shot.id == hub.pick then keep = true break end
  end
  if not keep then hub.pick = hub.shots[1] and hub.shots[1].id or nil end
end

function loadHubAlbums(limit, gen, token)
  while #hub.shots < limit and (hub.albumCursor or 0) < #hub.albums do
    local nextIndex = (hub.albumCursor or 0) + 1
    local album = hub.albums[nextIndex]
    wait(0)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token or useImgbb() then return end
    local body = httpGet(SITE .. '/api/albums/' .. album.id, authHead())
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token or useImgbb() then return end
    local err = readErr(body)
    if err then hub.note = err; return end
    addShots(body)
    hub.albumCursor = nextIndex
  end
end

function loadMoreShots()
  if deferUiAction(loadMoreShots) then return end
  if hub.loading or hub.albumBusy or hub.photoBusy then return end
  hub.shotLimit = (hub.shotLimit or 20) + 20
  if useImgbb() or #hub.shots >= hub.shotLimit or (hub.albumCursor or 0) >= #hub.albums then return end
  hub.loading = true
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    local ok = pcall(loadHubAlbums, hub.shotLimit, gen, token)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    hub.loading = false
    if not ok then hub.note = 'Не удалось загрузить список. Повторите ещё раз.' end
  end)
end

function loadHub()
  if deferUiAction(loadHub) then return end
  if hub.albumBusy or hub.photoBusy or hub.loading then return end
  hub.shotLimit, hub.albumLimit, hub.albumCursor = 20, 20, 0
  if useImgbb() then
    hub.shots = readImgbbShots()
    hub.albums, hub.openAlbum, hub.sideAlbum = {}, nil, nil
    hub.side = 'shots'
    if hub.tab == 'albums' then hub.tab = 'shots' end
    hub.note = #hub.shots == 0 and 'Пока нет кадров ImgBB. Нажмите ' .. shotKeyLabel() or ''
    return
  end
  if not loggedIn() then return end
  hub.loading, hub.note = true, ''
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    local ok = pcall(function()
      wait(0)
      if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token or useImgbb() then return end
      local hdr = authHead()
      local shots = httpGet(SITE .. '/api/inbox', hdr)
      local albums = httpGet(SITE .. '/api/albums?user=' .. tostring(cfg.referenz.username), hdr)
      if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token or useImgbb() then return end
      local err = readErr(shots) or readErr(albums)
      if err then hub.note = err; return end
      hub.shots, hub.albums = {}, parseAlbums(albums)
      addShots(shots)
      loadHubAlbums(hub.shotLimit, gen, token)
      if #hub.shots == 0 and #hub.albums == 0 then hub.note = 'Пока пусто' end
    end)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    hub.loading = false
    if not ok then hub.note = 'Не удалось обновить список. Повторите ещё раз.' end
  end)
end

function shrinkShot(id, bytes)
  if not gdiplus or not bytes then return nil end
  local dir = getWorkingDirectory() .. '\\referenz-cache'
  pcall(function() kernel32.CreateDirectoryA(dir, nil) end)
  local ext = '.jpg'
  if bytes:sub(1, 8) == '\137PNG\r\n\26\n' then ext = '.png'
  elseif bytes:sub(1, 4) == 'RIFF' and bytes:sub(9, 12) == 'WEBP' then ext = '.webp'
  elseif bytes:sub(1, 2) ~= '\255\216' then ext = '.img' end
  local src = dir .. '\\' .. id .. ext
  local dst = dir .. '\\' .. id .. '.thumb.jpg'
  local f = io.open(src, 'wb')
  if not f then return nil end
  f:write(bytes)
  f:close()
  local image = ffi.new('void*[1]')
  if gdiplus.GdipLoadImageFromFile(wide(src), image) ~= 0 or image[0] == nil then
    return nil
  end
  local w = ffi.new('unsigned int[1]')
  local h = ffi.new('unsigned int[1]')
  gdiplus.GdipGetImageWidth(image[0], w)
  gdiplus.GdipGetImageHeight(image[0], h)
  local tw, th = tonumber(w[0]) or 1, tonumber(h[0]) or 1
  local edge = 480
  if tw > edge or th > edge then
    if tw >= th then
      th = math.max(1, math.floor(th * edge / tw))
      tw = edge
    else
      tw = math.max(1, math.floor(tw * edge / th))
      th = edge
    end
  end
  local thumb = ffi.new('void*[1]')
  local status = gdiplus.GdipGetImageThumbnail(image[0], tw, th, thumb, nil, nil)
  gdiplus.GdipDisposeImage(image[0])
  if status ~= 0 or thumb[0] == nil then return nil end
  status = gdiplus.GdipSaveImageToFile(thumb[0], wide(dst), jpegClsid, nil)
  gdiplus.GdipDisposeImage(thumb[0])
  if status ~= 0 then return nil end
  local rf = io.open(dst, 'rb')
  if not rf then return nil end
  local out = rf:read('*a')
  rf:close()
  if not out or #out < 32 then return nil end
  return out
end

local clipPending = nil

pcall(ffi.cdef, [[
  int OpenClipboard(void* hwnd);
  int CloseClipboard(void);
  int EmptyClipboard(void);
  void* SetClipboardData(unsigned int format, void* mem);
  void* GlobalAlloc(unsigned int flags, unsigned long bytes);
  void* GlobalLock(void* mem);
  int GlobalUnlock(void* mem);
  void* GlobalFree(void* mem);
]])

function clipNull(p)
  if p == nil then return true end
  local ok, n = pcall(function() return tonumber(ffi.cast('uintptr_t', p)) end)
  return not ok or n == nil or n == 0
end

function writeClipboard(text)
  text = tostring(text or '')
  if text == '' then return false end
  local GMEM_MOVEABLE = 2
  local function alloc(bytes)
    local hmem = kernel32.GlobalAlloc(GMEM_MOVEABLE, bytes)
    if clipNull(hmem) then return nil end
    local ptr = kernel32.GlobalLock(hmem)
    if clipNull(ptr) then
      kernel32.GlobalFree(hmem)
      return nil
    end
    ffi.fill(ptr, bytes)
    return hmem, ptr
  end
  local ansi, ansiPtr = alloc(#text + 1)
  local unicode = wide(text)
  local wideMem, widePtr = alloc(ffi.sizeof(unicode))
  if ansi == nil or wideMem == nil then
    if ansi ~= nil then
      kernel32.GlobalUnlock(ansi)
      kernel32.GlobalFree(ansi)
    end
    if wideMem ~= nil then
      kernel32.GlobalUnlock(wideMem)
      kernel32.GlobalFree(wideMem)
    end
    return false
  end
  ffi.copy(ansiPtr, text)
  kernel32.GlobalUnlock(ansi)
  ffi.copy(widePtr, unicode, ffi.sizeof(unicode))
  kernel32.GlobalUnlock(wideMem)
  if user32.OpenClipboard(nil) == 0 then
    kernel32.GlobalFree(ansi)
    kernel32.GlobalFree(wideMem)
    return false
  end
  user32.EmptyClipboard()
  local a = user32.SetClipboardData(1, ansi)
  local w = user32.SetClipboardData(13, wideMem)
  user32.CloseClipboard()
  if clipNull(a) then kernel32.GlobalFree(ansi) end
  if clipNull(w) then kernel32.GlobalFree(wideMem) end
  return not clipNull(a) or not clipNull(w)
end

function hubClip(url)
  clipPending = tostring(url or '')
end

function flushClip()
  if not clipPending or clipPending == '' then return end
  local ok, done = pcall(writeClipboard, clipPending)
  if ok and done then clipPending = nil end
end

pcall(ffi.cdef, 'short __stdcall GetAsyncKeyState(int vKey);')

function keyDown(vk)
  local ok, state = pcall(user32.GetAsyncKeyState, vk)
  if ok and state ~= nil and (tonumber(state) or 0) < 0 then return true end
  return type(isKeyDown) == 'function' and isKeyDown(vk) or false
end

function altHeld()
  return keyDown(0x12) or keyDown(0xA4) or keyDown(0xA5)
end

function apiPost(path, payload)
  return httpPost(
    SITE .. path,
    'Content-Type: application/json\r\n' .. authHead(),
    payload or '{}'
  )
end

function readErr(body)
  if not body or body == '' then return 'Нет связи с сайтом' end
  local data = parseJson(body)
  if not data then return 'Некорректный ответ сайта' end
  if type(data.error) == 'string' then return data.error end
  if data.error ~= nil or data.success == false then
    return type(data.error) == 'table' and type(data.error.message) == 'string' and data.error.message or 'Ошибка сервера'
  end
  return nil
end

function visName(vis)
  if vis == 'link' then return 'По ссылке' end
  if vis == 'public' then return 'В ленте' end
  return 'Только я'
end

function validVis(vis)
  return vis == 'private' or vis == 'link' or vis == 'public'
end

function availableWidth(lib)
  return math.max(1, lib.GetContentRegionAvail().x)
end

function beginCard(lib, id, size)
  local pushed = pushStyleMetric(lib, 'WindowPadding', 10, 10)
  lib.BeginChild(id, size, true)
  if pushed then lib.PopStyleVar() end
end

function wrappedText(lib, text, muted)
  if muted then lib.PushStyleColor(lib.Col.Text, v4(lib, PAL.muted)) end
  lib.TextWrapped('%s', tostring(text or ''))
  if muted then lib.PopStyleColor() end
end

function drawVisibility(lib, id, value, busy, onChange)
  lib.TextDisabled(busy and 'Сохраняю доступ…' or 'Кто видит')
  local width = availableWidth(lib)
  local stacked = width < 285
  local buttonW = stacked and width or (width - 16) / 3
  for i, vis in ipairs({'private', 'link', 'public'}) do
    if i > 1 and not stacked then lib.SameLine(0, 8) end
    local label = visName(vis) .. '##' .. id .. vis
    local pressed
    if vis == value then pressed = goldBtn(lib, label, buttonW, 32)
    else pressed = lib.Button(label, lib.ImVec2(buttonW, 32)) end
    if pressed and not busy and vis ~= value then onChange(vis) end
  end
  local hint = value == 'public' and 'Публикация в ленте — по правилам сайта.'
    or (value == 'link' and 'Откроет тот, кому вы отправите ссылку.' or 'Доступен только вашему аккаунту.')
  wrappedText(lib, hint, true)
end

function updateShotCopies(id, info)
  for _, list in ipairs({hub.shots, hub.albumShots, hub.sideShots}) do
    for _, shot in ipairs(list) do
      if shot.id == id then
        if validVis(info.visibility) then shot.vis = info.visibility end
        if info.status then shot.status = info.status end
        if info.review ~= nil then shot.review = info.review == true end
      end
    end
  end
end

function setPhotoVis(shot, vis)
  if deferUiAction(setPhotoVis, shot, vis) then return end
  if not shot or useImgbb() or hub.loading or hub.photoBusy or hub.albumBusy or not validVis(vis) then return end
  hub.photoBusy, hub.photoMsg = true, ''
  hub.photoMsgId = shot.id
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    wait(0)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    local body = apiPost('/api/photos/' .. shot.id .. '/visibility', '{"visibility":"' .. vis .. '"}')
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    hub.photoBusy = false
    local err = readErr(body)
    if err then hub.photoMsg = err; chat(err); return end
    local info = parseJson(body) or {}
    local photo = type(info.photo) == 'table' and info.photo or {}
    local actual = photo.visibility or info.visibility
    if not validVis(actual) then hub.photoMsg = 'Обновите список, чтобы проверить доступ'; return end
    photo.visibility = actual
    updateShotCopies(shot.id, photo)
    shot.vis = actual
    hub.photoMsg = info.note and info.note ~= '' and info.note or ('Доступ: ' .. visName(actual))
    chat(hub.photoMsg)
  end)
end

function applyAlbumVis(album, vis)
  album.vis = vis
  for _, item in ipairs(hub.albums) do if item.id == album.id then item.vis = vis end end
  for _, list in ipairs({hub.shots, hub.albumShots, hub.sideShots}) do
    for _, shot in ipairs(list) do
      if shot.albumId == album.id and shot.status == 'public' then shot.vis = vis end
    end
  end
end

function shotsFrom(body, cap)
  local list = {}
  cap = cap or math.huge
  for _, shot in ipairs(parseShots(body or '')) do
    local url = shot.url:lower()
    if #list < cap and shot.kind ~= 'video' and not url:match('%.mp4[%?#]?') and not url:match('%.webm[%?#]?') then
      list[#list + 1] = shot
    end
  end
  return list
end

function refreshAlbums()
  local albums = httpGet(SITE .. '/api/albums?user=' .. tostring(cfg.referenz.username), authHead())
  hub.albums = parseAlbums(albums or '')
  hub.albumCursor = 0
end

function openAlbum(album)
  if deferUiAction(openAlbum, album) then return end
  hub.openAlbum = {
    id = album.id,
    title = album.title or '',
    count = album.count or '0',
    vis = album.vis or 'private',
    desc = album.desc or '',
  }
  hub.albumShots = {}
  hub.albumMsg = ''
  hub.confirmDel = false
  hub.moveOpen = false
  hub.pick = nil
  local id = album.id
  lua_thread.create(function()
    wait(0)
    local body = httpGet(SITE .. '/api/albums/' .. id, authHead()) or ''
    if not hub.openAlbum or hub.openAlbum.id ~= id then return end
    local err = readErr(body)
    if err then
      hub.albumMsg = err
      return
    end
    local data = parseJson(body) or {}
    local info = type(data.album) == 'table' and data.album or data
    local vis, title, desc = info.visibility, info.title, info.description
    if vis then hub.openAlbum.vis = vis end
    if title and title ~= '' then hub.openAlbum.title = title end
    hub.openAlbum.desc = desc or ''
    hub.albumShots = shotsFrom(body)
    hub.albumShotLimit = 20
    hub.openAlbum.count = tostring(info.count or #hub.albumShots)
    hub.pick = hub.albumShots[1] and hub.albumShots[1].id or nil
    if ui.albumTitle then setBuf(ui.albumTitle, hub.openAlbum.title, 81) end
    if ui.albumDesc then setBuf(ui.albumDesc, hub.openAlbum.desc, 281) end
  end)
end

function loadSideAlbum(album)
  if deferUiAction(loadSideAlbum, album) then return end
  hub.sideAlbum = { id = album.id, title = album.title or '' }
  hub.sideShots = {}
  hub.sideNote = 'Загрузка…'
  local id = album.id
  lua_thread.create(function()
    wait(0)
    local body = httpGet(SITE .. '/api/albums/' .. id, authHead()) or ''
    if not hub.sideAlbum or hub.sideAlbum.id ~= id then return end
    local err = readErr(body)
    if err then
      hub.sideNote = err
      return
    end
    hub.sideShots = shotsFrom(body)
    hub.sideShotLimit = 20
    hub.sideNote = #hub.sideShots == 0 and 'В альбоме пусто' or ''
  end)
end

function createAlbum()
  if deferUiAction(createAlbum) then return end
  if hub.loading or hub.photoBusy or hub.albumBusy or not ui.albumTitle then return end
  local title = ffi.string(ui.albumTitle):gsub('^%s+', ''):gsub('%s+$', '')
  local desc = ui.albumDesc and ffi.string(ui.albumDesc) or ''
  desc = desc:gsub('^%s+', ''):gsub('%s+$', '')
  if title == '' then
    hub.albumMsg = 'Нужно название'
    return
  end
  hub.albumBusy = true
  hub.albumMsg = ''
  local vis = validVis(hub.newAlbumVis) and hub.newAlbumVis or 'private'
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    wait(0)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    local body = apiPost('/api/albums', '{"title":"' .. jsonEscape(title) .. '","description":"' .. jsonEscape(desc) .. '"}')
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    local err = readErr(body)
    if err then
      hub.albumBusy = false
      hub.albumMsg = err
      return
    end
    local info = parseJson(body) or {}
    local id = type(info.id) == 'string' and info.id or nil
    local accessError
    if id and vis ~= 'private' then
      local changed = apiPost('/api/albums/' .. id .. '/update', '{"visibility":"' .. vis .. '"}')
      if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
      accessError = readErr(changed)
      if not accessError then info = parseJson(changed) or info end
    end
    hub.albumBusy = false
    hub.newAlbumVis = 'private'
    if ui.albumTitle then setBuf(ui.albumTitle, '', 81) end
    if ui.albumDesc then setBuf(ui.albumDesc, '', 281) end
    chat('Альбом создан')
    refreshAlbums()
    if id then
      openAlbum({ id = id, title = title, count = '0', vis = info.visibility or 'private', desc = desc })
    end
    if accessError then hub.albumMsg = 'Альбом создан. Доступ не изменён: ' .. accessError end
  end)
end

function saveAlbum()
  if deferUiAction(saveAlbum) then return end
  local album = hub.openAlbum
  if not album or hub.loading or hub.albumBusy or hub.photoBusy or not ui.albumTitle then return end
  local title = ffi.string(ui.albumTitle):gsub('^%s+', ''):gsub('%s+$', '')
  local desc = ui.albumDesc and ffi.string(ui.albumDesc) or ''
  desc = desc:gsub('^%s+', ''):gsub('%s+$', '')
  if title == '' then
    hub.albumMsg = 'Нужно название'
    return
  end
  local vis = album.vis or 'private'
  hub.albumBusy = true
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    wait(0)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    local body = apiPost(
      '/api/albums/' .. album.id .. '/update',
      '{"title":"' .. jsonEscape(title) .. '","description":"' .. jsonEscape(desc) .. '","visibility":"' .. vis .. '"}'
    )
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    hub.albumBusy = false
    local err = readErr(body)
    if err then
      hub.albumMsg = err
      return
    end
    album.title = title
    album.desc = desc
    local info = parseJson(body) or {}
    if validVis(info.visibility) then applyAlbumVis(album, info.visibility) end
    hub.albumMsg = 'Сохранено'
    chat('Альбом сохранён')
    refreshAlbums()
  end)
end

function setAlbumVis(vis)
  if deferUiAction(setAlbumVis, vis) then return end
  local album = hub.openAlbum
  if not album or hub.loading or hub.albumBusy or hub.photoBusy or not validVis(vis) then return end
  hub.albumBusy = true
  hub.albumMsg = ''
  local gen, token = hub.loginGen or 0, cfg.referenz.token
  lua_thread.create(function()
    wait(0)
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    local body = apiPost(
      '/api/albums/' .. album.id .. '/update',
      '{"visibility":"' .. vis .. '"}'
    )
    if gen ~= (hub.loginGen or 0) or token ~= cfg.referenz.token then return end
    hub.albumBusy = false
    local err = readErr(body)
    if err then
      hub.albumMsg = err
      chat(err)
      return
    end
    local info = parseJson(body) or {}
    if not validVis(info.visibility) then hub.albumMsg = 'Обновите список, чтобы проверить доступ'; return end
    applyAlbumVis(album, info.visibility)
    hub.albumMsg = 'Доступ к альбому: ' .. visName(info.visibility)
    chat(hub.albumMsg)
  end)
end

function deleteAlbum()
  if deferUiAction(deleteAlbum) then return end
  local album = hub.openAlbum
  if not album or hub.albumBusy or hub.photoBusy then return end
  if not hub.confirmDel then
    hub.confirmDel = true
    hub.albumMsg = 'Нажмите ещё раз, альбом удалится'
    return
  end
  hub.albumBusy = true
  hub.confirmDel = false
  local id = album.id
  lua_thread.create(function()
    wait(0)
    local body = apiPost('/api/albums/' .. id .. '/delete', '{}')
    hub.albumBusy = false
    local err = readErr(body)
    if err then
      hub.albumMsg = err
      return
    end
    if hub.openAlbum and hub.openAlbum.id == id then
      hub.openAlbum = nil
      hub.albumShots = {}
    end
    hub.albumMsg = ''
    chat('Альбом удалён, снимки снова во входящих')
    refreshAlbums()
  end)
end

function movePhoto(shotId, albumId)
  if deferUiAction(movePhoto, shotId, albumId) then return end
  if hub.albumBusy then return end
  hub.albumBusy = true
  lua_thread.create(function()
    wait(0)
    local body = apiPost('/api/photos/' .. shotId .. '/move', '{"albumId":"' .. albumId .. '"}')
    hub.albumBusy = false
    local err = readErr(body)
    if err then
      chat(err)
      return
    end
    local nextShots = {}
    for _, shot in ipairs(hub.shots) do
      if shot.id ~= shotId then nextShots[#nextShots + 1] = shot end
    end
    hub.shots = nextShots
    if hub.pick == shotId then hub.pick = hub.shots[1] and hub.shots[1].id or nil end
    hub.moveOpen = false
    chat('Снимок перенесён в альбом')
    refreshAlbums()
  end)
end

function photoToInbox(shotId)
  if deferUiAction(photoToInbox, shotId) then return end
  if hub.albumBusy then return end
  hub.albumBusy = true
  lua_thread.create(function()
    wait(0)
    local body = apiPost('/api/photos/' .. shotId .. '/inbox', '{}')
    hub.albumBusy = false
    local err = readErr(body)
    if err then
      hub.albumMsg = err
      return
    end
    local nextShots = {}
    for _, shot in ipairs(hub.albumShots) do
      if shot.id ~= shotId then nextShots[#nextShots + 1] = shot end
    end
    hub.albumShots = nextShots
    if hub.openAlbum then hub.openAlbum.count = tostring(#hub.albumShots) end
    if hub.pick == shotId then hub.pick = hub.albumShots[1] and hub.albumShots[1].id or nil end
    chat('Снимок снова во входящих')
    refreshAlbums()
  end)
end

local ensureTex
function drawShotPane(lib, list, kind)
  if hub.pick then ensureTex(hub.pick) end
  local total = availableWidth(lib)
  local rail = total < 480 and 108 or 148
  beginCard(lib, '##shotlist', lib.ImVec2(rail, -1))
  if #list == 0 then wrappedText(lib, kind == 'album' and 'В альбоме пока нет снимков' or 'Ваши снимки появятся здесь после F8', true) end
  local limit = kind == 'album' and (hub.albumShotLimit or 20) or (hub.shotLimit or 20)
  for index, item in ipairs(list) do
    if index > limit then break end
    lib.PushIDStr(item.id)
    local tex = ensureTex(item.id)
    local picked = item.id == hub.pick
    local thumbW = math.max(48, availableWidth(lib) - 8)
    local clicked = false
    if tex then
      local pushed = pushStyleMetric(lib, 'FramePadding', 2, 2)
      clicked = lib.ImageButton(tex, lib.ImVec2(thumbW, thumbW * 9 / 16))
      if pushed then lib.PopStyleVar() end
    end
    local label = (picked and 'Выбран' or item.id:sub(1, 8)) .. '##pick'
    if lib.Button(label, lib.ImVec2(-1, 26)) then clicked = true end
    wantThumbnail(lib, item.id)
    if clicked then hub.pick = item.id; hub.moveOpen = false; hub.photoMsg = '' end
    if not useImgbb() then lib.TextDisabled(item.review and 'На проверке' or visName(item.vis)) end
    lib.Dummy(lib.ImVec2(0, 4))
    lib.PopID()
  end
  if #list > limit or (kind ~= 'album' and not useImgbb() and (hub.albumCursor or 0) < #hub.albums) then
    if lib.Button(hub.loading and 'Загружаю…' or 'Ещё снимки', lib.ImVec2(-1, 32)) then
      if kind == 'album' then hub.albumShotLimit = limit + 20 else loadMoreShots() end
    end
  end
  lib.EndChild()
  lib.SameLine(0, 14)
  lib.BeginChild('##shotview', lib.ImVec2(0, -1), false)
  local shot
  for _, item in ipairs(list) do if item.id == hub.pick then shot = item; break end end
  if not shot then
    wrappedText(lib, 'Выберите снимок слева', true)
  else
    local width = availableWidth(lib)
    local previewW = math.min(width, 480, math.max(160, lib.GetContentRegionAvail().y * 0.46) * 16 / 9)
    local tex = hub.tex[shot.id]
    if tex then lib.Image(tex, lib.ImVec2(previewW, previewW * 9 / 16))
    else wrappedText(lib, shot.miss and 'Не удалось загрузить превью. Ссылка доступна ниже.' or 'Загружаю превью…', true) end
    if (shot.miss or hub.miss[shot.id]) and lib.Button('Повторить превью', lib.ImVec2(-1, 30)) then
      shot.miss, hub.miss[shot.id] = nil, nil
    end
    lib.TextDisabled('Снимок ' .. shot.id:sub(1, 12))
    if not useImgbb() then
      drawVisibility(lib, 'photo' .. shot.id, shot.vis, hub.photoBusy or hub.albumBusy, function(vis) setPhotoVis(shot, vis) end)
      if shot.review then wrappedText(lib, 'На проверке. Публикация появится после решения.', true) end
      if hub.photoMsg ~= '' and hub.photoMsgId == shot.id then wrappedText(lib, hub.photoMsg, true) end
    end
    if goldBtn(lib, 'Копировать ссылку', -1, 34) then
      hubClip(shot.link or (SITE .. '/p/' .. shot.id))
      chat('Ссылка на кадр скопирована')
    end
    if not useImgbb() then
      if kind == 'album' then
        if lib.Button('Убрать из альбома', lib.ImVec2(-1, 30)) and not hub.photoBusy then photoToInbox(shot.id) end
      else
        if lib.Button(shot.albumId and 'Переместить в другой альбом' or 'Добавить в альбом', lib.ImVec2(-1, 30)) then hub.moveOpen = not hub.moveOpen end
        if hub.moveOpen then
          if #hub.albums == 0 then wrappedText(lib, 'Сначала создайте альбом во вкладке «Альбомы».', true) end
          for _, album in ipairs(hub.albums) do
            if lib.Button(album.title .. '##move' .. album.id, lib.ImVec2(-1, 30)) and not hub.photoBusy then movePhoto(shot.id, album.id) end
          end
        end
      end
    end
  end
  lib.EndChild()
end

function ensureTex(id)
  if hub.tex[id] then
    hub.texClock = hub.texClock + 1
    hub.texUsed[id] = hub.texClock
  end
  return hub.tex[id]
end

function openReferenzHub()
  if deferUiAction(openReferenzHub) then return end
  if ui.ready ~= 'mimgui' or not ui.hub then
    chat('Окно сайта нужно открывать с mimgui')
    return
  end
  closeWindow()
  ui.hub[0] = true
  mouseHold = true
  loadPendingUploads()
  loadHub()
end

function closeReferenzHub()
  closeReferenzCef()
  mouseHold = false
  if ui.hub then ui.hub[0] = false end
end

function drawForumRail(lib, sw)
  if ui.rail then ui.rail[0] = true end
  local railW = 132
  local railX = sw - railW - 12
  local viewX = cefView.x or 0
  if viewX + (cefView.w or CEF_W) > railX - 8 then railX = 8 end
  lib.SetNextWindowPos(lib.ImVec2(railX, 12), 1)
  lib.SetNextWindowSize(lib.ImVec2(railW, 280), 1)
  if not lib.Begin('##referenzrail', ui.rail, windowFlags(lib)) then
    lib.End()
    return
  end
  lib.TextDisabled('форумы')
  for _, forum in ipairs(FORUMS) do
    if hub.forum == forum.name then
      goldBtn(lib, forum.name, -1, 32)
    elseif lib.Button(forum.name, lib.ImVec2(-1, 32)) then
      hub.forum = forum.name
      openReferenzCef(forum.url)
    end
  end
  if lib.Button('Закрыть', lib.ImVec2(-1, 28)) then
    wantCefClose = true
  end
  lib.End()
end

function drawForumSide(lib)
  if not ui.side then return end
  ui.side[0] = true
  local sx, sy = imguiScale(lib)
  local panelW = 210
  local bw = cefView.w or CEF_W
  local bh = cefView.h or CEF_H
  local x = cefView.x or 40
  local y = cefView.y or 80
  local px = x * sx - panelW - 8
  if px < 4 then px = 4 end
  lib.SetNextWindowPos(lib.ImVec2(px, y * sy), 1)
  lib.SetNextWindowSize(lib.ImVec2(panelW, math.max(220, bh * sy)), 1)
  local nCol, nVar = pushHardStyle(lib)
  local flags = 1 + 2 + 4 + 32
  if not mouseHold then flags = flags + 512 end
  if not lib.Begin('##referenzside', ui.side, flags) then
    lib.End()
    popHardStyle(lib, nCol, nVar)
    return
  end
  local function copyShot(item)
    hubClip(item.link or (SITE .. '/p/' .. item.id))
    chat('Ссылка на кадр скопирована')
  end
  local function shotRow(item)
    if lib.PushIDStr then lib.PushIDStr('s' .. item.id) end
    local tex = ensureTex(item.id)
    local rowH = 36
    if tex and lib.ImageButton(tex, lib.ImVec2(64, rowH)) then copyShot(item) end
    if tex then lib.SameLine() end
    local label = item.id:sub(1, 10)
    if lib.Button(label, lib.ImVec2(tex and 112 or 184, rowH)) then copyShot(item) end
    wantThumbnail(lib, item.id)
    if item.review and lib.TextColored then
      lib.TextColored(v4(lib, PAL.gold), 'на проверке')
    end
    if lib.PopID then lib.PopID() end
  end
  if useImgbb() then
    hub.side = 'shots'
    hub.sideAlbum = nil
  end
  if hub.side == 'shots' then
    goldBtn(lib, 'Снимки', 96, 26)
  elseif lib.Button('Снимки', lib.ImVec2(96, 26)) then
    hub.side = 'shots'
    hub.sideAlbum = nil
  end
  if not useImgbb() then
    lib.SameLine()
    if hub.side == 'albums' then
      goldBtn(lib, 'Альбомы', 96, 26)
    elseif lib.Button('Альбомы', lib.ImVec2(96, 26)) then
      hub.side = 'albums'
    end
  end
  if lib.Button('Обновить', lib.ImVec2(-1, 22)) then loadHub() end
  lib.BeginChild('##sidelist', lib.ImVec2(0, -1), false)
  if hub.loading and not useImgbb() then
    lib.TextDisabled('Загрузка…')
  elseif hub.side == 'shots' then
    if #hub.shots == 0 then lib.TextDisabled(hub.note ~= '' and hub.note or 'Пока пусто') end
    for index, item in ipairs(hub.shots) do
      if index > (hub.shotLimit or 20) then break end
      shotRow(item)
    end
    if #hub.shots > (hub.shotLimit or 20) or (hub.albumCursor or 0) < #hub.albums then
      if lib.Button('Ещё снимки', lib.ImVec2(-1, 28)) then loadMoreShots() end
    end
  elseif hub.sideAlbum then
    if lib.Button('Назад', lib.ImVec2(70, 24)) then
      hub.sideAlbum = nil
      hub.sideShots = {}
      hub.sideNote = ''
    end
    lib.SameLine()
    if lib.Button('Ссылка', lib.ImVec2(80, 24)) then
      hubClip(SITE .. '/a/' .. hub.sideAlbum.id)
      chat('Ссылка на альбом скопирована')
    end
    lib.TextDisabled(hub.sideAlbum.title or '')
    if hub.sideNote ~= '' then lib.TextDisabled(hub.sideNote) end
    for index, item in ipairs(hub.sideShots) do
      if index > (hub.sideShotLimit or 20) then break end
      shotRow(item)
    end
    if #hub.sideShots > (hub.sideShotLimit or 20) and lib.Button('Ещё снимки', lib.ImVec2(-1, 28)) then hub.sideShotLimit = (hub.sideShotLimit or 20) + 20 end
  else
    if useImgbb() and not loggedIn() then
      lib.TextDisabled('Альбомы есть только на сайте.')
      lib.TextDisabled('Кадры ImgBB — во вкладке Снимки.')
    elseif #hub.albums == 0 then
      lib.TextDisabled(hub.note ~= '' and hub.note or 'Альбомов нет')
    end
    for index, album in ipairs(hub.albums) do
      if index > (hub.albumLimit or 20) then break end
      if lib.PushIDStr then lib.PushIDStr('a' .. album.id) end
      local title = album.title or 'альбом'
      if #title > 16 then title = title:sub(1, 16) end
      if lib.Button(title, lib.ImVec2(120, 28)) then
        hubClip(SITE .. '/a/' .. album.id)
        chat('Ссылка на альбом скопирована')
      end
      lib.SameLine()
      if lib.Button('кадры', lib.ImVec2(58, 28)) then
        loadSideAlbum(album)
      end
      if lib.PopID then lib.PopID() end
    end
    if #hub.albums > (hub.albumLimit or 20) and lib.Button('Ещё альбомы', lib.ImVec2(-1, 28)) then hub.albumLimit = (hub.albumLimit or 20) + 20 end
  end
  lib.EndChild()
  lib.End()
  popHardStyle(lib, nCol, nVar)
end

function drawBrowseHit(lib)
  if not cefOpen or not mouseHold or not az.gm then return end
  local sx, sy = imguiScale(lib)
  local x = (cefView.x or 40) * sx
  local y = (cefView.y or 80) * sy
  local w = (cefView.w or CEF_W) * sx
  local h = (cefView.h or CEF_H) * sy
  lib.SetNextWindowPos(lib.ImVec2(x, y), 1)
  lib.SetNextWindowSize(lib.ImVec2(w, h), 1)
  local flags = 1 + 2 + 4 + 8 + 16 + 128
  if lib.Begin('##azhit', nil, flags) then
    if lib.InvisibleButton then
      lib.InvisibleButton('##azweb', lib.ImVec2(w, h))
    else
      lib.Dummy(lib.ImVec2(w, h))
    end
    local hov = (lib.IsItemHovered and lib.IsItemHovered()) or (lib.IsWindowHovered and lib.IsWindowHovered())
    azFeedWeb(x, y, w, h, hov)
  end
  lib.End()
end

function drawForumBar(lib)
  if not ui.cefBar then return end
  ui.cefBar[0] = true
  local sx, sy = imguiScale(lib)
  local barH = 32
  local bw = cefView.w or CEF_W
  local bh = cefView.h or CEF_H
  local x = cefView.x or 40
  local y = cefView.y or 80
  lib.SetNextWindowPos(lib.ImVec2(x * sx, math.max(0, y * sy - barH)), 1)
  lib.SetNextWindowSize(lib.ImVec2(math.max(48, bw * sx), barH), 1)
  local nCol, nVar = pushHardStyle(lib)
  local barFlags = 1 + 2 + 4 + 32
  if not mouseHold then barFlags = barFlags + 512 end
  if not lib.Begin('##referenzbar', ui.cefBar, barFlags) then
    lib.End()
  else
    lib.Button('Тащи', lib.ImVec2(math.max(48, bw * sx - 368), 22))
    local dragging = lib.IsItemActive() or (dragHeld and keyDown(0x01))
    if dragging then
      dragHeld = true
      local mx, my = lib.GetMousePos().x, lib.GetMousePos().y
      if barDragX then
        local dx = (mx - barDragX) / sx
        local dy = (my - barDragY) / sy
        local nx, ny = clampBrowser(x + dx, y + dy, bw, bh)
        cefView.x, cefView.y = nx, ny
        az.sent.view = nil
        local setWindowPos = lib.SetWindowPosVec2 or lib.SetWindowPos
        if setWindowPos then
          setWindowPos(lib.ImVec2(cefView.x * sx, math.max(0, cefView.y * sy - barH)))
        end
      end
      barDragX, barDragY = mx, my
    else
      if dragHeld then
        cfg.referenz.cefX = cefView.x
        cfg.referenz.cefY = cefView.y
        saveCfg()
        az.sent.view = nil
      end
      dragHeld = false
      barDragX, barDragY = nil, nil
    end
    lib.SameLine()
    lib.Button('Размер', lib.ImVec2(80, 22))
    if lib.IsItemActive() then
      local mx, my = lib.GetMousePos().x, lib.GetMousePos().y
      if barSizeX then
        cefView.w, cefView.h = clampSize(bw + (mx - barSizeX), bh + (my - barSizeY))
        az.sent.view = nil
      end
      barSizeX, barSizeY = mx, my
      sizeHeld = true
    else
      if sizeHeld then sizeApply = true end
      sizeHeld = false
      barSizeX, barSizeY = nil, nil
    end
    lib.SameLine()
    if lib.Button(mouseHold and 'Игра' or 'Писать', lib.ImVec2(80, 22)) then
      setUiMouse(not mouseHold)
    end
    lib.SameLine()
    if lib.Button('Назад', lib.ImVec2(70, 22)) then
      if az.status == 'ready' then
        azSend('back')
      else
        local url = FORUMS[1].url
        for _, forum in ipairs(FORUMS) do
          if forum.name == hub.forum then url = forum.url break end
        end
        browseNav(url)
      end
    end
    lib.SameLine()
    if lib.Button('Закрыть', lib.ImVec2(90, 22)) then wantCefClose = true end
    lib.End()
  end
  popHardStyle(lib, nCol, nVar)
  if not ui.cefBar[0] then
    ui.cefBar[0] = true
    wantCefClose = true
  end
end

function albumFields(lib)
  lib.PushItemWidth(-1)
  if ui.albumTitle then
    if lib.InputTextWithHint then lib.InputTextWithHint('##atitle', 'Название альбома', ui.albumTitle, 81)
    else lib.InputText('##atitle', ui.albumTitle, 81) end
  end
  if ui.albumDesc then
    if lib.InputTextWithHint then lib.InputTextWithHint('##adesc', 'Описание · необязательно', ui.albumDesc, 281)
    else lib.InputText('##adesc', ui.albumDesc, 281) end
  end
  lib.PopItemWidth()
end

function albumList(lib)
  lib.Text('Новый альбом')
  albumFields(lib)
  drawVisibility(lib, 'newalbum', hub.newAlbumVis, hub.albumBusy, function(vis) hub.newAlbumVis = vis end)
  if goldBtn(lib, hub.albumBusy and 'Создаю…' or 'Создать альбом', -1, 36) then createAlbum() end
  if hub.albumMsg ~= '' then wrappedText(lib, hub.albumMsg, true) end
  lib.Dummy(lib.ImVec2(0, 8))
  lib.Separator()
  lib.Dummy(lib.ImVec2(0, 4))
  if #hub.albums == 0 and not hub.loading then wrappedText(lib, 'Альбомов пока нет', true) end
  for index, album in ipairs(hub.albums) do
    if index > (hub.albumLimit or 20) then break end
    lib.PushIDStr(album.id)
    -- Titles can be long: keep them out of the button's fixed-height label.
    wrappedText(lib, album.title)
    lib.TextDisabled(tostring(album.count) .. ' снимков · ' .. visName(album.vis))
    if lib.Button('Открыть альбом', lib.ImVec2(-1, 30)) then openAlbum(album) end
    lib.Dummy(lib.ImVec2(0, 6))
    lib.Separator()
    lib.PopID()
  end
  if #hub.albums > (hub.albumLimit or 20) and lib.Button('Ещё альбомы', lib.ImVec2(-1, 32)) then hub.albumLimit = (hub.albumLimit or 20) + 20 end
end

function albumEditor(lib)
  local album = hub.openAlbum
  if lib.Button('К альбомам', lib.ImVec2(130, 28)) then
    hub.openAlbum = nil; hub.confirmDel = false; hub.albumMsg = ''
    if ui.albumTitle then setBuf(ui.albumTitle, '', 81) end
    if ui.albumDesc then setBuf(ui.albumDesc, '', 281) end
    return
  end
  lib.SameLine()
  lib.TextDisabled(tostring(album.count) .. ' снимков')
  albumFields(lib)
  drawVisibility(lib, 'album' .. album.id, album.vis, hub.albumBusy or hub.photoBusy, setAlbumVis)
  wrappedText(lib, 'Доступ к альбому применяется и к опубликованным снимкам в нём.', true)
  local width = availableWidth(lib)
  local w = (width - 16) / 3
  if goldBtn(lib, 'Сохранить', w, 32) then saveAlbum() end
  lib.SameLine(0, 8)
  if lib.Button('Ссылка', lib.ImVec2(w, 32)) then hubClip(SITE .. '/a/' .. album.id); chat('Ссылка на альбом скопирована') end
  lib.SameLine(0, 8)
  if lib.Button(hub.confirmDel and 'Подтвердить' or 'Удалить', lib.ImVec2(w, 32)) then deleteAlbum() end
  if hub.albumMsg ~= '' then wrappedText(lib, hub.albumMsg, true) end
  lib.Separator()
  -- The parent scrolls the complete editor on short screens.
  lib.BeginChild('##albumphotos', lib.ImVec2(0, math.max(360, lib.GetContentRegionAvail().y - 8)), false)
  drawShotPane(lib, hub.albumShots, 'album')
  lib.EndChild()
end

function drawReferenzHub(lib)
  lib = lib or imgui
  if not lib then return end
  hub.thumbWanted = {}
  hub.decoded = false
  local sw, sh = getScreenResolution()
  if cefOpen then
    drawForumBar(lib)
    drawBrowseHit(lib)
    drawForumSide(lib)
    local railCol, railVar = pushHardStyle(lib)
    drawForumRail(lib, sw)
    if az.status == 'setup' or az.status == 'starting' or az.status == 'fatal' then
      lib.SetNextWindowPos(lib.ImVec2(sw / 2, 48), 1, lib.ImVec2(0.5, 0))
      if lib.Begin('##azstat', nil, 1 + 2 + 4 + 32 + 64) then
        if az.status == 'fatal' then
          wrappedText(lib, 'Браузер: ' .. tostring(az.err))
          if lib.Button('Перезапустить браузер') then azRestart() end
          if lib.Button('Компоненты заново') then az.force_setup = true; azRestart() end
        else lib.TextDisabled(az.status == 'setup' and 'Скачиваю WebView2…' or 'Запуск браузера…') end
      end
      lib.End()
    end
    popHardStyle(lib, railCol, railVar)
    return
  end
  local nCol, nVar = pushHardStyle(lib)
  local ww, hh = math.min(1000, sw - 24), math.min(680, sh - 24)
  lib.SetNextWindowSize(lib.ImVec2(ww, hh), 1)
  lib.SetNextWindowPos(lib.ImVec2(sw / 2, sh / 2), 2, lib.ImVec2(0.5, 0.5))
  if not lib.Begin('##referenzhub', ui.hub, windowFlags(lib)) then
    lib.End(); popHardStyle(lib, nCol, nVar); return
  end
  lib.SetCursorPos(lib.ImVec2(18, 18))
  lib.TextColored(v4(lib, PAL.text), 'referenz')
  lib.SameLine(0, 0)
  lib.TextColored(v4(lib, PAL.gold), '.pics')
  lib.SameLine(0, 14)
  lib.TextDisabled('v' .. SCRIPT_VERSION)
  lib.SameLine(ww - 160)
  if lib.Button('Обновить', lib.ImVec2(100, 30)) then loadHub() end
  lib.SameLine(0, 8)
  if lib.Button('X', lib.ImVec2(28, 30)) then closeReferenzHub() end
  if useImgbb() then
    if hub.tab == 'albums' then hub.tab = 'shots' end
    hub.openAlbum = nil
  end

  local rail = ww < 760 and 130 or 164
  lib.SetCursorPos(lib.ImVec2(18, 64))
  beginCard(lib, '##navigation', lib.ImVec2(rail, hh - 82))
  wrappedText(lib, tostring(cfg.referenz.username or ''), true)
  lib.Dummy(lib.ImVec2(0, 8))
  local function nav(id, label)
    local pressed
    if hub.tab == id then pressed = goldBtn(lib, label, -1, 38)
    else pressed = lib.Button(label, lib.ImVec2(-1, 38)) end
    if pressed then hub.tab = id end
  end
  nav('shots', 'Снимки')
  if not useImgbb() then nav('albums', 'Альбомы') end
  nav('pending', 'Загрузки')
  if lib.Button('Настройки', lib.ImVec2(-1, 32)) then closeReferenzHub(); openLoginWindow() end
  lib.Dummy(lib.ImVec2(0, 10))
  lib.Separator()
  lib.TextDisabled('Форумы')
  for _, forum in ipairs(FORUMS) do
    if lib.Button(forum.name, lib.ImVec2(-1, 32)) then hub.forum = forum.name; openReferenzCef(forum.url) end
  end
  lib.Dummy(lib.ImVec2(0, 10))
  wrappedText(lib, shotKeyLabel() .. ' — снимок\nAlt — курсор', true)
  drawUpdatePanel(lib, true)
  lib.EndChild()
  lib.SameLine(0, 18)
  lib.BeginChild('##workspace', lib.ImVec2(ww - rail - 54, hh - 82), false)
  lib.Text(hub.tab == 'pending' and 'Неотправленные снимки' or (hub.tab == 'shots' and 'Мои снимки' or (hub.openAlbum and 'Альбом' or 'Мои альбомы')))
  if hub.loading then lib.TextDisabled('Обновляю список…')
  elseif hub.note ~= '' then wrappedText(lib, hub.note, true) end
  lib.Dummy(lib.ImVec2(0, 4))
  if hub.tab == 'pending' then drawPendingUploads(lib)
  elseif hub.tab == 'shots' then drawShotPane(lib, hub.shots, 'inbox')
  elseif hub.openAlbum then albumEditor(lib)
  else albumList(lib) end
  lib.EndChild()
  lib.End()
  popHardStyle(lib, nCol, nVar)
end

function setUiMouse(on)
  mouseHold = on and true or false
  if not mouseHold then azReleaseKeyboard() end
  if cefOpen then
    barMouse = mouseHold
    az.sent.inter = nil
  end
end

function pollAltToggle()
  local down = altHeld()
  local open = (ui.show and ui.show[0]) or (ui.hub and ui.hub[0])
  if down and not altWas and open then
    setUiMouse(not mouseHold)
  end
  altWas = down
end

function scriptWantsMouse()
  if not mouseHold then return false end
  if (ui.show and ui.show[0]) or (ui.hub and ui.hub[0]) then return true end
  return false
end

-- Balance ImGui scopes after a Lua exception before drawing a readable error.
-- A plain pcall would leave BeginChild/style stacks open and hide the cause.
function renderWindowSafely(draw, lib)
  local previousDrawing = uiDrawing
  uiDrawing = true
  local scopes = {}
  local opens = {
    Begin='window', BeginChild='child', PushStyleColor='color', PushStyleColorU32='color',
    PushStyleVarFloat='var', PushStyleVarVec2='var', PushStyleVar='var',
    PushIDStr='id', PushIDInt='id', PushItemWidth='width', PushTextWrapPos='wrap',
  }
  local closes = {End='window', EndChild='child', PopStyleColor='color', PopStyleVar='var', PopID='id', PopItemWidth='width', PopTextWrapPos='wrap'}
  local function remove(kind, count)
    for _ = 1, count do
      for i = #scopes, 1, -1 do
        if scopes[i] == kind then table.remove(scopes, i); break end
      end
    end
  end
  local proxy = setmetatable({}, {__index=function(t, key)
    local fn = lib[key]
    if not fn or not (opens[key] or closes[key]) then return fn end
    local wrapped = function(...)
      local result = fn(...)
      if opens[key] then scopes[#scopes + 1] = opens[key]
      else
        local count = (key == 'PopStyleColor' or key == 'PopStyleVar') and (tonumber((...)) or 1) or 1
        remove(closes[key], count)
      end
      return result
    end
    rawset(t, key, wrapped)
    return wrapped
  end})
  local ok, err = pcall(draw, proxy)
  if ok then uiDrawing = previousDrawing; return true end
  local unwind = {window='End', child='EndChild', color='PopStyleColor', var='PopStyleVar', id='PopID', width='PopItemWidth', wrap='PopTextWrapPos'}
  for i = #scopes, 1, -1 do
    local close = lib[unwind[scopes[i]]]
    if close then pcall(close) end
  end
  local message = tostring(err)
  if ui.renderError ~= message then deferUiAction(print, '[referenz.pics] UI error: ' .. message) end
  ui.renderError = message
  uiDrawing = previousDrawing
  return false, message
end

function drawRenderError(lib)
  local sw, sh = getScreenResolution()
  lib.SetNextWindowSize(lib.ImVec2(math.min(520, sw - 24), 230), 1)
  lib.SetNextWindowPos(lib.ImVec2(sw / 2, sh / 2), 1, lib.ImVec2(0.5, 0.5))
  if lib.Begin('referenz.pics##uierror', nil, 2 + 32) then
    lib.TextUnformatted('Не удалось показать интерфейс')
    lib.TextWrapped('%s', ui.renderError or '')
    lib.TextWrapped('%s', 'Ошибка записана в moonloader.log. Пришлите строку «UI error», если проблема повторяется.')
    if lib.Button('Повторить', lib.ImVec2(140, 32)) then ui.renderError = nil end
    lib.SameLine()
    if lib.Button('Закрыть', lib.ImVec2(140, 32)) then
      ui.renderError = nil
      closeReferenzHub()
      closeWindow()
    end
  end
  lib.End()
end

local uiFrame
if ui.ready == 'mimgui' then
  imgui.OnInitialize(function()
    imgui.GetIO().IniFilename = nil
  end)
  uiFrame = imgui.OnFrame(function()
    pollAltToggle()
    local on = (ui.show and ui.show[0]) or (ui.hub and ui.hub[0])
    if not on then mouseHold = false; ui.textInputActive = false end
    imgui.DisableInput = false
    return on
  end, function(player)
    local on = (ui.show and ui.show[0]) or (ui.hub and ui.hub[0])
    local want = on and mouseHold
    if player then
      player.HideCursor = not want
      player.LockPlayer = cefOpen and mouseHold and az.kb
    end
    imgui.DisableInput = false
    pcall(bakePendingTex)
    if not ui.renderError then
      if ui.show and ui.show[0] then renderWindowSafely(drawLoginWindow, imgui) end
      if not ui.renderError and ui.hub and ui.hub[0] then renderWindowSafely(drawReferenzHub, imgui) end
    end
    if ui.renderError then renderWindowSafely(drawRenderError, imgui) end
    ui.textInputActive = imgui.GetIO().WantTextInput and true or false
  end)
end

if ui.ready == 'imgui' then
  function old_imgui.OnDrawFrame()
    if ui.showClassic then
      drawLoginWindow()
    end
  end
end

function ftNum(ft)
  return tonumber(ft.dwHighDateTime) * 4294967296 + tonumber(ft.dwLowDateTime)
end

function nowStamp()
  local ft = ffi.new('FILETIME')
  kernel32.GetSystemTimeAsFileTime(ft)
  return ftNum(ft)
end

function isShotName(name)
  name = tostring(name or ''):lower()
  if name == '' or name == '.' or name == '..' then return false end
  if name == 'sampgui.png' or name:find('sampgui') then return false end
  return name:find('%.png$') or name:find('%.jpe?g$') or name:find('%.bmp$')
end

function screenRoots()
  local roots = {}
  local function add(p)
    if p and p ~= '' then roots[#roots + 1] = p end
  end
  pcall(function()
    add(getGameDirectory() .. '\\screens')
    add(getGameDirectory() .. '\\screenshots')
  end)
  local home = os.getenv('USERPROFILE') or ''
  if home ~= '' then
    local docs = home .. '\\Documents'
    add(docs .. '\\Arizona Games\\screens')
    add(docs .. '\\Arizona Games\\Arizona\\screens')
    add(docs .. '\\Arizona RP\\screens')
    add(docs .. '\\arizona\\screens')
    add(docs .. '\\GTA San Andreas User Files\\screens')
  end
  pcall(function()
    add(getWorkingDirectory() .. '\\screens')
  end)
  return roots
end

function listDir(dir, files, depth)
  if depth > 2 then return end
  local data = ffi.new('WIN32_FIND_DATAA')
  local handle = kernel32.FindFirstFileA(dir .. '\\*', data)
  if handle == nil or handle == ffi.cast('void*', -1) then return end
  repeat
    local name = ffi.string(data.cFileName)
    if name ~= '.' and name ~= '..' then
      local path = dir .. '\\' .. name
          local isDir = math.floor((tonumber(data.dwFileAttributes) or 0) / 16) % 2 == 1
      if isDir then
        listDir(path, files, depth + 1)
      elseif isShotName(name) then
        local size = tonumber(data.nFileSizeLow) or 0
        if size > 8000 then
          files[path] = {
            size = size,
            stamp = ftNum(data.ftLastWriteTime),
          }
        end
      end
    end
  until kernel32.FindNextFileA(handle, data) == 0
  kernel32.FindClose(handle)
end

function indexShots()
  local files = {}
  pcall(function()
    for _, dir in ipairs(screenRoots()) do
      listDir(dir, files, 0)
    end
  end)
  return files
end

function findChanged(before)
  local now = indexShots()
  local best, bestStamp = nil, 0
  for path, info in pairs(now) do
    local old = before[path]
    if (not old or old.size ~= info.size or old.stamp ~= info.stamp) and info.stamp >= bestStamp then
      best, bestStamp = path, info.stamp
    end
  end
  return best
end

function newShotPath(ext)
  shotSerial = shotSerial + 1
  return getWorkingDirectory() .. '\\referenz_up_' .. tostring(os.time()) .. '_' .. shotSerial .. (ext or '.jpg')
end


function pendingPath(entry)
  if type(entry) ~= 'table' or type(entry.id) ~= 'string' or not entry.id:match('^[%d_]+$') then return nil end
  local ext = type(entry.filename) == 'string' and entry.filename:match('(%.[a-z]+)$') or nil
  if ext ~= '.jpg' and ext ~= '.jpeg' and ext ~= '.png' and ext ~= '.bmp' then return nil end
  if entry.filename ~= entry.id .. ext then return nil end
  return PENDING_DIR .. '/' .. entry.filename, ext
end

function savePendingMeta(entry)
  if not pendingPath(entry) then return false end
  local path = PENDING_DIR .. '/' .. entry.id .. '.json'
  local text = '{"id":"' .. entry.id .. '","filename":"' .. entry.filename .. '","host":"' .. entry.host
    .. '","owner":"' .. jsonEscape(entry.owner or '') .. '"}'
  local file = io.open(path .. '.new', 'wb')
  if not file then return false end
  local written = file:write(text)
  local closed = file:close()
  if not written or not closed then return false end
  return kernel32.MoveFileExW(wide(path .. '.new'), wide(path), 1 + 8) ~= 0
end

function loadPendingUploads()
  if busy then return end
  local rows = {}
  local data = ffi.new('WIN32_FIND_DATAA')
  local handle = kernel32.FindFirstFileA(PENDING_DIR .. '/*.json', data)
  if handle ~= nil and handle ~= ffi.cast('void*', -1) then
    repeat
      local name = ffi.string(data.cFileName)
      local entry = parseJson(azRead(PENDING_DIR .. '/' .. name) or '')
      local path = pendingPath(entry)
      if path and name == entry.id .. '.json' and (entry.host == 'referenz' or entry.host == 'imgbb')
        and type(entry.owner) == 'string' and #entry.owner <= 20 and (entry.owner == '' or entry.owner:match('^[%w_]+$')) then
        local file = io.open(path, 'rb')
        if file then file:close(); rows[#rows + 1] = entry end
      end
    until kernel32.FindNextFileA(handle, data) == 0
    kernel32.FindClose(handle)
  end
  table.sort(rows, function(a, b) return a.id < b.id end)
  pendingUploads = rows
end

function stagePendingUpload(src)
  ensureDir(PENDING_DIR)
  local ext = '.' .. (src:lower():match('%.([a-z]+)$') or 'jpg')
  shotSerial = shotSerial + 1
  local id = tostring(os.time()) .. '_' .. tostring(math.floor(monotime() * 1000)) .. '_' .. tostring(shotSerial)
  local entry = {id=id, filename=id .. ext, host=useImgbb() and 'imgbb' or 'referenz', owner=tostring(cfg.referenz.username or ''):lower()}
  local path = pendingPath(entry)
  if not path then return nil end
  local input = io.open(src, 'rb')
  if not input then return nil end
  local bytes = input:read('*a')
  input:close()
  if not bytes or #bytes < 32 then return nil end
  local output = io.open(path, 'wb')
  if not output then return nil end
  local written = output:write(bytes)
  local closed = output:close()
  if not written or not closed or not savePendingMeta(entry) then
    pcall(os.remove, path)
    return nil
  end
  pendingUploads[#pendingUploads + 1] = entry
  return entry
end

function sendPendingUpload(entry)
  local path, ext = pendingPath(entry)
  if not path then return false end
  local host = useImgbb() and 'imgbb' or 'referenz'
  if entry.host ~= host then chat('Выберите ' .. entry.host .. ' в настройках для повтора'); return false end
  if entry.owner ~= '' and entry.owner ~= tostring(cfg.referenz.username or ''):lower() then
    chat('Этот кадр сохранён для аккаунта @' .. entry.owner)
    return false
  end
  local ok, result = pcall(queueUpload, path, ext, entry)
  if ok and result == true then
    pcall(os.remove, path)
    pcall(os.remove, PENDING_DIR .. '/' .. entry.id .. '.json')
    for i = #pendingUploads, 1, -1 do if pendingUploads[i].id == entry.id then table.remove(pendingUploads, i) end end
    return true
  end
  chat('Кадр сохранён. Повторите отправку в /referenz → Загрузки')
  return false
end

function retryPendingUpload(entry)
  if deferUiAction(retryPendingUpload, entry) then return end
  if busy then return end
  busy = true
  lua_thread.create(function()
    local ok = pcall(sendPendingUpload, entry)
    busy = false
    if not ok then chat('Не удалось отправить. Сохранённый кадр остаётся в очереди.') end
  end)
end

function drawPendingUploads(lib)
  wrappedText(lib, 'Неотправленные снимки сохраняются в moonloader/referenz-pending. Отправка повторяется по кнопке.', true)
  wrappedText(lib, 'Если ответ сайта потерялся, проверьте последние снимки перед повтором.', true)
  if #pendingUploads == 0 then lib.TextDisabled('Неотправленных снимков нет') end
  for _, entry in ipairs(pendingUploads) do
    lib.PushIDStr(entry.id)
    lib.TextUnformatted(entry.filename)
    wrappedText(lib, entry.host .. (entry.owner ~= '' and (' · @' .. entry.owner) or ''), true)
    if lib.Button(busy and 'Отправляю…' or 'Повторить отправку', lib.ImVec2(-1, 34)) then retryPendingUpload(entry) end
    lib.Separator()
    lib.PopID()
  end
end

function copyShot(src)
  local ext = src:match('(%.[^\\/%.]+)$') or '.png'
  local dst = newShotPath(ext)
  local inf = io.open(src, 'rb')
  if not inf then return nil, ext end
  local data = inf:read('*a')
  inf:close()
  if not data or #data < 32 then return nil, ext end
  local out = io.open(dst, 'wb')
  if not out then return nil, ext end
  out:write(data)
  out:close()
  ownedShots[dst] = true
  return dst, ext
end

function u32le(n)
  n = math.floor(tonumber(n) or 0) % 4294967296
  local b1 = n % 256
  n = math.floor(n / 256)
  local b2 = n % 256
  n = math.floor(n / 256)
  local b3 = n % 256
  n = math.floor(n / 256)
  return string.char(b1, b2, b3, n % 256)
end

function takeGdiShot()
  local ok, path = pcall(function()
    local hwnd = azGameHwnd()
    if hwnd == nil or user32.GetForegroundWindow() ~= hwnd or user32.IsIconic(hwnd) ~= 0 then return nil end
    local rc = ffi.new('RECT')
    if user32.GetClientRect(hwnd, rc) == 0 then return nil end
    local w, h = tonumber(rc.right - rc.left), tonumber(rc.bottom - rc.top)
    if w < 64 or h < 64 or w > 8192 or h > 8192 then return nil end
    local hdc = user32.GetDC(hwnd)
    if hdc == nil then return nil end
    local mem = gdi32.CreateCompatibleDC(hdc)
    if mem == nil then user32.ReleaseDC(hwnd, hdc); return nil end
    local bmp = gdi32.CreateCompatibleBitmap(hdc, w, h)
    if bmp == nil then gdi32.DeleteDC(mem); user32.ReleaseDC(hwnd, hdc); return nil end
    local old = gdi32.SelectObject(mem, bmp)
    local copied = gdi32.BitBlt(mem, 0, 0, w, h, hdc, 0, 0, 0x00CC0020) ~= 0
    if old ~= nil then gdi32.SelectObject(mem, old) end
    local dest = nil
    if copied and gdiplus then
      local image = ffi.new('void*[1]')
      if gdiplus.GdipCreateBitmapFromHBITMAP(bmp, nil, image) == 0 and image[0] ~= nil then
        dest = newShotPath('.jpg')
        local status = gdiplus.GdipSaveImageToFile(image[0], wide(dest), jpegClsid, nil)
        gdiplus.GdipDisposeImage(image[0])
        if status ~= 0 then pcall(os.remove, dest); dest = nil end
      end
    end
    gdi32.DeleteObject(bmp)
    gdi32.DeleteDC(mem)
    user32.ReleaseDC(hwnd, hdc)
    if dest then ownedShots[dest] = true end
    return dest
  end)
  if ok and path then return path, '.jpg' end
  return nil, '.jpg'
end

function unescapeUrl(s)
  return tostring(s or ''):gsub('\\/', '/')
end

function pickUrl(resp)
  local data = parseJson(resp)
  if not data then return nil end
  local item = type(data.data) == 'table' and data.data or data
  local url = item.direct_url or item.display_url or item.url
  if type(url) ~= 'string' or not url:find('^https?://') then return nil end
  local _, host = parseUrl(url)
  if host == 'ibb.co' or host == 'i.ibb.co' or host == 'imgbb.com' or item.host == 'imgbb' then return url end
  return nil
end

function imgbbFile()
  return getWorkingDirectory() .. '\\referenz-imgbb.txt'
end

function readImgbbShots()
  local list = {}
  local f = io.open(imgbbFile(), 'rb')
  if not f then return list end
  local text = f:read('*a') or ''
  f:close()
  for line in text:gmatch('[^\r\n]+') do
    local id, viewer, direct = line:match('^([^\t]+)\t([^\t]+)\t([^\t]+)')
    if id and direct and direct ~= '' then
      list[#list + 1] = {
        id = id,
        url = direct,
        link = direct,
        viewer = viewer,
        pub = true,
      }
    end
    if #list >= 40 then break end
  end
  return list
end

function rememberImgbb(resp)
  local data = parseJson(resp)
  if not data then return end
  local item = type(data.data) == 'table' and data.data or data
  local direct = item.display_url or item.direct_url or item.url or pickUrl(resp)
  if type(direct) ~= 'string' or not direct:find('^https?://') then return end
  local viewer = item.url_viewer or direct
  local id = tostring(item.id or direct:match('/([^/%?]+)%.%w+$') or os.time())
  id = id:gsub('[^%w%-_]', '')
  if id == '' then return end
  local rows = { id .. '\t' .. viewer .. '\t' .. direct }
  local seen = { [id] = true }
  local f = io.open(imgbbFile(), 'rb')
  if f then
    local text = f:read('*a') or ''
    f:close()
    for line in text:gmatch('[^\r\n]+') do
      local old = line:match('^([^\t]+)')
      if old and not seen[old] then
        rows[#rows + 1] = line
        seen[old] = true
      end
      if #rows >= 40 then break end
    end
  end
  local out = io.open(imgbbFile(), 'wb')
  if not out then return end
  out:write(table.concat(rows, '\n'))
  out:close()
  if useImgbb() then hub.shots = readImgbbShots() end
end

function copyUrl(url)
  hubClip(url)
end

function handleUploadResp(resp, err)
  if not resp then chat('Нет связи с сайтом' .. (err and (' (' .. err .. ')') or '')); return false end
  local data = parseJson(resp)
  if not data then chat('Некорректный ответ сервера'); return false end
  if data.error or data.success == false then
    local errorText = type(data.error) == 'table' and data.error.message or data.error
    chat(type(errorText) == 'string' and errorText or (data.message or 'Не удалось загрузить'))
    return false
  end
  local url = pickUrl(resp)
  if url then rememberImgbb(resp); copyUrl(url); chat(url); return true end
  if type(data.id) ~= 'string' or type(data.url) ~= 'string' then chat('Не удалось загрузить'); return false end
  chat('Скрин во входящих')
  return true
end

local ok_effil, effil = pcall(require, 'effil')
if not ok_effil then effil = nil end

function startBgUpload(url, token, path, filename)
  if not effil then return nil end
  return effil.thread(function(url, token, path, filename)
    local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    local function b64encode(data)
      local out = {}
      for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        b = b or 0
        c = c or 0
        local n = a * 65536 + b * 256 + c
        local c1 = math.floor(n / 262144) % 64 + 1
        local c2 = math.floor(n / 4096) % 64 + 1
        local c3 = math.floor(n / 64) % 64 + 1
        local c4 = n % 64 + 1
        if not data:byte(i + 1) then
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. '=='
        elseif not data:byte(i + 2) then
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. '='
        else
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. B64:sub(c4, c4)
        end
      end
      return table.concat(out)
    end
    local f = io.open(path, 'rb')
    if not f then return false, 'no file' end
    local size = f:seek('end')
    if not size or size > 15 * 1024 * 1024 then f:close(); return false, 'file size' end
    f:seek('set')
    local data = f:read('*a')
    f:close()
    if not data or #data < 32 then return false, 'empty' end
    local mime = 'image/png'
    if filename:lower():match('%.jpe?g$') then mime = 'image/jpeg' end
    if filename:sub(-4) == '.bmp' then mime = 'image/bmp' end
    local body = '{"image":"' .. b64encode(data) .. '","filename":"' .. filename .. '","mime":"' .. mime .. '","source":"samp"}'
    local ok_req, requests = pcall(require, 'requests')
    if not ok_req or not requests then return false, 'no requests' end
    local ok, resp = pcall(requests.post, url, {
      data = body,
      headers = {
        ['Content-Type'] = 'application/json',
        ['Authorization'] = 'Bearer ' .. token,
      },
      timeout = 60
    })
    if not ok then return false, tostring(resp) end
    if resp and resp.text then return true, resp.text, tonumber(resp.status_code) end
    return false, 'empty resp'
  end)(url, token, path, filename)
end

function startImgbbUpload(key, path, filename)
  if not effil then return nil end
  return effil.thread(function(key, path, filename)
    local B64 = 'ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/'
    local function b64encode(data)
      local out = {}
      for i = 1, #data, 3 do
        local a, b, c = data:byte(i, i + 2)
        b = b or 0
        c = c or 0
        local n = a * 65536 + b * 256 + c
        local c1 = math.floor(n / 262144) % 64 + 1
        local c2 = math.floor(n / 4096) % 64 + 1
        local c3 = math.floor(n / 64) % 64 + 1
        local c4 = n % 64 + 1
        if not data:byte(i + 1) then
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. '=='
        elseif not data:byte(i + 2) then
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. '='
        else
          out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2) .. B64:sub(c3, c3) .. B64:sub(c4, c4)
        end
      end
      return table.concat(out)
    end
    local function enc(s)
      return (tostring(s or ''):gsub('([^%w%-_%.~])', function(c)
        return string.format('%%%02X', string.byte(c))
      end))
    end
    local f = io.open(path, 'rb')
    if not f then return false, 'no file' end
    local size = f:seek('end')
    if not size or size > 15 * 1024 * 1024 then f:close(); return false, 'file size' end
    f:seek('set')
    local data = f:read('*a')
    f:close()
    if not data or #data < 32 then return false, 'empty' end
    local body = 'key=' .. enc(key) .. '&image=' .. enc(b64encode(data)) .. '&name=' .. enc(filename)
    local ok_req, requests = pcall(require, 'requests')
    if not ok_req or not requests then return false, 'no requests' end
    local ok, resp = pcall(requests.post, 'https://api.imgbb.com/1/upload', {
      data = body,
      headers = {
        ['Content-Type'] = 'application/x-www-form-urlencoded',
      },
      timeout = 60
    })
    if not ok then return false, tostring(resp) end
    if resp and resp.text then return true, resp.text, tonumber(resp.status_code) end
    return false, 'empty resp'
  end)(key, path, filename)
end

function awaitUpload(runner, timeout)
  if not runner then return false, 'no worker' end
  activeUpload = runner
  local deadline = monotime() + (timeout or 90)
  while monotime() < deadline do
    local okStatus, status, err = pcall(function() return runner:status() end)
    if not okStatus or err or status == 'failed' or status == 'cancelled' or status == 'canceled' then
      activeUpload = nil
      return false, tostring(err or status or 'worker error')
    end
    if status == 'completed' then
      activeUpload = nil
      local okGet, success, text, code = pcall(function() return runner:get(0) end)
      if not okGet then return false, 'worker result error' end
      return success == true, text, code
    end
    wait(0)
  end
  pcall(function() runner:cancel(0) end)
  activeUpload = nil
  return false, 'timeout'
end

function uploadFallback(path, filename, key)
  local f = io.open(path, 'rb')
  if not f then return nil, 'no file' end
  local size = f:seek('end')
  if not size or size < 32 or size > 15 * 1024 * 1024 then f:close(); return nil, 'file size' end
  f:seek('set')
  local bytes = f:read('*a')
  f:close()
  if not bytes then return nil, 'read file' end
  if key then
    local function enc(value)
      return (value:gsub('([^%w%-_%.~])', function(c) return string.format('%%%02X', c:byte()) end))
    end
    return httpPost('https://api.imgbb.com/1/upload', 'Content-Type: application/x-www-form-urlencoded',
      'key=' .. enc(key) .. '&image=' .. enc(b64encode(bytes)) .. '&name=' .. enc(filename))
  end
  local mime = filename:lower():match('%.jpe?g$') and 'image/jpeg' or (filename:lower():match('%.bmp$') and 'image/bmp' or 'image/png')
  return httpPost(SITE .. '/api/photos', 'Content-Type: application/json\r\n' .. authHead(),
    '{"image":"' .. b64encode(bytes) .. '","filename":"' .. jsonEscape(filename) .. '","mime":"' .. mime .. '","source":"samp"}')
end

function queueUpload(path, ext, pending)
  if not path then return false end
  local imgbb = useImgbb()
  local key = imgbb and imgbbKey() or nil
  if imgbb and key == '' then chat('Укажите ключ ImgBB в /referenz'); openLoginWindow(); return false end
  if not imgbb and not loggedIn() then
    if cfg.referenz.username ~= '' and cfg.referenz.password ~= '' then
      doAuth('login', cfg.referenz.username, cfg.referenz.password, true)
    end
    if not loggedIn() then openLoginWindow(); return false end
  end
  if pending and pending.owner == '' and cfg.referenz.username ~= '' then
    pending.owner = tostring(cfg.referenz.username):lower()
    if not savePendingMeta(pending) then return false end
  end
  local gen = hub.loginGen or 0
  local filename = 'samp-' .. tostring(os.time()) .. (ext or '.jpg'):lower()
  chat(imgbb and 'Загружаю на ImgBB...' or 'Загружаю...')
  for attempt = 1, 2 do
    local okStart, runner = pcall(function()
      if imgbb then return startImgbbUpload(key, path, filename) end
      return startBgUpload(SITE .. '/api/photos', cfg.referenz.token, path, filename)
    end)
    local success, text, code
    if okStart and runner then success, text, code = awaitUpload(runner, 90) end
    if not runner or not okStart or (not success and text == 'no requests') then
      local body, err, status = uploadFallback(path, filename, key)
      success, text, code = body ~= nil, body or err, status
    end
    if gen ~= (hub.loginGen or 0) then return false end
    if not imgbb and code == 401 and attempt == 1 then
      if cfg.referenz.username == '' or cfg.referenz.password == '' or not doAuth('login', cfg.referenz.username, cfg.referenz.password, true) then
        chat('Войдите заново через /referenz')
        return false
      end
    else
      if not success then return handleUploadResp(nil, text) end
      return handleUploadResp(text)
    end
  end
  return false
end

function startUpload(src, reserved)
  if not src then if reserved then busy = false end; return false end
  if busy and not reserved then return false end
  busy = true
  local tmp
  local ok, result = pcall(function()
    if ownedShots[src] then tmp = src else tmp = copyShot(src) end
    if not tmp then chat('Не удалось прочитать скрин'); return false end
    local entry = stagePendingUpload(tmp)
    if not entry then
      ownedShots[tmp] = nil
      chat('Не удалось создать очередь. Кадр сохранён: ' .. tmp)
      return false
    end
    if ownedShots[tmp] then pcall(os.remove, tmp); ownedShots[tmp] = nil end
    return sendPendingUpload(entry)
  end)
  if not ok and tmp then ownedShots[tmp] = nil end
  busy = false
  if not ok then chat('Ошибка загрузки. Локальный кадр сохранён.') end
  return ok and result == true
end

function onD3DPresent()
  if ui.ready == 'imgui' then
    old_imgui.Process = ui.showClassic
  end
end

function onWindowMessage(msg, wparam, lparam)
  if msg == 0x0008 then azReleaseKeyboard() end
  local vk = tonumber(wparam) or 0
  if ui.keyCapture and (msg == WM_KEYDOWN or msg == 0x104) then
    if validShotKey(vk) then
      ui.pendingShotKey = vk
      ui.keyCapture = false
    end
    if consumeWindowMessage then consumeWindowMessage(true, false) end
    return
  end
  local captureKey = vk == shotKey() and (msg == 0x100 or msg == 0x101 or msg == 0x104 or msg == 0x105)
  if (not captureKey or azKeyboardActive()) and azRelayKeyboard(msg, wparam, lparam) then
    if consumeWindowMessage then consumeWindowMessage(true, false) end
    return
  end
  if not captureKey or msg ~= WM_KEYDOWN or shotInputBlocked() then return end
  if math.floor((tonumber(lparam) or 0) / 1073741824) % 2 == 1 then return end
  if windowOpen() or (ui.hub and ui.hub[0]) or cefOpen then needClose = true; return end
  if not busy and not f8Wait then f8Clock = monotime(); f8Wait = true end
end

function onDialogResponse(dialogId, button, list, input)
  if (dialogId ~= DLG_USER and dialogId ~= DLG_PASS) or authPending.dialog ~= dialogId then return end
  authPending.dialog = nil
  if button ~= 1 and button ~= true then authPending.mode = ''; authPending.user = ''; return end
  input = tostring(input or '')
  if dialogId == DLG_USER then
    input = input:gsub('^%s+', ''):gsub('%s+$', '')
    if input == '' then chat('Логин пустой'); openLoginWindow(); return end
    authPending.user = input
    authPending.dialog = DLG_PASS
    sampShowDialog(DLG_PASS, ru('Вход referenz.pics'), ru('Введите пароль'), ru('Готово'), ru('Отмена'), 3)
    return
  end
  local user = authPending.user
  authPending.mode, authPending.user = '', ''
  submitAuth('login', user, input)
end

function pollLoginDialogs()
  local id = authPending.dialog
  if not id or type(sampHasDialogRespond) ~= 'function' then return end
  local ok, responded, button, list, input = pcall(sampHasDialogRespond, id)
  if ok and responded then onDialogResponse(id, button, list, input) end
end

updateBusy = false
local UPDATE_JSON = 'https://raw.githubusercontent.com/andergr0ynd/referenz.pics/refs/heads/main/version.json'
local UPDATE_LUA = 'https://raw.githubusercontent.com/andergr0ynd/referenz.pics/refs/heads/main/referenz.pics.lua'

function updateIsHtml(s)
  s = tostring(s or ''):gsub('^%s+', ''):sub(1, 96):lower()
  return s:sub(1, 9) == '<!doctype' or s:sub(1, 5) == '<html'
end

function scriptBodyVersion(body)
  return type(body) == 'string' and body:match("script_version%s*%(%s*['\"]([^'\"]+)['\"]%s*%)") or nil
end

function versionNewer(candidate, current)
  local function parts(value)
    value = tostring(value or '')
    if #value > 40 or not value:match('^%d+[.%d]*$') or value:sub(-1) == '.' or value:find('..', 1, true) then return nil end
    local out = {}
    for n in value:gmatch('%d+') do out[#out + 1] = tonumber(n) end
    return out
  end
  local a, b = parts(candidate), parts(current)
  if not a or not b then return false end
  for i = 1, math.max(#a, #b) do
    local av, bv = a[i] or 0, b[i] or 0
    if av ~= bv then return av > bv end
  end
  return false
end

local pendingUpdateVersion

function updateFetch(urls, minLen, expectedVersion)
  for i = 1, #urls do
    local url = urls[i] .. (urls[i]:find('?', 1, true) and '&' or '?') .. 't=' .. tostring(os.time())
    local body, _, status = httpGet(url)
    if type(body) == 'string' and status == 200 and #body >= (minLen or 8) and not updateIsHtml(body)
      and (not expectedVersion or scriptBodyVersion(body) == expectedVersion) then return body end
  end
  return nil
end

function updateWriteFile(latest, body)
  if pendingUpdateVersion then chat('Обновление уже записано. Нажмите Ctrl+R.'); return false end
  if type(body) == 'string' and body:sub(1, 3) == '\239\187\191' then body = body:sub(4) end
  if type(body) ~= 'string' or #body < 4000 or not body:find('script_name', 1, true)
    or not body:find('function main', 1, true) or scriptBodyVersion(body) ~= latest or not loadstring(body) then
    chat('Файл обновления повреждён или имеет другую версию. Текущий скрипт сохранён.')
    return false
  end
  local path = thisScript().path
  if type(path) ~= 'string' or path == '' then chat('Нет пути скрипта'); return false end
  local function writeChecked(target, bytes)
    local f = io.open(target, 'wb')
    if not f then return false end
    local okWrite, written = pcall(function() return f:write(bytes) end)
    local okClose, closed = pcall(function() return f:close() end)
    if not okWrite or not written or not okClose or not closed then pcall(os.remove, target); return false end
    local verify = io.open(target, 'rb')
    if not verify then return false end
    local actual = verify:read('*a')
    verify:close()
    return actual == bytes
  end
  local old = io.open(path, 'rb')
  if not old then chat('Не удалось прочитать текущий скрипт'); return false end
  local previous = old:read('*a')
  old:close()
  if not previous or not writeChecked(path .. '.bak', previous) then chat('Не удалось сохранить резервную копию'); return false end
  local staged = path .. '.new'
  if not writeChecked(staged, body) then chat('Не записалось обновление. Текущий скрипт сохранён.'); return false end
  if kernel32.MoveFileExW(wide(staged), wide(path), 0x1 + 0x8) == 0 then
    pcall(os.remove, staged)
    chat('Не удалось заменить файл. Текущий скрипт сохранён.')
    return false
  end
  pendingUpdateVersion = latest
  chat(('Файл обновлён до %s. Резервная копия: .bak'):format(latest))
  chat('Перезагрузите скрипт: Ctrl+R или /reload.')
  return true
end

function checkUpdate(manual)
  if deferUiAction(checkUpdate, manual) then return end
  if updateBusy then if manual then chat('Обновление уже идёт') end; return end
  if pendingUpdateVersion then if manual then chat('Обновление уже записано. Нажмите Ctrl+R.') end; return end
  updateBusy = true
  if manual then chat('Проверяю обновление…') end
  lua_thread.create(function()
    local ok = pcall(function()
      local raw = updateFetch({ UPDATE_JSON, 'https://cdn.jsdelivr.net/gh/andergr0ynd/referenz.pics@main/version.json' }, 8)
      local info = parseJson(raw)
      if not info or type(info.latest) ~= 'string' then if manual then chat('Не удалось проверить обновление') end; return end
      local latest = info.latest
      local cur = tostring(thisScript().version or '0')
      if not versionNewer(latest, cur) then if manual then chat(('Уже актуальная версия %s'):format(cur)) end; return end
      local url = type(info.updateurl) == 'string' and info.updateurl:find('^https://') and info.updateurl or UPDATE_LUA
      chat(('Есть обновление: %s -> %s'):format(cur, latest))
      local body = updateFetch({ url, UPDATE_LUA, 'https://cdn.jsdelivr.net/gh/andergr0ynd/referenz.pics@main/referenz.pics.lua' }, 4000, latest)
      if not body then chat('Не скачался новый скрипт нужной версии'); return end
      updateWriteFile(latest, body)
    end)
    updateBusy = false
    if not ok then chat('Ошибка проверки обновления. Текущий скрипт сохранён.') end
  end)
end

function startAutoUpdate()
  if tostring(cfg.referenz.autoUpdate or '1') == '0' then return end
  lua_thread.create(function()
    local t0 = monotime()
    while monotime() - t0 < 45 do wait(500) end
    for _ = 1, 60 do
      local spawned = false
      pcall(function()
        spawned = sampIsLocalPlayerSpawned and sampIsLocalPlayerSpawned()
      end)
      if spawned then break end
      wait(1000)
    end
    wait(2000)
    if not updateBusy then checkUpdate(false) end
  end)
end

function cmdReferenz(args)
  args = args or ''
  local cmd = (args:match('^(%S+)') or ''):lower()
  if cmd == 'logout' then
    doLogout()
    openLoginWindow()
  elseif cmd == 'update' or cmd == 'upd' then
    checkUpdate(true)
  elseif loggedIn() or (useImgbb() and imgbbKey() ~= '') then
    openReferenzHub()
  else
    openLoginWindow()
  end
end

function onScriptTerminate(script)
  if script ~= thisScript() then return end
  cefOpen = false
  uiActions = {}
  if loginJob then pcall(function() loginJob.th:cancel(0) end) end
  if thumbThread then pcall(function() thumbThread.th:cancel(0) end) end
  if activeUpload then pcall(function() activeUpload:cancel(0) end) end
  for worker in pairs(httpJobs) do pcall(function() worker:cancel(0) end) end
  pcall(killBrowseHelper)
  for path in pairs(ownedShots) do pcall(os.remove, path) end
  if gdiplus and gdipToken[0] ~= nil then pcall(function() gdiplus.GdiplusShutdown(gdipToken[0]) end); gdiplus = nil end
end

function startQuietLogin()
  if loginJob or not effilLib then return end
  local user = tostring(cfg.referenz.username or '')
  local pass = tostring(cfg.referenz.password or '')
  if user == '' or pass == '' then return end
  local payload = '{"username":"' .. jsonEscape(user) .. '","password":"' .. jsonEscape(pass) .. '"}'
  local url = SITE .. '/api/login'
  local ok, th = pcall(function()
    return effilLib.thread(function(loginUrl, body)
      local okReq, requests = pcall(require, 'requests')
      if not okReq or not requests then return '' end
      local okHttp, resp = pcall(requests.post, loginUrl, {
        data = body,
        headers = { ['Content-Type'] = 'application/json' },
        timeout = 20,
      })
      if not okHttp or not resp or type(resp.text) ~= 'string' then return '' end
      return resp.text
    end)(url, payload)
  end)
  if ok and th then
    loginJob = { th = th, user = user, pass = pass, gen = hub.loginGen or 0, deadline = monotime() + 30 }
  end
end

function pollQuietLogin()
  local job = loginJob
  if not job then return end
  if job.gen ~= (hub.loginGen or 0) or monotime() >= job.deadline then
    pcall(function() job.th:cancel(0) end)
    loginJob = nil
    return
  end
  local okStatus, status = pcall(function() return job.th:status() end)
  if okStatus and (status == 'running' or status == 'paused') then return end
  loginJob = nil
  if not okStatus or status ~= 'completed' then return end
  local ok, text = pcall(function() return job.th:get(0) end)
  if ok then finishAuth(text, 'login', job.user, job.pass, true) end
end

function main()
  while not isSampAvailable() do wait(200) end
  pcall(function()
    local dir = thisScript().path:match('^(.*)[/\\][^/\\]+$')
    if dir and dir ~= '' then
      package.path = dir .. '\\?.lua;' .. package.path
    end
  end)
  sampRegisterChatCommand('referenz', cmdReferenz)
  sampRegisterChatCommand('pics', cmdReferenz)
  sampRegisterChatCommand('refupdate', function()
    checkUpdate(true)
  end)
  pcall(fillAuthFields)
  loadPendingUploads()
  if cfg.referenz.username ~= '' and cfg.referenz.password ~= '' then
    startQuietLogin()
  end
  startAutoUpdate()
  while true do
    wait(0)
    flushUiActions()
    applyShotKey()
    if cefOpen or az.status == 'setup' or az.status == 'starting' or az.status == 'ready' or az.pending then
      pumpBrowse()
    end
    if sizeApply then
      sizeApply = false
      commitBrowserSize()
    end
    if wantCefClose then
      wantCefClose = false
      closeReferenzCef()
    end
    pumpThumbs()
    pumpLogo()
    flushClip()
    pollLoginDialogs()
    pollQuietLogin()
    if dropHub then
      dropHub = false
      closeReferenzCef()
      if ui.hub then ui.hub[0] = false end
      if hub.openLogin then
        hub.openLogin = false
        openLoginWindow()
      else
        mouseHold = false
      end
    elseif hubWant then
      hubWant = false
      openReferenzHub()
    elseif needClose then
      needClose = false
      pcall(closeWindow)
      pcall(closeReferenzHub)
      chat('Закройте окно и нажмите ' .. shotKeyLabel() .. ' ещё раз')
    elseif f8Wait then
      f8Wait = false
      if not busy then
        busy = true
        lua_thread.create(function()
          local ok, path = pcall(takeGdiShot)
          if not ok or not path then
            busy = false
            chat('Не удалось снять кадр. Откройте окно игры и повторите ' .. shotKeyLabel() .. '.')
            return
          end
          startUpload(path, true)
        end)
      end
    else
      takeThumb()
    end
  end
end
