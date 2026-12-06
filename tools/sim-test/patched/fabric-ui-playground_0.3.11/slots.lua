-- Slot definitions belong to a template; assignments belong to each reference.
-- Anchors are geometry, never a persistent entity-ID scheme.
local S=require('__fabric-ui-playground__/snapshots')
local ghosts=require('__fabric-ui-playground__/ghosts')
local C=require('__fabric-ui-playground__/components')
local Preview=require('__fabric-ui-playground__/world_preview')
local M={}
local R,clear_preview,picker_ui
function M.bind_picker(value) picker_ui=value end
function M.bind_preview(fn) clear_preview=fn end
function M.bind(value) R=value end
local function runtime() return R end
function M.has_slots(t,seen)
  if #(t.slot_definitions or {})>0 then return true end
  seen=seen or {};if seen[t.id] then return false end;seen[t.id]=true
  for _,ref in ipairs(t.committed_refs or {}) do
    if not ref.preview_only and M.has_slots(runtime().template(ref.template_id),seen) then return true end
  end
  return false
end
function M.anchor_exists(t,anchor)
  if not anchor then return false end
  for _,e in ipairs(t.snapshot.entities or {}) do
    if e.name==anchor.name and e.position.x==anchor.position.x and e.position.y==anchor.position.y and (e.direction or 0)==(anchor.direction or 0) then return true end
  end
  return false
end
-- An anchor names one object of its template by kind, spot and direction. When the player moves that object the
-- anchor follows it, instead of pointing at the empty spot and switching the slot off. It follows only where it is
-- clear which object is meant: all lost anchors of one kind fit the template again after one and the same shift,
-- or a single lost anchor has exactly one object of its kind and direction to go to. Otherwise nothing changes
-- and the slot row asks for a new anchor as before. Returns what followed and how many stay lost.
function M.reanchor(t)
  local function spot(name,p) return name..'@'..p.x..','..p.y end
  local groups,held={}, {}
  local function note(slot,anchor)
    if not anchor then return end
    if M.anchor_exists(t,anchor) then held[spot(anchor.name,anchor.position)]=true
    else groups[anchor.name]=groups[anchor.name] or {};table.insert(groups[anchor.name],{slot=slot,anchor=anchor}) end
  end
  for i,slot in ipairs(t.slot_definitions or {}) do note(i,slot.anchor) end
  note(0,t.slot_anchor)
  local moved,lost={},0
  for name,group in pairs(groups) do
    local free={}
    for _,e in ipairs(t.snapshot.entities or {}) do
      if e.name==name and not held[spot(name,e.position)] then free[#free+1]=e end
    end
    local function target(anchor,dx,dy)
      for _,e in ipairs(free) do
        if e.position.x==anchor.position.x+dx and e.position.y==anchor.position.y+dy and (e.direction or 0)==(anchor.direction or 0) then return e end
      end
    end
    local shifts={}
    for _,e in ipairs(free) do
      local dx,dy=e.position.x-group[1].anchor.position.x,e.position.y-group[1].anchor.position.y
      local fits=true
      for _,entry in ipairs(group) do if not target(entry.anchor,dx,dy) then fits=false;break end end
      if fits then shifts[#shifts+1]={dx,dy} end
    end
    if #shifts==1 then
      for _,entry in ipairs(group) do
        local a=entry.anchor
        local to={x=a.position.x+shifts[1][1],y=a.position.y+shifts[1][2]}
        moved[#moved+1]={slot=entry.slot,name=name,from={x=a.position.x,y=a.position.y},to=to}
        a.position=to
      end
    else
      lost=lost+#group
    end
  end
  table.sort(moved,function(a,b) return a.slot<b.slot end)
  return moved,lost
end
-- The sentence that tells the player which anchors followed.
function M.reanchor_text(t,moved)
  local slots,own={},false
  for _,m in ipairs(moved) do if m.slot==0 then own=true else slots[#slots+1]=tostring(m.slot) end end
  local parts={}
  if #slots>0 then parts[#parts+1]=(#slots==1 and 'the anchor of slot ' or 'the anchors of slots ')..table.concat(slots,', ') end
  if own then parts[#parts+1]='its own anchor as a slot template' end
  local m=moved[1]
  local dx,dy=m.to.x-m.from.x,m.to.y-m.from.y
  local way={}
  if dx~=0 then way[#way+1]=math.abs(dx)..(math.abs(dx)==1 and ' tile ' or ' tiles ')..(dx>0 and 'right' or 'left') end
  if dy~=0 then way[#way+1]=math.abs(dy)..(math.abs(dy)==1 and ' tile ' or ' tiles ')..(dy>0 and 'down' or 'up') end
  return '[Fabric] '..t.name..': '..table.concat(parts,' and ')..(#moved==1 and ' follows its object' or ' follow their objects')
    ..' to where '..(#moved==1 and 'it was' or 'they were')..' moved ('..m.name..', '..table.concat(way,' and ')..').'
end
-- A slot fill: a reference of t that stands in one of t's slots (ref.slot = the slot's key in t: its number, or
-- 'r<ref>.<key>' for a slot passed on by a reference). It is a reference like any other, with the same three
-- switches: part of t or context, hidden, ghosts or built. A fill that is part of t fixes the slot: every instance
-- builds it, and the slot is neither offered to t's instances nor passed on. A context fill only shows what could
-- stand there; the slot stays open. *"wir brauchen im Prinzip die gleichen Optionen wie für die References … Wenn
-- ich aber irgendwas da drin fest verankere, sodass es Teil vom Template ist … dann wird der Slot natürlich nicht
-- durchgereicht"* (Max, 2026-12-05)
---@return table|nil
function M.fill_ref(refs,key)
  if key==nil then return nil end
  for _,r in ipairs(refs or {}) do if r.slot~=nil and tostring(r.slot)==tostring(key) then return r end end
end
-- Whether t fills slot `key` itself (stored state; `refs` = t.children for the state being edited).
function M.fixed(t,key,refs)
  local r=M.fill_ref(refs or t.committed_refs,key);return r~=nil and not r.preview_only
end
-- Where slot `key` of t is, in t's own coordinates, and its definition (for compatibility), from the references
-- as they are being edited.
function M.locate(t,key,refs)
  refs=refs or t.children
  if type(key)=='number' then local slot=(t.slot_definitions or {})[key];return slot and slot.anchor,slot end
  local rid,inner=tostring(key):match('^r(%d+)%.(.+)$');rid=tonumber(rid);inner=tonumber(inner) or inner
  for _,ref in ipairs(refs or {}) do if ref.id==rid and ref.template_id then
    local host=runtime().template(ref.template_id);if not host then return nil end
    local anchor,def=M.locate(host,inner,host.committed_refs)
    if not anchor then return nil end
    return S.transform({entities={{name=anchor.name,position=anchor.position,direction=anchor.direction}}},ref).entities[1],def
  end end
end
-- Puts template `id` into slot `key` of the template being edited, or empties it (id 0 or nil). A new fill is
-- context, as a new reference is; one that replaces another keeps whether it was part of the template.
function M.fill(player,state,key,id)
  local R=runtime();local t=state.parent_template;if not t then return end
  local old=M.fill_ref(t.children,key)
  local before=old and R.reference_display(t,old)
  if old then for i,r in ipairs(t.children) do if r==old then table.remove(t.children,i);break end end end
  local made
  if id and id~=0 then
    local anchor,def=M.locate(t,key);local filler=R.template(id)
    if anchor and filler and filler.slot_anchor then
      local transform=M.transform({anchor=anchor},filler)
      made=R.make_ref{template_id=id,x=transform.x,y=transform.y,direction=transform.direction,preview_only=not old or old.preview_only,slot=key}
      t.children[#t.children+1]=made
    end
  end
  t.review_cache=nil
  clear_preview(state)
  if before=='built' or (made and R.reference_display(t,made)=='built') then R.render_editor(player,t,R.capture(t)) else R.underlay(player,t) end
  return made
end
-- Every slot a player of template t can fill: its own (key = its number), then the slots of each reference that is
-- part of it, passed on. A reference keeps one inside with ref.slots_kept[tostring(key)], and a slot t fills itself
-- (ref.slot_assignments) is decided there and not passed on. A passed slot's key is 'r<ref id>.<key inside>'; its
-- anchor is the inner anchor as it stands in t (turned with the reference), path the references down to it.
function M.list(t,seen)
  local out={}
  for i,slot in ipairs(t.slot_definitions or {}) do if not M.fixed(t,i) then
    out[#out+1]={key=i,name=slot.name or ('Slot '..i),anchor=slot.anchor,def=slot,path={},active=M.anchor_exists(t,slot.anchor)}
  end end
  seen=seen or {};if seen[t.id] then return out end;seen[t.id]=true
  local R=runtime();local refs,count,nth={}, {}, {}
  for _,ref in ipairs(t.committed_refs or {}) do
    if not ref.preview_only and ref.template_id and R.template(ref.template_id) then
      refs[#refs+1]=ref;count[ref.template_id]=(count[ref.template_id] or 0)+1
    end
  end
  for _,ref in ipairs(refs) do
    local inner=R.template(ref.template_id)
    nth[ref.template_id]=(nth[ref.template_id] or 0)+1
    local label=inner.name..(count[ref.template_id]>1 and (' '..nth[ref.template_id]) or '')
    for _,e in ipairs(M.list(inner,seen)) do
      if M.passed(ref,e.key) and not M.fixed(t,'r'..ref.id..'.'..e.key) then
        local anchor=e.anchor and S.transform({entities={{name=e.anchor.name,position=e.anchor.position,direction=e.anchor.direction}}},ref).entities[1]
        local path={ref};for _,r in ipairs(e.path) do path[#path+1]=r end
        out[#out+1]={key='r'..ref.id..'.'..e.key,inner=e.key,ref=ref.id,name=label..' · '..e.name,anchor=anchor,def=e.def,path=path,active=e.active,
          short=e.short or e.name,group=e.group and (label..' · '..e.group) or label}
      end
    end
  end
  seen[t.id]=nil
  return out
end
-- Whether a reference passes the slot `key` of its template on to whoever uses the template that holds it.
function M.passed(ref,key)
  return not (ref.slots_kept or {})[tostring(key)] and not (ref.slot_assignments or {})[key]
end
function M.entry(t,key)
  if type(key)=='number' then
    local slot=(t.slot_definitions or {})[key]
    return slot and {key=key,name=slot.name or ('Slot '..key),anchor=slot.anchor,def=slot,path={},active=M.anchor_exists(t,slot.anchor)}
  end
  for _,e in ipairs(M.list(t)) do if e.key==key then return e end end
end
-- The key a passed slot has inside reference `ref`, or nil when `key` does not go through it.
function M.inner_key(ref,key)
  if type(key)~='string' then return nil end
  local id,inner=key:match('^r(%d+)%.(.+)$')
  if tonumber(id)~=ref.id then return nil end
  inner=tonumber(inner) or inner
  return M.passed(ref,inner) and inner or nil
end
-- What fills template t's references, given what the user of t chose for its passed slots: for each reference id the
-- assignments inside it, and which key outside each of them answers to.
function M.split(t,assignments)
  local inner,outer={}, {}
  for _,ref in ipairs(t.committed_refs or {}) do
    local mine,map=nil,{}
    for key,id in pairs(assignments or {}) do
      local k=not M.fixed(t,key) and M.inner_key(ref,key)
      if k then mine=mine or S.copy(ref.slot_assignments or {});mine[k]=id;map[k]=key end
    end
    inner[ref.id]=mine or ref.slot_assignments;outer[ref.id]=map
  end
  return inner,outer
end
-- The transforms from a slot's filler into the template the slot is listed in, outermost first.
function M.chain(entry,filler)
  local out={};for _,r in ipairs(entry.path or {}) do out[#out+1]=r end
  out[#out+1]=M.transform(entry.def,filler)
  return out
end
local function live(host,slot) if slot.path then return slot.active end return M.anchor_exists(host,slot.anchor) end
function M.compatible(host,slot,filler)
  if not slot or not live(host,slot) then return false end
  if not filler or not filler.slot_eligible or not M.anchor_exists(filler,filler.slot_anchor) or M.has_slots(filler) then return false end
  local a,b=prototypes.entity[slot.anchor.name],prototypes.entity[filler.slot_anchor.name]
  slot=slot.def or slot -- a passed slot turns as its own template turns it: the anchor there decides
  return a and b and a.type==b.type and ((slot.anchor.direction or 0)-(filler.slot_anchor.direction or 0))%4==0
end
-- Why a template cannot fill a slot, in a player's words; nil when it can.
function M.incompatible_reason(host,slot,filler)
  if M.compatible(host,slot,filler) then return nil end
  if not slot then return 'the slot no longer exists' end
  if not live(host,slot) then return 'the slot\'s anchor object is no longer in '..host.name end
  if not filler then return 'the template no longer exists' end
  if not filler.slot_eligible then return filler.name..' is not marked as a slot template' end
  if not M.anchor_exists(filler,filler.slot_anchor) then return filler.name..' has lost its anchor object' end
  if M.has_slots(filler) then return filler.name..' has slots of its own' end
  local a,b=prototypes.entity[slot.anchor.name],prototypes.entity[filler.slot_anchor.name]
  if not (a and b and a.type==b.type) then return 'the anchors are different kinds of object ('..slot.anchor.name..' and '..filler.slot_anchor.name..')' end
  return 'the anchors face directions that no rotation of the template can match'
end
function M.transform(slot,filler)
  local rotation=((slot.anchor.direction or 0)-(filler.slot_anchor.direction or 0))%16
  local point=S.point(filler.slot_anchor.position,{direction=rotation})
  return {direction=rotation,x=slot.anchor.position.x-point.x,y=slot.anchor.position.y-point.y}
end
function M.layers(host,assignments,seen)
  local R=runtime();local out={}
  for i,slot in ipairs(host.slot_definitions or {}) do
    local id=assignments and not M.fixed(host,i) and assignments[i];local filler=id and R.template(id)
    if M.compatible(host,slot,filler) then
      local transform=M.transform(slot,filler)
      for _,layer in ipairs(R.layers(id,seen)) do out[#out+1]={snapshot=S.transform(layer.snapshot,transform),slot=i} end
    end
  end
  return out
end
function M.choices(host,slot)
  local result={}
  for _,t in ipairs(runtime().catalog()) do if M.compatible(host,slot,t) then result[#result+1]=t end end
  table.sort(result,function(a,b)return a.name:lower()<b.name:lower() end)
  return result
end
function M.can_configure(t,count,eligible)
  if not count or count%1~=0 or count<0 or count>32 then return false,'Choose between 0 and 32 slots.' end
  if count>0 and eligible then return false,'A template with slots cannot itself fill a slot.' end
  if t and (count>0 or not eligible) then
    local function used(refs)
      for _,ref in ipairs(refs or {}) do for _,id in pairs(ref.slot_assignments or {}) do if id==t.id then return true end end end
    end
    local reason='Remove this template from its slots before disabling slot eligibility or adding slots.'
    for _,host in ipairs(runtime().catalog()) do if used(host.children) or used(host.committed_refs) then return false,reason end end
    for _,cell in ipairs(runtime().store().cells) do if used(cell.items) then return false,reason end end
  end
  return true
end
function M.configure(t,count,eligible)
  local ok,reason=M.can_configure(t,count,eligible);assert(ok,reason)
  t.slot_definitions=t.slot_definitions or {}
  for i=#t.slot_definitions,count+1,-1 do table.remove(t.slot_definitions,i) end
  for i=#t.slot_definitions+1,count do t.slot_definitions[i]={name='Slot '..i} end
  t.slot_eligible=eligible or false
  local function prune(refs)
    for _,ref in ipairs(refs or {}) do if ref.template_id==t.id then
      -- Only number keys are t's own slots; 'r<ref>.<key>' is a slot passed on from one of its references.
      for i in pairs(ref.slot_assignments or {}) do if type(i)=='number' and i>count then ref.slot_assignments[i]=nil end end
    end end
  end
  for _,host in ipairs(runtime().catalog()) do prune(host.children);prune(host.committed_refs) end
  for _,cell in ipairs(runtime().store().cells) do prune(cell.items) end
end
-- A slot keeps the name the player gave it; only a name never given ("Slot 3") follows the slot's number.
local function renumber(t)
  for i,slot in ipairs(t.slot_definitions) do if not slot.named then slot.name='Slot '..i end end
end
function M.name(t,index)
  local slot=t and M.entry(t,index)
  return slot and slot.name or ('Slot '..index)
end
-- Everything that names a slot by its number follows when the numbers change: the previews, what every instance
-- and every template using this one fills into it, and the changes filed under it. map(old) gives the new number,
-- nil when the slot is gone.
local function renumber_uses(t,map)
  local previews={}
  for i,id in pairs(t.slot_previews or {}) do local j=map(i);if j then previews[j]=id end end
  t.slot_previews=previews
  local function refill(refs,map_key)
    for i=#(refs or {}),1,-1 do local ref=refs[i];if ref.slot~=nil then
      local j=map_key(ref.slot);if j==nil then table.remove(refs,i) else ref.slot=j end
    end end
  end
  local function own(k) if type(k)=='number' then return map(k) end return k end
  refill(t.children,own);refill(t.committed_refs,own)
  local function shift(refs)
    for _,ref in ipairs(refs or {}) do if ref.template_id==t.id then
      if ref.slot_assignments then
        local next_assignments={}
        for i,id in pairs(ref.slot_assignments) do local j=own(i);if j then next_assignments[j]=id end end
        ref.slot_assignments=next_assignments
      end
      for _,change in ipairs(ref.patches or {}) do if type(change.slot)=='number' and change.slot>0 then change.slot=map(change.slot) end end
    end end
  end
  for _,host in ipairs(runtime().catalog()) do shift(host.children);shift(host.committed_refs) end
  for _,cell in ipairs(runtime().store().cells) do shift(cell.items) end
  -- The same slot passed on by a template that holds t: its key there carries the number ('r<ref>.<number>').
  local function passed(id,map_key,seen)
    seen=seen or {};if seen[id] then return end;seen[id]=true
    for _,host in ipairs(runtime().catalog()) do
      local through={}
      for _,list in ipairs({host.children or {},host.committed_refs or {}}) do for _,ref in ipairs(list) do if ref.template_id==id then
        through[ref.id]=true
        if ref.slots_kept then
          local kept={};for k,v in pairs(ref.slots_kept) do local j=map_key(tonumber(k) or k);if j then kept[tostring(j)]=v end end
          ref.slots_kept=next(kept) and kept or nil
        end
      end end end
      if next(through) then
        local function outer(key)
          if type(key)~='string' then return key end
          local rid,inner=key:match('^r(%d+)%.(.+)$')
          if not (rid and through[tonumber(rid)]) then return key end
          local j=map_key(tonumber(inner) or inner);return j and ('r'..rid..'.'..j) or nil
        end
        local function remap(refs)
          for _,ref in ipairs(refs or {}) do if ref.template_id==host.id and ref.slot_assignments then
            local next_assignments={}
            for k,v in pairs(ref.slot_assignments) do local j=outer(k);if j then next_assignments[j]=v end end
            ref.slot_assignments=next_assignments
          end end
        end
        for _,other in ipairs(runtime().catalog()) do remap(other.children);remap(other.committed_refs) end
        refill(host.children,outer);refill(host.committed_refs,outer)
        for _,cell in ipairs(runtime().store().cells) do remap(cell.items) end
        passed(host.id,outer,seen)
      end
    end
  end
  passed(t.id,function(k) if type(k)=='number' then return map(k) end return k end)
end
function M.remove(t,index)
  assert(t.slot_definitions[index],'Missing slot')
  table.remove(t.slot_definitions,index)
  renumber(t)
  renumber_uses(t,function(i) if i~=index then return i>index and i-1 or i end end)
end
-- Moving a slot changes its number only: its anchor, what fills it and its changes go with it.
function M.move(t,index,to)
  local slots=t.slot_definitions or {}
  assert(slots[index] and slots[to],'Missing slot')
  -- The slot leaves its place and is put in at the new one; the slots between close up (a drag over several places).
  table.insert(slots,to,table.remove(slots,index))
  renumber(t)
  renumber_uses(t,function(i)
    if i==index then return to end
    if index<to and i>index and i<=to then return i-1 end
    if index>to and i>=to and i<index then return i+1 end
    return i
  end)
end
function M.rename(t,index,name)
  local slot=assert((t.slot_definitions or {})[index],'Missing slot')
  name=(name or ''):match('^%s*(.-)%s*$')
  if name=='' then slot.named=nil;slot.name='Slot '..index else slot.named=true;slot.name=name:sub(1,40) end
end
function M.seed()
  local R=runtime();local db=R.store();if db.slots_schema==3 then return end
  for _,t in ipairs(R.catalog()) do
    t.slot_definitions=t.slot_definitions or {}
    if not db.slots_schema and t.source_label=='Bay spine' then M.configure(t,3,false) end
    -- Imported station templates already have an unambiguous physical anchor.
    local source=(t.source_label or ''):gsub('%[[^%]]+%]',''):match('^%s*(.-)%s*$')
    local station=source=='HT solid request' or source=='HT solid provider'
    if not station then t.slot_eligible=false end
    if station and #(t.slot_definitions or {})==0 then
      local stops={}
      for _,e in ipairs(t.snapshot.entities or {}) do local proto=prototypes.entity[e.name];if proto and proto.type=='train-stop' then stops[#stops+1]=e end end
      if #stops==1 then t.slot_eligible=true;t.slot_anchor={name=stops[1].name,position=S.copy(stops[1].position),direction=stops[1].direction or 0} end
    end
  end
  for _,t in ipairs(R.catalog()) do
    local source=(t.source_label or ''):gsub('%[[^%]]+%]',''):match('^%s*(.-)%s*$')
    if source=='HT solid request' then t.name='Bayspine Requester';t.icon='item/requester-chest'
    elseif source=='HT solid provider' then t.name='Bayspine Provider';t.icon='item/passive-provider-chest' end
  end
  db.slots_schema=3
end
function M.picker(player,state,id,index)
  local ref;for _,r in ipairs(state.items) do if r.id==id then ref=r end end
  if not ref then return end
  local host=runtime().template(ref.template_id)
  local slot=M.entry(host,index)
  local target=state.camera_area
  local focus
  if target and not state.parent_template and slot and slot.anchor then
    local anchor=S.point(slot.anchor.position,ref)
    focus={x=target.center.x+anchor.x,y=target.center.y+anchor.y}
    if not S.inside(focus,target.bounds) then focus=nil end
  end
  picker_ui.picker(player,state,{id=id,slot=index,catalog=M.choices(host,slot),focus=focus})
end
-- Author previews never enter committed layers or instance assignments.
local function author_host(t)
  local host={snapshot={entities={}}}
  if t.area then
    for _,slot in ipairs(t.slot_definitions or {}) do
      if slot.anchor and S.find(runtime().store().collection_surface,slot.anchor,t.area.center) then
        host.snapshot.entities[#host.snapshot.entities+1]=slot.anchor
      end
    end
  end
  return host
end
function M.author_layers(t,assignments)
  local host=author_host(t);host.slot_definitions=t.slot_definitions
  return M.layers(host,assignments or t.slot_previews)
end
function M.author_picker(player,state,index)
  local t=state.parent_template;local slot=t and t.slot_definitions[index]
  if not slot or not slot.anchor then return end
  picker_ui.picker(player,state,{author=true,id=t.id,slot=index,catalog=M.choices(author_host(t),slot)})
end
function M.author_select(player,state,index,id)
  local t=state.parent_template;local slot=t and t.slot_definitions[index]
  if not slot or not M.compatible(author_host(t),slot,runtime().template(id)) then return end
  M.fill(player,state,index,id)
end
function M.highlight_anchor(player,state,index)
  clear_preview(state)
  local t=state.parent_template;if not t or not t.area then return end
  local anchor=index==0 and t.slot_anchor or (t.slot_definitions[index] or {}).anchor
  local entity=anchor and S.find(runtime().store().collection_surface,anchor,t.area.center)
  state.highlight_objects={}
  local function outline(box,color)
    state.highlight_objects[#state.highlight_objects+1]=rendering.draw_rectangle{surface=player.surface,
      left_top=box.left_top,right_bottom=box.right_bottom,color=color,width=3,filled=false,draw_on_ground=false,players={player.index}}
  end
  local fill=index>0 and M.fill_ref(t.children,index)
  for _,layer in ipairs(fill and runtime().layers(fill.template_id) or {}) do do
    for _,e in ipairs(S.transform(layer.snapshot,fill).entities or {}) do
      local box=prototypes.entity[e.name].selection_box
      local p={x=t.area.center.x+e.position.x,y=t.area.center.y+e.position.y}
      outline({left_top={x=p.x+box.left_top.x,y=p.y+box.left_top.y},right_bottom={x=p.x+box.right_bottom.x,y=p.y+box.right_bottom.y}},{0.2,0.8,1,1})
    end
  end end
  if entity then outline(entity.bounding_box,{0.1,1,0.2,1}) end
end
function M.preview_drafts(player,state,hover)
  clear_preview(state)
  local target=state.parent_template and state.parent_template.area or state.camera_area
  if not target then return end
  local db=runtime().store()
  local robot_world=not state.parent_template and db.build_mode=='robots' and player.surface==db.world_surface
  if robot_world then
    state.slot_preview_objects={}
    state.slot_preview_mode=Preview.mode(player)
  else
    state.preview_ghosts={}
  end
  for _,ref in ipairs(state.items or {}) do
    local draft=state.pending_slots and state.pending_slots[ref.id]
    if draft or (hover and hover.id==ref.id) then
      local assignments=S.copy(draft and draft.assignments or ref.slot_assignments or {})
      if hover and hover.id==ref.id then assignments[hover.slot]=hover.preview_slot~=0 and hover.preview_slot or nil end
      local host=runtime().template(ref.template_id)
      local applied=ref.slot_assignments or {}
      for _,layer in ipairs(M.layers(host,assignments)) do
        if robot_world then
          if assignments[layer.slot]~=applied[layer.slot] then
            Preview.draw(player,state.slot_preview_objects,state.slot_preview_mode,
              S.transform(layer.snapshot,ref),target.center,{slot=layer.slot,reference=ref.id})
          end
        else
          for _,ghost in ipairs(ghosts.show(player.surface,S.transform(layer.snapshot,ref),target.center)) do state.preview_ghosts[#state.preview_ghosts+1]=ghost end
        end
      end
    end
  end
  if state.parent_template then runtime().preview_conflicts(state.parent_template) end
end
function M.draft(player,state,id,index,value)
  local ref;for _,r in ipairs(state.items or {}) do if r.id==id then ref=r end end
  if not ref then return end
  state.pending_slots=state.pending_slots or {}
  local draft=state.pending_slots[id]
  if not draft then
    local original=ref.slot_assignments or {}
    draft={assignments=S.copy(original),expected_assignments=S.copy(original)}
  end
  draft.assignments[index]=value~=0 and value or nil
  state.pending_slots[id]=draft
  if helpers.table_to_json(draft.assignments)==helpers.table_to_json(ref.slot_assignments or {}) then state.pending_slots[id]=nil end
  M.preview_drafts(player,state)
end
function M.preview(player,state,tags)
  clear_preview(state)
  local R=runtime();local db=R.store()
  if tags.author then
    local t=state.parent_template;if not t or t.id~=tags.id then return end
    local assignments=S.copy(t.slot_previews or {});assignments[tags.slot]=tags.preview_slot
    R.underlay(player,t,assignments)
    state.author_hover=true
    return
  end
  if tags.preview_create then
    local w,h=db.world_width,db.world_height
    local center={x=math.floor((player.position.x+w/2)/w)*w,y=math.floor((player.position.y+h/2)/h)*h}
    state.preview_ghosts=ghosts.show(player.surface,R.flatten(db.world_origin),center);return
  end
  M.preview_drafts(player,state,tags)
end
function M.pick(player,state,slot)
  local t=state.parent_template;if not t then return end
  state.anchor_pick={template_id=t.id,slot=slot}
  local panel=player.gui.screen.fabric_ui_metadata;if panel then panel.visible=false end
  -- No window of its own: the anchor button in the Edit Template window shows that a click on the map is awaited.
  local old=player.gui.screen.fabric_anchor_prompt;if old then old.destroy() end
  pcall(function() player.create_local_flying_text{text=(slot>0 and M.name(t,slot) or 'Template')..' anchor: click an object of this template',create_at_cursor=true} end)
end
-- A click on the map can land on something that is not the template's own while an own object stands on the same
-- spot: a preview ghost lying over it, an object of a reference or of the base grid. The player then means the
-- own object, never the other one. *"wenn zwei Sachen auf der gleichen Stelle sind und eins davon ist der Preview,
-- dann meine ich nie das Preview"* (Max, 2026-11-29)
function M.own_under(t,entity)
  if not entity or not entity.valid or not t or not t.area then return entity end
  local area=t.area;local sf=runtime().store().collection_surface
  if entity.surface~=sf then return entity end
  local excluded=runtime().not_own(t)
  -- A ghost of the player's own force is the template's own (a base grid's link roboport, link_ports.lua).
  local foreign=(entity.type=='entity-ghost' and entity.force.name=='Fabric Preview') or excluded[S.entity_key(entity)]
  if not foreign then return entity end
  local wanted=entity.type=='entity-ghost' and entity.ghost_name or entity.name
  local best
  for _,e in pairs(sf.find_entities_filtered{position=entity.position}) do
    if e.valid and not (e.type=='entity-ghost' and e.force.name=='Fabric Preview') and e.name~='fabric-editor-power' and not excluded[S.entity_key(e)] and S.inside(e.position,area.edit_bounds) then
      if e.name==wanted or (e.type=='entity-ghost' and e.ghost_name==wanted) then return e end
      best=best or e
    end
  end
  return best or entity
end
function M.select(player,state,entity)
  local pick=state.anchor_pick;if not pick then return false end
  local t=runtime().template(pick.template_id)
  entity=M.own_under(t,entity)
  if not entity or not entity.valid or entity.type=='entity-ghost' or entity.surface~=runtime().store().collection_surface or not S.inside(entity.position,t.area.edit_bounds) then
    player.print('Nothing of this template stands there. Click an object of this template.');return false
  end
  if runtime().not_own(t)[S.entity_key(entity)] then player.print('That belongs to a reference or the base grid. Click an object of this template.');return false end
  local anchor={name=entity.name,position={x=entity.position.x-t.area.center.x,y=entity.position.y-t.area.center.y},direction=entity.direction}
  if pick.slot==0 then t.slot_anchor=anchor else t.slot_definitions[pick.slot].anchor=anchor end
  state.anchor_pick=nil;player.opened=nil
  local prompt=player.gui.screen.fabric_anchor_prompt;if prompt then prompt.destroy() end
  local panel=player.gui.screen.fabric_ui_metadata;if panel then panel.visible=true;panel.bring_to_front() end
  return t.id
end
function M.cancel(player,state)
  state.anchor_pick=nil
  local prompt=player.gui.screen.fabric_anchor_prompt;if prompt then prompt.destroy() end
  local panel=player.gui.screen.fabric_ui_metadata;if panel then panel.visible=true;panel.bring_to_front() end
end
return M
