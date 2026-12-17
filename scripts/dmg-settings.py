# Settings loaded by dmgbuild. Positions are measured from the top-left of the window.
from pathlib import Path

app = Path(defines["app"])
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/AppIcon.icns")

background = defines["background"]
window_rect = ((160, 160), (700, 410))
icon_locations = {app.name: (180, 202), "Applications": (520, 202)}
icon_size = 112
text_size = 13
default_view = "icon-view"
show_toolbar = False
show_sidebar = False
show_pathbar = False
show_status_bar = False
show_tab_view = False
format = "UDZO"
