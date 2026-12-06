data:extend({
  {type="sprite",name="fabric-ui-eye",filename="__fabric-ui-playground__/graphics/eye-64.png",width=64,height=64,scale=0.5,flags={"gui-icon"}},
  {type="sprite",name="fabric-ui-brand",filename="__fabric-ui-playground__/graphics/fabric-white-56.png",
    width=56,height=56,scale=0.5,flags={"gui-icon"}},
  {type="selection-tool",name="fabric-ui-place",icon="__fabric-ui-playground__/graphics/fabric-56.png",
    icon_size=56,stack_size=1,flags={"only-in-cursor","not-stackable"},
    select={border_color={0.2,0.9,1},cursor_box_type="entity",mode={"any-tile"}},
    alt_select={border_color={0.2,0.9,1},cursor_box_type="entity",mode={"any-tile"}}},
  -- Selects hand-built objects of an instance to stitch them into a template.
  {type="selection-tool",name="fabric-ui-select",icon="__fabric-ui-playground__/graphics/fabric-56.png",
    icon_size=56,stack_size=1,flags={"only-in-cursor","not-stackable"},hidden=true,
    select={border_color={1,0.75,0.2},cursor_box_type="entity",mode={"any-entity"}},
    alt_select={border_color={1,0.75,0.2},cursor_box_type="entity",mode={"any-entity"}}},
  {type="sprite",name="fabric-ui-stitch",filename="__fabric-ui-playground__/graphics/stitch-64.png",
    width=64,height=64,scale=0.5,flags={"gui-icon"}},
  {
    type="shortcut",name="fabric-ui-library",action="lua",
    localised_name={"shortcut-name.fabric-ui-library"},
    order="b[blueprints]-z[fabric]",style="default",
    icon="__fabric-ui-playground__/graphics/fabric-56.png",icon_size=56,
    small_icon="__fabric-ui-playground__/graphics/fabric-24.png",small_icon_size=24,
  },
  {type="custom-input", name="fabric-ui-reload", key_sequence="CONTROL + SHIFT + R", consuming="none"},
  {type="custom-input", name="fabric-ui-open", key_sequence="CONTROL + SHIFT + U", consuming="none"},
  {type="custom-input", name="fabric-ui-screenshot", key_sequence="CONTROL + SHIFT + P", consuming="none"},
  -- Move the offset of a reference while the "Reference a Template" window is open.
  {type="custom-input", name="fabric-placement-left", key_sequence="LEFT", consuming="none"},
  {type="custom-input", name="fabric-placement-right", key_sequence="RIGHT", consuming="none"},
  {type="custom-input", name="fabric-placement-up", key_sequence="UP", consuming="none"},
  {type="custom-input", name="fabric-placement-down", key_sequence="DOWN", consuming="none"},
  -- A left click on a refused piece's ghost, where two references want the same ground: keep that piece.
  {type="custom-input", name="fabric-keep-piece", key_sequence="", linked_game_control="open-gui", consuming="none"},
  -- E (the character screen) and Escape (the menu) as bound by the player: a Fabric window the game closed on one of
  -- them is closed like its close button (dismiss.lua).
  {type="custom-input", name="fabric-dismiss-character", key_sequence="", linked_game_control="open-character-gui", consuming="none"},
  {type="custom-input", name="fabric-dismiss-menu", key_sequence="", linked_game_control="toggle-menu", consuming="none"},
})

data:extend({{type='sprite',name='fabric-ui-map-white',filename='__fabric-ui-playground__/graphics/map-white.png',width=64,height=64,scale=.5,flags={'gui-icon'}}})

data:extend({{type='sprite',name='fabric-ui-neighbors-white',filename='__fabric-ui-playground__/graphics/neighbors-white.png',width=64,height=64,scale=.5,flags={'gui-icon'}}})

for _,c in ipairs({'undo','redo','cut','copy','paste','clear-cursor','build','build-ghost','super-forced-build'})do data:extend{{type='custom-input',name='fabric-pg-'..c,key_sequence='',linked_game_control=c,consuming='none'}}end

-- Invisible power source for the origin grid that the template editor builds under a template.
data:extend({{
  type='electric-energy-interface',name='fabric-editor-power',hidden=true,
  icon='__fabric-ui-playground__/graphics/fabric-56.png',icon_size=56,
  flags={'not-on-map','not-blueprintable','not-deconstructable','placeable-off-grid','hide-alt-info','not-flammable'},
  selectable_in_game=false,collision_mask={layers={}},
  collision_box={{-0.1,-0.1},{0.1,0.1}},selection_box={{-0.1,-0.1},{0.1,0.1}},
  energy_source={type='electric',usage_priority='primary-output',buffer_capacity='10GJ',input_flow_limit='0W',output_flow_limit='10GW'},
  energy_production='10GW',energy_usage='0W',
}})
