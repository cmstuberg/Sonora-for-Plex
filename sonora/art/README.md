# Sonora art

- `sonora_icon.jpg`, `sonora_splash_screen.jpg`: the original artwork (Chris Stuberg). Not
  redrawn; everything else here is made from them.
- `icon-master.png`: the icon with its white background made transparent (`cutout.py`:
  white becomes transparency, so the orange glow keeps its look over any background; the
  object itself is untouched), cropped to the art, 827 px square, never upscaled.
- `Sonora.icns`: from the master with `../../tools/make-icns.sh` (16/32/48/128 for 10.4,
  plus 256/512 for 10.5). Every size is the full art scaled down.
- The splash is used as a high-resolution master: the app scales it down, or crops it
  (aspect fill, centred), to fit the window on whatever screen it's on.

Rebuild: `python cutout.py sonora_icon.jpg icon-master.png` (Pillow, NumPy, SciPy), then
`make-icns.sh icon-master.png Sonora.icns` on the quad.
