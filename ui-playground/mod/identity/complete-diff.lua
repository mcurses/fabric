-- Identity is an optional compression of a complete structural diff.
-- Missing continuity produces remove/add, never a blocked or unknown result.
local D={}
function D.compute(baseline,live,api)
 local d={Added={},Removed={},Moved={},Changed={},Unresolved={},blocked=false,tick=api.tick}
 local replaced={}
 for id,r in pairs(live)do
  local old=baseline[id]
  local gap=old and (r.settings_unverified or r.wires_unverified or r.domain_unresolved
   or old.settings_unverified or old.wires_unverified or old.domain_unresolved
   or old.ghost and old.settings==nil
   or api.settings_gap(old.settings,r.settings) or api.wires_gap(old.wires,r.wires))
  -- Readout gaps cannot establish an unchanged object. Conservatively replace
  -- the represented object; do not invent missing settings or ask for acceptance.
  if gap or old and old.unit~=r.unit and (r.lineage_proven==false or r.unresolved==true)then
   replaced[id]=true;d.Removed[#d.Removed+1]=api.describe(old)
   d.Added[#d.Added+1]=api.describe(r)..' (replacement)'
  elseif not old then d.Added[#d.Added+1]=api.describe(r)..' (new)'
  else
   if old.position.x~=r.position.x or old.position.y~=r.position.y then d.Moved[#d.Moved+1]=api.describe(r)..' from '..api.pos(old)end
   if old.name~=r.name or old.direction~=r.direction or old.quality~=r.quality or old.ghost~=r.ghost
    or api.canonical(old.settings)~=api.canonical(r.settings)or api.canonical(old.wires)~=api.canonical(r.wires)then
    d.Changed[#d.Changed+1]=api.describe(r)..' direction/settings/prototype/wires/construction changed'
   end
  end
 end
 for id,r in pairs(baseline)do if not live[id]and not replaced[id]then d.Removed[#d.Removed+1]=api.describe(r)end end
 for _,k in ipairs{'Added','Removed','Moved','Changed'}do table.sort(d[k])end
 return d
end
return D
