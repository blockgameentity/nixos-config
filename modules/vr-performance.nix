# While VR runs (monado.service active): VR (Steam games, Monado, WayVR) gets
# the P-cores up to 5.6 GHz with HWP dynamic boost enabled (leaving idle P-cores
# free to enter deep C-states so Intel's few-core 5.5-5.6 GHz turbo bins engage)
# and nvidia + xhci_hcd IRQs pinned to dedicated P-cores; every other user
# slice/scope (including Steam/steamwebhelper) plus system build units are
# confined to the E-cores via cgroup v2 cpuset (instantaneous on fork, no
# polling race). E-cores are frequency-capped to 1.1 GHz to leave the 125 W
# package budget for VRChat's active P-cores, GPU clocks get a floor and a
# ceiling below the top boost bins, the GPU power limit drops to 380 W, VR memory
# is pinned against swap, background slices get tighter memory.high limits to
# prevent kswapd0/compaction storms, THP switches to madvise, and scx_bpfland is
# paused for BORE/EEVDF. Everything is saved and restored when Monado stops.
# See docs/vr.md.
#
# Both need root and Monado is a user service, so:
#   user   vr-performance.service follows monado.service and only starts/stops
#   system vr-performance.service does the work. polkit lets the primary user
#          start and stop that one unit and nothing else; it takes no input.
# The system unit also watches the monado-service process itself, so a crash,
# a logout or a lost stop request still ends it, and ExecStopPost restores even
# if the script is killed. All settings are runtime only: a reboot clears them.
#
# scx_bpfland (1.1.5) is paused: with many jobs held to the E-cores it stalled
# tasks for 5 s until the kernel removed it. Without load both are equally fast.
# Monado's compositor threads are SCHED_FIFO (cap_sys_nice wrapper), above
# every ordinary task, so they need no placement.
#
# Anti-cheat: for the game this only sets cgroup/CPU affinity from outside,
# what a task manager does. Nothing is injected, traced, read or hidden, and no
# file changes.
{
  config,
  lib,
  pkgs,
  ...
}: let
  cfg = config.desu.vrPerformance;
  user = config.desu.primaryUser;
  systemctl = "${config.systemd.package}/bin/systemctl";
  nvidia-smi = lib.getExe' config.hardware.nvidia.package.bin "nvidia-smi";
  unit = "vr-performance.service";
  scx = config.services.scx-loader.enable;
  # "0-15" -> [ 0 1 .. 15 ]
  cpuList = cpus: lib.concatMap (part: let
    ends = map lib.toInt (lib.splitString "-" part);
  in lib.range (lib.head ends) (lib.last ends)) (lib.splitString "," cpus);
  vrCpus = lib.unique (
    lib.optionals (cfg.gameCpus != null) (cpuList cfg.gameCpus)
    ++ lib.optionals (cfg.compositorCpus != null) (cpuList cfg.compositorCpus)
  );
  vrCpuDirs = map (n: "/sys/devices/system/cpu/cpu${toString n}") vrCpus;
  buildCpuDirs = map (n: "/sys/devices/system/cpu/cpu${toString n}/cpufreq") (cpuList cfg.buildCpus);
  slowBuilds = cfg.buildCpus != null;
  tuneCpus = vrCpuDirs != [ ] && (cfg.gameCpuMaxMHz != null || cfg.gameCpuMinMHz != null);
  gameRe = lib.concatStringsSep "|" (map lib.escapeRegex cfg.gameProcesses);

  script = pkgs.writeShellApplication {
    name = "vr-performance";
    runtimeInputs = [ pkgs.coreutils pkgs.procps pkgs.gawk pkgs.gnugrep pkgs.gnused config.systemd.package ] ++ lib.optional scx pkgs.scx-loader;
    text = ''
      user_uid=$(id -u ${user})
      user_cg=/sys/fs/cgroup/user.slice/user-''${user_uid}.slice
      user_svc=$user_cg/user@''${user_uid}.service
      app_cg=$user_svc/app.slice
      ${lib.optionalString (cfg.buildMemory != null) ''
        build_mem_b=$(numfmt --from=iec ${cfg.buildMemory})
      ''}
      ${lib.optionalString (cfg.otherMemory != null) ''
        other_mem_b=$(numfmt --from=iec ${cfg.otherMemory})
      ''}
      ${lib.optionalString (cfg.gameMemory != null) ''
        game_mem_b=$(numfmt --from=iec ${cfg.gameMemory})
        monado_mem_b=$(numfmt --from=iec ${cfg.monadoMemory})
        wayvr_mem_b=$(numfmt --from=iec 256M)
        parent_mem_b=$((game_mem_b + monado_mem_b + wayvr_mem_b))
      ''}

      # Record KEY -> VAL the first time we touch KEY so restore puts back the
      # exact pre-VR value (even if a slice had a custom limit).
      save_once() {
        local file=$1 key=$2 val=$3
        [ -e "$file" ] || : >"$file"
        awk -F '\t' -v k="$key" '$1 == k { found = 1 } END { exit !found }' "$file" && return 0
        printf '%s\t%s\n' "$key" "$val" >>"$file"
      }

      # Enable cgroup v2 cpuset down to user@UID.service/app.slice so every
      # child slice/scope can be confined atomically in the kernel.
      enable_cpuset() {
        for cg in /sys/fs/cgroup/user.slice "$user_cg" "$user_svc" "$app_cg"; do
          if [ -w "$cg/cgroup.subtree_control" ]; then
            echo +cpuset >"$cg/cgroup.subtree_control" 2>/dev/null || true
          fi
        done
      }

      set_cpuset() {
        local cg=$1 cpus=$2 cur
        [ -w "$cg/cpuset.cpus" ] || return 0
        cur=$(cat "$cg/cpuset.cpus" 2>/dev/null || true)
        [ "$cur" = "$cpus" ] && return 0
        save_once "$RUNTIME_DIRECTORY/cpuset-saved" "$cg" "$cur"
        echo "$cpus" >"$cg/cpuset.cpus" 2>/dev/null || true
      }

      set_weight() {
        local cg=$1 w=$2 cur
        [ -w "$cg/cpu.weight" ] || return 0
        cur=$(cat "$cg/cpu.weight" 2>/dev/null || true)
        [ "$cur" = "$w" ] && return 0
        save_once "$RUNTIME_DIRECTORY/weight-saved" "$cg" "$cur"
        echo "$w" >"$cg/cpu.weight" 2>/dev/null || true
      }

      # lim must be "max" or an integer byte count (matching what the kernel
      # prints), so unchanged cgroups return immediately without re-triggering
      # synchronous kernel memory reclaim every loop iteration.
      set_mem_high() {
        local cg=$1 lim=$2 cur
        [ -w "$cg/memory.high" ] || return 0
        cur=$(cat "$cg/memory.high" 2>/dev/null || true)
        [ "$cur" = "$lim" ] && return 0
        save_once "$RUNTIME_DIRECTORY/mem-high-saved" "$cg" "$cur"
        echo "$lim" >"$cg/memory.high" 2>/dev/null || true
      }

      set_mem_min() {
        local cg=$1 val=$2 cur
        [ -w "$cg/memory.min" ] || return 0
        cur=$(cat "$cg/memory.min" 2>/dev/null || true)
        [ "$cur" = "$val" ] && return 0
        echo "$val" >"$cg/memory.min" 2>/dev/null || true
      }

      # Cgroup paths currently holding a matching gameProcess (e.g. reaper), so
      # a game launched outside app-steam-app*.scope is never sent to E-cores.
      game_cgroup_paths() {
        local pids p
        pids=$(pgrep -u ${user} -x "(${gameRe})" 2>/dev/null || true)
        for p in $pids; do
          awk -F '::' 'NR == 1 { print "/sys/fs/cgroup" $2 }' "/proc/$p/cgroup" 2>/dev/null || true
        done
      }

      is_build_user_unit() {
        local name=$1
        for u in ${lib.escapeShellArgs cfg.buildUserUnits}; do
          [ "$name" = "$u" ] && return 0
        done
        return 1
      }

      # Apply allowlist isolation across user@UID.service and app.slice:
      # VR units get P-cores + high weight + memory.min; everything else
      # (victory.slice, icebreaklive.slice, app-t3code.slice, T3Code Electron,
      # Steam/steamwebhelper, transient run-*.scope, Ghostty terminals, etc.)
      # gets E-cores + low weight + individual memory.high limits.
      # Confine cpuset/weight in pass 1 before writing memory.high in pass 2,
      # so any initial synchronous reclaim runs while builds are already on E-cores.
      isolate_user_cgroups() {
        local game_cgs cg base
        local -a mem_cgs=() mem_lims=()
        game_cgs=$(game_cgroup_paths)

        # Login session scope(s) under user-UID.slice (Wayfire, Firefox, Ghostty,
        # ironbar, ame): move off P-cores with higher E-core weight (200 vs 20
        # for builds) so desktop peeking in WayVR stays snappy while Firefox and
        # Wayfire stop stealing P-core turbo/PL1 from VRChat. Skip memory.high
        # here so desktop apps don't stall on synchronous reclaim; if a game ever
        # runs directly inside session-*.scope (reaper in game_cgs), keep it on
        # gameCpus instead.
        for cg in "$user_cg"/session-*.scope; do
          [ -d "$cg" ] || continue
          if [ -n "$game_cgs" ] && printf '%s\n' "$game_cgs" | grep --fixed-strings --quiet -- "$cg"; then
            ${lib.optionalString (cfg.gameCpus != null) ''
              set_cpuset "$cg" ${cfg.gameCpus}
              set_weight "$cg" 1000
            ''}
          else
            ${lib.optionalString (cfg.buildCpus != null) ''
              set_cpuset "$cg" ${cfg.buildCpus}
              set_weight "$cg" 200
            ''}
          fi
        done

        # Sibling slices under user@UID.service (victory.slice, icebreaklive.slice,
        # background.slice, podman user.slice, ...). Keep app.slice, session.slice
        # (PipeWire/dbus/portals), and init.scope unrestricted at this level.
        for cg in "$user_svc"/*; do
          [ -d "$cg" ] || continue
          base=$(basename "$cg")
          case "$base" in
            app.slice|session.slice|init.scope) continue ;;
          esac
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_cpuset "$cg" ${cfg.buildCpus}
            set_weight "$cg" 20
          ''}
          ${lib.optionalString (cfg.otherMemory != null) ''
            mem_cgs+=("$cg")
            mem_lims+=("$other_mem_b")
          ''}
        done

        # Units inside app.slice: allowlist VR and desktop plumbing; confine
        # everything else (including Steam/steamwebhelper, which burned 110% of
        # a P-core during VRChat) to E-cores. Games launch in their own
        # app-steam-app*.scope (matched above) or hold reaper (game_cgs).
        for cg in "$app_cg"/*; do
          [ -d "$cg" ] || continue
          base=$(basename "$cg")
          case "$base" in
            app-steam-app*.scope)
              ${lib.optionalString (cfg.gameCpus != null) ''
                set_cpuset "$cg" ${cfg.gameCpus}
                set_weight "$cg" 1000
              ''}
              ;;
            monado.service)
              ${lib.optionalString (cfg.compositorCpus != null) ''
                set_cpuset "$cg" ${cfg.compositorCpus}
                set_weight "$cg" 1000
              ''}
              ;;
            wayvr.service)
              ${lib.optionalString (cfg.compositorCpus != null) ''
                set_cpuset "$cg" ${cfg.compositorCpus}
                set_weight "$cg" 500
              ''}
              ;;
            monado.socket|vr-*.service|xdg-desktop-portal*|dbus*|app-dbus*|dconf.service|gcr-ssh-agent*|speech-dispatcher.service)
              continue
              ;;
            *)
              if [ -n "$game_cgs" ] && printf '%s\n' "$game_cgs" | grep --fixed-strings --quiet -- "$cg"; then
                ${lib.optionalString (cfg.gameCpus != null) ''
                  set_cpuset "$cg" ${cfg.gameCpus}
                  set_weight "$cg" 1000
                ''}
              else
                ${lib.optionalString (cfg.buildCpus != null) ''
                  set_cpuset "$cg" ${cfg.buildCpus}
                  set_weight "$cg" 20
                ''}
                if is_build_user_unit "$base"; then
                  ${lib.optionalString (cfg.buildMemory != null) ''
                    mem_cgs+=("$cg")
                    mem_lims+=("$build_mem_b")
                  ''}
                else
                  ${lib.optionalString (cfg.otherMemory != null) ''
                    mem_cgs+=("$cg")
                    mem_lims+=("$other_mem_b")
                  ''}
                fi
              fi
              ;;
          esac
        done

        local i
        for ((i = 0; i < ''${#mem_cgs[@]}; i++)); do
          set_mem_high "''${mem_cgs[i]}" "''${mem_lims[i]}"
        done
      }

      # memory.min, not low: MGLRU reclaims from a cgroup below its low all the
      # same (219000 times in 10 minutes, 1.2 GB of VRChat swapped out, 70 fps).
      # Ancestors carry the sum of protected children so none dilutes another.
      protect_memory() {
        local mode=$1 cg
        if [ "$mode" = off ]; then
          for cg in /sys/fs/cgroup/user.slice "$user_cg" "$user_svc" "$app_cg" "$app_cg"/app-steam-app*.scope "$app_cg/monado.service" "$app_cg/wayvr.service"; do
            set_mem_min "$cg" 0
          done
          return 0
        fi
        for cg in /sys/fs/cgroup/user.slice "$user_cg" "$user_svc" "$app_cg"; do
          set_mem_min "$cg" "$parent_mem_b"
        done
        for cg in "$app_cg"/app-steam-app*.scope; do
          set_mem_min "$cg" "$game_mem_b"
        done
        set_mem_min "$app_cg/monado.service" "$monado_mem_b"
        set_mem_min "$app_cg/wayvr.service" "$wayvr_mem_b"
      }

      # cpu_speed PREFERENCE MIN_KHZ MAX_KHZ; "min"/"max" use hardware limits.
      # Write max before min when raising, and min before max when lowering, so
      # the kernel never rejects min > max.
      cpu_speed() {
        local pref=$1 min_arg=$2 max_arg=$3 dir freq_dir min_khz max_khz
        for dir in ${lib.escapeShellArgs (lib.optionals tuneCpus vrCpuDirs)}; do
          freq_dir="$dir/cpufreq"
          min_khz=$min_arg
          max_khz=$max_arg
          [ "$min_khz" != min ] || min_khz=$(cat "$freq_dir/cpuinfo_min_freq")
          [ "$max_khz" != max ] || max_khz=$(cat "$freq_dir/cpuinfo_max_freq")
          echo "$pref" >"$freq_dir/energy_performance_preference" || true
          echo "$max_khz" >"$freq_dir/scaling_max_freq" 2>/dev/null || true
          echo "$min_khz" >"$freq_dir/scaling_min_freq" 2>/dev/null || true
          echo "$max_khz" >"$freq_dir/scaling_max_freq" 2>/dev/null || true
        done
      }

      ${lib.optionalString (vrCpuDirs != [ ] && cfg.disableDeepCStates) ''
      # Optional: disable deep cpuidle states (latency > 10 us) on P-cores. Off
      # by default because keeping idle P-cores in C1 eats into the 125 W PL1
      # and blocks Intel's few-core 5.5-5.6 GHz turbo bins.
      set_cstates() {
        local mode=$1 dir state lat cur
        if [ "$mode" = off ]; then
          for dir in ${lib.escapeShellArgs vrCpuDirs}; do
            for state in "$dir"/cpuidle/state*; do
              [ -w "$state/disable" ] && [ -r "$state/latency" ] || continue
              lat=$(cat "$state/latency" 2>/dev/null || echo 0)
              if [ "$lat" -gt 10 ]; then
                cur=$(cat "$state/disable" 2>/dev/null || echo 0)
                save_once "$RUNTIME_DIRECTORY/cstate-saved" "$state" "$cur"
                echo 1 >"$state/disable" 2>/dev/null || true
              fi
            done
          done
        else
          restore_file "$RUNTIME_DIRECTORY/cstate-saved" disable
        fi
      }
      ''}

      # Convert a Linux CPU list (e.g. "16-27") to a kernel hex cpumask
      # (comma-separated 32-bit hex words, high word first) for workqueue/cpumask.
      cpulist_to_mask() {
        awk -v list="$1" 'BEGIN {
          n = split(list, parts, ",")
          max_w = 0
          for (i = 1; i <= n; i++) {
            if (split(parts[i], r, "-") == 2) { a = r[1] + 0; b = r[2] + 0 }
            else { a = b = parts[i] + 0 }
            for (c = a; c <= b; c++) {
              w = int(c / 32)
              if (w > max_w) max_w = w
              word[w] += 2 ^ (c % 32)
            }
          }
          out = ""
          for (w = max_w; w >= 0; w--) {
            if (w == max_w) out = sprintf("%x", word[w] + 0)
            else out = out "," sprintf("%08x", word[w] + 0)
          }
          print out
        }'
      }

      # Pin GPU (nvidia) and USB Lighthouse (xhci_hcd) interrupts to dedicated
      # P-cores: by default nvidia IRQ 180 landed on E-core 18 (1.5-2.0 GHz,
      # saturated by builds).
      pin_irqs() {
        local name=$1 cpu=$2 irq cur
        while read -r irq; do
          [ -n "$irq" ] && [ -w "/proc/irq/$irq/smp_affinity_list" ] || continue
          cur=$(cat "/proc/irq/$irq/smp_affinity_list" 2>/dev/null || true)
          save_once "$RUNTIME_DIRECTORY/irq-saved" "/proc/irq/$irq" "$cur"
          echo "$cpu" >"/proc/irq/$irq/smp_affinity_list" 2>/dev/null || true
        done < <(awk -v n="$name" '$NF ~ n { gsub(/:/, "", $1); print $1 }' /proc/interrupts)
      }

      # build_speed GOVERNOR PREFERENCE KHZ. The governor "performance" refuses
      # any other preference, so leave it first and return to it last.
      build_speed() {
        for dir in ${lib.escapeShellArgs (lib.optionals slowBuilds buildCpuDirs)}; do
          khz=$3
          [ "$khz" != max ] || khz=$(cat "$dir/cpuinfo_max_freq")
          echo powersave >"$dir/scaling_governor" || true
          echo "$2" >"$dir/energy_performance_preference" || true
          echo "$khz" >"$dir/scaling_max_freq" || true
          echo "$1" >"$dir/scaling_governor" || true
        done
      }

      set_units() {
        for u in ${lib.escapeShellArgs cfg.buildUnits}; do
          systemctl set-property --runtime "$u" "AllowedCPUs=$1" || true
        done
      }

      restore_file() {
        local file=$1 attr=$2 cg orig
        [ -r "$file" ] || return 0
        while IFS=$'\t' read -r cg orig; do
          [ -n "$cg" ] && [ -w "$cg/$attr" ] || continue
          echo "$orig" >"$cg/$attr" 2>/dev/null || true
        done <"$file"
      }

      case "$1" in
        run)
          # Pause CI queue polling while VR runs so no new KVM CI guests boot;
          # any guest already running in ci-runners.slice is confined to E-cores below.
          if systemctl is-active --quiet ci-demand.service 2>/dev/null; then
            : >"$RUNTIME_DIRECTORY/ci-demand-was-active"
            systemctl stop --no-block ci-demand.service || true
          fi
          ${lib.optionalString (cfg.buildMemory != null) ''
            if [ -d /sys/fs/cgroup/ci-runners.slice ]; then
              set_mem_high /sys/fs/cgroup/ci-runners.slice "$build_mem_b"
            fi
          ''}
          ${lib.optionalString (cfg.gpuMinClock != null) ''
            ${nvidia-smi} --lock-gpu-clocks=${toString cfg.gpuMinClock},${toString cfg.gpuMaxClock} || true
          ''}
          ${lib.optionalString (cfg.gpuPowerLimit != null) ''
            if [ ! -e "$RUNTIME_DIRECTORY/gpu-power-limit" ]; then
              ${nvidia-smi} --query-gpu=power.limit --format=csv,noheader,nounits >"$RUNTIME_DIRECTORY/gpu-power-limit" || true
            fi
            ${nvidia-smi} --power-limit=${toString cfg.gpuPowerLimit} || true
          ''}
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_units ${cfg.buildCpus}
            cat ${lib.head buildCpuDirs}/scaling_governor >"$RUNTIME_DIRECTORY/build-governor"
            cat ${lib.head buildCpuDirs}/energy_performance_preference >"$RUNTIME_DIRECTORY/build-epp"
            build_speed powersave balance_power ${if cfg.buildCpuMaxMHz != null then toString (cfg.buildCpuMaxMHz * 1000) else "max"}
            if [ -w /sys/devices/virtual/workqueue/cpumask ]; then
              cat /sys/devices/virtual/workqueue/cpumask >"$RUNTIME_DIRECTORY/wq-cpumask" 2>/dev/null || true
              cpulist_to_mask ${cfg.buildCpus} >/sys/devices/virtual/workqueue/cpumask 2>/dev/null || true
            fi
          ''}
          ${lib.optionalString tuneCpus ''
            cat ${lib.head vrCpuDirs}/cpufreq/energy_performance_preference >"$RUNTIME_DIRECTORY/epp"
            cpu_speed performance \
              ${if cfg.gameCpuMinMHz != null then toString (cfg.gameCpuMinMHz * 1000) else "min"} \
              ${if cfg.gameCpuMaxMHz != null then toString (cfg.gameCpuMaxMHz * 1000) else "max"}
          ''}
          if [ -w /sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost ]; then
            cat /sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost >"$RUNTIME_DIRECTORY/hwp-boost" 2>/dev/null || true
            echo 1 >/sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost 2>/dev/null || true
          fi
          ${lib.optionalString (vrCpuDirs != [ ] && cfg.disableDeepCStates) ''
            set_cstates off
          ''}
          ${lib.optionalString (cfg.nvidiaIrqCpu != null) ''
            pin_irqs '^nvidia$' ${toString cfg.nvidiaIrqCpu}
          ''}
          ${lib.optionalString (cfg.usbIrqCpu != null) ''
            pin_irqs '^xhci_hcd$' ${toString cfg.usbIrqCpu}
          ''}
          ${lib.optionalString scx "scxctl stop || true"}
          if [ -w /sys/kernel/mm/transparent_hugepage/enabled ]; then
            sed -n 's/.*\[\([^]]*\)\].*/\1/p' /sys/kernel/mm/transparent_hugepage/enabled >"$RUNTIME_DIRECTORY/thp-enabled" || true
            echo madvise >/sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
          fi
          enable_cpuset
          ${lib.optionalString (cfg.buildMemory != null || cfg.otherMemory != null) ''
            set_mem_high "$app_cg" max
          ''}
          while pgrep -u ${user} -x monado-service >/dev/null; do
            isolate_user_cgroups
            ${lib.optionalString (cfg.gameMemory != null) ''
              protect_memory on
            ''}
            sleep 5
          done
          ;;
        restore)
          if [ -e "$RUNTIME_DIRECTORY/ci-demand-was-active" ]; then
            systemctl start --no-block ci-demand.service || true
            rm -f "$RUNTIME_DIRECTORY/ci-demand-was-active"
          fi
          ${lib.optionalString (cfg.gpuMinClock != null) ''
            ${nvidia-smi} --reset-gpu-clocks || true
          ''}
          ${lib.optionalString (cfg.gpuPowerLimit != null) ''
            if [ -r "$RUNTIME_DIRECTORY/gpu-power-limit" ]; then
              ${nvidia-smi} --power-limit="$(cut -d. -f1 "$RUNTIME_DIRECTORY/gpu-power-limit")" || true
              rm -f "$RUNTIME_DIRECTORY/gpu-power-limit"
            fi
          ''}
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_units ""
            if [ -r "$RUNTIME_DIRECTORY/wq-cpumask" ] && [ -w /sys/devices/virtual/workqueue/cpumask ]; then
              wq=$(cat "$RUNTIME_DIRECTORY/wq-cpumask" 2>/dev/null || true)
              [ -n "$wq" ] && echo "$wq" >/sys/devices/virtual/workqueue/cpumask 2>/dev/null || true
            fi
            build_speed "$(cat "$RUNTIME_DIRECTORY/build-governor" 2>/dev/null || echo powersave)" \
              "$(cat "$RUNTIME_DIRECTORY/build-epp" 2>/dev/null || echo balance_performance)" max
          ''}
          ${lib.optionalString tuneCpus ''
            cpu_speed "$(cat "$RUNTIME_DIRECTORY/epp" 2>/dev/null || echo balance_performance)" min max
          ''}
          if [ -r "$RUNTIME_DIRECTORY/hwp-boost" ] && [ -w /sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost ]; then
            hwp=$(cat "$RUNTIME_DIRECTORY/hwp-boost" 2>/dev/null || echo 0)
            [ -n "$hwp" ] && echo "$hwp" >/sys/devices/system/cpu/intel_pstate/hwp_dynamic_boost 2>/dev/null || true
          fi
          ${lib.optionalString (vrCpuDirs != [ ] && cfg.disableDeepCStates) ''
            set_cstates on
          ''}
          restore_file "$RUNTIME_DIRECTORY/irq-saved" smp_affinity_list
          ${lib.optionalString scx "scxctl restore || true"}
          if [ -r "$RUNTIME_DIRECTORY/thp-enabled" ] && [ -w /sys/kernel/mm/transparent_hugepage/enabled ]; then
            thp=$(cat "$RUNTIME_DIRECTORY/thp-enabled" 2>/dev/null || echo always)
            [ -n "$thp" ] && echo "$thp" >/sys/kernel/mm/transparent_hugepage/enabled 2>/dev/null || true
          fi
          ${lib.optionalString (cfg.gameMemory != null) "protect_memory off"}
          restore_file "$RUNTIME_DIRECTORY/mem-high-saved" memory.high
          restore_file "$RUNTIME_DIRECTORY/weight-saved" cpu.weight
          restore_file "$RUNTIME_DIRECTORY/cpuset-saved" cpuset.cpus
          ;;
      esac
    '';
  };
in {
  options.desu.vrPerformance = {
    buildCpus = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "16-27";
      description = ''
        CPUs for all non-VR user slices/scopes, system build/background units,
        and unbound kernel workqueues while VR runs, enforced via cgroup v2
        cpuset. null leaves them alone.
      '';
    };

    buildCpuMaxMHz = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # All cores share the board's 125 W PL1. Even capped at 2.0 GHz, 12 busy
      # E-cores were PL1-throttled to 1.5 GHz and held active P-cores down at
      # 5.07 GHz during VRChat. Capping E-cores at 1.1 GHz cuts their dynamic
      # power sharply so VRChat's 2-3 active P-cores hold 5.5-5.6 GHz turbo.
      default = 1100;
      description = "Clock ceiling (MHz) on buildCpus while VR runs; null leaves it uncapped.";
    };

    buildUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [
        "ci-runners.slice"
        "nix-daemon.service"
        "sccache-dist-server.service"
        "attic-upload.service"
        "tailscaled.service"
        "systemd-journal-upload.service"
        "prometheus-node-exporter.service"
        "prometheus-smartctl-exporter.service"
        "hub-capacity.service"
      ];
      description = "System units held to buildCpus (the whole cgroup).";
    };

    buildProcesses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "claude" "codex" "cargo" "rustc" "sccache" "ninja" "make" "cmake" "cc1" "cc1plus" "clang" "clang-cl" "clippy-driver" "ld" "lld" "lld-link" "mold" "rust-lld" "qemu-system-x86" ];
      description = "Retained for compatibility; isolation is now enforced via cgroup v2 cpuset allowlist.";
    };

    buildUserUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # T3 Code's agents with all they start, and the Windows CI VM.
      default = [ "app-t3code.slice" "ci-windows-build.service" "ci-windows-www.service" ];
      description = "Heavy user units in app.slice that receive buildMemory (higher than otherMemory).";
    };

    gameCpus = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # i7-14700K: physical P-cores 0-5 (threads 0-11) dedicated to Steam games,
      # kept clear of Monado's SCHED_FIFO RT threads and nvidia/xhci_hcd IRQs
      # on physical P-cores 6-7 (12-15). Paired with WINE_CPU_TOPOLOGY=6:0,2,4,6,8,10.
      default = "0-11";
      description = "CPUs for Steam games while VR runs; null leaves them alone.";
    };

    compositorCpus = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # i7-14700K: physical P-cores 6-7 (threads 12-15) for Monado, WayVR, and
      # the pinned xhci_hcd (cpu12) and nvidia (cpu14) IRQs. Moving Monado off
      # VRChat's cores cut Unity CPU from 8.43 -> 8.28 ms and main preemptions.
      default = "12-15";
      description = "CPUs for Monado and WayVR while VR runs; null leaves them alone.";
    };

    gameProcesses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # Steam starts every game under its "reaper", which also adopts Wine's
      # daemons. Used to keep any non-standard scope holding a game on gameCpus.
      default = [ "reaper" ];
      description = "Process names whose cgroups are kept on gameCpus.";
    };

    gameCpuMinMHz = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # Left at hardware min (null) so idle P-cores stay low-power inside the
      # 125 W PL1 while hwp_dynamic_boost ramps active VRChat threads to 5.6 GHz.
      default = null;
      description = "Clock floor (MHz) on gameCpus while VR runs; null leaves it at hardware min.";
    };

    disableDeepCStates = lib.mkOption {
      type = lib.types.bool;
      # Off by default: disabling C2/C3 across all 8 P-cores consumed PL1 power
      # and blocked Intel's few-core 5.5-5.6 GHz turbo bins (stuck at 5.07 GHz).
      default = false;
      description = "Disable P-core cpuidle states with latency > 10 us while VR runs.";
    };

    gameCpuMaxMHz = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # Full i7-14700K max turbo for VRChat's single-thread-bound main loop.
      default = 5600;
      description = ''
        Clock limit of gameCpus while VR runs, with the energy preference set to
        performance; null leaves it at hardware max.
      '';
    };

    nvidiaIrqCpu = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.unsigned;
      # Dedicated physical P-core 7 (cpu14) for RTX 4090 interrupts; default
      # routing landed IRQ 180 on saturated 1.5-2.0 GHz E-core 18.
      default = 14;
      description = "P-core CPU number for nvidia IRQs while VR runs; null leaves routing alone.";
    };

    usbIrqCpu = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.unsigned;
      # Separate physical P-core 6 (cpu12) for xhci_hcd (Index + Lighthouse dongles).
      default = 12;
      description = "P-core CPU number for xhci_hcd IRQs while VR runs; null leaves routing alone.";
    };

    gameMemory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # A hard guarantee for what the game really uses, up to this much; the rest
      # of the system has to do with the remaining RAM and swap. VRChat needs 13-14 GB
      # with 30 players, 17 with 65 and up to 23 with 80. At 12G, a Unity Editor in the
      # background pushed up to 8.5 GB of it to swap (2027-01-01).
      default = "18G";
      description = "Memory of Steam games kept from being swapped out; null for none.";
    };

    monadoMemory = lib.mkOption {
      type = lib.types.str;
      # Monado swapped 58.7 MiB in run-lim without memory.min protection.
      default = "512M";
      description = "Memory of monado.service kept from being swapped out while gameMemory is active.";
    };

    buildMemory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # At 14G + 8G VRChat + desktop + other slices, free RAM fell to 273 MB
      # and kswapd0/compaction thrashed at 59% CPU / 318 compact_stalls/s. 10G was
      # still too much next to a game that needs more than 8G.
      default = "8G";
      description = ''
        Memory each of buildUserUnits may hold while VR runs before it has to swap
        and drop its own caches, in place of the shared limit on app.slice; null
        leaves it alone.
      '';
    };

    otherMemory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # Caps other background slices/scopes (victory.slice, icebreaklive.slice,
      # T3Code Electron, Steam, transient run-*.scope) while app.slice's shared
      # limit is lifted, keeping several GiB free so kswapd0 stays quiet.
      default = "4G";
      description = "Memory ceiling (memory.high) for other non-VR slices/scopes while VR runs; null for none.";
    };

    gpuMinClock = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # The RTX 4090's base clock.
      default = 2235;
      description = ''
        Lowest GPU core clock (MHz) while VR runs; null leaves the driver
        alone. With the clock down, Monado's compositing takes 1.2-5 ms of
        the frame instead of 0.2 ms.
      '';
    };

    gpuMaxClock = lib.mkOption {
      type = lib.types.ints.positive;
      # 3105 MHz is the top of the RTX 4090's clock table, above its stock boost
      # (~2750 MHz). Locked up to there, a cold card at VR start ran its highest,
      # highest-voltage bins and twice dropped off the bus (Xid 79) within
      # seconds of VRChat starting, on 2027-01-01.
      default = 2700;
      description = "Highest GPU core clock (MHz) while the floor is set.";
    };

    gpuPowerLimit = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # 450 W is the RTX 4090's default. A lower limit trims the load spikes
      # that trip the card's power delivery; VR loses a few percent at most.
      default = 380;
      description = "GPU power limit (W) while VR runs, restored afterwards; null leaves it alone.";
    };
  };

  config = {
    # Delegate cpuset to the user manager so cgroup v2 CPU isolation works
    # natively under user@UID.service.
    systemd.services."user@".serviceConfig.Delegate = "cpu cpuset io memory pids";

    systemd.services.vr-performance = {
      description = "CPU, GPU and memory settings while VR runs";
      # A switch during VR must not drop and re-apply the settings.
      restartIfChanged = false;
      serviceConfig = {
        ExecStart = "${lib.getExe script} run";
        ExecStopPost = "${lib.getExe script} restore";
        RuntimeDirectory = "vr-performance";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        NoNewPrivileges = true;
      } // lib.optionalAttrs (cfg.buildCpus != null) {
        AllowedCPUs = cfg.buildCpus;
      };
    };

    security.polkit.extraConfig = ''
      polkit.addRule(function(action, subject) {
        if (action.id == "org.freedesktop.systemd1.manage-units" &&
            action.lookup("unit") == "${unit}" &&
            (action.lookup("verb") == "start" || action.lookup("verb") == "stop") &&
            subject.user == "${user}") {
          return polkit.Result.YES;
        }
      });
    '';

    systemd.user.services.vr-performance = {
      description = "Ask for the system's VR performance settings while Monado runs";
      wantedBy = [ "monado.service" ];
      bindsTo = [ "monado.service" ];
      after = [ "monado.service" ];
      unitConfig.ConditionUser = user;
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
        ExecStart = "-${systemctl} start --no-block ${unit}";
        ExecStop = "-${systemctl} stop --no-block ${unit}";
      };
    };
  };
}
