{
  lib,
  config,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.server.services.netbird-gitlab;
  escapedGitlabHost = escapeRegex cfg.gitlabHost;

  authHelperScript =
    pkgs.writers.writePython3 "nb-gitlab-auth-helper" {
      flakeIgnore = ["E501" "W503"];
    } ''
      import grp
      import json
      import os
      import re
      import select
      import signal
      import socket
      import stat
      import subprocess
      import sys
      import threading
      import time
      from urllib.parse import urlparse

      SOCKET_PATH = ${builtins.toJSON cfg.authHelper.socketPath}
      SOCKET_GROUP = ${builtins.toJSON cfg.authHelper.group}
      MACHINECTL_BIN = "${pkgs.systemd}/bin/machinectl"
      NETBIRD_BIN = "/run/current-system/sw/bin/netbird"

      MAX_REQUEST_BYTES = 256
      STATUS_TIMEOUT_SECS = 5.0
      URL_WAIT_TIMEOUT_SECS = 15.0
      BG_KILL_TIMEOUT_SECS = 120.0
      MAX_URL_BYTES = 4096
      MAX_LINE_BYTES = 8192

      ANSI_RE = re.compile(r"\x1b\[[0-9;?]*[ -/]*[@-~]")
      URL_RE = re.compile(r"https://[^\s\"'<>)\]]+")
      CONNECTED_RE = re.compile(r"(?m)^\s*Management:\s*Connected\b")

      login_lock = threading.Lock()
      bg_lock = threading.Lock()
      active_bg = {"proc": None, "cancel": None, "thread": None}
      shutdown_event = threading.Event()


      def log_info(msg: str) -> None:
          sys.stderr.write(f"nb-gitlab-auth-helper: {msg}\n")
          sys.stderr.flush()


      def strip_ansi(text: str) -> str:
          return ANSI_RE.sub("", text).replace("\r", "")


      def extract_https_url(line: str):
          clean = strip_ansi(line)
          for match in URL_RE.finditer(clean):
              cand = match.group(0).rstrip(".,;:)")
              if not cand or len(cand) > MAX_URL_BYTES:
                  continue
              if any(ord(ch) < 32 or ord(ch) == 127 for ch in cand):
                  continue
              try:
                  parsed = urlparse(cand)
              except ValueError:
                  continue
              if (
                  parsed.scheme == "https"
                  and parsed.netloc
                  and parsed.username is None
                  and parsed.password is None
              ):
                  return cand
          return None


      def kill_process_group(proc: subprocess.Popen) -> None:
          try:
              if proc.poll() is None:
                  try:
                      os.killpg(proc.pid, signal.SIGTERM)
                  except ProcessLookupError:
                      pass
                  try:
                      proc.wait(timeout=2.0)
                  except subprocess.TimeoutExpired:
                      try:
                          os.killpg(proc.pid, signal.SIGKILL)
                      except ProcessLookupError:
                          pass
                      try:
                          proc.wait(timeout=2.0)
                      except subprocess.TimeoutExpired:
                          pass
          finally:
              if proc.stdout is not None:
                  try:
                      proc.stdout.close()
                  except OSError:
                      pass


      def stop_active_bg() -> None:
          with bg_lock:
              cancel = active_bg["cancel"]
              thread = active_bg["thread"]
              proc = active_bg["proc"]
          if cancel is not None:
              cancel.set()
          if thread is not None and thread.is_alive():
              thread.join(timeout=3.0)
          if proc is not None and proc.poll() is None:
              kill_process_group(proc)
          with bg_lock:
              active_bg["proc"] = None
              active_bg["cancel"] = None
              active_bg["thread"] = None


      def spawn_bg_watcher(proc: subprocess.Popen, timeout_secs: float) -> None:
          cancel = threading.Event()
          deadline = time.monotonic() + timeout_secs

          def _watch() -> None:
              fd = proc.stdout.fileno() if proc.stdout is not None else None
              try:
                  while not cancel.is_set() and not shutdown_event.is_set():
                      if proc.poll() is not None:
                          break
                      remaining = deadline - time.monotonic()
                      if remaining <= 0:
                          log_info("background netbird login reached 120s timeout; terminating")
                          break
                      wait_for = min(0.5, remaining)
                      if fd is not None:
                          try:
                              ready, _, _ = select.select([fd], [], [], wait_for)
                          except (OSError, ValueError):
                              ready = []
                          if ready:
                              try:
                                  chunk = os.read(fd, 4096)
                                  if not chunk:
                                      fd = None
                              except BlockingIOError:
                                  pass
                              except OSError:
                                  fd = None
                      else:
                          time.sleep(wait_for)
              finally:
                  if proc.poll() is None:
                      kill_process_group(proc)
                  else:
                      if proc.stdout is not None:
                          try:
                              proc.stdout.close()
                          except OSError:
                              pass
                  log_info(f"background netbird login finished (rc={proc.returncode})")
                  with bg_lock:
                      if active_bg["proc"] is proc:
                          active_bg["proc"] = None
                          active_bg["cancel"] = None
                          active_bg["thread"] = None

          thread = threading.Thread(target=_watch, name="nb-bg-watch", daemon=True)
          with bg_lock:
              active_bg["proc"] = proc
              active_bg["cancel"] = cancel
              active_bg["thread"] = thread
          thread.start()


      def check_netbird_connected() -> bool:
          argv = [
              MACHINECTL_BIN,
              "shell",
              "--quiet",
              "root@nb-gitlab",
              NETBIRD_BIN,
              "status",
          ]
          proc = subprocess.Popen(
              argv,
              stdin=subprocess.DEVNULL,
              stdout=subprocess.PIPE,
              stderr=subprocess.STDOUT,
              start_new_session=True,
          )
          try:
              out, _ = proc.communicate(timeout=STATUS_TIMEOUT_SECS)
          except subprocess.TimeoutExpired:
              kill_process_group(proc)
              log_info("netbird status timed out")
              return False
          clean = strip_ansi((out or b"").decode("utf-8", errors="replace"))
          return bool(CONNECTED_RE.search(clean))


      def start_netbird_login() -> dict:
          stop_active_bg()
          connected = check_netbird_connected()
          if connected:
              argv = [
                  MACHINECTL_BIN,
                  "shell",
                  "--quiet",
                  "root@nb-gitlab",
                  NETBIRD_BIN,
                  "login",
                  "--extend",
                  "--no-browser",
              ]
              mode = "extend"
          else:
              argv = [
                  MACHINECTL_BIN,
                  "shell",
                  "--quiet",
                  "root@nb-gitlab",
                  NETBIRD_BIN,
                  "up",
                  "--no-browser",
              ]
              mode = "up"

          try:
              proc = subprocess.Popen(
                  argv,
                  stdin=subprocess.DEVNULL,
                  stdout=subprocess.PIPE,
                  stderr=subprocess.STDOUT,
                  start_new_session=True,
              )
          except OSError:
              log_info(f"failed to spawn machinectl ({mode})")
              return {"status": "error", "message": "failed to start NetBird login helper"}

          if proc.stdout is None:
              kill_process_group(proc)
              return {"status": "error", "message": "NetBird helper stdout unavailable"}

          fd = proc.stdout.fileno()
          os.set_blocking(fd, False)
          deadline = time.monotonic() + URL_WAIT_TIMEOUT_SECS
          line_buf = ""

          while True:
              remaining = deadline - time.monotonic()
              if remaining <= 0:
                  kill_process_group(proc)
                  log_info(f"start_login ({mode}) -> timeout waiting for SSO URL")
                  return {
                      "status": "error",
                      "message": "timed out waiting for NetBird SSO URL",
                  }

              try:
                  ready, _, _ = select.select([fd], [], [], min(0.25, remaining))
              except (OSError, ValueError):
                  ready = []

              if ready:
                  try:
                      chunk = os.read(fd, 4096)
                  except BlockingIOError:
                      continue
                  except OSError:
                      chunk = b""

                  if not chunk:
                      # EOF: scan any remaining partial line before checking exit code.
                      if line_buf:
                          url = extract_https_url(line_buf)
                          if url:
                              spawn_bg_watcher(proc, BG_KILL_TIMEOUT_SECS)
                              log_info(f"start_login ({mode}) -> status=url")
                              return {"status": "url", "url": url}
                      try:
                          rc = proc.wait(timeout=2.0)
                      except subprocess.TimeoutExpired:
                          kill_process_group(proc)
                          rc = -1
                      else:
                          try:
                              proc.stdout.close()
                          except OSError:
                              pass
                      if rc == 0:
                          log_info(f"start_login ({mode}) -> status=already_connected")
                          return {"status": "already_connected"}
                      log_info(f"start_login ({mode}) -> status=error (exit={rc})")
                      return {
                          "status": "error",
                          "message": "NetBird login exited without returning an SSO URL",
                      }

                  line_buf += chunk.decode("utf-8", errors="replace")
                  while "\n" in line_buf:
                      line, line_buf = line_buf.split("\n", 1)
                      url = extract_https_url(line)
                      if url:
                          spawn_bg_watcher(proc, BG_KILL_TIMEOUT_SECS)
                          log_info(f"start_login ({mode}) -> status=url")
                          return {"status": "url", "url": url}
                  if len(line_buf) > MAX_LINE_BYTES:
                      line_buf = line_buf[-MAX_LINE_BYTES:]
              elif proc.poll() is not None:
                  # Process exited; drain once more before concluding.
                  try:
                      tail = os.read(fd, 4096)
                  except (BlockingIOError, OSError):
                      tail = b""
                  if tail:
                      line_buf += tail.decode("utf-8", errors="replace")
                  for line in line_buf.splitlines():
                      url = extract_https_url(line)
                      if url:
                          spawn_bg_watcher(proc, BG_KILL_TIMEOUT_SECS)
                          log_info(f"start_login ({mode}) -> status=url")
                          return {"status": "url", "url": url}
                  rc = proc.returncode
                  try:
                      proc.stdout.close()
                  except OSError:
                      pass
                  if rc == 0:
                      log_info(f"start_login ({mode}) -> status=already_connected")
                      return {"status": "already_connected"}
                  log_info(f"start_login ({mode}) -> status=error (exit={rc})")
                  return {
                      "status": "error",
                      "message": "NetBird login exited without returning an SSO URL",
                  }


      def send_reply(conn: socket.socket, payload: dict) -> None:
          raw = (json.dumps(payload, separators=(",", ":")) + "\n").encode("utf-8")
          try:
              conn.sendall(raw)
          except OSError:
              pass


      def handle_client(conn: socket.socket) -> None:
          try:
              conn.settimeout(2.0)
              buf = bytearray()
              while len(buf) <= MAX_REQUEST_BYTES:
                  try:
                      chunk = conn.recv(MAX_REQUEST_BYTES + 1 - len(buf))
                  except socket.timeout:
                      send_reply(conn, {"status": "error", "message": "request timed out"})
                      return
                  if not chunk:
                      break
                  buf.extend(chunk)
                  if b"\n" in chunk:
                      break

              if len(buf) > MAX_REQUEST_BYTES:
                  send_reply(conn, {"status": "error", "message": "request too large"})
                  return

              line_bytes = bytes(buf).split(b"\n", 1)[0]
              try:
                  req = json.loads(line_bytes.decode("utf-8"))
              except (UnicodeDecodeError, json.JSONDecodeError):
                  send_reply(conn, {"status": "error", "message": "invalid JSON request"})
                  return

              if (
                  not isinstance(req, dict)
                  or set(req.keys()) != {"op"}
                  or req.get("op") != "start_login"
              ):
                  send_reply(conn, {"status": "error", "message": "unsupported operation"})
                  return

              if not login_lock.acquire(blocking=False):
                  send_reply(conn, {"status": "error", "message": "VPN login already in progress"})
                  return

              try:
                  reply = start_netbird_login()
              finally:
                  login_lock.release()
              send_reply(conn, reply)
          except Exception:
              log_info("unexpected error while handling client connection")
              send_reply(conn, {"status": "error", "message": "internal helper error"})
          finally:
              try:
                  conn.close()
              except OSError:
                  pass


      def prepare_socket() -> socket.socket:
          parent = os.path.dirname(os.path.abspath(SOCKET_PATH))
          if os.path.islink(parent):
              raise RuntimeError("refusing symlink parent directory for helper socket")
          if not os.path.isdir(parent):
              raise RuntimeError("helper socket parent directory does not exist")

          if os.path.lexists(SOCKET_PATH):
              st = os.lstat(SOCKET_PATH)
              if stat.S_ISLNK(st.st_mode):
                  raise RuntimeError("refusing symlink at helper socket path")
              if not stat.S_ISSOCK(st.st_mode):
                  raise RuntimeError("refusing non-socket path at helper socket path")
              os.unlink(SOCKET_PATH)

          gid = grp.getgrnam(SOCKET_GROUP).gr_gid
          srv = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
          os.umask(0o077)
          srv.bind(SOCKET_PATH)
          os.chown(SOCKET_PATH, 0, gid)
          os.chmod(SOCKET_PATH, 0o660)
          srv.listen(8)
          srv.settimeout(1.0)
          return srv


      def cleanup_socket() -> None:
          try:
              if os.path.lexists(SOCKET_PATH):
                  st = os.lstat(SOCKET_PATH)
                  if not stat.S_ISLNK(st.st_mode) and stat.S_ISSOCK(st.st_mode):
                      os.unlink(SOCKET_PATH)
          except OSError:
              pass


      def main() -> int:
          def _on_signal(_signum, _frame) -> None:
              shutdown_event.set()

          signal.signal(signal.SIGTERM, _on_signal)
          signal.signal(signal.SIGINT, _on_signal)
          signal.signal(signal.SIGPIPE, signal.SIG_IGN)

          srv = prepare_socket()
          log_info(f"listening on {SOCKET_PATH} (group={SOCKET_GROUP}, mode=0660)")
          try:
              while not shutdown_event.is_set():
                  try:
                      conn, _ = srv.accept()
                  except socket.timeout:
                      continue
                  except OSError:
                      if shutdown_event.is_set():
                          break
                      raise
                  worker = threading.Thread(target=handle_client, args=(conn,), daemon=True)
                  worker.start()
          finally:
              try:
                  srv.close()
              except OSError:
                  pass
              stop_active_bg()
              cleanup_socket()
          return 0


      if __name__ == "__main__":
          raise SystemExit(main())
    '';
in {
  options.configured.server.services.netbird-gitlab = {
    enable = mkEnableOption "isolated NetBird container exposing strictly GitLab HTTPS (443) and Git SSH";

    managementUrl = mkOption {
      type = types.singleLineStr;
      default = "https://netbird.meetovo.dev";
      description = "NetBird management server URL.";
    };

    gitlabHost = mkOption {
      type = types.singleLineStr;
      default = "gitlab.tools.meetovo.dev";
      description = "GitLab hostname allowlisted through the container proxy (exact match plus subdomains).";
    };

    hostAddress = mkOption {
      type = types.singleLineStr;
      default = "10.233.1.1";
      description = "Host-side IPv4 address of the container veth link.";
    };

    localAddress = mkOption {
      type = types.singleLineStr;
      default = "10.233.1.2";
      description = "Container-side IPv4 address of the veth link (where the allowlisted proxy listens).";
    };

    externalInterface = mkOption {
      type = types.singleLineStr;
      default = "ens4";
      description = "Host external network interface used for outbound container NAT.";
    };

    sshProxyPort = mkOption {
      type = types.port;
      default = 2222;
      description = "Container TCP port forwarding Git SSH strictly to `<gitlabHost>:22`.";
    };

    authHelper = {
      enable = mkEnableOption "narrow root Unix-socket helper for triggering NetBird SSO login inside nb-gitlab";

      group = mkOption {
        type = types.str;
        default = "hey-computer";
        description = "Group allowed to connect to the NetBird SSO helper Unix socket (mode 0660).";
      };

      socketPath = mkOption {
        type = types.str;
        default = "/run/nb-gitlab-auth/helper.sock";
        description = "Unix domain socket path bound by nb-gitlab-auth-helper.service.";
      };
    };
  };

  config = mkIf cfg.enable {
    # Outbound NAT solely for the isolated container veth (`ve-nb-gitlab` is
    # 12 chars, staying safely under Linux's 15-character IFNAMSIZ limit).
    networking = {
      nat = {
        enable = true;
        internalInterfaces = ["ve-nb-gitlab"];
        inherit (cfg) externalInterface;
      };

      # Resolve the GitLab hostname directly to the SNI-enforced TLS passthrough
      # proxy inside the container so the host never receives NetBird L3 routes.
      hosts.${cfg.localAddress} = [cfg.gitlabHost];
    };

    systemd.services.nb-gitlab-auth-helper = mkIf cfg.authHelper.enable {
      description = "Narrow Unix-socket helper for triggering NetBird SSO login inside nb-gitlab";
      after = ["container@nb-gitlab.service"];
      wants = ["container@nb-gitlab.service"];
      wantedBy = ["multi-user.target"];
      onFailure = ["gcp-alert-unit-failed@%n.service"];
      serviceConfig = {
        Type = "simple";
        Group = cfg.authHelper.group;
        RuntimeDirectory = "nb-gitlab-auth";
        RuntimeDirectoryMode = "0750";
        ExecStart = "${authHelperScript}";
        Restart = "on-failure";
        RestartSec = 2;
        UMask = "0077";
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
      };
    };

    containers.nb-gitlab = {
      autoStart = true;
      privateNetwork = true;
      inherit (cfg) hostAddress localAddress;
      enableTun = true;
      additionalCapabilities = ["CAP_NET_ADMIN"];

      config = {
        nixpkgs.pkgs = pkgs;
        boot.kernel.sysctl."net.ipv4.ip_forward" = 0;

        networking = {
          useHostResolvConf = false;
          firewall = {
            enable = true;
            # Allow only the host veth endpoint to reach the SNI HTTPS and Git SSH proxies.
            # Note: `containers.nb-gitlab` uses the default iptables firewall backend
            # (`networking.nftables.enable = false`), so use `extraCommands` rather than
            # the nftables-only `extraInputRules`. `nixos-fw` is flushed on every reload.
            extraCommands = ''
              iptables -w -A nixos-fw -i eth0 -s ${cfg.hostAddress} -p tcp --dport 443 -j nixos-fw-accept
              iptables -w -A nixos-fw -i eth0 -s ${cfg.hostAddress} -p tcp --dport ${toString cfg.sshProxyPort} -j nixos-fw-accept
            '';
          };
        };

        services = {
          resolved.enable = true;

          netbird = {
            enable = true;
            ui.enable = false;
            clients.default.environment.NB_MANAGEMENT_URL = cfg.managementUrl;
          };

          nginx = {
            enable = true;
            recommendedOptimisation = false;
            recommendedProxySettings = false;
            recommendedTlsSettings = false;
            recommendedGzipSettings = false;
            virtualHosts = {};
            streamConfig = ''
              resolver 127.0.0.53 valid=30s ipv6=off;

              map $ssl_preread_server_name $gitlab_https_upstream {
                ~^([a-zA-Z0-9-]+\.)*${escapedGitlabHost}$ $ssl_preread_server_name:443;
                default "";
              }

              map $remote_addr $gitlab_ssh_upstream {
                default "${cfg.gitlabHost}:22";
              }

              server {
                listen ${cfg.localAddress}:443;
                ssl_preread on;
                proxy_pass $gitlab_https_upstream;
                proxy_connect_timeout 10s;
                proxy_timeout 300s;
              }

              server {
                listen ${cfg.localAddress}:${toString cfg.sshProxyPort};
                proxy_pass $gitlab_ssh_upstream;
                proxy_connect_timeout 10s;
                proxy_timeout 600s;
              }
            '';
          };
        };

        systemd.services.nginx = {
          after = ["systemd-resolved.service" "netbird.service"];
          wants = ["systemd-resolved.service"];
        };

        system.stateVersion = "26.11";
      };
    };
  };
}
