-- text.lua - text utilities for MiniOS (disk toolkit)
-- Install: copy to /toolkits/text.lua. Adds: sed, cut, uniq, diff, hex.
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

-- text for a file argument; "-" or a missing argument reads the pipe input
local function inp(f)
  if SIN and (f == nil or f == "-") then return SIN end
  return f and R(A(f)) or nil
end

-- sed s/old/new/ [file]    print result (file optional when piping)
-- sed -i s/old/new/ file   edit the file in place
D.sed=function(a)
  local edit=false
  if a:sub(1,3)=="-i "then edit=true a=a:sub(4)end
  local pat,rep,f=a:match("^s/(.-)/(.-)/%s*(%S*)$")
  if not pat or pat==""or(edit and(f==nil or f==""))then W(TR("sed [-i] s/a/b/ [file]\n", "sed [-i] s/旧/新/ [文件]\n"))return end
  local g=f
  if g==""then g=nil end
  local d=inp(g)
  if d==nil then W"nf\n"return end
  local out={}
  for _,l in ipairs(lines(d))do
    local r,p={},1
    while true do
      local i=l:find(pat,p,true)
      if not i then r[#r+1]=l:sub(p)break end
      r[#r+1]=l:sub(p,i-1)r[#r+1]=rep p=i+#pat
    end
    out[#out+1]=table.concat(r)
  end
  local res=table.concat(out,"\n")
  if d:sub(-1)=="\n"then res=res.."\n"end
  if edit then
    if V(A(f),res)then W"ok\n"end
  else W(res)end
end

-- cut [-d c] N [file] - print the N-th field of every line (whitespace or c)
D.cut=function(a)
  local t={}
  for x in a:gmatch("%S+")do t[#t+1]=x end
  local dl
  if t[1]=="-d"then dl=t[2] table.remove(t,1) table.remove(t,1)
  elseif t[1]and t[1]:sub(1,2)=="-d"then dl=t[1]:sub(3) table.remove(t,1)end
  local n,f=t[1],t[2]
  local d=n and inp(f)
  if not d then W(TR("cut [-d c] N file\n", "cut [-d c] 列号 文件\n"))return end
  n=tonumber(n)
  for _,l in ipairs(lines(d))do
    if dl then
      local i,p=0,1
      while true do
        local j=l:find(dl,p,true)
        local seg=j and l:sub(p,j-1)or l:sub(p)
        i=i+1
        if i==n then W(seg.."\n")break end
        if not j then break end
        p=j+#dl
      end
    else
      local i=0
      for w in l:gmatch("%S+")do
        i=i+1
        if i==n then W(w.."\n")break end
      end
    end
  end
end

-- uniq [-c] [file] - drop consecutive duplicate lines
D.uniq=function(a)
  local t={}
  for x in a:gmatch("%S+")do t[#t+1]=x end
  local cnt=false
  if t[1]=="-c"then cnt=true table.remove(t,1)end
  local d=inp(t[1])
  if d==nil then W(TR("uniq [-c] file\n", "uniq [-c] 文件\n"))return end
  local last,n
  for _,l in ipairs(lines(d))do
    if l==last then n=n+1
    else
      if last~=nil then W((cnt and n.." "or"")..last.."\n")end
      last=l n=1
    end
  end
  if last~=nil then W((cnt and n.." "or"")..last.."\n")end
end

-- diff a b - line by line comparison
D.diff=function(a)
  local x,y=a:match("^(%S+)%s+(%S+)$")
  if not x then W(TR("diff a b\n", "diff 文件1 文件2\n"))return end
  local p,q=R(A(x)),R(A(y))
  if p==nil or q==nil then W"nf\n"return end
  local t,u=lines(p),lines(q)
  local same=true
  for i=1,math.max(#t,#u)do
    if t[i]~=u[i]then
      same=false
      W(i.." -"..(t[i]or"").."\n"..i.." +"..(u[i]or"").."\n")
    end
  end
  if same then W(TR("same\n", "相同\n"))end
end

-- hex file [bytes] - hex dump with offset and ascii column
D.hex=function(a)
  local f,n=a:match("^(%S+)%s*(%d*)$")
  local d=f and R(A(f))
  if d==nil then W(TR("hex file [n]\n", "hex 文件 [字节数]\n"))return end
  n=math.min(tonumber(n)or 256,#d)
  for i=1,n,16 do
    local c=d:sub(i,math.min(n,i+15))
    local b={}
    for j=1,#c do b[#b+1]=string.format("%02x",c:byte(j))end
    W(string.format("%04x ",i-1)..table.concat(b," ").."  "..c:gsub("[^%g]",".").."\n")
  end
end
