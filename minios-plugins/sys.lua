-- sys.lua - standard system utilities for MiniOS (disk toolkit)
-- Install: copy to /toolkits/sys.lua. Adds: clear, df, label, touch,
-- head, tail, grep, wc, find, sort, uname, which, uptime, free, date, sleep, calc, seq.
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

D.clear=L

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
  W((v or"(none)").."\n")
end

D.touch=function(a)
  local p=A(a)
  if fs.isDirectory(p)then W"dir\n"return end
  if R(p)==nil then V(p,"")end
end

D.head=function(a)
  local f,n=a:match("^(%S+)%s*(%d*)$")
  if not f then W("head file [n]\n")return end
  local d=R(A(f))
  if d==nil then W"nf\n"return end
  n=tonumber(n)or 10
  local t=lines(d)
  for i=1,math.min(n,#t)do W(t[i].."\n")end
end

D.tail=function(a)
  local f,n=a:match("^(%S+)%s*(%d*)$")
  if not f then W("tail file [n]\n")return end
  local d=R(A(f))
  if d==nil then W"nf\n"return end
  n=tonumber(n)or 10
  local t=lines(d)
  for i=math.max(1,#t-n+1),#t do W(t[i].."\n")end
end

D.grep=function(a)
  local q,f=a:match("^(%S+)%s+(%S+)$")
  if not q then W("grep pattern file\n")return end
  local d=R(A(f))
  if d==nil then W"nf\n"return end
  local hit=false
  for _,l in ipairs(lines(d))do
    if l:find(q,1,true)then W(l.."\n")hit=true end
  end
  if not hit then W"nm\n"end
end

D.wc=function(a)
  local d=R(A(a))
  if d==nil then W("wc file\n")return end
  local t=lines(d)
  local words=0
  for _,l in ipairs(t)do
    for _ in l:gmatch"%S+"do words=words+1 end
  end
  W(#t.." "..words.." "..#d.."\n")
end

D.sort=function(a)
  local d=R(A(a))
  if d==nil then W("sort file\n")return end
  local t=lines(d)
  table.sort(t)
  for _,l in ipairs(t)do W(l.."\n")end
end

D.find=function(a)
  local p,q=a:match("^(%S*)%s*(%S*)$")
  p=p~=""and A(p)or P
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

D.free=function()
  local ok,f=pcall(computer.freeMemory)
  local ot,t=pcall(computer.totalMemory)
  if ok and ot then
    W(math.floor((t-f)/1024).."K used / "..math.floor(t/1024).."K\n")
  else W"nmi\n"end
end

D.date=function()
  local ok,d=pcall(os.date,"%Y-%m-%d %H:%M:%S")
  if ok and d then W(d.."\n")else W"nclk\n"end
end

D.sleep=function(a)computer.pullSignal(tonumber(a)or 1)end

-- calc <expr> - arithmetic expression
D.calc=function(a)
  if not a:match("^[%d%s%+%-%*/%^%.%(%)]+$")then W("calc expr\n")return end
  local f=load("return "..a)
  local ok,r=false,nil
  if f then ok,r=pcall(f)end
  if ok then W(tostring(r).."\n")else W"er\n"end
end

-- seq a [b] - count from a to b (or 1 to a)
D.seq=function(a)
  local x,y=a:match("^%s*(%-?%d+)%s*(%-?%d*)%s*$")
  if not x then W("seq a [b]\n")return end
  x=tonumber(x)
  y=tonumber(y)or x
  if y==x then x=1 end
  local step=x<=y and 1 or -1
  for i=x,y,step do W(i.."\n")end
end
