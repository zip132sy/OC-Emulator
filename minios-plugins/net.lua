-- net.lua - networking toolkit for MiniOS (disk toolkit)
-- Install: copy to /toolkits/net.lua.
-- Commands: dev, net, open, close, ports, ping, send, broadcast, recv,
--           wget, curl, post, put, b64, unb64, install, update.
local C=component
local mad=C.list("modem")()
local md=mad and C.proxy(mad)or nil
local it=fd("internet")
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end
local function cut(s, n)
  if CUTW then return CUTW(s, n) end
  return tostring(s or ""):sub(1, n)
end

-- Real OC returns the response asynchronously: read may return "" before
-- data arrives, so loop until EOF or a short idle timeout.
local function rd(h)
  local t={}
  local k=0
  while k<200 do
    local c=h.read(4096)
    if c==nil then break end
    if c~=""then t[#t+1]=c k=0 else k=k+1 computer.pullSignal(.1) end
  end
  h.close()
  return table.concat(t)
end

local function show(h,max)
  local d=rd(h)
  W(cut(d, max or 2048))
  if d:sub(-1)~="\n"then W"\n"end
end

-- Remember the current volume as the boot volume (the EEPROM data field), so the
-- next boot loads /toolkits from it instead of landing on another filesystem.
-- Returns true when the address could be stored (read-only EEPROMs refuse).
local function saveVol()
  local a=fs and fs.address
  if not a then
    for x,t in C.list()do
      if t=="filesystem"then
        local ok,p=pcall(C.proxy,x)
        if ok and p==fs then a=x break end
      end
    end
  end
  local e=a and C.list("eeprom")()
  if not e then return false end
  local ok,r=pcall(C.invoke,e,"setData",a)
  return ok and r~=false
end

D.dev=function()for a,t in C.list()do W(t.." "..a.."\n")end end

D.net=function()
  W(TR("modem %s\n","调制解调器 %s\n",mad or TR("none","无")))
  if md then
    local ok,s=pcall(md.getStrength)
    if ok then W(TR("strength %s\n","信号强度 %s\n",tostring(s)))end
  end
  W(TR("internet %s\n","网络 %s\n",it and TR("on","已连接")or TR("off","未连接")))
end

D.open=function(a)
  local p=tonumber(a)
  if md and p then md.open(p)end
end

D.close=function(a)
  local p=tonumber(a)
  if md and p then md.close(p)end
end

D.ports=function()
  if not md then W"nm\n"return end
  local ok,t=pcall(md.getOpenPorts)
  W(ok and table.concat(t," ")or"?" )
  W"\n"
end

-- ping host[:port] [-c n] - TCP connect probe (OC has no ICMP)
-- OpenComputers connects asynchronously: finishConnect returns false while the
-- socket is still connecting, true once established, and errors on failure.
local function waitConnect(s)
  if not s.finishConnect then return true end
  for _=1,100 do
    local ok,r,e=pcall(function()return s.finishConnect()end)
    if not ok then return false,(tostring(r):gsub("^.-:%d+: ","",1))end
    if r==true then return true end
    if r==nil and e then return false,tostring(e)end
    computer.pullSignal(.05)
  end
  return false,"timeout"
end

D.ping=function(a)
  if not it then W"nw\n"return end
  if not it.connect then W(TR("tcp unavailable\n","TCP 不可用\n"))return end
  local t={}
  for x in (a or ""):gmatch("%S+")do t[#t+1]=x end
  local n=3
  local rest={}
  local i=1
  while i<=#t do
    if t[i]=="-c"and t[i+1]then n=tonumber(t[i+1])or n i=i+2
    else rest[#rest+1]=t[i] i=i+1 end
  end
  if n<1 then n=1 end
  if n>20 then n=20 end
  local spec=rest[1]
  if not spec then W(TR("ping host[:port] [-c n]\n","ping 主机[:端口] [-c 次数]\n"))return end
  local host,port=spec:match("^([^:]+):(%d+)$")
  if not host then host=spec port=80 end
  port=tonumber(port)or 80
  local upd=computer.uptime
  local okn=0
  for i=1,n do
    local t0=upd and upd()or 0
    local s,e=it.connect(host,port)
    local good=false
    if s then
      good,e=waitConnect(s)
      if s.close then pcall(s.close)end
    else
      e=e or "connect failed"
    end
    local ms=math.floor(((upd and upd()or 0)-t0)*1000)
    if good then okn=okn+1 W(i.." ok "..ms.."ms\n")
    else W(i.." fail "..tostring(e or"err").."\n")end
  end
  W(okn.."/"..n.." ok\n")
end

D.send=function(a)
  local d,p,m=a:match("(%S+)%s+(%d+)%s*(.*)")
  if md and d then
    if d=="*"then md.broadcast(tonumber(p),m)else md.send(d,tonumber(p),m)end
  end
end

D.broadcast=function(a)
  local p,m=a:match("(%d+)%s*(.*)")
  if md and p then md.broadcast(tonumber(p),m)end
end

D.recv=function(a)
  local p,t,n=a:match("^(%d+)%s*(%d*)%s*(%d*)$")
  if not(md and p)then return end
  p=tonumber(p)
  local to=tonumber(t)or 10
  n=tonumber(n)or 1
  md.open(p)
  for i=1,n do
    local e,s,l,m
    while true do
      local x,_,sa,po,_,ms=computer.pullSignal(to)
      if not x then break end
      if x=="modem_message"then e=true s=sa l=po m=ms break end
    end
    if not e then
      if i==1 then W"to\n"end
      break
    end
    W(s..":"..l.." "..tostring(m).."\n")
  end
  md.close(p)
end

D.wget=function(a)
  a=a:match("^%s*(.-)%s*$")
  for _=1,2 do
    if a:sub(1,3)=="-f "then a=a:sub(4)end
  end
  local u,f=a:match("^(%S+)%s*(%S*)$")
  if not u then W(TR("wget [-f] url [file]\n","wget [-f] 网址 [文件]\n"))return end
  if not it then W"nw\n"return end
  local h,e=it.request(u)
  if not h then W("er "..tostring(e).."\n")return end
  local d=rd(h)
  if f~=""then
    local ok,why=writeSafe(A(f),d)
    if ok then W("ok "..#d.."B\n")
    elseif why=="space"then W"full\n"
    else W"er\n"end
  else W(cut(d, 2048))end
end

D.curl=function(a)
  if not it then W"nw\n"return end
  local h,e=it.request(a)
  if not h then W("er "..tostring(e).."\n")return end
  show(h)
end

D.post=function(a)
  if not it then W"nw\n"return end
  local u,d=a:match("^(%S+)%s*(.*)$")
  local h,e=it.request(u,d)
  if not h then W("er "..tostring(e).."\n")return end
  show(h)
end

D.put=function(a)
  if not it then W"nw\n"return end
  local u,f=a:match("^(%S+)%s+(%S+)$")
  if not u then W(TR("put url file\n","put 网址 文件\n"))return end
  local d=R(A(f))
  if d==nil then W"nf\n"return end
  local h,e=it.request(u,d)
  if not h then W("er "..tostring(e).."\n")return end
  show(h)
end

D.b64=function(a)
  if it and it.encodeBase64 then W(it.encodeBase64(a).."\n")else W"ns\n"end
end

D.unb64=function(a)
  if it and it.decodeBase64 then W(it.decodeBase64(a).."\n")else W"ns\n"end
end

-- Free bytes on the current filesystem, using the OpenComputers filesystem API
-- (spaceTotal/spaceUsed). Returns nil when the volume does not report capacity.
local function freeBytes()
  local okT,total=pcall(function() return fs.spaceTotal() end)
  local okU,used=pcall(function() return fs.spaceUsed() end)
  if okT and okU and type(total)=="number"and type(used)=="number"then
    return total-used
  end
end

-- Write a file and read it back to verify it really landed on the volume.
-- On real OpenComputers a write on a full/read-only volume can truncate the
-- file first and then fail, so callers must keep a backup of the old content.
local function writeRaw(path,data)
  local ok=pcall(function()
    local f=fs.open(path,"w")
    if not f then error("open") end
    local wok,wr=pcall(function() return fs.write(f,data) end)
    pcall(function() fs.close(f) end)
    if not wok or wr==false then error("write") end
  end)
  if not ok then return false end
  return R(path)==data
end

-- Space-aware, rollback-safe file write for toolkits (especially floppies with
-- 512 KB and per-file overhead). Never leaves an existing file truncated on
-- failure: the previous content is restored when possible.
local function writeSafe(path,data)
  local old=R(path)
  local need=#data-(old and #old or 0)+(old and 0 or 512)
  local free=freeBytes()
  if free and free<need then return false,"space" end
  if writeRaw(path,data)then return true end
  if old then writeRaw(path,old)
  else pcall(function() fs.remove(path) end)end
  return false,"fail"
end

-- Download every toolkit into /toolkits and load them afterwards.
-- Writes important toolkits first (pkg, sh, ...) so a nearly full floppy still
-- ends up with a working package manager; loading keeps the original order.
-- install            -> https://m.zip132sy.asia/ (MiniOS repo raw fallback)
-- install <base-url> -> custom mirror directory (must end with /)
D.installall=nil
function installall(a)
  if not it then W"nw\n"return end
  local M="https://m.zip132sy.asia/"
  local B={a~=""and a or M}
  if a==""then
    B[2]="https://raw.githubusercontent.com/zip132sy/MiniOS/main/minios-plugins/"
    B[3]="https://gitee.com/zip132sy/MiniOS/raw/main/minios-plugins/"
  end
  if not fs.isDirectory("/toolkits")then fs.makeDirectory("/toolkits")end
  local order={"pkg","sh","lang","net","mount","files","sys","nano","text","repl"}
  local loadOrder={"lang","net","repl","files","sys","nano","mount","text","sh","pkg"}
  local written,saved={},0
  for _,n in ipairs(order)do
    local d
    for _,b in ipairs(B)do
      local u=(b:sub(-1)=="/"and b or b.."/")..n..".lua"
      local h=it.request(u)
      if h then
        local x=rd(h)
        if x~=""then d=x break end
      end
    end
    if d and d~=""then
      local ok,why=writeSafe("/toolkits/"..n..".lua",d)
      if ok then
        W(n.." ok\n")
        written[n]=true
        saved=saved+1
      elseif why=="space"then W(n.." full\n")
      else W(n.." failed\n")end
    else W(n.." failed\n")end
  end
  for _,n in ipairs(loadOrder)do
    if written[n]then pcall(lf,"/toolkits/"..n..".lua")end
  end
  if saved>0 then W(saveVol()and"vol ok\n"or"vol ro\n")end
end

D.install=function(a)installall(a)end

-- update [base-url] - one-key update: fetch the MiniOS core, flash the EEPROM,
-- refresh every toolkit and reboot so the new core takes effect.
D.update=function(a)
  if not it then W"nw\n"return end
  local base=a~=""and(a:sub(-1)=="/"and a or a.."/")or"https://m.zip132sy.asia/"
  local U={base.."minios.efi","https://raw.githubusercontent.com/zip132sy/MiniOS/main/minios.efi","https://gitee.com/zip132sy/MiniOS/raw/main/minios.efi"}
  local core
  for _,u in ipairs(U)do
    local h=it.request(u)
    if h then
      local x=rd(h)
      if x~=""and x:sub(1,8)=="--MiniOS"then core=x break end
    end
  end
  if not core then W"up nf\n"return end
  if #core>4096 then W"up big\n"return end
  local ea=C.list("eeprom")()
  local ee=ea and C.proxy(ea)
  if not(ee and ee.set)then W"ne\n"return end
  local ok,r,m=pcall(ee.set,core)
  if not ok or r==false then W("fl er "..tostring(ok and m or r).."\n")return end
  V("/minios.lua",core)
  W"core ok\n"
  installall(a)
  W"reboot\n"
  computer.shutdown(1)
end

