-- pkg.lua - package manager for MiniOS (disk toolkit)
-- Install: copy to /toolkits/pkg.lua. Adds: pkg.
-- Packages come from the minios-packages repository (index.lua + pkgs/*.lua)
-- and are installed into /packages, where they load automatically at boot.
--   pkg                     list available packages (* installed, ^ update)
--   pkg search <word...>    search package names and descriptions
--   pkg info <name>         details, dependencies and installed version
--   pkg install <name...>   install packages plus missing dependencies
--   pkg remove <name...>    delete installed package files
--   pkg installed           list installed packages with versions
--   pkg outdated            list installed packages with newer versions
--   pkg upgrade [name...]   update outdated packages (all when no name given)
--   pkg update              refresh index and install all available updates
local it=fd("internet")
local BASES={
  "https://raw.githubusercontent.com/zip132sy/minios-packages/main/",
  "https://gitee.com/zip132sy/minios-packages/raw/main/",
}
local IDX_PATH="/packages/.index"
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end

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

local function stamp()
  local t=type(os)=="table"and os.time and os.time()
  return tostring(t or math.floor(computer.uptime()*1000))
end

local function dl(path,ver)
  if not it then return nil end
  local q=(ver and("?v="..tostring(ver)))or""
  local hdrs={["Cache-Control"]="no-cache",["Pragma"]="no-cache"}
  for _,b in ipairs(BASES)do
    local h=it.request(b..path..q,nil,hdrs)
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
  local txt=dl("index.lua","i"..stamp())
  if not txt then return nil end
  if not fs.isDirectory("/packages")then fs.makeDirectory("/packages")end
  V(IDX_PATH,txt)
  INDEX=parseIndex(txt)
  return INDEX
end

-- Compare dotted versions: returns true when a is older than b.
local function verCmp(a,b)
  a,b=tostring(a or"0"),tostring(b or"0")
  if a==b then return false end
  local function parts(s)
    local t={}
    for x in s:gmatch("%d+")do t[#t+1]=tonumber(x)end
    return t
  end
  local pa,pb=parts(a),parts(b)
  for i=1,math.max(#pa,#pb)do
    local x,y=pa[i]or 0,pb[i]or 0
    if x~=y then return x<y end
  end
  return a<b
end

local function editDist(a,b)
  a,b=a:lower(),b:lower()
  local n,m=#a,#b
  if n==0 then return m end
  if m==0 then return n end
  local prev={}
  for j=0,m do prev[j]=j end
  for i=1,n do
    local cur={[0]=i}
    local ai=a:byte(i)
    for j=1,m do
      local cost=ai==b:byte(j)and 0 or 1
      local d=prev[j]+1
      local ins=cur[j-1]+1
      local sub=prev[j-1]+cost
      if ins<d then d=ins end
      if sub<d then d=sub end
      cur[j]=d
    end
    prev=cur
  end
  return prev[m]
end

local function suggest(name,idx)
  local low=tostring(name):lower()
  local best,bd=nil,99
  for n in pairs(idx)do
    local d=editDist(low,n)
    if d<bd or (d==bd and (not best or n<best))then
      bd=d best=n
    end
  end
  if best and (bd<=2 or (#low>=3 and best:lower():find(low,1,true)))then
    return best
  end
end

local function searchList(idx,terms)
  local res={}
  for n,e in pairs(idx)do
    local dzh=(LANG=="zh" and e.desc_zh)and(" "..tostring(e.desc_zh))or""
    local hay=(n.." "..tostring(e.desc or"")..dzh):lower()
    local ok=true
    for _,q in ipairs(terms)do
      if not hay:find(q,1,true)then ok=false break end
    end
    if ok then
      local nl=n:lower()
      local score=3
      for _,q in ipairs(terms)do
        if nl==q then score=0
        elseif nl:sub(1,#q)==q then score=math.min(score,1)
        elseif nl:find(q,1,true)then score=math.min(score,2)end
      end
      res[#res+1]={n=n,score=score}
    end
  end
  table.sort(res,function(a,b)
    if a.score~=b.score then return a.score<b.score end
    return a.n<b.n
  end)
  return res
end

local function installed(n)
  return R("/packages/"..n..".lua")~=nil
end

local function present(n)
  return installed(n)or R("/toolkits/"..n..".lua")~=nil
end

-- Installed version comes from the .ver sidecar, with the package header
-- comment as fallback so older installs are still recognised.
local function installedVer(n)
  local v=R("/packages/"..n..".ver")
  if v then
    v=v:gsub("%s+","")
    if v~=""then return v end
  end
  local d=R("/packages/"..n..".lua")
  if d then
    local h=d:match("^%-%-%s*[^%s]+%s+(%S+)")
    if h and h:match("^%d")then return h end
  end
end

-- Returns true, installedVer, repoVer when a newer version is available.
local function outdated(n,e)
  if not installed(n)then return false end
  local new=e and e.ver and tostring(e.ver)or""
  if new==""then return false end
  local cur=installedVer(n)
  if not cur then return true,"?",new end
  if verCmp(cur,new)then return true,cur,new end
  return false
end

local function showPkg(n,e)
  local mark=""
  if installed(n)then
    mark=outdated(n,e)and" *^"or" *"
  end
  local desc=(LANG=="zh" and e.desc_zh)or e.desc or""
  W(n.." "..tostring(e.ver or"").." "..tostring(desc)..mark.."\n")
end

local function writeVer(n,e)
  V("/packages/"..n..".ver",tostring(e.ver or"0"))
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

-- Resolve targets into dependency order (dependencies first) so updates never
-- load a package before the newer dependency it needs.
local function depOrder(names,idx)
  local order,mark,stack={},{},{}
  for _,n in ipairs(names)do resolve(n,idx,order,mark,stack) end
  return order
end

local function loadFile(path)
  local src=R(path)
  if not src then return false end
  local f=load(src,path)
  if not f then return false end
  local ok=pcall(f)
  return ok
end

local function installOne(n,e)
  local d=dl(e.file or("pkgs/"..n..".lua"),tostring(e.ver or"").."-"..stamp())
  if not d then W(n.." failed\n")return false end
  local path="/packages/"..n..".lua"
  local old=R(path)
  if not V(path,d) then W(n.." ro\n")return false end
  if not loadFile(path) then
    if old then V(path,old)loadFile(path)
    else pcall(fs.remove,path)end
    W(n.." bad\n")
    return false
  end
  writeVer(n,e)
  W(n.." ok\n")
  return true
end

local function ask(q)
  W(q)
  local s=I()or""
  local a=s:match("^%s*(%a)")
  return a and a:lower()=="y"
end

local function checkUpdates(idx)
  local out={}
  for _,f in pairs(listDir("/packages"))do
    local n=f:match("^(.+)%.lua$")
    local e=n and idx[n]
    if e then
      local o,cur,new=outdated(n,e)
      if o then out[#out+1]={name=n,cur=cur,new=new} end
    end
  end
  table.sort(out,function(a,b)return a.name<b.name end)
  return out
end

local function printUpdates(us)
  for _,u in ipairs(us)do
    W(u.name.." "..tostring(u.cur).." -> "..tostring(u.new).."\n")
  end
end

local function doInstall(args)
  if not it then W"nw\n"return end
  local idx=index()
  if not idx then W"nf\n"return end
  local order,mark,stack={},{},{}
  for _,n in ipairs(args)do
    local ok,err=resolve(n,idx,order,mark,stack)
    if not ok then
      local s=suggest(tostring(err),idx)
      W("dep "..tostring(err)..(s and TR(" (%s?)"," (是不是 %s?)",s)or"").."\n")
      return
    end
  end
  local req={}
  for _,n in ipairs(args)do req[n]=true end
  if not fs.isDirectory("/packages")then fs.makeDirectory("/packages")end
  for _,p in ipairs(order)do
    local n=p.name
    if installed(n)then
      local o,cur,new=outdated(n,p.e)
      if o then
        if req[n] then
          W(n.." "..tostring(cur).." -> "..tostring(new).."\n")
          installOne(n,p.e)
        elseif ask(TR("update %s %s -> %s? (y/n) ","更新 %s %s -> %s? (y/n) ",n,tostring(cur),tostring(new)))then
          W(n.." "..tostring(cur).." -> "..tostring(new).."\n")
          installOne(n,p.e)
        else
          W(n.." skip\n")
        end
      else
        W(n.." ok\n")
      end
    else
      installOne(n,p.e)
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
      local desc=(LANG=="zh" and e.desc_zh)or e.desc or""
      local text=n.." "..tostring(desc)
      if not pat or text:lower():find(pat,1,true)then
        hit=true
        showPkg(n,e)
      end
    end
    if not hit then W"nm\n"end
    return
  end
  if sub=="search"or sub=="find"then
    local idx=index()
    if not idx then
      if it then W"nf\n"else W"nw\n"end
      return
    end
    local terms={}
    for w in rest:gmatch("%S+")do terms[#terms+1]=w:lower() end
    if #terms==0 then W(TR("pkg search word...\n","pkg search 关键词...\n"))return end
    local res=searchList(idx,terms)
    if #res==0 then W"nm\n"return end
    for _,r in ipairs(res)do showPkg(r.n,idx[r.n])end
    return
  end
  if sub=="installed"then
    local hit=false
    for _,f in pairs(listDir("/packages"))do
      local n=f:match("^(.+)%.lua$")
      if n then
        local v=installedVer(n)
        W(n..(v and(" "..v)or"").."\n")
        hit=true
      end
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
    W(tostring((LANG=="zh" and e.desc_zh)or e.desc or"").."\n")
    local deps=e.deps or{}
    if #deps>0 then W(TR("deps: %s\n","依赖: %s\n",table.concat(deps," ")))end
    if installed(n)then
      local o,cur,new=outdated(n,e)
      if o then W(TR("installed %s (update %s)\n","已安装 %s (可更新 %s)\n",tostring(cur),tostring(new)))
      else W(TR("installed %s\n","已安装 %s\n",tostring(cur or e.ver or"?")))end
    else W(TR("not installed\n","未安装\n"))end
    return
  end
  if sub=="outdated"or sub=="check"then
    local idx=index()
    if not idx then
      if it then W"nf\n"else W"nw\n"end
      return
    end
    local us=checkUpdates(idx)
    if #us==0 then W(TR("up to date\n","已是最新\n"))else printUpdates(us)end
    return
  end
  if sub=="update"then
    if not it then W"nw\n"return end
    local idx=index(true)
    if not idx then W"nf\n"return end
    W"ok\n"
    local us=checkUpdates(idx)
    if #us==0 then W(TR("up to date\n","已是最新\n"))return end
    printUpdates(us)
    local names={}
    for _,u in ipairs(us)do names[#names+1]=u.name end
    for _,p in ipairs(depOrder(names,idx))do
      if outdated(p.name,p.e)then installOne(p.name,p.e)end
    end
    return
  end
  if sub=="upgrade"or sub=="up"then
    if not it then W"nw\n"return end
    local idx=index()
    if not idx then W"nf\n"return end
    local args={}
    for w in rest:gmatch("%S+")do args[#args+1]=w end
    local targets={}
    if #args==0 then
      targets=checkUpdates(idx)
      if #targets==0 then W(TR("up to date\n","已是最新\n"))return end
      for _,t in ipairs(targets)do t.e=idx[t.name] end
      printUpdates(targets)
    else
      for _,n in ipairs(args)do
        local e=idx[n]
        if not installed(n)or not e then
          W(n.." nf\n")
        else
          local o,cur,new=outdated(n,e)
          if o then
            W(n.." "..tostring(cur).." -> "..tostring(new).."\n")
            targets[#targets+1]={name=n,e=e}
          else
            W(n.." ok\n")
          end
        end
      end
    end
    local names={}
    for _,t in ipairs(targets)do names[#names+1]=t.name end
    for _,p in ipairs(depOrder(names,idx))do
      if outdated(p.name,p.e)then installOne(p.name,p.e)end
    end
    return
  end
  if sub=="install"or sub=="add"then
    local args={}
    for w in rest:gmatch("%S+")do args[#args+1]=w end
    if #args==0 then W(TR("pkg install name...\n","pkg install 包名...\n"))return end
    doInstall(args)
    return
  end
  if sub=="remove"or sub=="rm"or sub=="uninstall"then
    local args={}
    for w in rest:gmatch("%S+")do args[#args+1]=w end
    if #args==0 then W(TR("pkg remove name...\n","pkg remove 包名...\n"))return end
    for _,n in ipairs(args)do
      if installed(n)then
        local ok,r=pcall(fs.remove,"/packages/"..n..".lua")
        if ok and r~=false then
          pcall(fs.remove,"/packages/"..n..".ver")
          W(n.." ok\n")
        else W(n.." ro\n")end
      else W(n.." nf\n")end
    end
    return
  end
  W(TR("pkg [list|search|installed|outdated|info|install|upgrade|remove|update]\n","用法: pkg [list|search|installed|outdated|info|install|upgrade|remove|update]\n"))
end

-- load already installed packages at boot
for _,f in pairs(listDir("/packages"))do
  if f:match("%.lua$")then pcall(lf,"/packages/"..f)end
end
