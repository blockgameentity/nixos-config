# The NVIDIA driver with one change in its open kernel module: the state that
# nvidia-drm allocates for every screen update no longer needs contiguous memory.
#
# The state is over 16 KiB, so `kzalloc` asks for 8 pages in a row. With memory
# fragmented there are none even with 1.3 GB free, and the kernel then kills a
# process to make some: 19 kills from Wayfire between 2026-12-23 and 27, one in
# the middle of a VR session. `kvzalloc` falls back to separate pages instead.
# The driver only touches this memory with the CPU, so either kind works.
{ nvidia }:
nvidia
// {
  open = nvidia.open.overrideAttrs (old: {
    postPatch = (old.postPatch or "") + ''
      f=kernel-open/nvidia-drm/nvidia-drm-modeset.c
      substituteInPlace $f \
        --replace-fail '#include "nvidia-drm-helper.h"' '#include "nvidia-drm-helper.h"
      #include <linux/mm.h>' \
        --replace-fail 'nv_drm_calloc(1, sizeof(*nv_state));' 'kvzalloc(sizeof(*nv_state), GFP_KERNEL);' \
        --replace-fail 'nv_drm_free(nv_state);' 'kvfree(nv_state);'
      # One allocation and its two frees; anything else means the file changed.
      [ "$(grep -c 'kvzalloc(\|kvfree(' $f)" = 3 ]
    '';
  });
}
