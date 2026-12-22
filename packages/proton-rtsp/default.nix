# Proton-RTSP (proton: the flake's package) with two changes for VRChat:
#
# - An FFmpeg that can decode H.264 in software. Proton takes FFmpeg from the
#   Steam client, whose H.264 decoder does not open, so web videos fail to play.
# - ntdll.so with ntdll-spawn-no-fork.patch. Wine starts a process with two
#   fork()s, which copy the page tables of the whole game: VRChat froze for 0.3 s
#   at every video lookup. ntdll.so is prebuilt, from the source of exactly this
#   release in Valve's SDK container (steamrt4/sdk/x86_64:4.0.20260331.220802-0).
#   Another release needs a rebuild, the assert below is there for that.
{
  lib,
  stdenv,
  ffmpeg_4,
  nasm,
  patchelf,
  proton,
}:
let
  ffmpeg = stdenv.mkDerivation {
    pname = "ffmpeg-proton-h264";
    inherit (ffmpeg_4) version src;
    nativeBuildInputs = [ nasm patchelf ];
    enableParallelBuilding = true;
    configureFlags = [
      "--enable-shared"
      "--disable-static"
      "--disable-everything"
      "--disable-programs"
      "--disable-doc"
      "--disable-autodetect"
      "--disable-inline-asm" # does not assemble with current binutils
      "--enable-avresample"
      # What Steam's build has, so that nothing else loses a format: its own
      # copy is no longer reached. VP8 and VP9 are FFmpeg's instead of libvpx.
      "--enable-decoder=h264,hevc,vp8,vp9,aac,aac_latm,mp3,flac,vorbis,alac,gif,mjpeg,pcm*"
      "--enable-encoder=aac"
      "--enable-parser=h264,hevc,vp8,vp9,aac,aac_latm"
      "--enable-demuxer=aac,matroska,gif,ogg,mov,mp3,flac,wav,flv,apng"
      "--enable-muxer=aac,flv,mp4,dash,webm"
      "--enable-protocol=file"
    ];
    # Loaded inside Steam's container: no RUNPATH, or it would pull in Nix's
    # glibc libraries next to the container's.
    dontPatchELF = true;
    postFixup = ''
      for f in $out/lib/*.so.*; do [ -L "$f" ] || patchelf --remove-rpath "$f"; done
    '';
  };
in
assert lib.hasInfix "beta.4" (proton.version or proton.name);
proton.overrideAttrs (old: {
  postFixup = (old.postFixup or "") + ''
    dir=$steamcompattool/files/lib/ffmpeg-h264
    mkdir -p $dir
    cp -a ${ffmpeg}/lib/lib*.so.* $dir/
    install -m755 ${./ntdll.so} $steamcompattool/files/lib/wine/x86_64-unix/ntdll.so
    substituteInPlace $steamcompattool/proton --replace-fail \
      'steamdir + "/ubuntu12_64/video/:"' \
      'g_proton.lib_dir + "ffmpeg-h264:" + steamdir + "/ubuntu12_64/video/:"'
  '';
})
