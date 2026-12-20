{
  lib,
  antigravity-cli,
}: let
  sources = {
    version = "1.6.2";
    platforms = {
      aarch64-darwin.libSystem = {
        url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-6330288968695808/darwin-arm/cli_mac_arm64.tar.gz";
        hash = "sha512-KcN9LigJ7qDulvrrV3Pj+/WuUrRK9m82/HiNFFBv4e89ySGaFa/V9y/FT59+f8KDXySyPALw9cIIZkwfKKzTAA==";
      };
      aarch64-linux = {
        glibc = {
          url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-6330288968695808/linux-arm/cli_linux_arm64.tar.gz";
          hash = "sha512-4RENsl890q2hXe2+idDNf8t2BtWAALAsYWZpkwcsSFOCVkugWdL0iKzvlNJziEDBwfmMv2rf3i6+CJC7ehf8hA==";
        };
        musl = {
          url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-6330288968695808/linux-arm-musl/cli_linux_arm64_musl.tar.gz";
          hash = "sha512-AUO2brwc9Wr+xzlujQMwqRNZAyVFrgFvOSh5Xi/ZkjRZhkX+69zBLwGBvvZ6LOT8gUkvuzSvBsEl9uCRxDfqhw==";
        };
      };
      x86_64-linux = {
        glibc = {
          url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-6330288968695808/linux-x64/cli_linux_x64.tar.gz";
          hash = "sha512-OqSeEl4zzD0QrhU07cRNAgOMoRb+ubzpfzuD0eTlgJv6t9XldwxiWvGvd9VXGtzDmeYSHEtygXrask4n6/fa4g==";
        };
        musl = {
          url = "https://storage.googleapis.com/antigravity-public/antigravity-cli/1.6.2-6330288968695808/linux-x64-musl/cli_linux_x64_musl.tar.gz";
          hash = "sha512-VKfoTcU9YE2E+uNOvWbIpgBiBUGYOnvi3xdmhnrlw/82aMbIp7ld87ptYqAP/756e2Lltwlp0IYWpSLxlSq87g==";
        };
      };
    };
  };
in
  # Temporary override until antigravity-cli >= 1.6.2 lands in nixpkgs_master
  # (1.5.30+ enforces settings.json permissions.deny under ACP always-proceed).
  if lib.versionOlder antigravity-cli.version sources.version
  then
    antigravity-cli.overrideAttrs (oldAttrs: {
      passthru = oldAttrs.passthru // {inherit sources;};
    })
  else antigravity-cli
