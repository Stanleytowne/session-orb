"""Finder layout for dmgbuild. Coordinates match RenderInstaller.swift."""

from pathlib import Path

stage = Path(defines["stage"])
app = stage / "SessionOrb.app"
format = "UDZO"
filesystem = "HFS+"
files = [str(app)]
symlinks = {"Applications": "/Applications"}
icon = str(app / "Contents/Resources/SessionOrb.icns")
background = str(stage / "installer.png")
window_rect = ((180, 140), (640, 368))
icon_locations = {"SessionOrb.app": (164, 164), "Applications": (476, 164)}
icon_size = 100
text_size = 13
