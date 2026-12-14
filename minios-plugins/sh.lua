-- sh.lua - Linux-style shell extras for MiniOS (disk toolkit)
-- Install: copy to /toolkits/sh.lua. Adds: history, alias, unalias, export,
-- unset, env, source; adds line editing and $VAR expansion to the prompt.
-- Overrides the core globals W/L/I so the 4KB EEPROM stays untouched.

local u = unicode
local g = fd("gpu")
local w, h = g.getResolution()
local cx, cy = 1, 1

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
  end

  while true do
    local ev, _, c, k = computer.pullSignal()
    if ev == "key_down" then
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
  if not n then W("alias n=cmd\n")return end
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
  if not n then W("export K=V\n")return end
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
  if not p then W("source file\n")return end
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

local function stageRun(seg, sin, cap)
  local c, a = seg:match("^(%S*)%s*(.*)$")
  local f = D[c]
  local old = SIN
  SIN = sin
  if cap then CAP = {} end
  if f then
    local ok, err = pcall(f, a)
    if not ok then W(tostring(err) .. "\n") end
  elseif c ~= "" then
    W("?" .. c .. "\n")
  end
  SIN = old
  if cap then
    local o = table.concat(CAP)
    CAP = nil
    return o
  end
end

local function runPart(line)
  local part = line:match("^%s*(.-)%s*$")
  if part == "" then return end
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
  for seg in (part .. "|"):gmatch("(.-)|") do
    local x = seg:match("^%s*(.-)%s*$")
    if x ~= "" then stages[#stages + 1] = x end
  end
  if #stages == 0 then return end
  local sin
  if inFile then
    local d = R(A(inFile))
    if d == nil then W"nf\n"return end
    sin = d
  end
  if #stages == 1 and not outFile then
    stageRun(stages[1], sin, false)
    return
  end
  local out
  for i = 1, #stages do
    out = stageRun(stages[i], sin, true)
    sin = out
  end
  if outFile then
    local p = A(outFile)
    if app then out = (R(p) or "") .. out end
    if not V(p, out) then W"er\n" end
  else
    W(out)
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
