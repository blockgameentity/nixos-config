# While VR runs (monado.service active): Steam games stay on the P-cores, which
# run at full speed, and builds, coding agents and the CI VM move to the E-cores.
# The GPU gets a clock floor, the game's memory is kept out of swap, and the
# kernel's own CPU scheduler replaces scx_bpfland. All of it is undone when
# Monado stops. See docs/vr.md.
#
# Measured in VRChat (90 Hz, standing still, 2026-12-22): with ordinary
# background work 68 -> 90 fps, nearly all of it from the P-cores' energy
# preference: balance_performance left them at 3.7 GHz. With every CPU saturated
# 20 -> 89 fps.
#
# Measured with a Unity-like 90 Hz frame loop while real builds loaded the
# machine, 8 interleaved rounds, median missed frames: unrestricted 33%, held to
# the P-cores 0.5%; with 28 more compile loops 65% and 11%. Likely cause: the
# main thread landing on an E-core, too slow to make the frame.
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
# Anti-cheat: for the game this only sets CPU affinity from outside, what a task
# manager does. Nothing is injected, traced, read or hidden, and no file changes.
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
  gameCpuDirs = map (n: "/sys/devices/system/cpu/cpu${toString n}/cpufreq") (cpuList cfg.gameCpus);
  buildCpuDirs = map (n: "/sys/devices/system/cpu/cpu${toString n}/cpufreq") (cpuList cfg.buildCpus);
  slowBuilds = cfg.buildCpus != null;
  tuneCpus = cfg.gameCpus != null && cfg.gameCpuMaxMHz != null;
  # CPU list -> names of the processes whose trees are held to it.
  groups =
    lib.optional (cfg.buildCpus != null) { cpus = cfg.buildCpus; names = cfg.buildProcesses; }
    ++ lib.optional (cfg.gameCpus != null) { cpus = cfg.gameCpus; names = cfg.gameProcesses; };
  eachGroup = f: lib.concatMapStrings (g: f g.cpus (lib.concatStringsSep "|" (map lib.escapeRegex g.names))) groups;

  script = pkgs.writeShellApplication {
    name = "vr-performance";
    runtimeInputs = [ pkgs.coreutils pkgs.procps pkgs.util-linux pkgs.gawk pkgs.gnugrep pkgs.findutils config.systemd.package ] ++ lib.optional scx pkgs.scx-loader;
    text = ''
      all="0-$(($(nproc --all) - 1))"

      # The user's processes with a matching name, and everything they started.
      tree_pids() {
        ps -u ${user} -o pid=,ppid=,comm= | awk -v re="^($1)\$" '
          { parent[$1] = $2; if ($3 ~ re) hit[$1] = 1 }
          END {
            for (p in parent)
              for (q = p; q in parent; q = parent[q])
                if (q in hit) { print p; break }
          }'
      }

      user_cg=/sys/fs/cgroup/user.slice/user-$(id -u ${user}).slice
      app_cg=$user_cg/user@$(id -u ${user}).service/app.slice

      # Everything in the user's build slices and services.
      cgroup_pids() {
        for u in ${lib.escapeShellArgs cfg.buildUserUnits}; do
          find "$app_cg/$u" -name cgroup.procs -exec cat {} + 2>/dev/null || true
        done
      }

      # hold CPUS PID...: set the affinity of the processes that lack it.
      hold() {
        local cpus=$1
        shift
        [ $# -gt 0 ] || return 0
        { awk -v c="$cpus" '/^Pid:/ { p = $2 } /^Cpus_allowed_list:/ && $2 != c { print p }' \
            "''${@/%//status}" 2>/dev/null || true; } |
          while read -r pid; do
            taskset --all-tasks --pid --cpu-list "$cpus" "$pid" >/dev/null 2>&1 || true
          done
      }

      # memory.min, not low: MGLRU reclaims from a cgroup below its low all the
      # same (219000 times in 10 minutes, 1.2 GB of VRChat swapped out, 70 fps).
      # It counts only as far as every parent grants it too.
      protect_memory() {
        for cg in /sys/fs/cgroup/user.slice "$user_cg" "''${app_cg%/app.slice}" "$app_cg" "$app_cg"/app-steam-app*.scope; do
          if [ -e "$cg/memory.min" ]; then echo "$1" >"$cg/memory.min" || true; fi
        done
      }

      # limit_builds HIGH APPS_HIGH: memory.high of the builds and of app.slice.
      # The game is in app.slice too: once builds fill that up to its limit, the
      # game must reclaim their memory whenever it allocates (60 instead of 90
      # fps). So in VR the builds get the limit, and app.slice none.
      limit_builds() {
        for u in ${lib.escapeShellArgs cfg.buildUserUnits}; do
          if [ -e "$app_cg/$u/memory.high" ]; then echo "$1" >"$app_cg/$u/memory.high" || true; fi
        done
        echo "$2" >"$app_cg/memory.high" || true
      }

      # cpu_speed PREFERENCE KHZ; "max" is the hardware's own limit.
      cpu_speed() {
        for dir in ${lib.escapeShellArgs (lib.optionals tuneCpus gameCpuDirs)}; do
          khz=$2
          [ "$khz" != max ] || khz=$(cat "$dir/cpuinfo_max_freq")
          echo "$1" >"$dir/energy_performance_preference" || true
          echo "$khz" >"$dir/scaling_max_freq" || true
        done
      }

      # build_speed GOVERNOR PREFERENCE. The governor "performance" refuses any
      # other preference, so leave it first and return to it last.
      build_speed() {
        for dir in ${lib.escapeShellArgs (lib.optionals slowBuilds buildCpuDirs)}; do
          echo powersave >"$dir/scaling_governor" || true
          echo "$2" >"$dir/energy_performance_preference" || true
          echo "$1" >"$dir/scaling_governor" || true
        done
      }

      set_units() {
        for u in ${lib.escapeShellArgs cfg.buildUnits}; do
          systemctl set-property --runtime "$u" "AllowedCPUs=$1" || true
        done
      }

      case "$1" in
        run)
          ${lib.optionalString (cfg.gpuMinClock != null) ''
            ${nvidia-smi} --lock-gpu-clocks=${toString cfg.gpuMinClock},${toString cfg.gpuMaxClock} || true
          ''}
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_units ${cfg.buildCpus}
            cat ${lib.head buildCpuDirs}/scaling_governor >"$RUNTIME_DIRECTORY/build-governor"
            cat ${lib.head buildCpuDirs}/energy_performance_preference >"$RUNTIME_DIRECTORY/build-epp"
            build_speed powersave balance_power
          ''}
          ${lib.optionalString tuneCpus ''
            cat ${lib.head gameCpuDirs}/energy_performance_preference >"$RUNTIME_DIRECTORY/epp"
            cpu_speed performance ${toString (cfg.gameCpuMaxMHz * 1000)}
          ''}
          ${lib.optionalString scx "scxctl stop || true"}
          ${lib.optionalString (cfg.buildMemory != null) ''
            cat "$app_cg/memory.high" >"$RUNTIME_DIRECTORY/apps-high" || true
          ''}
          while pgrep -u ${user} -x monado-service >/dev/null; do
            # Again each round: a game or build can start at any time. New
            # children inherit the mask, so this mostly finds nothing to change.
            ${eachGroup (cpus: names: ''
              mapfile -t pids < <(tree_pids '${names}')
              hold ${cpus} "''${pids[@]/#//proc/}"
            '')}
            ${lib.optionalString (cfg.buildCpus != null) ''
              mapfile -t pids < <(cgroup_pids)
              hold ${cfg.buildCpus} "''${pids[@]/#//proc/}"
            ''}
            ${lib.optionalString (cfg.gameMemory != null) ''
              protect_memory ${cfg.gameMemory}
            ''}
            ${lib.optionalString (cfg.buildMemory != null) ''
              limit_builds ${cfg.buildMemory} max
            ''}
            sleep 3
          done
          ;;
        restore)
          ${lib.optionalString (cfg.gpuMinClock != null) ''
            ${nvidia-smi} --reset-gpu-clocks || true
          ''}
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_units ""
            build_speed "$(cat "$RUNTIME_DIRECTORY/build-governor" 2>/dev/null || echo powersave)" \
              "$(cat "$RUNTIME_DIRECTORY/build-epp" 2>/dev/null || echo balance_performance)"
          ''}
          ${lib.optionalString tuneCpus ''
            cpu_speed "$(cat "$RUNTIME_DIRECTORY/epp" 2>/dev/null || echo balance_performance)" max
          ''}
          ${lib.optionalString scx "scxctl restore || true"}
          ${lib.optionalString (cfg.gameMemory != null) "protect_memory 0"}
          ${lib.optionalString (cfg.buildMemory != null) ''
            limit_builds max "$(cat "$RUNTIME_DIRECTORY/apps-high" 2>/dev/null || echo max)"
          ''}
          # By mask, not by name: children and daemons (the sccache server) keep
          # the mask after the process that was matched is gone.
          ${eachGroup (cpus: _: ''
            for pid in $(ps -u ${user} -o pid=); do
              { grep -l "^Cpus_allowed_list:[[:space:]]*${cpus}$" /proc/"$pid"/task/*/status 2>/dev/null || true; } |
                while IFS=/ read -r _ _ _ _ tid _; do
                  taskset --pid --cpu-list "$all" "$tid" >/dev/null 2>&1 || true
                done
            done
          '')}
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
        CPUs for builds while VR runs, set to save power: all cores share the
        board's 125 W, and at full speed these slow the game's (4.7 instead of
        5.0 GHz, 10.1 instead of 9.2 ms per VRChat frame). null leaves them alone.
      '';
    };

    buildUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "nix-daemon.service" "sccache-dist-server.service" ];
      description = "System units held to buildCpus (the whole cgroup).";
    };

    buildProcesses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # sccache: its server, not cargo, is the parent of the compilers.
      default = [ "claude" "codex" "cargo" "rustc" "sccache" "ninja" "make" "cmake" "cc1" "cc1plus" "clang" "ld" "mold" "rust-lld" ];
      description = ''
        Process names (as in /proc/PID/comm) of the user's builds; they and
        their children are held to buildCpus. By name because builds share
        app.slice with Steam and are scattered over terminal scopes.
      '';
    };

    buildUserUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # T3 Code's agents with all they start, and the Windows CI VM.
      default = [ "app-t3code.slice" "ci-windows-build.service" "ci-windows-www.service" ];
      description = "The user's units in app.slice held to buildCpus.";
    };

    gameCpus = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # i7-14700K: P-core threads 0-15, E-cores 16-27.
      default = "0-15";
      description = "CPUs for Steam games while VR runs; null leaves them alone.";
    };

    gameProcesses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # Steam starts every game under its "reaper", which also adopts Wine's
      # daemons. The Steam client itself is not matched.
      default = [ "reaper" ];
      description = "Process names whose trees are held to gameCpus.";
    };

    gameCpuMaxMHz = lib.mkOption {
      type = lib.types.nullOr lib.types.ints.positive;
      # Unlimited (5.6 GHz) took 160-175 W; the board holds 125 W for longer than
      # a minute, and then the clock drops anyway. 5.0 GHz fits and is steady.
      default = 5000;
      description = ''
        Clock limit of gameCpus while VR runs, with the energy preference set to
        performance; null leaves both alone.
      '';
    };

    gameMemory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      # A hard guarantee for what the game really uses, up to this much; the rest
      # of the system has to do with the remaining RAM and swap.
      default = "8G";
      description = "Memory of Steam games kept from being swapped out; null for none.";
    };

    buildMemory = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = "14G";
      description = ''
        Memory each of buildUserUnits may hold while VR runs before it has to swap
        and drop its own caches, in place of the shared limit on app.slice; null
        leaves both alone.
      '';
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
      default = 3105;
      description = "Highest GPU core clock (MHz) while the floor is set.";
    };
  };

  config = {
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
