-- nano.lua - nano-like full-screen editor for MiniOS (disk plugin)
-- Install: copy to /plugins/nano.lua on the VM disk; it does not use the 4KB EEPROM.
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
  if cx-hoff>W0 then hoff=cx-W0 end
  if cx<=hoff then hoff=cx-1 end
  if hoff<0 then hoff=0 end
end

local function status()
  local name=fn==""and"[No Name]"or fn
  local left=" "..name..(dirty and" [Modified]"or"")
  local right=cy..","..cx
  local pad=W0-#left-#right-1
  if pad<0 then pad=0 end
  g.setBackground(white)g.setForeground(black)
  g.set(1,H0-1,(left..string.rep(" ",pad)..right):sub(1,W0))
  g.setBackground(black)g.setForeground(white)
end

local function redraw()
  g.setBackground(black)g.setForeground(white)
  g.fill(1,1,W0,H0," ")
  for i=0,rows-1 do
    local n=top+i
    if n>#T then break end
    local l=T[n]
    if l and #l>0 then g.set(1,i+1,u.sub(l,hoff+1,hoff+W0)) end
  end
  status()
  g.set(1,H0,(msg~=""and msg or"^O Save  ^X Exit  ^K Cut  ^U Paste  ^F Find  ^G Help"):sub(1,W0))
  local sy=cy-top+1
  if sy>=1 and sy<=rows then
    local sx=cx-hoff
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
    g.set(1,H0,((" "..label..s)..string.rep(" ",W0)):sub(1,W0))
    g.setBackground(black)g.setForeground(white)
  end
  d()
  while true do
    local ch,c=pk()
    if c==28 then return s end
    if c==1 then return nil end
    if c==14 then
      if #s>0 then s=s:sub(1,-2)d() end
    elseif ch and ch>=32 then
      s=s..u.char(ch)d()
    end
  end
end

local function confirm()
  g.setBackground(white)g.setForeground(black)
  g.set(1,H0,((" Save modified buffer? (Y/N/C) ")..string.rep(" ",W0)):sub(1,W0))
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
    fn=p dirty=false msg="Saved "..p.." ("..#d.."B)"
    return true
  end
  msg="Write failed: "..p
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
      cy=i cx=u.len(l:sub(1,b-1))+1 msg="Found: "..q
      return
    end
  end
  msg="Not found: "..q
end

local function helpScreen()
  local lines={
    "nano - MiniOS editor",
    "",
    "  Arrows / Home / End / PgUp / PgDn   move",
    "  Enter / Backspace / Delete          edit",
    "  ^O  Save file       ^X  Exit",
    "  ^K  Cut line        ^U  Paste line",
    "  ^F  Find            ^G  This help",
    "  ^C  Cursor position",
    "",
    "  nano <file>   or   nano http://host/file",
    "",
    "Press any key to return",
  }
  g.setBackground(black)g.setForeground(white)
  g.fill(1,1,W0,H0," ")
  for i=1,math.min(#lines,H0)do g.set(1,i,lines[i]:sub(1,W0)) end
  pk()
end

local function open(arg)
  arg=(arg or""):gsub("^%s+",""):gsub("%s+$","")
  T={""}fn=""dirty=false msg=""
  cy,cx,top,hoff=1,1,1,0
  if arg==""then msg="New buffer - ^O to save" return end
  if arg:match("^https?://")then
    local it=fd("internet")
    if not it then msg="No internet card" return end
    msg="Downloading "..arg
    redraw()
    local h,e=it.request(arg)
    if not h then msg="Download failed: "..tostring(e) return end
    local d=h.read()or""
    h.close()
    T=split(d)
    fn=arg:match("/([^/]+)$")or"download.txt"
    dirty=true
    msg="Downloaded "..#d.."B - ^O to save"
  else
    fn=A(arg)
    local d=R(fn)
    if d then
      T=split(d)
      msg="Opened "..fn.." ("..#d.."B)"
    else
      T={""}
      msg="New file: "..fn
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
        local n=ask("File name to write: ",fn)
        if n and n~=""then saveAs(n) end
      elseif ctrl and c==0x2D then
        if not dirty then break end
        local k=confirm()
        if k=="y"then
          local n=ask("File name to write: ",fn)
          if n and n~=""and saveAs(n)then break end
        elseif k=="n"then
          break
        end
      elseif ctrl and c==0x25 then
        cut=line()
        table.remove(T,cy)
        if #T==0 then T[1]="" end
        if cy>#T then cy=#T end
        cx=1 dirty=true msg="Line cut"
      elseif ctrl and c==0x16 then
        if cut then
          table.insert(T,cy,cut)
          cy=cy+1 cx=1 dirty=true msg="Pasted"
        end
      elseif ctrl and c==0x21 then
        local q=ask("Search: ","")
        if q and q~=""then search(q) end
      elseif ctrl and c==0x22 then
        helpScreen()
      elseif ctrl and c==0x2E then
        msg="Line "..cy..", Col "..cx..", "..#T.." lines"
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
      elseif ch and ch>=32 then
        insertStr(u.char(ch))
      end
      norm()
      need=true
    end
  end
  L()
  W("nano: closed "..(fn==""and"buffer"or fn).."\n")
end

D.edit=D.nano
H=H.." nano"
