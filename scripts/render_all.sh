#!/bin/zsh
# Apply mountain LUTs to FX30 S-Log3 clips. Output: HEVC 10-bit Rec.709, 80 Mbit/s.
set -e
cd "${0:A:h}/.."
SRC=/Volumes/Untitled/PRIVATE/M4ROOT/CLIP
mkdir -p renders
rm -f renders/test.mp4

# per-clip exposure offset in stops (applied in log space before the LUT)
typeset -A EXPO
EXPO=(3319 0 3325 0 3326 0 3331 0.6)

for id in 3319 3325 3326 3331; do
  O=$(python3 -c "print(round(${EXPO[$id]}*78.72/876,5))")
  for look in Alpenglow Nordic_Moody Film_Summit Clean_Alpine; do
    out="renders/fx30_${id}_${look}.mp4"
    echo "== $out"
    ffmpeg -hide_banner -v error -y -i "$SRC/fx30_$id.MP4" -map 0:v:0 -map 0:a:0 \
      -vf "scale=in_color_matrix=bt709:in_range=tv:out_range=pc,format=rgb48le,lutrgb=r=val+maxval*$O:g=val+maxval*$O:b=val+maxval*$O,lut3d=file=luts/FX30_SLog3_$look.cube:interp=tetrahedral,scale=out_color_matrix=bt709:in_range=pc:out_range=tv,format=p010le,setparams=color_primaries=bt709:color_trc=bt709:colorspace=bt709:range=tv" \
      -c:v hevc_videotoolbox -profile:v main10 -b:v 80M -tag:v hvc1 \
      -c:a aac -b:a 256k -movflags +faststart "$out"
  done
done
echo ALL DONE
