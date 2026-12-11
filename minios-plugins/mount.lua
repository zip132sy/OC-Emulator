-- mount.lua - volume switching for MiniOS (disk toolkit)
-- Install: copy to /toolkits/mount.lua. Adds: mount.
-- Lives outside the 4KB EEPROM because the core only needs the boot volume.
D.mount=function(a)
  a=a:gsub("%s",""):lower()
  if a==""then
    W("ram\n")
    for ad,t in component.list()do
      if t=="filesystem"then
        local v=component.proxy(ad)
        W(ad.." "..(v.getLabel()or"").."\n")
      end
    end
    return
  end
  if a=="ram"then fs=ram P="/"W("RAM\n")return end
  local v,n
  for x,t in component.list()do
    if t=="filesystem"and x:sub(1,#a)==a then v=component.proxy(x)n=(n or 0)+1 end
  end
  if not v then W("no fs\n")return end
  if n>1 then W("amb\n")return end
  fs=v P="/"W("ok\n")
end
