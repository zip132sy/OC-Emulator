-- files.lua - file operations for MiniOS (disk toolkit)
-- Install: copy to /toolkits/files.lua. Adds: cp, mv, du, tree, stat.
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end
local function join(a,b)return (a=="/"and""or a).."/"..b end

local function copy(s,d)
  if fs.isDirectory(s)then
    fs.makeDirectory(d)
    local t=fs.list(s)
    if t then for _,k in pairs(t)do copy(join(s,k),join(d,k))end end
  else
    local x=R(s)
    if x then V(d,x)end
  end
end

D.cp=function(a)
  local s,d=a:match("^(%S+)%s+(%S+)")
  if not s then W(TR("cp a b\n", "cp 源 目标\n"))return end
  s,d=A(s),A(d)
  if not R(s)and not fs.isDirectory(s)then W"nf\n"return end
  if fs.isDirectory(d)then d=join(d,s:match("[^/]+$"))end
  copy(s,d)
end

D.mv=function(a)
  local s,d=a:match("^(%S+)%s+(%S+)")
  if not s then W(TR("mv a b\n", "mv 源 目标\n"))return end
  s,d=A(s),A(d)
  if fs.isDirectory(d)then d=join(d,s:match("[^/]+$"))end
  if fs.rename and fs.rename(s,d)then return end
  local t=R(s)
  if t and V(d,t)and fs.remove(s)then return end
  W"er\n"
end

local function dirsize(p)
  local n=0
  local t=fs.list(p)
  if t then
    for _,k in pairs(t)do
      local x=join(p,k)
      if fs.isDirectory(x)then n=n+dirsize(x)
      else local d=R(x)n=n+#(d or"")end
    end
  end
  return n
end

D.du=function(a)
  local p=A(a)
  if fs.isDirectory(p)then W(dirsize(p).." "..p.."\n")return end
  local d=R(p)
  if d==nil then W"nf\n"return end
  W(#d.." "..p.."\n")
end

local function walk(p,pre)
  local t=fs.list(p)
  if not t then return end
  table.sort(t)
  for _,k in pairs(t)do
    local x=join(p,k)
    if fs.isDirectory(x)then
      W(pre..k.."/\n")
      walk(x,pre.."  ")
    else
      local d=R(x)
      W(pre..k.." "..#(d or"").."\n")
    end
  end
end

D.tree=function(a)
  local p=A(a)
  if not fs.isDirectory(p)then W"nd\n"return end
  W(p.."\n")
  walk(p,"  ")
end

D.stat=function(a)
  local p=A(a)
  if fs.isDirectory(p)then
    local t=fs.list(p)
    W(TR("dir %s %d entries\n", "dir %s %d 项\n", p, #(t or{})))
    return
  end
  local d=R(p)
  if d==nil then W"nf\n"return end
  W(TR("file %s %d bytes\n", "file %s %d 字节\n", p, #d))
end
