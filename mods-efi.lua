-- Mods EFI: headless controller using the original OC component API.
local P,IV=7777,0.2
local function emit(t)if modsEmit then modsEmit(t)end end
local function log(l,m)emit{type="mod_log",level=l or"info",msg=tostring(m)}end
local function now()if modWallTime then return modWallTime()end return os.clock()end
local function pk(ok,...)local n=select("#",...)local r={ok=ok==true,n=n}for i=1,n do r[i]=select(i,...)end return r end
local C=component
local function first(t)local a=C.list(t)()return a and C.proxy(a)or nil end
local mods=first("mods")
local dt,dev
for _,t in ipairs{"drone","robot","microcontroller"}do local d=first(t)if d then dt,dev=t,d break end end
if not dev and mods then dt=mods.getDeviceType and mods.getDeviceType()or"robot"dev=mods end
if not dev then log("error","no device component")return end
local name=(dev.name and dev.name())or(mods and mods.name and mods.name())or"device"
log("info","Mods EFI 1.2.0 "..dt)
local modem=first("modem")
if modem then
  local ok=pcall(function()modem.open(P)end)
  log(ok and"info"or"warn",ok and("wireless "..tostring(modem.address)..":"..P)or"open failed")
else log("warn","no modem")end
local function state()
  if mods and mods.getState then
    local s=mods.getState()s.deviceType=dt
    if mods.listComponents then s.components=mods.listComponents()end
    return s
  end
  local s={deviceType=dt,running=true}
  local nav=first("navigation")
  if nav and nav.getPosition then local x,y,z=nav.getPosition()if x then s.position={x=x,y=y,z=z}end end
  return s
end
local function call(p,m,a)
  local f=p and p[m]
  if type(f)~="function"then return pk(false,"no method "..tostring(m))end
  a=a or{}local n=tonumber(a.n)or#a
  local ok,x,y,z,w=pcall(f,table.unpack(a,1,n))
  if not ok then return pk(false,tostring(x))end
  return pk(true,x,y,z,w)
end
local function on(t,m,a)return call(first(t),m,a)end
local function handle(c)
  if type(c)~="table"then return pk(false,"table expected")end
  local op=c.op or c.cmd
  if op=="discover"or op=="info"then return{ok=true,mod={name=name,type=dt,address=modem and modem.address}}end
  if op=="state"then return{ok=true,state=state()}end
  if op=="invoke"then if c.component then return on(c.component,c.method,c.args)end return call(mods or dev,c.method,c.args)end
  if op=="components"then return{ok=true,components=(mods and mods.listComponents and mods.listComponents())or{}}end
  if op=="api"then return{ok=true,apis=(mods and mods.listAPIs and mods.listAPIs())or{}}end
  if c.component then return on(c.component,c.method,c.args)end
  if op=="move"then
    if type(dev.move)~="function"then return pk(false,"move not supported")end
    local a,b
    if c.dx or c.dy or c.dz then a,b=dev.move(c.dx or 0,c.dy or 0,c.dz or 0)
    else a,b=dev.move(c.direction or c.side or 3)end
    if a==false or(a==nil and b)then return pk(false,b)end
    return{ok=true}
  end
  if op=="turn"then
    if type(dev.turn)~="function"then return pk(false,"turn not supported")end
    local a,b=dev.turn(c.clockwise~=false)
    if a==false or(a==nil and b)then return pk(false,b)end
    return{ok=true}
  end
  if op=="shutdown"then pcall(function()computer.shutdown()end)return{ok=true}end
  if op=="reboot"then pcall(function()computer.shutdown("reboot")end)return{ok=true}end
  return call(mods or dev,op,c.args)
end
local function emitState()
  if not modsEmit then return end
  emit{type="mod_state",state=state(),address=modem and modem.address,deviceType=dt}
end
emitState()
local last=now()
while true do
  local s=table.pack(computer.pullSignal(IV))
  if s.n>0 then
    if s[1]=="modem_message"then
      local p=s[6]
      if type(p)=="table"then
        local r=handle(p)
        if modem and s[3] and s[4]then
          r.reqId=p.reqId r.mod=name
          pcall(function()modem.send(s[3],s[4],r)end)
        end
      end
    elseif s[1]=="mod_command"then handle(s[2])
    elseif s[1]=="shutdown"then pcall(function()computer.shutdown()end)end
  end
  if now()-last>=IV then emitState()last=now()end
end
