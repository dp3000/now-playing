# These settings are evaluated by dmgbuild. Only the app and the shortcut are visible.
format = "UDZO"
filesystem = "HFS+"
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
background = defines["background"]
window_rect = ((230, 160), (592, 376))
icon_size = 112
text_size = 14
icon_locations = {"Now Playing.app": (132, 184), "Applications": (460, 184)}
