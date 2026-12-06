-- E (and Escape) close Fabric's windows the way the game closes its own: one press closes the newest window, the
-- next press the one under it, the Edit window last. *"implement: dismiss edit modals with e key (not the fabric
-- controls, not the tab bar, not the instance status thing top right)"* (Max, 2026-12-06)
--
-- How: the newest Fabric window is the player's opened GUI (player.opened). The game then closes it on E or Escape
-- itself and raises on_gui_closed; a key typed into a text field stays in the field. A press is carried out as a click
-- on the window's own close button, so it does exactly what that button does (a refused click is refused here too).
--
-- The game also closes the opened GUI when the player opens an object (a chest) or another game window. That is no
-- press: the close is held until the same input either opens something else (then the Fabric window stays, and is
-- the opened GUI again once that window is closed) or is confirmed by E or Escape (custom inputs linked to the game's
-- controls). An unconfirmed close is carried out on the next tick.
local M={}

-- Windows with a title bar close button are closed by E. These have one or not, and are never closed by E: the Fabric
-- controls panel, the instance status at the top right, the stopped-work panel (it has its own ways on). The tab bar
-- lives in gui.top, not in gui.screen.
local KEEP={fabric_ui_controls=true,fabric_instance_status=true,fabric_loading=true}

local function close_button(frame)
  local bar=frame.titlebar
  local button=bar and bar.valid and bar.close_window
  return button and button.valid and button or nil
end
local function closable(element)
  return element and element.valid and element.type=='frame' and element.visible and not KEEP[element.name]
    and element.parent and element.parent.name=='screen' and element.get_mod()==script.mod_name and close_button(element)~=nil
end

-- Fabric's windows on screen, the newest last. A window is as new as the first time it was seen open; rebuilding it
-- under the same name keeps its place.
local function windows(player,state)
  local seen=state.dismiss_seen or {};local now={}
  state.dismiss_serial=state.dismiss_serial or 0
  for _,element in pairs(player.gui.screen.children) do
    if closable(element) then
      local serial=seen[element.name]
      if not serial then state.dismiss_serial=state.dismiss_serial+1;serial=state.dismiss_serial end
      now[element.name]=serial
    end
  end
  state.dismiss_seen=now
  local top,best=nil,-1
  for name,serial in pairs(now) do if serial>best then top,best=name,serial end end
  return top and player.gui.screen[top] or nil
end
M.top=windows

local function ours(player)
  if player.opened_gui_type~=defines.gui_type.custom then return nil end
  local element=player.opened
  return element and element.valid and element.object_name=='LuaGuiElement' and element.get_mod()==script.mod_name and element or nil
end

-- The newest Fabric window becomes the opened GUI, unless the player has an object or another game window open.
function M.sync(player,state)
  if not (player and player.valid and state) then return end
  local top=windows(player,state)
  local current=ours(player)
  if not top then
    if current and closable(current) then return end
    return
  end
  if player.opened_gui_type~=defines.gui_type.none and not current then return end
  if current==top then return end
  state.dismiss_switching=true
  pcall(function() player.opened=top end)
  state.dismiss_switching=nil
end

local function carry_out(player,state,click)
  local pending=state.dismiss_pending;state.dismiss_pending=nil
  if not pending then return end
  local frame=player.gui.screen[pending.name]
  -- The window was rebuilt or removed meanwhile: the close was Fabric's own, not a press.
  if not (frame and frame.valid and frame.index==pending.index and closable(frame)) then return end
  click{name=defines.events.on_gui_click,tick=game.tick,player_index=player.index,element=close_button(frame),
    button=defines.mouse_button_type.left,alt=false,control=false,shift=false}
  M.sync(player,state)
end

-- on_gui_closed. Returns true when the closed GUI was a Fabric window.
function M.closed(player,state,event,click)
  if not (player and state) or state.dismiss_switching then return false end
  if event.gui_type~=defines.gui_type.custom then
    -- An object or game window was closed: the Fabric window under it is the opened GUI again.
    if event.gui_type~=defines.gui_type.none then M.sync(player,state) end
    return false
  end
  local element=event.element
  if not closable(element) then return false end
  state.dismiss_pending={name=element.name,index=element.index,tick=game.tick}
  if state.dismiss_key==game.tick then carry_out(player,state,click) end
  return true
end

-- on_gui_opened: the player opened something else, so the Fabric window was replaced, not closed.
function M.opened(player,state,event)
  if not state or state.dismiss_switching then return end
  if event.gui_type==defines.gui_type.custom and event.element and closable(event.element) then return end
  state.dismiss_pending=nil
end

-- E or Escape was pressed.
function M.key(player,state,click)
  if not (player and state) then return end
  state.dismiss_key=game.tick
  local pending=state.dismiss_pending
  if pending and pending.tick==game.tick then carry_out(player,state,click) end
end

function M.tick(player,state,tick,click)
  local pending=state.dismiss_pending
  if pending and pending.tick<tick then carry_out(player,state,click) end
  if tick%10==7 then M.sync(player,state) end
end

return M
