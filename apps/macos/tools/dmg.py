# Executed by dmgbuild. Coordinates are Finder points, measured from the top left.
files = [defines["app"]]
symlinks = {"Applications": "/Applications"}
icon = defines["app"] + "/Contents/Resources/Lightspeed.icns"
background = defines["art"] + "/background.png"
window_rect = ((200, 140), (660, 370))
icon_locations = {"Lightspeed.app": (172, 205), "Applications": (488, 205)}
icon_size = 112
text_size = 14
