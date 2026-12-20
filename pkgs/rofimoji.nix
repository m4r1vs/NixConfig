{
  rofimoji,
  python3,
  apple-color-emoji,
}:
# Filter out newer Unicode emojis (e.g. Emoji 18.0) that Apple Color Emoji does not ship
# glyphs for yet, avoiding tofu/question-mark boxes on macOS and pixelated fallback on NixOS.
rofimoji.overrideAttrs (oldAttrs: {
  postInstall =
    (oldAttrs.postInstall or "")
    + ''
      ${python3}/bin/python3 - \
        "${apple-color-emoji}/share/fonts/truetype/AppleColorEmoji.ttf" \
        "$out"/lib/python*/site-packages/picker/data/emojis_*.csv <<'PY'
      import pathlib, struct, sys

      def read_cmap(ttf_path):
          data = pathlib.Path(ttf_path).read_bytes()
          num_tables = struct.unpack_from(">H", data, 4)[0]
          cmap_off = None
          for i in range(num_tables):
              tag, _chk, off, _length = struct.unpack_from(">4sIII", data, 12 + i * 16)
              if tag == b"cmap":
                  cmap_off = off
                  break
          assert cmap_off is not None, "TTF missing cmap table"
          _ver, num_sub = struct.unpack_from(">HH", data, cmap_off)
          cps = set()
          for i in range(num_sub):
              _plat, _enc, sub_off = struct.unpack_from(">HHI", data, cmap_off + 4 + i * 8)
              off = cmap_off + sub_off
              fmt = struct.unpack_from(">H", data, off)[0]
              if fmt == 12:
                  num_groups = struct.unpack_from(">I", data, off + 12)[0]
                  for g in range(num_groups):
                      start, end, glyph = struct.unpack_from(">III", data, off + 16 + g * 12)
                      for cp in range(start, end + 1):
                          if glyph + (cp - start) != 0:
                              cps.add(cp)
              elif fmt == 4:
                  seg_count = struct.unpack_from(">H", data, off + 6)[0] // 2
                  end_codes = struct.unpack_from(f">{seg_count}H", data, off + 14)
                  start_codes = struct.unpack_from(f">{seg_count}H", data, off + 16 + 2 * seg_count)
                  id_deltas = struct.unpack_from(f">{seg_count}h", data, off + 16 + 4 * seg_count)
                  id_ro_off = off + 16 + 6 * seg_count
                  id_ros = struct.unpack_from(f">{seg_count}H", data, id_ro_off)
                  for s in range(seg_count):
                      if start_codes[s] == 0xFFFF:
                          continue
                      for cp in range(start_codes[s], end_codes[s] + 1):
                          if id_ros[s] == 0:
                              gid = (cp + id_deltas[s]) & 0xFFFF
                          else:
                              addr = id_ro_off + 2 * s + id_ros[s] + 2 * (cp - start_codes[s])
                              gid = struct.unpack_from(">H", data, addr)[0]
                              if gid != 0:
                                  gid = (gid + id_deltas[s]) & 0xFFFF
                          if gid != 0:
                              cps.add(cp)
          return cps

      cmap = read_cmap(sys.argv[1])
      assert len(cmap) > 1000, f"Unexpectedly small AppleColorEmoji cmap: {len(cmap)}"
      ignore_cp = {0x200D, 0xFE0F, 0xFE0E, 0x20E3}
      removed = 0
      for csv_arg in sys.argv[2:]:
          p = pathlib.Path(csv_arg)
          kept = []
          for line in p.read_text(encoding="utf-8").splitlines(keepends=True):
              stripped = line.strip()
              if stripped and " " in stripped:
                  ch = stripped.split(" ", 1)[0]
                  if any(ord(c) not in ignore_cp and ord(c) not in cmap for c in ch):
                      removed += 1
                      continue
              kept.append(line)
          p.write_text("".join(kept), encoding="utf-8")
      print(f"Filtered {removed} unsupported emojis from rofimoji data files")
      PY
    '';
})
