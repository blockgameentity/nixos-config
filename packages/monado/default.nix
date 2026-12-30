# Monado (OpenXR runtime) from our fork: upstream main plus the commits on its
# `desu` branch; see docs/vr.md. To update, change rev and hash.
{
  lib,
  monado,
  fetchFromGitHub,
}:
let
  droppedInputs = [
    "gstreamer"
    "gst-plugins-base"
    "librealsense"
    "libsurvive"
    "libuvc"
    "v4l-utils"
    "onnxruntime"
    "opencv"
  ];
in
monado.overrideAttrs (old: {
  version = "25.1.0-unstable-2026-12-27";
  src = fetchFromGitHub {
    owner = "blockgameentity";
    repo = "monado";
    rev = "6eb95fe360184f9667e230123cc13c4e3bc1c102";
    hash = "sha256-jFs3IsXp8YUF5RIGdDAvX9U7y5Ow1aLGIfuW1km7HvM=";
  };
  # nixpkgs' one patch is a backport from main.
  patches = [ ];
  # Drop unused camera/SLAM/other-HMD drivers and their heavy shared libraries
  # (OpenCV, ONNXRuntime, GStreamer, RealSense, Libsurvive, UVC/V4L2).
  # SDL2 stays although Monado itself hardly uses it: SteamVR's lighthouse driver
  # (closed, loaded at run time) needs libSDL2-2.0.so.0 and only finds it because
  # monado-service has it loaded. Without it no headset is found.
  buildInputs = builtins.filter (
    p: !(builtins.elem (p.pname or (lib.getName p)) droppedInputs)
  ) (old.buildInputs or [ ]);
  cmakeFlags = (old.cmakeFlags or [ ]) ++ [
    (lib.cmakeBool "XRT_HAVE_OPENCV" false)
    (lib.cmakeBool "XRT_HAVE_ONNXRUNTIME" false)
    (lib.cmakeBool "XRT_HAVE_GST" false)
    (lib.cmakeBool "XRT_HAVE_REALSENSE" false)
    (lib.cmakeBool "XRT_HAVE_LIBUVC" false)
    (lib.cmakeBool "XRT_HAVE_V4L2" false)
    (lib.cmakeBool "XRT_BUILD_DRIVER_SURVIVE" false)
  ];
})
