-- mount.lua - volume switching for MiniOS (disk toolkit)
-- Install: copy to /toolkits/mount.lua. Adds: mount.
-- Lives outside the 4KB EEPROM because the core only needs the boot volume.
-- A switched volume is stored as the EEPROM boot address, so the next boot
-- keeps using it (that is how extensions on an add-on disk stay active).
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
  local v,n,ad
  for x,t in component.list()do
    if t=="filesystem"and x:sub(1,#a)==a then v=component.proxy(x)ad=x n=(n or 0)+1 end
  end
  if not v then W("no fs\n")return end
  if n>1 then W("amb\n")return end
  fs=v P="/"
  -- Store the choice as the boot volume so the next boot reuses this device
  local ok,r=false,false
  local e=component.list("eeprom")()
  if e then ok,r=pcall(component.invoke,e,"setData",ad)end
  W(ok and r~=false and"ok\n"or"ok (vol not saved)\n")
end
