-- sh.lua - Linux-style shell extras for MiniOS (disk toolkit)
-- Install: copy to /toolkits/sh.lua. Adds: history, alias, unalias, export,
-- unset, env, source; adds line editing and $VAR expansion to the prompt.
-- Overrides the core globals W/L/I so the 4KB EEPROM stays untouched.

local u = unicode
local g = fd("gpu")
local w, h = g.getResolution()
local cx, cy = 1, 1
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end

local function scroll()
  g.copy(1, 2, w, h - 1, 0, -1)
  g.fill(1, h, w, 1, " ")
end

local function nl()
  cx = 1
  cy = cy + 1
  if cy > h then scroll() cy = h end
end

local CAP
local sw = function(s)
  for i = 1, u.len(s) do
    local c = u.sub(s, i, i)
    if c == "\n" then
      nl()
    else
      if cx > w then nl() end
      g.set(cx, cy, c)
      cx = cx + 1
    end
  end
end

-- W is a dispatcher so pipelines/redirections can capture command output
W = function(s)
  if CAP then CAP[#CAP + 1] = s else sw(s) end
end

L = function()
  g.fill(1, 1, w, h, " ")
  cx, cy = 1, 1
end

local HOME = fs
local HIST, ENV, AL = {}, {}, {}
local LIMIT = 100

local function readFile(p)
  local f = HOME.open(p, "r")
  if not f then return nil end
  local t = {}
  while true do
    local c = HOME.read(f, 4096)
    if not c or c == "" then break end
    t[#t + 1] = c
  end
  HOME.close(f)
  return table.concat(t)
end

local function writeFile(p, d)
  local f = HOME.open(p, "w")
  if not f then return false end
  HOME.write(f, d)
  HOME.close(f)
  return true
end

local function keys(t)
  local k = {}
  for x in pairs(t) do k[#k + 1] = x end
  table.sort(k)
  return k
end

local function save()
  local t = {}
  for _, k in ipairs(keys(AL)) do t[#t + 1] = "alias " .. k .. "=" .. AL[k] end
  for _, k in ipairs(keys(ENV)) do t[#t + 1] = "export " .. k .. "=" .. ENV[k] end
  writeFile("/toolkits/sh.rc", table.concat(t, "\n") .. (#t > 0 and "\n" or ""))
end

local function defAlias(name, val)
  AL[name] = val
  local cmd, rest = val:match("^(%S+)%s*(.*)$")
  D[name] = function(a)
    local f = cmd and D[cmd]
    if not f then
      W("nf\n")
      return
    end
    f(rest ~= "" and (a ~= "" and rest .. " " .. a or rest) or a)
  end
end

local d = readFile("/toolkits/sh.rc")
if d then
  for line in d:gmatch("[^\n]+") do
    local kind, body = line:match("^(%S+)%s+(.*)$")
    local k, v = body and body:match("^([^=]+)=(.*)$")
    if k and v then
      if kind == "alias" then
        defAlias(k, v)
      elseif kind == "export" then
        ENV[k] = v
      end
    end
  end
end

local function expand(s)
  return (s:gsub("%$([%a_][%w_]*)", function(k)
    if k == "PWD" then return P end
    local v = ENV[k]
    if v ~= nil then return v end
    return "$" .. k
  end))
end

I = function()
  local s, pos, hi, saved = "", 1, #HIST + 1, ""
  local lx, ly = cx, cy
  local old = 0

  local function endpos()
    local x2, y2 = lx, ly
    for _ = 1, u.len(s) do
      if x2 > w then x2 = 1 y2 = y2 + 1 end
      x2 = x2 + 1
    end
    cx, cy = x2, y2
  end

  local function posxy()
    local x2, y2 = lx, ly
    for _ = 1, pos - 1 do
      if x2 > w then x2 = 1 y2 = y2 + 1 end
      x2 = x2 + 1
    end
    return x2, y2
  end

  local function showcur(on)
    if not g.setBackground then return end
    local x2, y2 = posxy()
    local ch = pos <= u.len(s) and u.sub(s, pos, pos) or " "
    if on then
      g.setBackground(0xFFFFFF) g.setForeground(0)
      g.set(x2, y2, ch)
      g.setBackground(0) g.setForeground(0xFFFFFF)
    else
      g.set(x2, y2, ch)
    end
  end

  local function redraw()
    local x2, y2 = lx, ly
    local n = u.len(s)
    local lim = math.max(n, old)
    for i = 1, lim do
      local c = i <= n and u.sub(s, i, i) or " "
      if x2 > w then x2 = 1 y2 = y2 + 1 end
      g.set(x2, y2, c)
      x2 = x2 + 1
    end
    old = n
    endpos()
    showcur(true)
  end

  redraw()
  while true do
    local ev, _, c, k = computer.pullSignal()
    if ev == "key_down" then
      showcur(false)
      if k == 28 then
        W"\n"
        if s ~= "" and HIST[#HIST] ~= s then
          HIST[#HIST + 1] = s
          if #HIST > LIMIT then table.remove(HIST, 1) end
        end
        return expand(s)
      elseif k == 14 then
        if pos > 1 then
          s = s:sub(1, pos - 2) .. s:sub(pos)
          pos = pos - 1
          redraw()
        end
      elseif k == 211 then
        if pos <= u.len(s) then
          s = s:sub(1, pos - 1) .. s:sub(pos + 1)
          redraw()
        end
      elseif k == 200 then
        if hi > 1 then
          if hi == #HIST + 1 then saved = s end
          hi = hi - 1
          s = HIST[hi]
          pos = u.len(s) + 1
          redraw()
        end
      elseif k == 208 then
        if hi <= #HIST then
          hi = hi + 1
          s = hi > #HIST and saved or HIST[hi]
          pos = u.len(s) + 1
          redraw()
        end
      elseif k == 203 then
        if pos > 1 then pos = pos - 1 end
      elseif k == 205 then
        if pos <= u.len(s) then pos = pos + 1 end
      elseif k == 199 then
        pos = 1
      elseif k == 207 then
        pos = u.len(s) + 1
      elseif c == 12 then
        L()
        W(P .. ">")
        lx, ly = cx, cy
        old = 0
        redraw()
      elseif c == 3 then
        W"\n"
        return ""
      elseif c and c > 31 and c < 127 then
        s = s:sub(1, pos - 1) .. u.char(c) .. s:sub(pos)
        pos = pos + 1
        redraw()
      end
      showcur(true)
    end
  end
end

D.history = function(a)
  if a:gsub("%s", "") == "-c" then
    for i = #HIST, 1, -1 do HIST[i] = nil end
    return
  end
  for i, h in ipairs(HIST) do W(i .. "  " .. h .. "\n") end
end

D.alias = function(a)
  a = a:match("^%s*(.-)%s*$")
  if a == "" then
    for _, k in ipairs(keys(AL)) do W(k .. "=" .. AL[k] .. "\n") end
    return
  end
  local n, v = a:match("^([^=%s]+)%s*=%s*(.+)$")
  if not n then W(TR("alias n=cmd\n","alias 名称=命令\n"))return end
  defAlias(n, v)
  save()
  W"ok\n"
end

D.unalias = function(a)
  local n = a:match("^%s*(%S+)")
  if n and AL[n] then
    AL[n] = nil
    D[n] = nil
    save()
    W"ok\n"
  else
    W"nf\n"
  end
end

D.export = function(a)
  a = a:match("^%s*(.-)%s*$")
  if a == "" then
    for _, k in ipairs(keys(ENV)) do W(k .. "=" .. ENV[k] .. "\n") end
    return
  end
  local n, v = a:match("^([^=%s]+)%s*=%s*(.-)$")
  if not n then W(TR("export K=V\n","export 变量=值\n"))return end
  ENV[n] = v
  save()
  W"ok\n"
end

D.unset = function(a)
  local n = a:match("^%s*(%S+)")
  if n and ENV[n] ~= nil then
    ENV[n] = nil
    save()
    W"ok\n"
  else
    W"nf\n"
  end
end

D.env = function()
  W("PWD=" .. P .. "\n")
  for _, k in ipairs(keys(ENV)) do W(k .. "=" .. ENV[k] .. "\n") end
end

D.source = function(a)
  local p = a:match("^%s*(%S+)")
  if not p then W(TR("source file\n","source 文件\n"))return end
  lf(p)
end

-- Pipes, redirections and ; chaining -----------------------------------
-- SIN holds the text produced by the previous pipeline stage; commands that
-- take a file argument fall back to SIN when the argument is missing or "-".
SIN = nil

local ocat = D.cat
D.cat = function(a)
  if a == "" and SIN then
    W(SIN)
    return
  end
  ocat(a)
end

local ERRT = { nf = 1, nd = 1, er = 1, nm = 1, nw = 1, ns = 1, ntf = 1, amb = 1, dir = 1, em = 1, big = 1 }

local function failed(out, ok)
  if not ok then return true end
  local s = (out or ""):gsub("%s+$", "")
  if s == "" then return false end
  if s:sub(1, 1) == "?" then return true end
  return ERRT[s] ~= nil
end

local function stageRun(seg, sin, cap)
  local c, a = seg:match("^(%S*)%s*(.*)$")
  local f = D[c]
  local old = SIN
  SIN = sin
  if cap then CAP = {} end
  local ok = false
  if f then
    local p, err = pcall(f, a)
    ok = p
    if not p then W(tostring(err) .. "\n") end
  elseif c ~= "" then
    W("?" .. c .. "\n")
  else
    ok = true
  end
  SIN = old
  if cap then
    local o = table.concat(CAP)
    CAP = nil
    return o, ok
  end
  return nil, ok
end

local function runSeg(seg, capAll)
  local part = seg:match("^%s*(.-)%s*$")
  if part == "" then return true end
  local outFile, app, inFile
  local a1, f1 = part:match("^(.-)%s*>>%s*(%S+)$")
  if a1 then
    part, outFile, app = a1, f1, true
  else
    local a2, f2 = part:match("^(.-)%s*>%s*(%S+)$")
    if a2 then part, outFile = a2, f2 end
  end
  local b1, i1 = part:match("^(.-)%s*<%s*(%S+)$")
  if b1 then part, inFile = b1, i1 end
  part = part:match("^%s*(.-)%s*$")
  local stages = {}
  for s in (part .. "|"):gmatch("(.-)|") do
    local x = s:match("^%s*(.-)%s*$")
    if x ~= "" then stages[#stages + 1] = x end
  end
  if #stages == 0 then return true end
  local sin
  if inFile then
    local d = R(A(inFile))
    if d == nil then W"nf\n"return false end
    sin = d
  end
  if not capAll and #stages == 1 and not outFile then
    local _, ok = stageRun(stages[1], sin, false)
    return ok
  end
  local out, ok
  for i = 1, #stages do
    local o
    o, ok = stageRun(stages[i], sin, true)
    out = o
    sin = o
  end
  if outFile then
    local p = A(outFile)
    if app then out = (R(p) or "") .. out end
    if not V(p, out) then W"er\n"return false end
  else
    W(out)
  end
  return not failed(out, ok)
end

local function runPart(line)
  local rest = line:match("^%s*(.-)%s*$")
  if rest == "" then return end
  local segs, ops = {}, {}
  while true do
    local a = rest:find("&&", 1, true)
    local b = rest:find("||", 1, true)
    local pos, op
    if a and (not b or a < b) then
      pos, op = a, "&&"
    elseif b then
      pos, op = b, "||"
    else
      break
    end
    segs[#segs + 1] = rest:sub(1, pos - 1)
    ops[#ops + 1] = op
    rest = rest:sub(pos + 2)
  end
  segs[#segs + 1] = rest
  local chained = #ops > 0
  local ok = true
  for i = 1, #segs do
    local run = true
    if i > 1 then
      if ops[i - 1] == "&&" and not ok then run = false end
      if ops[i - 1] == "||" and ok then run = false end
    end
    if run then ok = runSeg(segs[i], chained) end
  end
end

X = function(line)
  for part in (line .. ";"):gmatch("(.-);") do
    runPart(part)
  end
end

-- Align with the screen cursor: the core keeps its cursor in locals, so start
-- on a fresh bottom line (matters when the toolkit is hot-loaded by install).
cx, cy = 1, h
nl()
