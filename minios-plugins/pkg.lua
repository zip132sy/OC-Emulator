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
--   pkg source              list package sources (custom + built-in)
--   pkg source add <url>    add a custom package source (tried before built-in)
--   pkg source remove <n|url> | clear
local it=fd("internet")
local BASES={
  "https://raw.githubusercontent.com/zip132sy/minios-packages/main",
  "https://gitee.com/zip132sy/minios-packages/raw/main",
}
local IDX_PATH="/packages/.index"
local SRC_PATH="/packages/.sources"
local UA="MiniOS-Pkg/1.0"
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

local function trim(s)
  return (tostring(s or ""):match("^%s*(.-)%s*$"))
end

local function normBase(u)
  u=trim(u)
  if u==""then return nil end
  if not u:match("^https?://")then return nil end
  u=u:gsub("/+$",""):gsub("/index%.lua$","")
  return u
end

local function hash(s)
  local h=5381
  for i=1,#s do h=(h*33+s:byte(i))%2147483647 end
  return string.format("%x",h)
end

local CUSTOM
local function customSources()
  if CUSTOM then return CUSTOM end
  CUSTOM={}
  local d=R(SRC_PATH)
  if d then
    for line in d:gmatch("[^\n]+")do
      local u=normBase(line)
      if u then
        local dup=false
        for _,x in ipairs(CUSTOM)do if x==u then dup=true break end end
        if not dup then CUSTOM[#CUSTOM+1]=u end
      end
    end
  end
  return CUSTOM
end

local function saveSources()
  if not fs.isDirectory("/packages")then pcall(fs.makeDirectory,"/packages")end
  local t={}
  for _,u in ipairs(customSources())do t[#t+1]=u end
  return V(SRC_PATH,#t>0 and(table.concat(t,"\n").."\n")or"")
end

-- Logical sources: custom sources first, then the official repository (mirrors).
local function sourceList()
  local out={}
  for _,u in ipairs(customSources())do out[#out+1]={id=u,custom=true}end
  out[#out+1]={id="official",custom=false}
  return out
end

local function withQuery(url,ver)
  if not ver then return url end
  local sep=url:find("?",1,true)and"&"or"?"
  return url..sep.."v="..tostring(ver)
end

local function fetchURL(url)
  if not it then return nil end
  local hdrs={["Cache-Control"]="no-cache",["Pragma"]="no-cache",["User-Agent"]=UA}
  local ok,h=pcall(it.request,url,nil,hdrs)
  if not ok or not h then return nil end
  local good=true
  if h.response then
    local o,c=pcall(h.response)
    if o and c and c~=200 then good=false end
  end
  if not good then
    if h.close then pcall(h.close)end
    return nil
  end
  local d=rd(h)
  if d~=""then return d end
end

local function dlBase(base,path,ver)
  return fetchURL(withQuery(base.."/"..(path:gsub("^/+","")),ver))
end

local function dl(path,ver,bases)
  if not it then return nil end
  local seen={}
  for _,b in ipairs(bases or BASES)do
    if b and not seen[b]then
      seen[b]=true
      local d=dlBase(b,path,ver)
      if d then return d end
    end
  end
end

local function idxCachePath(id)
  if id=="official"then return IDX_PATH end
  return "/packages/.idx."..hash(id)
end

local INDEX
local function parseIndex(txt)
  if not txt or txt==""then return nil end
  local f=load(txt,"=index")
  if not f then return nil end
  local ok,t=pcall(f)
  if ok and type(t)=="table"then return t end
end

-- Returns index text, didFetch. Cached text is reused unless refresh is true;
-- when a refresh fails the previous cached copy for that source is kept.
local function sourceIndexText(src,refresh)
  local cp=idxCachePath(src.id)
  local txt
  if not refresh then
    txt=R(cp)
    if txt and txt~=""and parseIndex(txt)then return txt,false end
  end
  local q="i"..stamp()
  local fetched
  if src.custom then
    fetched=dlBase(src.id,"index.lua",q)
  else
    for _,b in ipairs(BASES)do
      fetched=dlBase(b,"index.lua",q)
      if fetched then break end
    end
  end
  if fetched and parseIndex(fetched)then
    if not fs.isDirectory("/packages")then pcall(fs.makeDirectory,"/packages")end
    V(cp,fetched)
    return fetched,true
  end
  if refresh then
    local old=R(cp)
    if old and old~=""and parseIndex(old)then return old,false end
  end
end

local function index(refresh)
  if INDEX and not refresh then return INDEX end
  local merged={}
  local fetched=0
  local gotAny=false
  for _,src in ipairs(sourceList())do
    local txt,did=sourceIndexText(src,refresh)
    if did then fetched=fetched+1 end
    local idx=parseIndex(txt)
    if idx then
      gotAny=true
      for n,e in pairs(idx)do
        if type(e)=="table"and not merged[n]then
          local c={}
          for k,v in pairs(e)do c[k]=v end
          if type(c.deps)=="table"then
            local d={}
            for i,x in ipairs(c.deps)do d[i]=x end
            c.deps=d
          end
          c.source=src.id
          merged[n]=c
        end
      end
    end
  end
  if refresh and fetched==0 and not gotAny then return nil end
  if not gotAny then return nil end
  INDEX=merged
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

-- ---------- storage space, install targets and package sizes ----------
local function fmtBytes(n)
  n=tonumber(n)or 0
  if n<1024 then return string.format("%d B",n)end
  if n<1024*1024 then return string.format("%.1f KB",n/1024)end
  if n<1024*1024*1024 then return string.format("%.2f MB",n/(1024*1024))end
  return string.format("%.2f GB",n/(1024*1024*1024))
end

local function ramFree()
  if type(computer)=="table"and computer.freeMemory then
    local ok,m=pcall(computer.freeMemory)
    if ok and type(m)=="number"then return math.max(0,m-16384)end
  end
  return nil
end

local function proxyStats(p)
  if not p then return nil end
  local okT,t=pcall(function()return p.spaceTotal and p.spaceTotal()or nil end)
  local okU,u=pcall(function()return p.spaceUsed and p.spaceUsed()or nil end)
  if not(okT and okU and type(t)=="number"and type(u)=="number"and t>0)then return nil end
  local writable=true
  if p.isReadOnly then
    local okR,r=pcall(p.isReadOnly)
    if okR and r then writable=false end
  end
  return {total=t,used=u,free=math.max(0,t-u),writable=writable}
end

local RAMFS=type(ram)=="table"and ram or nil

local function targetKey(t)
  if not t then return nil end
  if t.kind=="current"then return "current"end
  if t.kind=="ram"then return "ram"end
  if t.addr then return tostring(t.addr)end
  return tostring(t.name or t)
end

local function currentTarget()
  return {kind="current",current=true,isRam=(RAMFS~=nil and fs==RAMFS),
    name=TR("current (/packages)","当前磁盘 (/packages)")}
end

local function proxyTarget(p,addr,label,isRam)
  local nm=label
  if not nm or nm==""then nm=isRam and"RAM"or TR("filesystem","文件系统")end
  nm=tostring(nm).." ["..tostring(addr or"?"):sub(1,8).."]"
  if isRam then nm=nm..TR(" (RAM)"," (内存)")end
  return {kind="component",proxy=p,addr=addr,label=label,isRam=isRam,name=nm}
end

local function allTargets()
  local out={currentTarget()}
  local seen={}
  if fs then seen[fs]=true end
  if component and component.list then
    pcall(function()
      for addr,typ in component.list("filesystem")do
        local okP,p=pcall(component.proxy,addr)
        if okP and p and not seen[p]then
          seen[p]=true
          local label=""
          if p.getLabel then
            local okL,l=pcall(p.getLabel)
            if okL and type(l)=="string"then label=l end
          end
          local low=label:lower()
          local isRam=(low:find("tmp",1,true)~=nil)or(low:find("ram",1,true)~=nil)or(RAMFS~=nil and p==RAMFS)
          local st=proxyStats(p)
          local writable=st==nil or st.writable
          if writable then out[#out+1]=proxyTarget(p,addr,label,isRam)end
        end
      end
    end)
  end
  if RAMFS and RAMFS~=fs and not seen[RAMFS]then
    out[#out+1]={kind="ram",proxy=RAMFS,isRam=true,
      name="R: "..TR("RAM (temporary)","内存 RAM (临时)")}
  end
  return out
end

local function targetFree(t)
  if not t then return nil end
  if t.kind=="ram"then return ramFree()end
  if t.kind=="current"then
    if RAMFS and fs==RAMFS then return ramFree()end
    local st=proxyStats(fs)
    return st and st.free or nil
  end
  if t.proxy==RAMFS then
    local st=proxyStats(t.proxy)
    if st then return st.free end
    return ramFree()
  end
  local st=proxyStats(t.proxy)
  return st and st.free or nil
end

local function readProxy(p,path)
  local okO,h=pcall(p.open,path,"r")
  if not okO or not h then return nil end
  local parts={}
  local okR=pcall(function()
    while true do
      local c=p.read(h,4096)
      if not c or c==""then break end
      parts[#parts+1]=c
    end
  end)
  pcall(p.close,h)
  if not okR then return nil end
  return table.concat(parts)
end

local function writeProxy(p,path,data)
  pcall(function()
    if not(p.isDirectory and p.isDirectory("/packages"))then p.makeDirectory("/packages")end
  end)
  local okO,h=pcall(p.open,path,"w")
  if not okO or not h then return false end
  local okW=pcall(p.write,h,data)
  pcall(p.close,h)
  if not okW then return false end
  local back=readProxy(p,path)
  return back==data
end

local function targetRead(t,path)
  if t.kind=="current"then return R(path)end
  return readProxy(t.proxy,path)
end

local function targetWrite(t,path,data)
  if t.kind=="current"then
    -- pcall: OpenComputers can throw on a full/read-only/out-of-energy volume
    local ok,r=pcall(V,path,data)
    if not ok or not r then return false end
    return R(path)==data
  end
  return writeProxy(t.proxy,path,data)
end

local function targetRemove(t,path)
  if t.kind=="current"then
    local ok,r=pcall(fs.remove,path)
    return ok and r~=false
  end
  local ok,r=pcall(t.proxy.remove,path)
  return ok and r~=false
end

local function targetList(t,path)
  if t.kind=="current"then return listDir(path)end
  local ok,l=pcall(t.proxy.list,path)
  if ok and l then return l end
  return {}
end

local function targetMkdir(t,path)
  if t.kind=="current"then pcall(fs.makeDirectory,path)else pcall(t.proxy.makeDirectory,path)end
end

local function findPkg(n)
  local rel="/packages/"..n..".lua"
  for _,t in ipairs(allTargets())do
    local d=targetRead(t,rel)
    if d~=nil then return t,d end
  end
end

local function installed(n)
  return findPkg(n)~=nil
end

local function present(n)
  return installed(n)or R("/toolkits/"..n..".lua")~=nil
end

-- Installed version comes from the .ver sidecar, with the package header
-- comment as fallback so older installs are still recognised.
local function installedVerFor(t,n)
  local v=targetRead(t,"/packages/"..n..".ver")
  if v then
    v=v:gsub("%s+","")
    if v~=""then return v end
  end
  local d=targetRead(t,"/packages/"..n..".lua")
  if d then
    local h=d:match("^%-%-%s*[^%s]+%s+(%S+)")
    if h and h:match("^%d")then return h end
  end
end

local function installedNames()
  local seen,names={},{}
  for _,t in ipairs(allTargets())do
    for _,f in ipairs(targetList(t,"/packages"))do
      local n=f:match("^(.+)%.lua$")
      if n and not seen[n]then
        local ft=findPkg(n)
        if ft then
          seen[n]=true
          names[#names+1]={name=n,target=ft}
        end
      end
    end
  end
  table.sort(names,function(a,b)return a.name<b.name end)
  return names
end

local function installedVer(n)
  local t=findPkg(n)
  if not t then return nil end
  return installedVerFor(t,n)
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

local function writeVer(t,n,e)
  targetMkdir(t,"/packages")
  targetWrite(t,"/packages/"..n..".ver",tostring(e.ver or"0"))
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

local function loadSource(path,src)
  if not src then return false end
  local f=load(src,"@"..path,"t",_ENV)
  if not f then return false end
  local ok=pcall(f)
  return ok
end

local function loadFile(path)
  return loadSource(path,R(path))
end

local function dlEntry(n,e)
  local ver=tostring(e.ver or"").."-"..stamp()
  local file=trim(e.file or("pkgs/"..n..".lua"))
  if file:match("^https?://")then return fetchURL(withQuery(file,ver))end
  if e.source and e.source~="official"then
    return dlBase(e.source,file,ver)
  end
  return dl(file,ver,BASES)
end

local INSTALL_TARGET

local function chooseInstallTarget(need,preferred,noRam)
  local cur=preferred or currentTarget()
  local curFree=targetFree(cur)
  if curFree==nil or curFree>=need then return cur end
  local curKey=targetKey(cur)
  local alts={}
  for _,t in ipairs(allTargets())do
    if targetKey(t)~=curKey and not(noRam and t.isRam)then
      local f=targetFree(t)
      if f~=nil and f>=need then alts[#alts+1]={target=t,free=f}end
    end
  end
  local function rank(t)
    if not t.isRam then return 0 end
    if t.kind=="component" then return 1 end
    return 2
  end
  table.sort(alts,function(a,b)
    local ra,rb=rank(a.target),rank(b.target)
    if ra~=rb then return ra<rb end
    if a.free~=b.free then return a.free>b.free end
    return tostring(a.target.name)<tostring(b.target.name)
  end)
  W(TR("nospace: need %s, free %s on %s\n",
    "空间不足: 需要 %s，%s 剩余 %s\n",fmtBytes(need),fmtBytes(curFree),cur.name))
  if #alts==0 then
    if noRam then
      W(TR("no other persistent location has enough space; update refused (old file kept)\n",
        "没有其他可持久安装位置空间足够，拒绝更新（保留旧文件）\n"))
    else
      W(TR("no other install location has enough space (RAM checked); refused\n",
        "没有其他可安装位置（已检测 RAM）空间足够，拒绝安装\n"))
    end
    return nil
  end
  W(TR("available install locations:\n","可安装位置:\n"))
  for i,a in ipairs(alts)do
    local note=a.target.isRam and TR(" (RAM/temporary)","（内存/临时）")or""
    W(string.format("  %d. %s  %s%s\n",i,a.target.name,TR("free ","剩余 ")..fmtBytes(a.free),note))
  end
  W(TR("using: %s\n","将安装到: %s\n",alts[1].target.name))
  return alts[1].target
end

local function installOne(n,e)
  local d=dlEntry(n,e)
  if not d or d==""then W(n.." failed\n")return false end
  local path="/packages/"..n..".lua"
  local existingT=findPkg(n)
  local baseNeed=#d+#tostring(e.ver or"0")+128
  local target=existingT or INSTALL_TARGET
  local need
  if target then
    local oldData=targetRead(target,path)
    need=baseNeed-(oldData and #oldData or 0)
    if need<64 then need=64 end
    local f=targetFree(target)
    if f~=nil and f<need then
      -- Updating an existing package must stay on persistent storage; falling
      -- back to RAM would delete the disk copy and lose the app after reboot.
      target=chooseInstallTarget(need,target,existingT and not existingT.isRam)
    end
  else
    need=baseNeed
    target=chooseInstallTarget(need,nil,false)
  end
  if not target then return false end
  if existingT and not existingT.isRam and target.isRam then
    W(TR("keeping old version: no persistent space for ", "保留旧版: 持久存储空间不足 "))
    W(n.."\n")
    return false
  end
  if target.kind~="current"then INSTALL_TARGET=target end
  targetMkdir(target,"/packages")
  local old=targetRead(target,path)
  if not targetWrite(target,path,d)then
    if old then targetWrite(target,path,old)end
    W(n.." ro\n")
    return false
  end
  if not loadSource(path,d)then
    if old then
      targetWrite(target,path,old)
      loadSource(path,old)
    else
      targetRemove(target,path)
    end
    W(n.." bad\n")
    return false
  end
  writeVer(target,n,e)
  if existingT and targetKey(existingT)~=targetKey(target)then
    targetRemove(existingT,path)
    targetRemove(existingT,"/packages/"..n..".ver")
  end
  if target.kind~="current"then
    W(TR("installed at: %s\n","安装位置: %s\n",target.name))
    if target.isRam then
      W(TR("note: RAM install is temporary and lost after reboot\n",
        "注意: 安装到内存仅在本次运行有效，重启后会丢失\n"))
    end
  end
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
  for _,it in ipairs(installedNames())do
    local n=it.name
    local e=idx[n]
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
  INSTALL_TARGET=nil
  if not fs.isDirectory("/packages")then pcall(fs.makeDirectory,"/packages")end
  for _,p in ipairs(order)do
    local n=p.name
    if installed(n)then
      local o,cur,new=outdated(n,p.e)
      if o then
        if req[n] then
          W(n.." "..tostring(cur).." -> "..tostring(new).."\n")
          if not installOne(n,p.e)then W(TR("install aborted\n","安装已中止\n"))return end
        elseif ask(TR("update %s %s -> %s? (y/n) ","更新 %s %s -> %s? (y/n) ",n,tostring(cur),tostring(new)))then
          W(n.." "..tostring(cur).." -> "..tostring(new).."\n")
          if not installOne(n,p.e)then W(TR("install aborted\n","安装已中止\n"))return end
        else
          W(n.." skip\n")
        end
      else
        W(n.." ok\n")
      end
    else
      if not installOne(n,p.e)then W(TR("install aborted\n","安装已中止\n"))return end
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
    local list=installedNames()
    if #list==0 then W"nm\n"return end
    for _,it in ipairs(list)do
      local v=installedVerFor(it.target,it.name)
      local extra=""
      if not it.target.current then extra=" @ "..it.target.name end
      W(it.name..(v and(" "..v)or"")..extra.."\n")
    end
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
    local t,pkgData=findPkg(n)
    if t then
      local verData=targetRead(t,"/packages/"..n..".ver")
      local luaSize=#pkgData
      local verSize=verData and #verData or 0
      local total=luaSize+verSize
      W(TR("occupied size: %s (%d bytes)\n","占用大小: %s（%d 字节）\n",fmtBytes(total),total))
      W(TR("files: %s.lua %s, %s.ver %s\n","文件: %s.lua %s，%s.ver %s\n",n,fmtBytes(luaSize),n,fmtBytes(verSize)))
      if not t.current then W(TR("location: %s\n","安装位置: %s\n",t.name))end
      local o,cur,new=outdated(n,e)
      if o then W(TR("installed %s (update %s)\n","已安装 %s (可更新 %s)\n",tostring(cur),tostring(new)))
      else W(TR("installed %s\n","已安装 %s\n",tostring(cur or e.ver or"?")))end
    else W(TR("not installed\n","未安装\n"))end
    if e.source then
      W(TR("source: %s (%s)\n","来源: %s (%s)\n",tostring(e.source),e.source=="official"and TR("built-in","内置")or TR("custom","自定义")))
    end
    return
  end
  if sub=="source"or sub=="sources"or sub=="repo"then
    local ac,arg=rest:match("^%s*(%S*)%s*(.*)$")
    ac=(ac or""):lower()
    arg=arg or""
    if ac==""or ac=="list"then
      local cs=customSources()
      W(TR("Package sources:\n","应用源:\n"))
      if #cs==0 then W(TR("  (no custom sources)\n","  （暂无自定义源）\n"))
      else
        for i,u in ipairs(cs)do W(("%d. [%s] %s\n"):format(i,TR("custom","自定义"),u))end
      end
      W(TR("official (built-in):\n","官方（内置）:\n"))
      for _,b in ipairs(BASES)do W("  - "..b.."\n")end
      return
    end
    if ac=="add"or ac=="set"then
      local u=normBase(arg)
      if not u then W(TR("invalid url (need http:// or https://)\n","无效地址（需要 http:// 或 https://）\n"))return end
      local cs=customSources()
      for _,x in ipairs(cs)do
        if x==u then W(TR("source already exists: ","应用源已存在: ")..u.."\n")return end
      end
      cs[#cs+1]=u
      saveSources()
      INDEX=nil
      local txt=sourceIndexText({id=u,custom=true},true)
      if txt then W(TR("source added: %s (index ok)\n","已添加应用源: %s（索引已更新）\n",u))
      else W(TR("source added: %s (index fetch failed, run pkg update later)\n","已添加应用源: %s（索引获取失败，稍后可运行 pkg update）\n",u))end
      return
    end
    if ac=="remove"or ac=="rm"or ac=="del"then
      local cs=customSources()
      local target=normBase(arg)
      local idx,found=tonumber(arg),nil
      if idx and idx>=1 and idx<=#cs and not arg:match("%.")then
        found=cs[idx]
      elseif target then
        for _,x in ipairs(cs)do if x==target then found=x break end end
      end
      if not found then W(TR("source not found: ","应用源不存在: ")..tostring(arg).."\n")return end
      for i=1,#cs do
        if cs[i]==found then table.remove(cs,i) break end
      end
      saveSources()
      INDEX=nil
      pcall(fs.remove,idxCachePath(found))
      W(TR("source removed: ","已移除应用源: ")..found.."\n")
      return
    end
    if ac=="clear"or ac=="reset"then
      local cs=customSources()
      for _,u in ipairs(cs)do pcall(fs.remove,idxCachePath(u))end
      for i=#cs,1,-1 do cs[i]=nil end
      saveSources()
      INDEX=nil
      W(TR("custom sources cleared\n","已清空自定义应用源\n"))
      return
    end
    W(TR("usage: pkg source [list|add <url>|remove <n|url>|clear]\n","用法: pkg source [list|add <地址>|remove <序号|地址>|clear]\n"))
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
    INSTALL_TARGET=nil
    for _,p in ipairs(depOrder(names,idx))do
      if outdated(p.name,p.e)then
        if not installOne(p.name,p.e)then W(TR("update aborted\n","更新已中止\n"))return end
      end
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
    INSTALL_TARGET=nil
    for _,p in ipairs(depOrder(names,idx))do
      if outdated(p.name,p.e)then
        if not installOne(p.name,p.e)then W(TR("update aborted\n","更新已中止\n"))return end
      end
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
      local t=findPkg(n)
      if t then
        if targetRemove(t,"/packages/"..n..".lua")then
          targetRemove(t,"/packages/"..n..".ver")
          W(n.." ok\n")
        else W(n.." ro\n")end
      else W(n.." nf\n")end
    end
    return
  end
  W(TR("pkg [list|search|installed|outdated|info|install|upgrade|remove|update|source]\n","用法: pkg [list|search|installed|outdated|info|install|upgrade|remove|update|source]\n"))
end

-- load installed packages from all available volumes at boot (current volume first)
do
  local seen={}
  for _,t in ipairs(allTargets())do
    local files=targetList(t,"/packages")
    table.sort(files)
    for _,f in ipairs(files)do
      if f:match("%.lua$")and not seen[f]then
        seen[f]=true
        local path="/packages/"..f
        local src=targetRead(t,path)
        if src then
          if t.kind=="current"then pcall(lf,path)else loadSource(path,src)end
        end
      end
    end
  end
end
