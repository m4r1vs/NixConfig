let
  marius = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIN6sMTjk1LAXVX9qRKsB3VgsfqCfcJSeosgoYWTgSHW";
  worknix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIHyXq6MxwAcn55nD22wBAdUC4gikMSF78zlT/MMQCbmx";
  desknix = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIIA8y3pICsx5j+ZhbMc1/R9ouxLWIo5K8nCcNQqfGapg";
  nixbook = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIG+pbZ5F6Pc8I+5kAYrMO1r9FoUNI7BSfrfrxd9kDNYC";
  worknixKeys = [
    marius
    worknix
  ];
  wakewordKeys = [
    marius
    worknix
    desknix
  ];
  gitlabKeys = [
    marius
    worknix
    nixbook
  ];
in {
  "hey-computer-memory.age".publicKeys = worknixKeys;
  "hey-computer-notification-senders.age".publicKeys = worknixKeys;
  "hey-computer-whatsapp-allow.age".publicKeys = worknixKeys;
  "hey-computer-signal-allow.age".publicKeys = worknixKeys;
  "hey-computer-signal-account.age".publicKeys = worknixKeys;
  "google-workspace-client-secret.age".publicKeys = worknixKeys;
  "slack-mcp-xoxc.age".publicKeys = worknixKeys;
  "slack-mcp-xoxd.age".publicKeys = worknixKeys;
  "gitlab-pat.age".publicKeys = gitlabKeys;
  # Host key only: the user's key is readable by every program the user runs.
  "gemini-api-key.age".publicKeys = [worknix];
  # Shared multi-mic wakeword heads + per-host speaker voiceprints for npu-dictate.
  "npu-dictate-hey-computer.onnx.age".publicKeys = wakewordKeys;
  "npu-dictate-hey-puter.onnx.age".publicKeys = wakewordKeys;
  "npu-dictate-voiceprint-worknix.age".publicKeys = [
    marius
    worknix
  ];
  "npu-dictate-voiceprint-desknix.age".publicKeys = [
    marius
    desknix
  ];
}
