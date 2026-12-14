-- pkg.lua - package manager for MiniOS (disk toolkit)
-- Install: copy to /toolkits/pkg.lua. Adds: pkg.
-- Packages come from the minios-packages repository (index.lua + pkgs/*.lua)
-- and are installed into /packages, where they load automatically at boot.
--   pkg                     list available packages (* = installed)
--   pkg info <name>         details and dependencies
--   pkg install <name...>   install packages plus every missing dependency
--   pkg remove <name...>    delete installed package files
--   pkg installed           list installed packages
--   pkg update              refresh the cached index
local it=fd("internet")
local BASES={
  "https://raw.githubusercontent.com/zip132sy/minios-packages/main/",
  "https://gitee.com/zip132sy/minios-packages/raw/main/",
}
local IDX_PATH="/packages/.index"

local function listDir(path)
  local ok,t=pcall(fs.list,path)
  if ok and t then return t end
  return {}
end

local function rd(h)
  local t,k={},0
  while k<200 do
    local c=h.read(4096)
    if c==nil then break end
    if c~=""then t[#t+1]=c k=0 else k=k+1 computer.pullSignal(.1)end
  end
  h.close()
  return table.concat(t)
end

local function dl(path)
  if not it then return nil end
  for _,b in ipairs(BASES)do
    local h=it.request(b..path)
    if h then
      local good=true
      if h.response then
        local o,c=pcall(h.response)
        if o and c and c~=200 then good=false end
      end
      if good then
        local d=rd(h)
        if d~=""then return d end
      elseif h.close then h.close()end
    end
  end
end

local INDEX
local function parseIndex(txt)
  if not txt or txt==""then return nil end
  local f=load(txt,"=index")
  if not f then return nil end
  local ok,t=pcall(f)
  if ok and type(t)=="table"then return t end
end

local function index(refresh)
  if INDEX and not refresh then return INDEX end
  if not refresh then
    local cached=R(IDX_PATH)
    if cached then INDEX=parseIndex(cached) end
    if INDEX then return INDEX end
  end
  local txt=dl("index.lua")
  if not txt then return nil end
  if not fs.isDirectory("/packages")then fs.makeDirectory("/packages")end
  V(IDX_PATH,txt)
  INDEX=parseIndex(txt)
  return INDEX
end

local function installed(n)
  return R("/packages/"..n..".lua")~=nil
end

local function present(n)
  return installed(n)or R("/toolkits/"..n..".lua")~=nil
end

local function resolve(n,idx,order,mark,stack)
  if mark[n]then return true end
  if stack[n]then return false,"cyc "..n end
  stack[n]=true
  local e=idx[n]
  if not e then
    stack[n]=nil
    if present(n)then return true end
    return false,n
  end
  for _,d in ipairs(e.deps or{})do
    local ok,err=resolve(d,idx,order,mark,stack)
    if not ok then stack[n]=nil return false,err end
  end
  stack[n]=nil
  mark[n]=true
  order[#order+1]={name=n,e=e}
  return true
end

local function doInstall(args)
  if not it then W"nw\n"return end
  local idx=index()
  if not idx then W"nf\n"return end
  local order,mark,stack={},{},{}
  for _,n in ipairs(args)do
    local ok,err=resolve(n,idx,order,mark,stack)
    if not ok then W("dep "..tostring(err).."\n")return end
  end
  if not fs.isDirectory("/packages")then fs.makeDirectory("/packages")end
  for _,p in ipairs(order)do
    local n=p.name
    if installed(n)then
      W(n.." ok\n")
    else
      local d=dl(p.e.file or("pkgs/"..n..".lua"))
      if not d then W(n.." failed\n")
      elseif V("/packages/"..n..".lua",d)then
        W(n.." ok\n")
        pcall(lf,"/packages/"..n..".lua")
      else W(n.." ro\n")end
    end
  end
end

D.pkg=function(a)
  local sub,rest=(a or""):match("^%s*(%S*)%s*(.*)$")
  sub=sub or""
  if sub==""or sub=="list"then
    local idx=index()
    if not idx then
      if it then W"nf\n"else W"nw\n"end
      return
    end
    local pat=rest~=""and rest:lower()or nil
    local names={}
    for n in pairs(idx)do names[#names+1]=n end
    table.sort(names)
    local hit=false
    for _,n in ipairs(names)do
      local e=idx[n]
      local text=n.." "..tostring(e.desc or"")
      if not pat or text:lower():find(pat,1,true)then
        hit=true
        W(n.." "..tostring(e.ver or"").." "..tostring(e.desc or"")..(installed(n)and" *"or"").."\n")
      end
    end
    if not hit then W"nm\n"end
    return
  end
  if sub=="installed"then
    local hit=false
    for _,f in pairs(listDir("/packages"))do
      local n=f:match("^(.+)%.lua$")
      if n then W(n.."\n")hit=true end
    end
    if not hit then W"nm\n"end
    return
  end
  if sub=="info"then
    local n=rest:match("^%s*(%S+)")
    local idx=n and index()
    local e=idx and n and idx[n]
    if not e then W"nf\n"return end
    W(n.." "..tostring(e.ver or"").."\n")
    W(tostring(e.desc or"").."\n")
    local deps=e.deps or{}
    if #deps>0 then W("deps: "..table.concat(deps," ").."\n")end
    W(installed(n)and"installed\n"or"not installed\n")
    return
  end
  if sub=="update"then
    if index(true)then W"ok\n"
    elseif it then W"nf\n"else W"nw\n"end
    return
  end
  if sub=="install"or sub=="add"then
    local args={}
    for w in rest:gmatch("%S+")do args[#args+1]=w end
    if #args==0 then W"pkg install name...\n"return end
    doInstall(args)
    return
  end
  if sub=="remove"or sub=="rm"or sub=="uninstall"then
    local args={}
    for w in rest:gmatch("%S+")do args[#args+1]=w end
    if #args==0 then W"pkg remove name...\n"return end
    for _,n in ipairs(args)do
      if installed(n)then
        local ok,r=pcall(fs.remove,"/packages/"..n..".lua")
        if ok and r~=false then W(n.." ok\n")else W(n.." ro\n")end
      else W(n.." nf\n")end
    end
    return
  end
  W"pkg [list|installed|info|install|remove|update]\n"
end

-- load already installed packages at boot
for _,f in pairs(listDir("/packages"))do
  if f:match("%.lua$")then pcall(lf,"/packages/"..f)end
end
