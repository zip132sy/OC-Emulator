-- mount.lua - drive letters for MiniOS (disk toolkit)
-- Install: copy to /toolkits/mount.lua. Adds: mount, plus drive letters.
-- The letter layer lives here instead of the 4KB core: R: is always RAM and
-- the boot volume becomes C: (or the letter that already points at it).
--   mount                  list letters, volumes and disks without a letter
--   mount C | mount R      switch to a letter (R = RAM)
--   mount <addr-prefix>    switch to that disk, binding a free letter if needed
--   mount D <prefix|ram|C> bind letter D to a volume and switch to it
--   mount D -              drop the binding of letter D
--   cd / cd -              drive root / previous directory (may change drive)
-- Bindings are saved to /toolkits/letters so the next boot keeps them.

local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end

local HOME = fs
local DRV = { R = ram }
local ADR = { R = "ram" }

local function curPath()
  local c = P:match("^%a:(.*)$") or P
  if c == "" then c = "/" end
  return c
end

local function addrOf(v)
  if v.address then return v.address end
  for x, t in component.list() do
    if t == "filesystem" then
      local ok, p = pcall(component.proxy, x)
      if ok and p == v then return x end
    end
  end
end

local function freeLetter()
  for c = 65, 90 do
    local l = string.char(c)
    if l ~= "R" and not DRV[l] then return l end
  end
end

local function writeFile(path, data)
  local f = HOME.open(path, "w")
  if not f then return false end
  HOME.write(f, data)
  HOME.close(f)
  return true
end

local function readFile(path)
  local f = HOME.open(path, "r")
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

local function save()
  local t = {}
  for l, a in pairs(ADR) do
    if l ~= "R" and a ~= "ram" then t[#t + 1] = l .. "=" .. a end
  end
  table.sort(t)
  writeFile("/toolkits/letters", table.concat(t, "\n") .. (#t > 0 and "\n" or ""))
end

-- bindings saved by an earlier session (stale addresses are skipped)
local saved = readFile("/toolkits/letters")
if saved then
  for l, a in saved:gmatch("(%a)=(%S+)") do
    l = l:upper()
    local ok, v = pcall(component.proxy, a)
    if ok and v and l ~= "R" then DRV[l] = v ADR[l] = a end
  end
end

local function bootLetter()
  if fs == ram then return "R" end
  if DRV.C == fs then return "C" end
  for l, v in pairs(DRV) do
    if v == fs then return l end
  end
  local l = not DRV.C and "C" or freeLetter()
  if l then
    DRV[l] = fs ADR[l] = addrOf(fs) or ""
    save()
  end
  return l or "R"
end

local function switch(l)
  local v = DRV[l]
  if not v then return false end
  fs = v P = l .. ":"
  return true
end

P = bootLetter() .. ":"

function A(p)
  p = p or ""
  local l = p:match("^(%a):")
  if l then
    l = l:upper()
    if not switch(l) then W"nd\n"return"/"end
    p = p:sub(3)
  end
  if p == "" then p = curPath()
  elseif p:sub(1, 1) ~= "/" then
    local b = curPath()
    p = (b == "/" and "" or b) .. "/" .. p
  end
  local t = {}
  for s in p:gmatch"[^/]+" do
    if s == ".." then t[#t] = nil elseif s ~= "." then t[#t + 1] = s end
  end
  return "/" .. table.concat(t, "/")
end

local PREV
D.cd = function(a)
  local t = (a or ""):match("^%s*(%S*)") or ""
  local of, op = fs, P
  if t == "-" then
    if not PREV then W"nd\n"return end
    fs, P = PREV.fs, PREV.P
    PREV = { fs = of, P = op }
    W(P .. "\n")
    return
  end
  if t == "" then
    local d = P:match("^%a:") or "R:"
    if d ~= op then PREV = { fs = of, P = op } end
    P = d
    return
  end
  local p = A(t)
  if fs.isDirectory(p) then
    local d = P:match("^%a:") or "R:"
    local np = d .. (p == "/" and "" or p)
    if np ~= op or of ~= fs then PREV = { fs = of, P = op } end
    P = np
  else
    W"nd\n"
  end
end

local function findByPrefix(pre)
  pre = pre:upper()
  local v, ad, n
  for x, t in component.list() do
    if t == "filesystem" and x:upper():sub(1, #pre) == pre then
      v = component.proxy(x) ad = x n = (n or 0) + 1
    end
  end
  if n and n > 1 then return nil, "amb" end
  return v, ad
end

D.mount = function(a)
  local x, y = (a or ""):match("^%s*(%S*)%s*(.*)$")
  x = (x or ""):upper()
  y = (y or ""):gsub("%s", "")
  if y:sub(1, 1) == "=" then y = y:sub(2) end
  if x == "" then
    W("R: ram\n")
    local used = {}
    for c = 65, 90 do
      local l = string.char(c)
      local v = DRV[l]
      if v then
        if ADR[l] then used[ADR[l]] = true end
        local lab = ""
        if v.getLabel then
          local ok, r = pcall(v.getLabel)
          if ok and r then lab = tostring(r) end
        end
        W((P:sub(1, 2) == l .. ":" and "*" or " ") .. l .. ": " .. tostring(ADR[l] or "?") .. " " .. lab .. "\n")
      end
    end
    -- filesystems that have no letter yet: show their address so they can be mounted
    for ad, t in component.list() do
      if t == "filesystem" and not used[ad] then
        local ok, v = pcall(component.proxy, ad)
        if ok and v then
          local lab = ""
          if v.getLabel then
            local ok2, r = pcall(v.getLabel)
            if ok2 and r then lab = tostring(r) end
          end
          W("  " .. ad .. " " .. lab .. "\n")
        end
      end
    end
    return
  end
  -- bind: mount D <target>
  if #x == 1 and y ~= "" then
    if x == "R" then W"nd\n"return end
    if y == "-" then
      DRV[x] = nil ADR[x] = nil
      if P:sub(1, 2) == x .. ":" then P = "R:" fs = ram end
      save()
      W"ok\n"
      return
    end
    local v, ad
    if y == "RAM" then v, ad = ram, "ram"
    elseif #y == 1 and DRV[y] then v, ad = DRV[y], ADR[y]
    else v, ad = findByPrefix(y) end
    if not v then W(ad == "amb" and"amb\n"or"nf\n")return end
    DRV[x] = v ADR[x] = ad or addrOf(v) or ""
    switch(x)
    save()
    W"ok\n"
    return
  end
  -- switch: mount C | mount R
  if #x == 1 then
    if switch(x) then W"ok\n"else W"nf\n"end
    return
  end
  if x == "RAM" then switch("R") W"ok\n"return end
  -- switch by address prefix
  local v, ad = findByPrefix(x)
  if not v then W(ad == "amb" and"amb\n"or"nf\n")return end
  local l
  for k, z in pairs(DRV) do
    if z == v then l = k break end
  end
  if not l then
    l = freeLetter() or "C"
    DRV[l] = v ADR[l] = ad or ""
    save()
  end
  switch(l)
  W(l .. ":\n")
end
