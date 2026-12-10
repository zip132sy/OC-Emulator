-- files.lua - cp / mv for MiniOS (disk plugin)
-- Install: copy to /plugins/files.lua. Adds: cp, mv.
D.cp=function(a)
  local s,d=a:match("(%S+)%s+(%S+)")
  local t=s and R(A(s))
  if not t then W("cp a b\n")return end
  if not V(A(d),t)then W("err\n")end
end
D.mv=function(a)
  local s,d=a:match("(%S+)%s+(%S+)")
  if not s then W("mv a b\n")return end
  if fs.rename and fs.rename(A(s),A(d))then return end
  local t=R(A(s))
  if t and V(A(d),t)and fs.remove(A(s))then return end
  W("err\n")
end
H=H.." cp mv"
