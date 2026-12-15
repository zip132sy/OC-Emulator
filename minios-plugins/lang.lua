-- lang.lua - language switching for MiniOS (disk toolkit)
-- Install: copy to /toolkits/lang.lua. Adds: lang / language.
-- Global LANG is "en" (default) or "zh"; preference is saved in /lang.txt.
-- Press F2 in any program to toggle language instantly.
LANG = "en"
local HOME = fs
local function trim(s)
  return (tostring(s or ""):match("^%s*(.-)%s*$"))
end
local function readPref()
  if not (HOME and HOME.open) then return nil end
  local ok, f = pcall(HOME.open, "/lang.txt", "r")
  if not ok or not f then return nil end
  local t = {}
  while true do
    local o, c = pcall(HOME.read, f, 4096)
    if not o or not c or c == "" then break end
    t[#t + 1] = c
  end
  pcall(HOME.close, f)
  return table.concat(t)
end
local function savePref()
  if not (HOME and HOME.open) then return end
  local ok, f = pcall(HOME.open, "/lang.txt", "w")
  if ok and f then
    pcall(HOME.write, f, LANG .. "\n")
    pcall(HOME.close, f)
  end
end
local function loadPref()
  local d = readPref()
  if type(d) == "string" then
    local v = trim(d):lower()
    if v == "zh" or v == "cn" or v == "chinese" or v == "中文" then
      LANG = "zh"
    end
  end
end
loadPref()
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end

-- UTF-8 display width helpers (wide CJK characters take 2 screen cells).
local function decodeCP(ch)
  local b = ch:byte(1) or 0
  if b < 0x80 then return b end
  if b < 0xE0 then
    return ((b % 0x20) * 0x40) + ((ch:byte(2) or 0) % 0x40)
  elseif b < 0xF0 then
    return ((b % 0x10) * 0x1000) + (((ch:byte(2) or 0) % 0x40) * 0x40) + ((ch:byte(3) or 0) % 0x40)
  end
  return ((b % 0x08) * 0x40000) + (((ch:byte(2) or 0) % 0x40) * 0x1000) +
    (((ch:byte(3) or 0) % 0x40) * 0x40) + ((ch:byte(4) or 0) % 0x40)
end

local function isWideCP(cp)
  return (cp >= 0x1100 and cp <= 0x115F) or
    (cp >= 0x2E80 and cp <= 0xA4CF) or
    (cp >= 0xAC00 and cp <= 0xD7A3) or
    (cp >= 0xF900 and cp <= 0xFAFF) or
    (cp >= 0xFE30 and cp <= 0xFE4F) or
    (cp >= 0xFF00 and cp <= 0xFF60) or
    (cp >= 0xFFE0 and cp <= 0xFFE6) or
    (cp >= 0x1F300 and cp <= 0x1FAFF)
end

function CHW(ch)
  if type(ch) ~= "string" or ch == "" then return 0 end
  if unicode and unicode.wlen then
    local ok, n = pcall(unicode.wlen, ch)
    if ok and type(n) == "number" then return n end
  end
  if unicode and unicode.isWide then
    local ok, w = pcall(unicode.isWide, ch)
    if ok then return w and 2 or 1 end
  end
  return isWideCP(decodeCP(ch)) and 2 or 1
end

function STRW(s)
  s = tostring(s or "")
  local w = 0
  for ch in s:gmatch(".[\128-\191]*") do w = w + CHW(ch) end
  return w
end

function CUTW(s, maxw)
  s = tostring(s or "")
  maxw = tonumber(maxw) or 0
  if maxw <= 0 then return "" end
  if unicode and unicode.wtrunc then
    local ok, r = pcall(unicode.wtrunc, s, maxw)
    if ok and type(r) == "string" then return r end
  end
  local out, w = {}, 0
  for ch in s:gmatch(".[\128-\191]*") do
    local cw = CHW(ch)
    if w + cw > maxw then break end
    out[#out + 1] = ch
    w = w + cw
  end
  return table.concat(out)
end

function PADW(s, n)
  s = tostring(s or "")
  n = tonumber(n) or 0
  local w = STRW(s)
  if w < n then return s .. string.rep(" ", n - w) end
  return s
end

function RPADW(s, n)
  s = tostring(s or "")
  n = tonumber(n) or 0
  local w = STRW(s)
  if w < n then return string.rep(" ", n - w) .. s end
  return s
end
D.lang = function(a)
  local v = trim(a):lower()
  if v == "" or v == "toggle" or v == "switch" then
    LANG = LANG == "zh" and "en" or "zh"
    savePref()
  elseif v == "zh" or v == "cn" or v == "chinese" or v == "中文" then
    LANG = "zh"
    savePref()
  elseif v == "en" or v == "english" or v == "英文" then
    LANG = "en"
    savePref()
  elseif v == "show" or v == "status" or v == "?" then
    -- display only
  else
    W(TR("usage: lang [en|zh|toggle]\n", "用法: lang [en|zh|toggle]\n"))
    return
  end
  if LANG == "zh" then
    W("语言: 中文 (zh)\n")
  else
    W("Language: English (en)\n")
  end
end
D.language = D.lang

-- Toggle on F2 in any running program; the key event is passed through so
-- full-screen apps redraw with the new language.
if computer and computer.pullSignal and not _LANG_HOOK then
  _LANG_HOOK = true
  local orig = computer.pullSignal
  local pack = table.pack or function(...) return { n = select("#", ...), ... } end
  local unpack = table.unpack or unpack
  local hooked = function(...)
    local r = pack(orig(...))
    if r[1] == "key_down" and (r[4] == 60 or r[3] == 60) then
      LANG = LANG == "zh" and "en" or "zh"
      savePref()
    end
    return unpack(r, 1, r.n)
  end
  pcall(function() computer.pullSignal = hooked end)
end
