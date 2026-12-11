{
  config,
  lib,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.configured.wakewordSecrets;
  voiceprintFile = ../secrets/npu-dictate-voiceprint-${systemArgs.hostname}.age;
  userSecret = file: {
    inherit file;
    owner = systemArgs.username;
    group = "users";
    mode = "0400";
  };
in {
  options.configured.wakewordSecrets = {
    enable = mkEnableOption "agenix-encrypted personal wakeword models and per-host speaker voiceprint for npu-dictate";
  };

  config = mkIf cfg.enable {
    age.secrets =
      {
        npu-dictate-hey-computer = userSecret ../secrets/npu-dictate-hey-computer.onnx.age;
        npu-dictate-hey-puter = userSecret ../secrets/npu-dictate-hey-puter.onnx.age;
      }
      // optionalAttrs (builtins.pathExists voiceprintFile) {
        npu-dictate-voiceprint = userSecret voiceprintFile;
      };
  };
}
