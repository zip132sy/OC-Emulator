-- repl.lua - Lua REPL for MiniOS (disk plugin)
-- Install: copy to /plugins/repl.lua. Adds: lua.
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
H=H.." lua"
