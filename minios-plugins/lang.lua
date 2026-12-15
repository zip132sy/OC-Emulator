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
