# Draft for Tiny Tapeout Discord (Hriduan to review before sending)

Hi all, sharing a hardening failure and fix in case it helps others on the IHP flow.

My gds run failed in OpenROAD GlobalPlacement with:

```
[ERROR GRT-0010] Instance _31316_ is not placed.
```

The instance is `sg13cmos5l_IOPadOut4mA` (pins `.c2p(_25972_)`, `.pad(_10499_)`). Tracing the nets in the synthesized netlist: `_25972_` is driven by `sg13cmos5l_IOPadOut16mA`, whose input is a buffer on `rst_n`. So ABC mapped two stages of reset buffering to IO pad cells, and global placement cannot place pad cells in core rows. The synthesis log shows `ABC RESULTS: sg13cmos5l_IOPadOut16mA cells: 1` and `sg13cmos5l_IOPadOut4mA cells: 1`.

Setup: LibreLane Yosys synthesis with the DELAY 4 ABC script (`buffer -c -N 10`, `upsize -c`, `dnsize -c`), synthesis libraries = sg13cmos5l stdcell liberty plus the sg13cmos5l IO liberty. The IO pad output cells have a logic function (c2p to pad) and no dont_use, and the default synth_exclude list does not name them, so timing-driven buffering can pick them as strong buffers.

Fix that worked for me: add the pad cells to EXTRA_EXCLUDED_CELLS in src/config.json (all 15 sg13cmos5l_IOPad* cells). Everything else in the config stays at the template values.

Question: should the PDK synth_exclude list cover the IOPad cells by default, or is EXTRA_EXCLUDED_CELLS the intended route?
