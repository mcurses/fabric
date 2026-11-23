-- Run against the copied Bay fixture with [Empty, Provider, Provider].
local api='fabric-v1'
local request='gui-row-stability'

local function inspect(player)
  local row=assert(player.gui.screen.fabric_ui_playground_row_79,'The Bay spine editor row must be open')
  local slots=assert(row.slots,'The Bay spine row must show its slots')
  local first=slots.children[1].children[2]
  local third_badge=slots.children[3].children[1]
  assert(first.tags.action=='slot_open' and first.tags.slot==1 and first.caption=='Empty')
  return row,first,third_badge
end

script.on_event({defines.events.on_robot_built_entity,defines.events.on_robot_mined_entity},function()
  if storage.settled then storage.callbacks=(storage.callbacks or 0)+1 end
end)

script.on_event(defines.events.on_tick,function(event)
  local player=game.connected_players[1]
  if not player then return end
  if not storage.started then
    local result=remote.call(api,'submit',player.index,request,{
      action='slot_apply',cell_id=1,ref_id=79,
      expected_assignments={[2]=7,[3]=7},assignments={[2]=7,[3]=6},
    })
    assert(result.status=='queued','Fixture should admit the exact Slot 3 replacement')
    storage.started=event.tick
    return
  end
  if not storage.settled then
    local result=remote.call(api,'status',player.index,request)
    assert(result.status~='failed',result.error)
    assert(event.tick-storage.started<300,'Withheld foreground queue did not release')
    if result.status~='settled' then return end
    storage.settled=event.tick
    storage.row,storage.button,storage.label=inspect(player)
    storage.tooltip=storage.label.tooltip
    return
  end
  local row,button,label=inspect(player)
  assert(storage.button.valid and row==storage.row and button==storage.button and label==storage.label,
    'Native construction replaced an unchanged Slot 1 button or its neighboring patch badge')
  if label.tooltip~=storage.tooltip then storage.tooltip_updated=true end
  if event.tick-storage.settled>=600 then
    assert((storage.callbacks or 0)>0,'No actual Factorio robot work ran during the stability window')
    assert(storage.tooltip_updated,'Slot 3 patch tooltip did not refresh in place')
    log('GUI_ROW_STABILITY_PASS')
    script.finish_test(true)
  end
end)
