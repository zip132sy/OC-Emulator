-- nano.lua - nano-like full-screen editor for MiniOS (disk toolkit)
-- Install: copy to /toolkits/nano.lua on the VM disk; it does not use the 4KB EEPROM.
-- Usage: nano <file>   or   nano http://host/file   (internet card required for URLs)
-- Keys: arrows/Home/End/PgUp/PgDn move, ^O save, ^X exit, ^K cut line,
--       ^U paste line, ^F find, ^G help, ^C position.
local C=component
local g=fd("gpu")
if not g then return end
local kb=fd("keyboard")
local u=unicode
local W0,H0=g.getResolution()
local rows=H0-2
local T={""}
local cy,cx,top,hoff=1,1,1,0
local fn=""
local dirty=false
local msg=""
local cut=nil
local white,black=0xFFFFFF,0
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end
local function cutw(s, n)
  if CUTW then return CUTW(s, n) end
  return tostring(s or ""):sub(1, n)
end
local function strw(s)
  if STRW then return STRW(s) end
  return #tostring(s or "")
end

-- Wait for a key_down through the component API (works without OpenOS globals).
local function pk(t)
  local n,_,c,k=computer.pullSignal(t)
  while n and n~="key_down"do n,_,c,k=computer.pullSignal(t) end
  return c,k
end

local function line() return T[cy] or "" end

local function norm()
  local n=u.len(line())
  if cx<1 then cx=1 elseif cx>n+1 then cx=n+1 end
end

local function split(d)
  local t={}
  if d==""then t[1]=""return t end
  local p=1
  while true do
    local i=d:find("\n",p,true)
    if not i then t[#t+1]=d:sub(p)return t end
    t[#t+1]=d:sub(p,i-1)
    p=i+1
    if p>#d then t[#t+1]=""return t end
  end
end

local function scroll()
  if cy<top then top=cy end
  if cy>top+rows-1 then top=cy-rows+1 end
  if top<1 then top=1 end
  local l=line()
  while hoff<cx-1 and strw(u.sub(l,hoff+1,cx-1))+1>W0 do hoff=hoff+1 end
  if cx<=hoff then hoff=cx-1 end
  if hoff<0 then hoff=0 end
end

local function status()
  local name=fn==""and TR("[No Name]","[未命名]")or fn
  local left=" "..name..(dirty and TR(" [Modified]"," [已修改]")or"")
  local right=cy..","..cx
  local pad=W0-strw(left)-strw(right)-1
  if pad<0 then pad=0 end
  g.setBackground(white)g.setForeground(black)
  g.set(1,H0-1,cutw(left..string.rep(" ",pad)..right,W0))
  g.setBackground(black)g.setForeground(white)
end

local function redraw()
  g.setBackground(black)g.setForeground(white)
  g.fill(1,1,W0,H0," ")
  for i=0,rows-1 do
    local n=top+i
    if n>#T then break end
    local l=T[n]
    if l and #l>0 then g.set(1,i+1,cutw(u.sub(l,hoff+1),W0)) end
  end
  status()
  g.set(1,H0,cutw(msg~=""and msg or TR("^O Save  ^X Exit  ^K Cut  ^U Paste  ^F Find  ^G Help","^O 保存  ^X 退出  ^K 剪切  ^U 粘贴  ^F 查找  ^G 帮助"),W0))
  local sy=cy-top+1
  if sy>=1 and sy<=rows then
    local sx=strw(u.sub(line(),hoff+1,cx-1))+1
    if sx>=1 and sx<=W0 then
      local ch=u.sub(line(),cx,cx)
      if ch==""then ch=" " end
      g.setBackground(white)g.setForeground(black)
      g.set(sx,sy,ch)
      g.setBackground(black)g.setForeground(white)
    end
  end
end

local function ask(label,init)
  local s=init or""
  local function d()
    g.setBackground(white)g.setForeground(black)
    g.set(1,H0,cutw((" "..label..s)..string.rep(" ",W0),W0))
    g.setBackground(black)g.setForeground(white)
  end
  d()
  while true do
    local ch,c=pk()
    if c==28 then return s end
    if c==1 then return nil end
    if c==14 then
      if u.len(s)>0 then s=u.sub(s,1,u.len(s)-1)d() end
    elseif ch and ch>=32 and ch<=0x10FFFF and not(ch>=0xD800 and ch<=0xDFFF)then
      s=s..u.char(ch)d()
    end
  end
end

local function confirm()
  g.setBackground(white)g.setForeground(black)
  g.set(1,H0,cutw((TR(" Save modified buffer? (Y/N/C) "," 保存已修改的缓冲区? (Y/N/C) "))..string.rep(" ",W0),W0))
  g.setBackground(black)g.setForeground(white)
  while true do
    local ch,c=pk()
    if ch and ch>0 then
      local k=u.lower(u.char(ch))
      if k=="y"or k=="n"or k=="c"then return k end
    elseif c==1 then return"c" end
  end
end

local function saveAs(name)
  if not name or name==""then return false end
  local p=A(name)
  local d=table.concat(T,"\n")
  if V(p,d)then
    fn=p dirty=false msg=TR("Saved %s (%dB)","已保存 %s (%dB)",p,#d)
    return true
  end
  msg=TR("Write failed: %s","写入失败: %s",p)
  return false
end

local function search(q)
  local n=#T
  for k=0,n-1 do
    local i=(cy+k-1)%n+1
    local l=T[i]
    local from=1
    if i==cy then from=#u.sub(l,1,cx-1)+1 end
    local b=l:find(q,from,true)
    if b then
      cy=i cx=u.len(l:sub(1,b-1))+1 msg=TR("Found: %s","已找到: %s",q)
      return
    end
  end
  msg=TR("Not found: %s","未找到: %s",q)
end

local function helpScreen()
  local lines={
    TR("nano - MiniOS editor","nano - MiniOS 编辑器"),
    "",
    TR("  Arrows / Home / End / PgUp / PgDn   move","  方向键 / Home / End / PgUp / PgDn   移动"),
    TR("  Enter / Backspace / Delete          edit","  Enter / Backspace / Delete          编辑"),
    TR("  ^O  Save file       ^X  Exit","  ^O  保存文件        ^X  退出"),
    TR("  ^K  Cut line        ^U  Paste line","  ^K  剪切行          ^U  粘贴行"),
    TR("  ^F  Find            ^G  This help","  ^F  查找            ^G  本帮助"),
    TR("  ^C  Cursor position","  ^C  光标位置"),
    "",
    TR("  nano <file>   or   nano http://host/file","  nano <文件>   或   nano http://host/file"),
    "",
    TR("Press any key to return","按任意键返回"),
  }
  g.setBackground(black)g.setForeground(white)
  g.fill(1,1,W0,H0," ")
  for i=1,math.min(#lines,H0)do g.set(1,i,cutw(lines[i],W0)) end
  pk()
end

local function open(arg)
  arg=(arg or""):gsub("^%s+",""):gsub("%s+$","")
  T={""}fn=""dirty=false msg=""
  cy,cx,top,hoff=1,1,1,0
  if arg==""then msg=TR("New buffer - ^O to save","新缓冲区 - 按 ^O 保存") return end
  if arg:match("^https?://")then
    local it=fd("internet")
    if not it then msg=TR("No internet card","无网卡") return end
    msg=TR("Downloading %s","正在下载 %s",arg)
    redraw()
    local h,e=it.request(arg)
    if not h then msg=TR("Download failed: %s","下载失败: %s",tostring(e)) return end
    local d=h.read()or""
    h.close()
    T=split(d)
    fn=arg:match("/([^/]+)$")or"download.txt"
    dirty=true
    msg=TR("Downloaded %dB - ^O to save","已下载 %dB - 按 ^O 保存",#d)
  else
    fn=A(arg)
    local d=R(fn)
    if d then
      T=split(d)
      msg=TR("Opened %s (%dB)","已打开 %s (%dB)",fn,#d)
    else
      T={""}
      msg=TR("New file: %s","新文件: %s",fn)
    end
  end
end

local function insertStr(s)
  local l=line()
  T[cy]=u.sub(l,1,cx-1)..s..u.sub(l,cx)
  cx=cx+u.len(s)dirty=true
end

D.nano=function(a)
  open(a)
  local need=true
  while true do
    if need then
      scroll()
      redraw()
      need=false
    end
    -- A short timeout keeps the last keystroke visible quickly: pullSignal
    -- flushes the dirty screen before it blocks for the next signal.
    local ch,c=pk(0.1)
    if c then
      local ctrl=kb and kb.isControlPressed()
      msg=""
      if c==0x1D or c==0x9D or c==0x2A or c==0x36 or c==0x38 or c==0xB8 then
        -- modifier key itself
      elseif ctrl and(c==0x18 or c==0x1F)then
        local n=ask(TR("File name to write: ","写入文件名: "),fn)
        if n and n~=""then saveAs(n) end
      elseif ctrl and c==0x2D then
        if not dirty then break end
        local k=confirm()
        if k=="y"then
          local n=ask(TR("File name to write: ","写入文件名: "),fn)
          if n and n~=""and saveAs(n)then break end
        elseif k=="n"then
          break
        end
      elseif ctrl and c==0x25 then
        cut=line()
        table.remove(T,cy)
        if #T==0 then T[1]="" end
        if cy>#T then cy=#T end
        cx=1 dirty=true msg=TR("Line cut","行已剪切")
      elseif ctrl and c==0x16 then
        if cut then
          table.insert(T,cy,cut)
          cy=cy+1 cx=1 dirty=true msg=TR("Pasted","已粘贴")
        end
      elseif ctrl and c==0x21 then
        local q=ask(TR("Search: ","查找: "),"")
        if q and q~=""then search(q) end
      elseif ctrl and c==0x22 then
        helpScreen()
      elseif ctrl and c==0x2E then
        msg=TR("Line %d, Col %d, %d lines","第 %d 行, 第 %d 列, 共 %d 行",cy,cx,#T)
      elseif c==0xCB then
        if cx>1 then cx=cx-1
        elseif cy>1 then cy=cy-1 cx=u.len(line())+1 end
      elseif c==0xCD then
        if cx<=u.len(line())then cx=cx+1
        elseif cy<#T then cy=cy+1 cx=1 end
      elseif c==0xC8 then
        if cy>1 then cy=cy-1 end
      elseif c==0xD0 then
        if cy<#T then cy=cy+1 end
      elseif c==0xC7 then
        cx=1
      elseif c==0xCF then
        cx=u.len(line())+1
      elseif c==0xC9 then
        cy=math.max(1,cy-rows)
      elseif c==0xD1 then
        cy=math.min(#T,cy+rows)
      elseif c==28 then
        local l=line()
        T[cy]=u.sub(l,1,cx-1)
        table.insert(T,cy+1,u.sub(l,cx))
        cy=cy+1 cx=1 dirty=true
      elseif c==14 then
        if cx>1 then
          local l=line()
          T[cy]=u.sub(l,1,cx-2)..u.sub(l,cx)
          cx=cx-1 dirty=true
        elseif cy>1 then
          local prev=T[cy-1]
          cx=u.len(prev)+1
          T[cy-1]=prev..line()
          table.remove(T,cy)
          cy=cy-1 dirty=true
        end
      elseif c==0xD3 then
        local l=line()
        if cx<=u.len(l)then
          T[cy]=u.sub(l,1,cx-1)..u.sub(l,cx+1)dirty=true
        elseif cy<#T then
          T[cy]=l..T[cy+1]
          table.remove(T,cy+1)
          dirty=true
        end
      elseif c==15 then
        insertStr("  ")
      elseif ch and ch>=32 and ch<=0x10FFFF and not(ch>=0xD800 and ch<=0xDFFF)then
        insertStr(u.char(ch))
      end
      norm()
      need=true
    end
  end
  L()
  W(TR("nano: closed %s\n","nano: 已关闭 %s\n",fn==""and TR("buffer","缓冲区")or fn))
end

D.edit=D.nano
