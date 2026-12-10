-- net.lua - networking commands for MiniOS (disk plugin)
-- Install: copy to /plugins/net.lua. Adds: dev, send, recv, wget.
local md,it=fd("modem"),fd("internet")
D.dev=function()for a,t in component.list()do W(t.." "..a.."\n")end end
D.send=function(a)
  local d,p,m=a:match("(%S+)%s+(%d+)%s*(.*)")
  if md and d then
    if d=="*"then md.broadcast(tonumber(p),m)else md.send(d,tonumber(p),m)end
  end
end
D.recv=function(a)
  local p,t=a:match("(%d+)%s*(%d*)")
  if not(md and p)then return end
  p=tonumber(p)md.open(p)
  local to=tonumber(t)or 10
  local e,s,l,m
  while 1 do
    local n,_,sa,po,_,ms=computer.pullSignal(to)
    if not n then break end
    if n=="modem_message"then e=1 s=sa l=po m=ms break end
  end
  md.close(p)
  if e then W(s..":"..l.." "..tostring(m).."\n")else W("timeout\n")end
end
D.wget=function(a)
  local u,f=a:match("(%S+)%s*(%S*)")
  if not it then W("no web\n")return end
  local h,e=it.request(u)
  if not h then W("err "..tostring(e).."\n")return end
  local d=h.read()or""h.close()
  if f~=""then
    if V(A(f),d)then W("ok "..#d.."B\n")end
  else W(d:sub(1,2048))end
end
H=H.." dev send recv wget"
