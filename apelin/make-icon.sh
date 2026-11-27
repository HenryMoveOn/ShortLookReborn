#!/bin/bash
# Writes the Settings row icon: a dark rounded square with the white card the banner
# shows, at 29, 58 and 87 pixels. Hand-written because this device has no image tool
# and a compiled helper cannot be executed here.
#
#   bash apelin/make-icon.sh Resources
#
set -eu

OUT_DIR="${1:?output directory}"
mkdir -p "$OUT_DIR"

BG_R=24 BG_G=24 BG_B=26
CARD_R=250 CARD_G=250 CARD_B=252
BAR_R=118 BAR_G=118 BAR_B=124

CRCTAB=()
for ((n = 0; n < 256; n++)); do
  c=$n
  for ((i = 0; i < 8; i++)); do
    if ((c & 1)); then c=$(((c >> 1) ^ 0xEDB88320)); else c=$((c >> 1)); fi
  done
  CRCTAB[n]=$c
done

CRC=0
crc_init() { CRC=0xFFFFFFFF; }
crc_byte() { CRC=$((((CRC >> 8) ^ CRCTAB[(CRC ^ $1) & 0xFF]) & 0xFFFFFFFF)); }
crc_text() {
  local i
  for ((i = 0; i < ${#1}; i++)); do
    crc_byte $(($(printf '%d' "'${1:$i:1}") & 255))
  done
}
crc_value() { echo $(((CRC ^ 0xFFFFFFFF) & 0xFFFFFFFF)); }

put_be32() {
  local v=$1 f=$2 esc
  printf -v esc '\\%03o\\%03o\\%03o\\%03o' \
    $(((v >> 24) & 255)) $(((v >> 16) & 255)) $(((v >> 8) & 255)) $((v & 255))
  printf '%b' "$esc" >>"$f"
}

in_rrect() {
  local x=$1 y=$2 x0=$3 x1=$4 y0=$5 y1=$6 r=$7
  ((x >= x0 && x < x1 && y >= y0 && y < y1)) || return 1
  local cx cy
  cx=$x
  cy=$y
  if ((x < x0 + r)); then cx=$((x0 + r)); elif ((x > x1 - r)); then cx=$((x1 - r)); fi
  if ((y < y0 + r)); then cy=$((y0 + r)); elif ((y > y1 - r)); then cy=$((y1 - r)); fi
  local dx=$((x - cx)) dy=$((y - cy))
  ((dx * dx + dy * dy <= r * r))
}

make_icon() {
  local W=$1
  local out=$2
  local H=$W
  local r1=$((W * 26 / 100))
  local cx0=$((W * 16 / 100)) cx1=$((W * 84 / 100))
  local cy0=$((H * 30 / 100)) cy1=$((H * 74 / 100))
  local r2=$((W * 9 / 100))
  local bx0=$((W * 25 / 100)) bx1=$((W * 68 / 100)) by0=$((H * 44 / 100)) by1=$((H * 49 / 100))
  local bx2=$((W * 55 / 100)) by2=$((H * 55 / 100)) by3=$((H * 60 / 100))
  local raw_len=$((W * (1 + 4 * W)))
  local zlib_len=$((2 + 5 + raw_len + 4))

  : >"$out"
  printf '\x89PNG\r\n\x1a\n' >>"$out"

  put_be32 13 "$out"
  printf 'IHDR' >>"$out"
  crc_init
  crc_text 'IHDR'
  put_be32 "$W" "$out"
  crc_byte $(((W >> 24) & 255)); crc_byte $(((W >> 16) & 255)); crc_byte $(((W >> 8) & 255)); crc_byte $((W & 255))
  put_be32 "$H" "$out"
  crc_byte $(((H >> 24) & 255)); crc_byte $(((H >> 16) & 255)); crc_byte $(((H >> 8) & 255)); crc_byte $((H & 255))
  printf '\x08\x06\x00\x00\x00' >>"$out"
  crc_byte 8; crc_byte 6; crc_byte 0; crc_byte 0; crc_byte 0
  put_be32 "$(crc_value)" "$out"

  put_be32 "$zlib_len" "$out"
  printf 'IDAT' >>"$out"
  crc_init
  crc_text 'IDAT'
  # zlib stream: no compression, one stored block, adler32 at the end.
  # (Not `printf -v _`: bash resets `_` to the last argument after every command,
  # which wrote the length as decimal text and left the PNG unreadable.)
  printf '\x78\x01\x01' >>"$out"
  crc_byte 0x78; crc_byte 0x01; crc_byte 0x01
  printf -v hdr '\\%03o\\%03o' $((raw_len & 255)) $(((raw_len >> 8) & 255))
  printf '%b' "$hdr" >>"$out"
  crc_byte $((raw_len & 255)); crc_byte $(((raw_len >> 8) & 255))
  printf -v hdr '\\%03o\\%03o' $((~raw_len & 255)) $(((~raw_len >> 8) & 255))
  printf '%b' "$hdr" >>"$out"
  crc_byte $((~raw_len & 255)); crc_byte $(((~raw_len >> 8) & 255))

  local a=1 b=0 x y v px esc row
  for ((y = 0; y < H; y++)); do
    row=''
    printf -v esc '\\%03o' 0
    row+=$esc
    a=$(((a + 0) % 65521))
    b=$(((b + a) % 65521))
    crc_byte 0
    for ((x = 0; x < W; x++)); do
      px_a=0
      px_r=$BG_R
      px_g=$BG_G
      px_b=$BG_B
      if in_rrect "$x" "$y" 0 "$W" 0 "$H" "$r1"; then
        px_a=255
        if in_rrect "$x" "$y" "$cx0" "$cx1" "$cy0" "$cy1" "$r2"; then
          px_r=$CARD_R
          px_g=$CARD_G
          px_b=$CARD_B
          if in_rrect "$x" "$y" "$bx0" "$bx1" "$by0" "$by1" 0 ||
            in_rrect "$x" "$y" "$bx0" "$bx2" "$by2" "$by3" 0; then
            px_r=$BAR_R
            px_g=$BAR_G
            px_b=$BAR_B
          fi
        fi
      fi
      for v in "$px_r" "$px_g" "$px_b" "$px_a"; do
        printf -v esc '\\%03o' "$v"
        row+=$esc
        a=$(((a + v) % 65521))
        b=$(((b + a) % 65521))
        crc_byte "$v"
      done
    done
    printf '%b' "$row" >>"$out"
  done

  local adler=$(((b << 16) | a))
  put_be32 "$adler" "$out"
  crc_byte $(((adler >> 24) & 255)); crc_byte $(((adler >> 16) & 255))
  crc_byte $(((adler >> 8) & 255)); crc_byte $((adler & 255))
  put_be32 "$(crc_value)" "$out"

  put_be32 0 "$out"
  printf 'IEND' >>"$out"
  crc_init
  crc_text 'IEND'
  put_be32 "$(crc_value)" "$out"
}

make_icon 29 "$OUT_DIR/icon.png"
make_icon 58 "$OUT_DIR/icon@2x.png"
make_icon 87 "$OUT_DIR/icon@3x.png"
ls -l "$OUT_DIR"/icon*.png