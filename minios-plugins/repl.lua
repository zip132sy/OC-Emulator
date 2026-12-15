-- repl.lua - Lua REPL for MiniOS (disk toolkit)
-- Install: copy to /toolkits/repl.lua. Adds: lua.
local function TR(en, zh, ...)
  local s = LANG == "zh" and zh or en
  if select("#", ...) > 0 then return string.format(s, ...) end
  return s
end
D.lua=function()
  while 1 do
    W("lua> ")local s=I()
    if s=="quit"then break end
    local f,e=load("return "..s)
    if not f then f,e=load(s)end
    if f then
      local o,r=pcall(f)
      if o then W(tostring(r))else W("err "..tostring(r))end
    else W("err "..tostring(e))end
    W("\n")
  end
end
