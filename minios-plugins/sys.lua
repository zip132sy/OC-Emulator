-- sys.lua - standard system utilities for MiniOS (disk toolkit)
-- Install: copy to /toolkits/sys.lua. Adds: clear, df, label, touch,
-- head, tail, grep, wc, find, sort, uname, which, uptime, free, date, sleep, calc, seq,
-- more, basename, dirname, flash.
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end
local function lines(d)
  local t={}
  if d==""then return t end
  local p=1
  while true do
    local i=d:find("\n",p,true)
    if not i then t[#t+1]=d:sub(p)break end
    t[#t+1]=d:sub(p,i-1)p=i+1
    if p>#d then break end
  end
  return t
end

D.clear=function()L()end

D.df=function()
  if fs.spaceUsed and fs.spaceTotal then
    local u,t=fs.spaceUsed(),fs.spaceTotal()
    local pct=t>0 and math.floor(u*100/t)or 0
    W(math.floor(u/1024).."/"..math.floor(t/1024).."K "..pct.."%\n")
  else W"nsi\n"end
end

D.label=function(a)
  if a~=""and fs.setLabel then fs.setLabel(a)end
  local v=fs.getLabel and fs.getLabel()
  W((v or TR("(none)","(无)")).."\n")
end

D.touch=function(a)
  local p=A(a)
  if fs.isDirectory(p)then W"dir\n"return end
  if R(p)==nil then V(p,"")end
end

-- text for a file argument; "-" or a missing argument reads the pipe input
local function inp(f)
  if SIN and (f == nil or f == "-") then return SIN end
  return f and R(A(f)) or nil
end

D.head=function(a)
  local d,n
  if SIN and a:match("^%s*%d*%s*$")then
    d=SIN n=tonumber(a:match("%d+"))or 10
  else
    local f,k=a:match("^(%S+)%s*(%d*)$")
    if not f then W(TR("head file [n]\n","head 文件 [行数]\n"))return end
    d=R(A(f)) n=tonumber(k)or 10
    if d==nil then W"nf\n"return end
  end
  local t=lines(d)
  for i=1,math.min(n,#t)do W(t[i].."\n")end
end

D.tail=function(a)
  local d,n
  if SIN and a:match("^%s*%d*%s*$")then
    d=SIN n=tonumber(a:match("%d+"))or 10
  else
    local f,k=a:match("^(%S+)%s*(%d*)$")
    if not f then W(TR("tail file [n]\n","tail 文件 [行数]\n"))return end
    d=R(A(f)) n=tonumber(k)or 10
    if d==nil then W"nf\n"return end
  end
  local t=lines(d)
  for i=math.max(1,#t-n+1),#t do W(t[i].."\n")end
end

-- grep [-niv] pattern [file]
D.grep=function(a)
  local t,fl={},""
  for w in a:gmatch("%S+")do t[#t+1]=w end
  if t[1]and t[1]:sub(1,1)=="-"then fl=t[1] table.remove(t,1)end
  local q,f=t[1],t[2]
  if not q or(not f and not SIN)then W(TR("grep [-niv] pat file\n","grep [-niv] 模式 文件\n"))return end
  local d=inp(f)
  if d==nil then W"nf\n"return end
  local ig,inv,num=fl:find("i"),fl:find("v"),fl:find("n")
  local needle=ig and q:lower()or q
  local hit=false
  for i,l in ipairs(lines(d))do
    local hay=ig and l:lower()or l
    local m=hay:find(needle,1,true)~=nil
    if inv then m=not m end
    if m then
      hit=true
      W((num and(i..":")or"")..l.."\n")
    end
  end
  if not hit then W"nm\n"end
end

D.wc=function(a)
  local f=a:match("^%s*(%S*)%s*$")
  if f==""then f=nil end
  local d=inp(f)
  if d==nil then W(TR("wc file\n","wc 文件\n"))return end
  local t=lines(d)
  local words=0
  for _,l in ipairs(t)do
    for _ in l:gmatch"%S+"do words=words+1 end
  end
  W(#t.." "..words.." "..#d.."\n")
end

-- sort [-rn] file
D.sort=function(a)
  local t,fl={},""
  for w in a:gmatch("%S+")do t[#t+1]=w end
  if t[1]and t[1]:sub(1,1)=="-"then fl=t[1] table.remove(t,1)end
  local d=inp(t[1])
  if d==nil then W(TR("sort [-rn] file\n","sort [-rn] 文件\n"))return end
  local ls=lines(d)
  if fl:find("n")then
    table.sort(ls,function(x,y)
      local nx,ny=tonumber(x)or 0,tonumber(y)or 0
      if nx==ny then return x<y end
      return nx<ny
    end)
  else
    table.sort(ls)
  end
  if fl:find("r")then
    local i,j=1,#ls
    while i<j do ls[i],ls[j]=ls[j],ls[i] i=i+1 j=j-1 end
  end
  for _,l in ipairs(ls)do W(l.."\n")end
end

D.find=function(a)
  local p,q=a:match("^(%S*)%s*(%S*)$")
  p=A(p)
  local function walk(d)
    local ok,t=pcall(fs.list,d)
    if not ok or not t then return end
    for _,k in pairs(t)do
      local x=(d=="/"and""or d).."/"..k
      if q==""or x:find(q,1,true)then W(x.."\n")end
      if fs.isDirectory(x)then walk(x)end
    end
  end
  walk(p)
end

D.uname=function()W("MiniOS\n")end

D.which=function(a)
  if a~=""and D[a]then W(a.."\n")else W"ntf\n"end
end

D.uptime=function()
  local s=math.floor(computer.uptime())
  W(math.floor(s/3600)..":"..string.format("%02d:%02d",math.floor(s/60)%60,s%60).."\n")
end

-- Estimate the Lua memory reachable from the global table. Used when the
-- runtime hides collectgarbage and freeMemory() is the OC LuaJ stub.
local function mem_estimate()
  local seen, total = {}, 0
  local function add(v)
    local t=type(v)
    if t=="string" then
      if not seen[v] then seen[v]=true total=total+#v+40 end
    elseif t=="table" then
      if not seen[v] then
        seen[v]=true
        total=total+40
        for k,x in pairs(v)do
          total=total+24
          add(k)add(x)
        end
      end
    elseif t=="function" then
      if not seen[v] then
        seen[v]=true
        total=total+120
        if debug and debug.getupvalue then
          for i=1,80 do
            local ok,n,x=pcall(debug.getupvalue,v,i)
            if not ok or not n then break end
            if n~="_ENV" then add(x)end
          end
        end
      end
    elseif t=="userdata" then
      total=total+48
    elseif t=="number" then
      total=total+8
    elseif t=="thread" then
      total=total+256
    end
  end
  local root=_G
  if type(root)~="table" then root={D=D} end
  add(root)
  return total
end

D.free=function()
  local ot,t=pcall(computer.totalMemory)
  if not ot or type(t)~="number" then W"nmi\n"return end
  local ok,f=pcall(computer.freeMemory)
  local arch
  if computer.getArchitecture then
    local oa,a=pcall(computer.getArchitecture)
    if oa and type(a)=="string" then arch=a end
  end
  -- Real OC's LuaJ architecture returns totalMemory/2 for freeMemory (a stub)
  -- and its sandbox hides collectgarbage, so that figure is not usable.
  local stub
  if arch=="LuaJ" then stub=true
  elseif arch then stub=false
  else stub=ok and type(f)=="number" and f>0 and f*2==t end
  local used
  if ok and type(f)=="number" and f>=0 and not stub then
    used=t-f
  end
  if not used and arch~="LuaJ" then
    local okg,g=pcall(function()return collectgarbage("count")end)
    if okg and type(g)=="number" and g>0 then
      local v=math.floor(g*1024)
      if v<=t then used=v end
    end
  end
  if not used then used=mem_estimate()end
  if used<0 then used=0 end
  if t>0 and used>t then used=t end
  W(math.floor(used/1024).."K"..TR(" used / "," 已用 / ")..math.floor(t/1024).."K\n")
end

D.date=function()
  local ok,d=pcall(os.date,"%Y-%m-%d %H:%M:%S")
  if ok and d then W(d.."\n")else W"nclk\n"end
end

D.sleep=function(a)computer.pullSignal(tonumber(a)or 1)end

-- calc <expr> - arithmetic expression
D.calc=function(a)
  if not a:match("^[%d%s%+%-%*/%^%.%(%)]+$")then W(TR("calc expr\n","calc 表达式\n"))return end
  local f=load("return "..a)
  local ok,r=false,nil
  if f then ok,r=pcall(f)end
  if ok then W(tostring(r).."\n")else W"er\n"end
end

-- seq a [b] - count from a to b (or 1 to a)
D.seq=function(a)
  local x,y=a:match("^%s*(%-?%d+)%s*(%-?%d*)%s*$")
  if not x then W(TR("seq a [b]\n","seq 起 [止]\n"))return end
  x=tonumber(x)
  y=tonumber(y)or x
  if y==x then x=1 end
  local step=x<=y and 1 or -1
  for i=x,y,step do W(i.."\n")end
end

-- more file - page through a file (space/enter next, q quit)
D.more=function(a)
  local d=R(A(a))
  if d==nil then W"nf\n"return end
  local t=lines(d)
  local ok,_,h=pcall(function()
    local g=fd("gpu")
    return g.getResolution()
  end)
  local rows=ok and tonumber(h)and math.max(5,h-2)or 22
  local i=1
  while i<=#t do
    for j=i,math.min(#t,i+rows-1)do W(t[j].."\n")end
    i=i+rows
    if i<=#t then
      W(TR("-- more --","-- 更多 --"))
      while true do
        local ev,_,c,k=computer.pullSignal()
        if ev=="key_down"then
          if k==28 or c==32 or c==13 then break end
          if c==113 or c==3 then W"\n"return end
        end
      end
      W"\n"
    end
  end
end

-- basename path
D.basename=function(a)
  local b=a:match("^(.-)/*$")
  if not b or b==""then W"/\n"return end
  b=b:match("([^/]+)$")
  W((b or"/").."\n")
end

-- dirname path
D.dirname=function(a)
  local p=a:gsub("/+$","")
  if p==""then W"/\n"return end
  local d=p:match("^(.*)/[^/]+$")
  if d==nil then W".\n"
  elseif d==""then W"/\n"
  else W(d.."\n")end
end

-- flash [-q] [file] [label] - show EEPROM info, or write a file and set label
D.flash=function(a)
  local ea=component.list("eeprom")()
  local e=ea and component.proxy(ea)
  if not e then W"ne\n"return end
  local args={}
  for w in (a or""):gmatch("%S+")do
    if w~="-q"and w~="-f"then args[#args+1]=w end
  end
  local f=args[1]
  if not f then
    local code=""
    if e.get then
      local ok,x=pcall(e.get)
      if ok and x then code=x end
    end
    local lab="eeprom"
    if e.getLabel then
      local ok,x=pcall(e.getLabel)
      if ok and x then lab=tostring(x) end
    end
    W(lab.." "..#code.."B\n")
    return
  end
  local d=R(A(f))
  if d==nil then W"nf\n"return end
  if d==""then W"em\n"return end
  if #d>4096 then W"big\n"return end
  if not e.set then W"ns\n"return end
  local ok,r,m=pcall(e.set,d)
  if not(ok and r~=false)then W("er "..tostring(ok and m or r).."\n")return end
  local label=#args>1 and table.concat(args," ",2)or nil
  if label and label~=""then
    if not e.setLabel then W"nl\n"return end
    local lo,lr,le=pcall(e.setLabel,label)
    if lo and lr~=false and lr~=nil then
      W("ok "..tostring(lr).."\n")
    else
      W("le "..tostring(lo and le or lr).."\n")
    end
    return
  end
  W"ok\n"
end
