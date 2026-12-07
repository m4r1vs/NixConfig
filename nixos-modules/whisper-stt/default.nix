{
  lib,
  config,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.whisperStt;
  homeDir = config.users.users.${systemArgs.username}.home;

  whisperProxy = pkgs.writers.writePython3Bin "whisper-stt-proxy" {
    flakeIgnore = ["E501"];
  } (builtins.readFile ./whisper_proxy.py);
in {
  options.configured.whisperStt = {
    enable = mkEnableOption "local Vulkan-accelerated whisper.cpp STT server with idle VRAM reaping";

    port = mkOption {
      type = types.port;
      default = 52625;
      description = "Loopback port exposing the OpenAI-compatible `/v1/audio/transcriptions` and `/v1/models` endpoints.";
    };

    backendPort = mkOption {
      type = types.port;
      default = 52626;
      description = "Internal loopback port used by the lazily spawned `whisper-server` process.";
    };

    idleTimeoutSecs = mkOption {
      type = types.ints.unsigned;
      default = 300;
      description = "Seconds of inactivity after which `whisper-server` is stopped to return GPU VRAM to 0 MiB (0 disables unloading).";
    };

    threads = mkOption {
      type = types.ints.positive;
      default = 4;
      description = "CPU thread count passed to `whisper-server` alongside Vulkan GPU offload.";
    };

    modelName = mkOption {
      type = types.str;
      default = "whisper-v3:turbo";
      description = "Model identifier reported by `GET /v1/models`.";
    };

    model = mkOption {
      type = types.package;
      default = pkgs.fetchurl {
        name = "ggml-large-v3-turbo-q5_0.bin";
        url = "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin";
        hash = "sha256-OUIhcJzVrR9AxG5gMcphvOiJMebgiMGIKUxtWlX/p+I=";
      };
      description = "GGML Whisper model file passed to `whisper-server -m`.";
    };
  };

  config = mkIf cfg.enable {
    assertions = [
      {
        assertion = !(config.configured.npu.server.enable or false);
        message = "configured.whisperStt and configured.npu.server cannot both be enabled on the same host";
      }
      {
        assertion = cfg.port != cfg.backendPort;
        message = "configured.whisperStt.port and backendPort must differ";
      }
    ];

    /*
    The Vulkan whisper-server sits behind a lightweight stdlib Python proxy that:
    - serves `GET /v1/models` (npu-dictate's liveness probe, which whisper-server
      does not implement) without allocating GPU VRAM;
    - spawns `whisper-server` lazily on the first transcription (~484 ms cold
      load on RTX 2070 SUPER) and stops it after `idleTimeoutSecs` so gaming and
      idle desktop sessions pay 0 MiB VRAM.

    Runs as the login user with `HOME` and `XDG_CACHE_HOME` set so NVIDIA's
    Vulkan shader cache persists across restarts instead of recompiling shaders.
    */
    systemd.services.whisper-stt = {
      description = "Whisper.cpp Vulkan STT server with idle VRAM reaping";
      wantedBy = ["multi-user.target"];
      after = ["network.target"];

      environment = {
        HOME = homeDir;
        XDG_CACHE_HOME = "${homeDir}/.cache";
        XDG_DATA_DIRS = "/run/opengl-driver/share";
        LD_LIBRARY_PATH = "/run/opengl-driver/lib";
      };

      serviceConfig = {
        ExecStart = concatStringsSep " " [
          "${whisperProxy}/bin/whisper-stt-proxy"
          "--host 127.0.0.1"
          "--port ${toString cfg.port}"
          "--backend-port ${toString cfg.backendPort}"
          "--whisper-server ${pkgs.whisper-cpp-vulkan}/bin/whisper-server"
          "--model-path ${cfg.model}"
          "--model-name ${escapeShellArg cfg.modelName}"
          "--threads ${toString cfg.threads}"
          "--idle-timeout-secs ${toString cfg.idleTimeoutSecs}"
        ];
        User = systemArgs.username;
        SupplementaryGroups = ["video" "render"];
        WorkingDirectory = homeDir;
        Restart = "on-failure";
        RestartSec = 5;
      };
    };
  };
}
