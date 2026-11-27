#!/bin/bash
# Checks the PNGs apelin/make-icon.sh writes: signature, every chunk's CRC, the
# single stored zlib block with its adler32, and a coarse preview of the pixels.
# This device has no image tool and a compiled helper cannot run here, so a broken
# icon otherwise only shows up as a blank row in Settings.
#
#   bash apelin/check-icon.sh Resources
set -eu

DIR="${1:?icon directory}"

CRCTAB=()
for ((n = 0; n < 256; n++)); do
  c=$n
  for ((i = 0; i < 8; i++)); do
    if ((c & 1)); then c=$(((c >> 1) ^ 0xEDB88320)); else c=$((c >> 1)); fi
  done
  CRCTAB[n]=$c
done

fail() { echo "FAIL $(basename "$1"): $2"; exit 1; }

check_one() {
  local f=$1
  local -a b
  mapfile -t b < <(od -An -v -tu1 "$f" | tr -s ' ' '\n' | sed '/^$/d')
  local n=${#b[@]}

  local sig='137 80 78 71 13 10 26 10' i
  i=0
  for s in $sig; do
    (( b[i] == s )) || fail "$f" "bad signature at $i (${b[i]})"
    i=$((i + 1))
  done

  local pos=8 w=0 h=0 bd=0 ct=0 len type crc calc t
  local -a idat=()
  while (( pos < n )); do
    len=$(( (b[pos] << 24) | (b[pos+1] << 16) | (b[pos+2] << 8) | b[pos+3] ))
    type=$(printf '%b' "$(printf '\\%03o\\%03o\\%03o\\%03o' \
      "${b[pos+4]}" "${b[pos+5]}" "${b[pos+6]}" "${b[pos+7]}")")
    (( pos + 12 + len <= n )) || fail "$f" "chunk $type overruns the file"

    calc=0xFFFFFFFF
    for ((i = 0; i < 4; i++)); do
      t=${b[pos+4+i]}
      calc=$(( ((calc >> 8) ^ CRCTAB[(calc ^ t) & 0xFF]) & 0xFFFFFFFF ))
    done
    for ((i = 0; i < len; i++)); do
      t=${b[pos+8+i]}
      calc=$(( ((calc >> 8) ^ CRCTAB[(calc ^ t) & 0xFF]) & 0xFFFFFFFF ))
    done
    crc=$(( ((b[pos+8+len] << 24) | (b[pos+9+len] << 16) | (b[pos+10+len] << 8) | b[pos+11+len]) ))
    (( crc == ((calc ^ 0xFFFFFFFF) & 0xFFFFFFFF) )) || fail "$f" "bad CRC on $type"

    case $type in
      IHDR)
        w=$(( (b[pos+8] << 24) | (b[pos+9] << 16) | (b[pos+10] << 8) | b[pos+11] ))
        h=$(( (b[pos+12] << 24) | (b[pos+13] << 16) | (b[pos+14] << 8) | b[pos+15] ))
        bd=${b[pos+16]}
        ct=${b[pos+17]}
        ;;
      IDAT)
        for ((i = 0; i < len; i++)); do idat+=("${b[pos+8+i]}"); done
        ;;
    esac
    pos=$(( pos + 12 + len ))
  done

  (( bd == 8 && ct == 6 )) || fail "$f" "expected 8-bit RGBA, got depth=$bd type=$ct"
  (( w > 0 && h > 0 )) || fail "$f" "no IHDR"

  # The zlib stream make-icon.sh writes: one final stored block, then adler32.
  local m=${#idat[@]}
  (( idat[0] == 0x78 && idat[1] == 0x01 )) || fail "$f" "not a zlib stream"
  (( idat[2] == 1 )) || fail "$f" "expected one final stored block, got ${idat[2]}"
  local rlen=$(( idat[3] | (idat[4] << 8) ))
  local nlen=$(( idat[5] | (idat[6] << 8) ))
  (( nlen == (rlen ^ 0xFFFF) )) || fail "$f" "stored block length and its complement disagree"
  (( m == 7 + rlen + 4 )) || fail "$f" "IDAT is $m bytes, the stored block needs $((7 + rlen + 4))"
  (( rlen == h * (1 + 4 * w) )) || fail "$f" "stored block is $rlen bytes, expected $((h * (1 + 4 * w)))"

  local a=1 bb=0 v k
  for ((k = 7; k < 7 + rlen; k++)); do
    a=$(( (a + idat[k]) % 65521 ))
    bb=$(( (bb + a) % 65521 ))
  done
  local adler=$(( (bb << 16) | a ))
  local stored=$(( (idat[7+rlen] << 24) | (idat[8+rlen] << 16) | (idat[9+rlen] << 8) | idat[10+rlen] ))
  (( adler == stored )) || fail "$f" "adler32 mismatch"

  # Defilter (make-icon.sh only writes filter 0) and print one character per pixel.
  local x y stride=$((1 + 4 * w)) off r g bl al lum
  echo "== $(basename "$f") ${w}x${h} RGBA, ok"
  for ((y = 0; y < h; y++)); do
    local line=''
    off=$((7 + y * stride))
    (( idat[off] == 0 )) || fail "$f" "row $y uses filter ${idat[off]}"
    for ((x = 0; x < w; x++)); do
      r=${idat[off+1+4*x]}; g=${idat[off+2+4*x]}; bl=${idat[off+3+4*x]}; al=${idat[off+4+4*x]}
      if (( al < 128 )); then
        line+='.'
      else
        lum=$(( (r * 30 + g * 59 + bl * 11) / 100 ))
        if (( lum > 200 )); then line+='#'
        elif (( lum > 90 )); then line+='-'
        elif (( lum > 30 )); then line+='+'
        else line+=' '; fi
      fi
    done
    echo "$line"
  done
}

for f in "$DIR"/icon.png "$DIR"/icon@2x.png "$DIR"/icon@3x.png; do
  check_one "$f"
done
echo "all icons decode"
