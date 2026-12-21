-- sh.lua - Linux-style shell extras for MiniOS (disk toolkit)
-- Install: copy to /toolkits/sh.lua. Adds: history, alias, unalias, export,
-- unset, env, source; adds line editing and $VAR expansion to the prompt.
-- Overrides the core globals W/L/I so the 4KB EEPROM stays untouched.

local u = unicode
local g = fd("gpu")
local w, h = g.getResolution()
local cx, cy = 1, 1

-- True on low color depth / monochrome displays that cannot show custom shades.
local function lowColor()
  local depth, maxDepth = 8, 8
  if g.getDepth then
    local ok, d = pcall(g.getDepth)
    if ok and type(d) == "number" then depth = d end
  end
  if g.maxDepth then
    local ok, d = pcall(g.maxDepth)
    if ok and type(d) == "number" then maxDepth = d end
  end
  return depth < 8 or maxDepth < 8
end
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end

local function utf8char(code)
  if code < 0x80 then return string.char(code) end
  if code < 0x800 then return string.char(0xC0 + math.floor(code / 0x40), 0x80 + (code % 0x40)) end
  if code < 0x10000 then return string.char(0xE0 + math.floor(code / 0x1000), 0x80 + (math.floor(code / 0x40) % 0x40), 0x80 + (code % 0x40)) end
  return string.char(0xF0 + math.floor(code / 0x40000), 0x80 + (math.floor(code / 0x1000) % 0x40), 0x80 + (math.floor(code / 0x40) % 0x40), 0x80 + (code % 0x40))
end

local function chw(c)
  if u and u.wlen then
    local ok, n = pcall(u.wlen, c)
    if ok and type(n) == "number" then return n end
  end
  if u and u.isWide then
    local ok, wd = pcall(u.isWide, c)
    if ok then return wd and 2 or 1 end
  end
  local b = c:byte(1) or 0
  if b < 0x80 then return 1 end
  local cp
  if b < 0xE0 then
    cp = ((b % 0x20) * 0x40) + ((c:byte(2) or 0) % 0x40)
  elseif b < 0xF0 then
    cp = ((b % 0x10) * 0x1000) + (((c:byte(2) or 0) % 0x40) * 0x40) + ((c:byte(3) or 0) % 0x40)
  else
    cp = ((b % 0x08) * 0x40000) + (((c:byte(2) or 0) % 0x40) * 0x1000) +
      (((c:byte(3) or 0) % 0x40) * 0x40) + ((c:byte(4) or 0) % 0x40)
  end
  if (cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF) or
    (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0xF900 and cp <= 0xFAFF) or
    (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or
    (cp >= 0xFFE0 and cp <= 0xFFE6) or (cp >= 0x1F300 and cp <= 0x1FAFF) then
    return 2
  end
  return 1
end

-- ---------- scrollback ----------
-- SB mirrors the live screen (one cell table per row). Rows that scroll off the
-- top are flattened into HISTR, which the mouse wheel pages through (the
-- emulator turns the wheel into an OC "scroll" signal:
-- scroll, address, x, y, delta, player).
local SBMAX = 400
local SB, HISTR, off = {}, {}, 0
for i = 1, h do SB[i] = {} end

local function sbText(r)
  local t = {}
  for x = 1, w do
    local c = r[x]
    if c == "" then
      -- tail cell of a wide glyph, covered by the glyph itself
    elseif c == nil then
      t[#t + 1] = " "
    else
      t[#t + 1] = c
    end
  end
  return table.concat(t)
end

local function scroll()
  local r = table.remove(SB, 1)
  if r then
    HISTR[#HISTR + 1] = sbText(r)
    if #HISTR > SBMAX then table.remove(HISTR, 1) end
    for x = 1, w do r[x] = nil end
    SB[h] = r
  end
  g.copy(1, 2, w, h - 1, 0, -1)
  g.fill(1, h, w, 1, " ")
end

local function sbPut(x, y, ch, cw)
  local r = SB[y]
  if not r then return end
  r[x] = ch
  if cw == 2 then
    r[x + 1] = ""
  elseif r[x + 1] == "" then
    r[x + 1] = nil
  end
end

local function sbClear()
  SB, HISTR, off = {}, {}, 0
  for i = 1, h do SB[i] = {} end
end

local function cutw(s, n)
  if u and u.wtrunc then
    local ok, v = pcall(u.wtrunc, s, n)
    if ok then return v end
  end
  return s:sub(1, n)
end

local function sbRender(shift)
  for y = 1, h do
    local p = #HISTR - shift + y
    g.fill(1, y, w, 1, " ")
    local s
    if p >= 1 then
      if p <= #HISTR then s = HISTR[p] else s = sbText(SB[p - #HISTR]) end
    end
    if s and s ~= "" then g.set(1, y, s) end
  end
end

local function sbShow()
  sbRender(off)
  g.fill(1, h, w, 1, " ")
  g.set(1, h, cutw(TR("history -" .. off .. " (wheel / any key)", "回看 -" .. off .. " 行（滚轮 / 任意键）"), w))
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
      local cw = chw(c)
      if cx + cw - 1 > w then nl() end
      g.set(cx, cy, c)
      sbPut(cx, cy, c, cw)
      cx = cx + cw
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
  sbClear()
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

-- ---------- TAB completion ----------
local function listWidth(s)
  local n = 0
  for i = 1, u.len(s) do n = n + chw(u.sub(s, i, i)) end
  return n
end

local function padCell(s, n)
  local d = n - listWidth(s)
  if d > 0 then return s .. string.rep(" ", d) end
  return s
end

local function cutText(s, maxw)
  if maxw <= 0 then return "" end
  if u.wtrunc then
    local ok, v = pcall(u.wtrunc, s, maxw)
    if ok then return v end
  end
  return s
end

local function longestPrefix(list)
  if #list == 0 then return "" end
  local p = list[1]
  for i = 2, #list do
    local q = list[i]
    local np, nq = u.len(p), u.len(q)
    local j = 1
    while j <= np and j <= nq and u.sub(p, j, j) == u.sub(q, j, j) do j = j + 1 end
    p = u.sub(p, 1, j - 1)
    if p == "" then break end
  end
  return p
end

local function completeCandidates(tok, isCmd)
  local out = {}
  if tok:sub(1, 1) == "$" then
    local pre = tok:sub(2)
    local lpre = pre:lower()
    local names = { "PWD" }
    for k in pairs(ENV) do names[#names + 1] = k end
    table.sort(names)
    for _, name in ipairs(names) do
      if name:sub(1, #pre):lower() == lpre then out[#out + 1] = "$" .. name end
    end
    return out
  end
  local hasSlash = tok:find("/", 1, true) ~= nil
  if isCmd and not hasSlash and tok:sub(1, 1) ~= "." then
    local ltok = tok:lower()
    for name in pairs(D) do
      if type(name) == "string" and name:lower():sub(1, #ltok) == ltok then
        out[#out + 1] = name
      end
    end
    table.sort(out)
    return out
  end
  local dir, base = "", tok
  local slash = tok:match("^.*()/")
  if slash then dir = tok:sub(1, slash) base = tok:sub(slash + 1) end
  local target
  if dir == "" then target = P or "/"
  else target = A and A(dir) or dir end
  local ok, items = pcall(HOME.list, target)
  if ok and type(items) == "table" then
    local lb = base:lower()
    for _, name in ipairs(items) do
      if type(name) == "string" and name ~= "." and name ~= ".."
        and name:lower():sub(1, #lb) == lb then
        local full = dir .. name
        local p = (target == "/" and "" or target) .. "/" .. name
        local okd, isd = pcall(HOME.isDirectory, p)
        if okd and isd then full = full .. "/" end
        out[#out + 1] = full
      end
    end
    table.sort(out)
  end
  return out
end

-- ---------- argument completion ----------
local COMP_ARGS = {
  lang = { "en", "zh" },
  language = { "en", "zh" },
  mines = { "easy", "medium", "hard" },
  pkg = { "install", "remove", "installed", "list", "search", "info", "outdated", "upgrade", "update", "source", "help" },
  ["pkg source"] = { "list", "add", "remove", "clear" },
  chat = {
    "feed", "post", "view", "like", "comment", "delete", "users", "user",
    "friends", "addfriend", "accept", "reject", "cancel", "unfriend",
    "blocks", "block", "unblock", "groups", "gnew", "ginfo", "gadd",
    "gremove", "gleave", "gmsgs", "gsend", "chats", "pm", "msgs",
    "login", "register", "logout", "whoami", "server", "help",
  },
  ["chat post"] = { "public", "friends" },
  ["chat feed"] = { "public", "friends", "all", "mine" },
  ["chat server"] = { "default" },
}
local COMP_OPT = {
  ping = { "-c" },
  wget = { "-f" },
}
local PKG_ARG = { install = true, remove = true, upgrade = true, info = true }
local NO_PATH_ARGS = { lang = true, language = true, mines = true, pkg = true, chat = true, ping = true }

local function filterList(list, tok)
  local lt = tok:lower()
  local out = {}
  for _, name in ipairs(list) do
    if name:lower():sub(1, #lt) == lt then out[#out + 1] = name end
  end
  table.sort(out)
  return out
end

local function pkgNames()
  local set = {}
  local txt = R and R("/packages/.index")
  if txt and txt ~= "" then
    local f = load(txt, "=index")
    if f then
      local ok, t = pcall(f)
      if ok and type(t) == "table" then
        for k in pairs(t) do if type(k) == "string" then set[k] = true end end
      end
    end
  end
  local ok, items = pcall(HOME.list, "/packages")
  if ok and type(items) == "table" then
    for _, name in ipairs(items) do
      local n = type(name) == "string" and name:match("^(.-)%.lua$")
      if n then set[n] = true end
    end
  end
  local out = {}
  for k in pairs(set) do out[#out + 1] = k end
  table.sort(out)
  return out
end

local function completeArgs(cmd, args, tok)
  if not cmd then return nil end
  local lc = cmd:lower()
  if tok:sub(1, 1) == "$" then return nil end
  local opts = COMP_OPT[lc]
  if opts and (tok == "" or tok:sub(1, 1) == "-") then
    return filterList(opts, tok)
  end
  local n = #args
  if n == 0 and COMP_ARGS[lc] then
    return filterList(COMP_ARGS[lc], tok)
  end
  if n == 1 then
    local sub = args[1]:lower()
    local key = lc .. " " .. sub
    if COMP_ARGS[key] then return filterList(COMP_ARGS[key], tok) end
    if lc == "pkg" and PKG_ARG[sub] then return filterList(pkgNames(), tok) end
  end
  if NO_PATH_ARGS[lc] then return {} end
  return nil
end

I = function()
  local s, pos, hi, saved = "", 1, #HIST + 1, ""
  local lx, ly = cx, cy
  local oldw = 0

  local function endpos()
    local x2, y2 = lx, ly
    for i = 1, u.len(s) do
      local cwd = chw(u.sub(s, i, i))
      if x2 + cwd - 1 > w then x2 = 1 y2 = y2 + 1 end
      x2 = x2 + cwd
    end
    cx, cy = x2, y2
  end

  local function posxy()
    local x2, y2 = lx, ly
    for i = 1, pos - 1 do
      local cwd = chw(u.sub(s, i, i))
      if x2 + cwd - 1 > w then x2 = 1 y2 = y2 + 1 end
      x2 = x2 + cwd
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
    local cleared = 0
    while cleared < oldw do
      if x2 > w then x2 = 1 y2 = y2 + 1 end
      g.set(x2, y2, " ")
      sbPut(x2, y2, " ", 1)
      x2 = x2 + 1
      cleared = cleared + 1
    end
    x2, y2 = lx, ly
    local n = u.len(s)
    local neww = 0
    for i = 1, n do
      local c = u.sub(s, i, i)
      local cwd = chw(c)
      if x2 + cwd - 1 > w then x2 = 1 y2 = y2 + 1 end
      g.set(x2, y2, c)
      sbPut(x2, y2, c, cwd)
      x2 = x2 + cwd
      neww = neww + cwd
    end
    oldw = neww
    endpos()
    showcur(true)
  end

  local function clearShown()
    local x2, y2 = lx, ly
    for _ = 1, oldw do
      if x2 > w then x2 = 1 y2 = y2 + 1 end
      g.set(x2, y2, " ")
      sbPut(x2, y2, " ", 1)
      x2 = x2 + 1
    end
    oldw = 0
  end

  local function chooseCand(cands)
    showcur(false)
    local n = #cands
    local mw = 0
    for _, t in ipairs(cands) do
      local tw = listWidth(t)
      if tw > mw then mw = tw end
    end
    local boxW = math.max(4, math.min(math.max(24, mw + 6), w - 2))
    local maxRows = math.max(1, math.min(n, 10, h - 4))
    local boxH = maxRows + 2
    local boxX = math.max(1, math.floor((w - boxW) / 2) + 1)
    local boxY = math.max(1, math.floor((h - boxH) / 2) + 1)
    local snap = {}
    for yy = boxY, boxY + boxH - 1 do
      snap[yy] = {}
      for xx = boxX, boxX + boxW - 1 do
        snap[yy][xx] = (SB[yy] and SB[yy][xx]) or " "
      end
    end
    local sel, top = 1, 1
    local mono = lowColor()
    local function setBg(c) if g.setBackground then g.setBackground(c) end end
    local function setFg(c) if g.setForeground then g.setForeground(c) end end
    local function putRow(y, txt, hl)
      if mono then
        -- Low depth / monochrome screens: inverse video for the selected row.
        if hl then setBg(0xFFFFFF) setFg(0) else setBg(0) setFg(0xFFFFFF) end
      else
        if hl then setBg(0x2563EB) setFg(0xFFFFFF)
        else setBg(0x1E293B) setFg(0xE2E8F0) end
      end
      g.set(boxX, y, string.rep(" ", boxW))
      g.set(boxX + 1, y, cutText(txt, boxW - 2))
    end
    local function draw()
      putRow(boxY, TR("TAB select %d/%d", "TAB 补齐 %d/%d", sel, n), false)
      for r = 0, maxRows - 1 do
        local idx = top + r
        if idx <= n then
          putRow(boxY + 1 + r, (idx == sel and "> " or "  ") .. cands[idx], idx == sel)
        else
          if mono then setBg(0) setFg(0xFFFFFF)
          else setBg(0x1E293B) setFg(0xE2E8F0) end
          g.set(boxX, boxY + 1 + r, string.rep(" ", boxW))
        end
      end
      putRow(boxY + 1 + maxRows, TR(" up/down  enter  q cancel", " 上下键 回车选择  q 取消"), false)
      setBg(0) setFg(0xFFFFFF)
    end
    draw()
    local picked
    while true do
      local ev, _, c, k = computer.pullSignal()
      if ev == "key_down" then
        local ch = (c and c >= 32 and c < 127) and string.char(c):lower() or ""
        if k == 200 or c == 200 then sel = sel > 1 and sel - 1 or n
        elseif k == 208 or c == 208 then sel = sel < n and sel + 1 or 1
        elseif k == 201 or c == 201 then sel = math.max(1, sel - maxRows)
        elseif k == 209 or c == 209 then sel = math.min(n, sel + maxRows)
        elseif k == 199 or c == 199 then sel = 1
        elseif k == 207 or c == 207 then sel = n
        elseif k == 28 or k == 156 or c == 13 or c == 28 or c == 32 or k == 57 then
          picked = cands[sel]
          break
        elseif k == 1 or c == 1 or c == 27 or ch == "q" then
          break
        elseif ch:match("%d") then
          local idx = top + tonumber(ch) - 1
          if idx <= n then picked = cands[idx] break end
        end
        if sel < top then top = sel
        elseif sel >= top + maxRows then top = sel - maxRows + 1 end
        if top < 1 then top = 1 end
        local maxTop = math.max(1, n - maxRows + 1)
        if top > maxTop then top = maxTop end
        draw()
      end
    end
    for yy = boxY, boxY + boxH - 1 do
      for xx = boxX, boxX + boxW - 1 do
        local ch = snap[yy][xx]
        if ch == "" or ch == nil then ch = " " end
        g.set(xx, yy, ch)
        sbPut(xx, yy, ch, 1)
      end
    end
    setBg(0) setFg(0xFFFFFF)
    return picked
  end

  local function doComplete()
    local n = u.len(s)
    local a, b = pos, pos - 1
    while a > 1 do
      local ch = u.sub(s, a - 1, a - 1)
      if ch:match("[%s;|&<>]") then break end
      a = a - 1
    end
    while b < n do
      local ch = u.sub(s, b + 1, b + 1)
      if ch:match("[%s;|&<>]") then break end
      b = b + 1
    end
    local tok = u.sub(s, a, b)
    local pre = u.sub(s, 1, a - 1):gsub("%s+$", "")
    local isCmd = (a == 1) or (pre == "") or pre:sub(-1):match("[;|&]") ~= nil
    local cands
    if not isCmd then
      local seg = pre:gsub("^.*[;|&]", "")
      local words = {}
      for w in seg:gmatch("%S+") do words[#words + 1] = w end
      local args = {}
      for i = 2, #words do args[#args + 1] = words[i] end
      local res = completeArgs(words[1], args, tok)
      if res ~= nil then cands = res end
    end
    if not cands then cands = completeCandidates(tok, isCmd) end
    if #cands == 0 then return end
    if #cands == 1 then
      local pick = cands[1]
      local suffix = pick:sub(-1) ~= "/" and " " or ""
      s = u.sub(s, 1, a - 1) .. pick .. suffix .. u.sub(s, b + 1)
      pos = a + u.len(pick) + u.len(suffix)
      redraw()
      return
    end
    local cp = longestPrefix(cands)
    if u.len(cp) > u.len(tok) then
      s = u.sub(s, 1, a - 1) .. cp .. u.sub(s, b + 1)
      b = a + u.len(cp) - 1
      pos = a + u.len(cp)
    end
    redraw()
    local pick = chooseCand(cands)
    if pick then
      local suffix = pick:sub(-1) ~= "/" and " " or ""
      s = u.sub(s, 1, a - 1) .. pick .. suffix .. u.sub(s, b + 1)
      pos = a + u.len(pick) + u.len(suffix)
    end
    redraw()
  end

  off = 0
  redraw()
  while true do
    local ev, _, c, k, extra = computer.pullSignal()
    if ev == "scroll" then
      local d = tonumber(extra) or 1
      local maxOff = #HISTR
      local n = off + d * 3
      if n < 0 then n = 0 elseif n > maxOff then n = maxOff end
      if n ~= off then
        if off == 0 then showcur(false) end
        off = n
        if off > 0 then sbShow() else sbRender(0) end
      end
    elseif ev == "key_down" then
      if off > 0 then
        off = 0
        sbRender(0)
      end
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
          s = u.sub(s, 1, pos - 2) .. u.sub(s, pos)
          pos = pos - 1
          redraw()
        end
      elseif k == 211 then
        if pos <= u.len(s) then
          s = u.sub(s, 1, pos - 1) .. u.sub(s, pos + 1)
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
      elseif k == 15 or c == 9 then
        doComplete()
      elseif c == 12 then
        L()
        W(P .. ">")
        lx, ly = cx, cy
        oldw = 0
        redraw()
      elseif c == 3 then
        W"\n"
        return ""
      elseif type(c) == "number" and c > 31 and c ~= 127 and c <= 0x10FFFF
        and not (c >= 0xD800 and c <= 0xDFFF) then
        s = u.sub(s, 1, pos - 1) .. utf8char(c) .. u.sub(s, pos)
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
