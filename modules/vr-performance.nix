# While VR runs (monado.service active): Steam games stay on the P-cores and the
# GPU gets a clock floor; builds can also be moved to the E-cores (off). All of
# it is undone when Monado stops. See docs/vr.md.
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
# Affinity, not cpu.weight: scx_bpfland (1.1.5) has no cgroup callbacks and
# ignores cgroup weights. It does honour affinity, nice and SCHED_IDLE.
# Monado's compositor threads are SCHED_FIFO (cap_sys_nice wrapper), above
# every sched_ext task, so they need no placement.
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
  # CPU list -> names of the processes whose trees are held to it.
  groups =
    lib.optional (cfg.buildCpus != null) { cpus = cfg.buildCpus; names = cfg.buildProcesses; }
    ++ lib.optional (cfg.gameCpus != null) { cpus = cfg.gameCpus; names = cfg.gameProcesses; };
  eachGroup = f: lib.concatMapStrings (g: f g.cpus (lib.concatStringsSep "|" (map lib.escapeRegex g.names))) groups;

  script = pkgs.writeShellApplication {
    name = "vr-performance";
    runtimeInputs = [ pkgs.coreutils pkgs.procps pkgs.util-linux pkgs.gawk config.systemd.package ];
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
          ''}
          while pgrep -u ${user} -x monado-service >/dev/null; do
            # Again each round: a game or build can start at any time. New
            # children inherit the mask, so this mostly finds nothing to change.
            ${eachGroup (cpus: names: ''
              for pid in $(tree_pids '${names}'); do
                [ "$(awk '/^Cpus_allowed_list/ {print $2}' "/proc/$pid/status" 2>/dev/null)" = "${cpus}" ] ||
                  taskset --all-tasks --pid --cpu-list ${cpus} "$pid" >/dev/null 2>&1 || true
              done
            '')}
            sleep 3
          done
          ;;
        restore)
          ${lib.optionalString (cfg.gpuMinClock != null) ''
            ${nvidia-smi} --reset-gpu-clocks || true
          ''}
          ${lib.optionalString (cfg.buildCpus != null) ''
            set_units ""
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
      # Off: with the game already on the P-cores, the further gain was within
      # the noise, and builds lose about half their speed.
      default = null;
      example = "16-27";
      description = "CPUs for builds while VR runs; null leaves them alone.";
    };

    buildUnits = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      default = [ "nix-daemon.service" "sccache-dist-server.service" ];
      description = "System units held to buildCpus (the whole cgroup).";
    };

    buildProcesses = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      # sccache: its server, not cargo, is the parent of the compilers.
      default = [ "cargo" "rustc" "sccache" "ninja" "make" "cmake" "cc1" "cc1plus" "clang" "ld" "mold" "rust-lld" ];
      description = ''
        Process names (as in /proc/PID/comm) of the user's builds; they and
        their children are held to buildCpus. By name because builds share
        app.slice with Steam and are scattered over terminal scopes.
      '';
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
      description = "CPU placement and a GPU clock floor while VR runs";
      # A switch during VR must not drop and re-apply the settings.
      restartIfChanged = false;
      serviceConfig = {
        ExecStart = "${lib.getExe script} run";
        ExecStopPost = "${lib.getExe script} restore";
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
