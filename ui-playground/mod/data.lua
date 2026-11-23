data:extend({
  {type="sprite",name="fabric-ui-eye",filename="__fabric-ui-playground__/graphics/eye-64.png",width=64,height=64,scale=0.5,flags={"gui-icon"}},
  {type="sprite",name="fabric-ui-brand",filename="__fabric-ui-playground__/graphics/fabric-white-56.png",
    width=56,height=56,scale=0.5,flags={"gui-icon"}},
  {type="selection-tool",name="fabric-ui-place",icon="__fabric-ui-playground__/graphics/fabric-56.png",
    icon_size=56,stack_size=1,flags={"only-in-cursor","not-stackable"},
    select={border_color={0.2,0.9,1},cursor_box_type="entity",mode={"any-tile"}},
    alt_select={border_color={0.2,0.9,1},cursor_box_type="entity",mode={"any-tile"}}},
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
})

data:extend({{type='sprite',name='fabric-ui-map-white',filename='__fabric-ui-playground__/graphics/map-white.png',width=64,height=64,scale=.5,flags={'gui-icon'}}})

data:extend({{type='sprite',name='fabric-ui-neighbors-white',filename='__fabric-ui-playground__/graphics/neighbors-white.png',width=64,height=64,scale=.5,flags={'gui-icon'}}})

for _,c in ipairs({'undo','redo','cut','copy','paste','clear-cursor','build','build-ghost','super-forced-build'})do data:extend{{type='custom-input',name='fabric-pg-'..c,key_sequence='',linked_game_control=c,consuming='none'}}end
