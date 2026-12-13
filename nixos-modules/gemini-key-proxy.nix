{
  config,
  lib,
  pkgs,
  ...
}:
with lib; let
  cfg = config.configured.geminiKeyProxy;
  address = "127.0.0.1:${toString cfg.port}";

  # No secret in here: the key comes from the environment at request time.
  # Tab-indented to match `caddy fmt` and avoid startup formatting warnings.
  caddyfile = pkgs.writeText "gemini-key-proxy.Caddyfile" ''
    {
    	admin off
    	auto_https off
    	persist_config off
    	servers {
    		protocols h1
    	}
    }

    # Any other Host (DNS rebinding) matches no site and gets nothing.
    http://${address} {
    	bind 127.0.0.1

    	# A browser page reaching for localhost sends an Origin; agy does not
    	# (measured with agy 1.5.13). Refuse it, so no web page can spend the key.
    	@browser header Origin *
    	handle @browser {
    		respond 403
    	}

    	@api path /v1beta/* /v1/*
    	handle @api {
    		reverse_proxy https://generativelanguage.googleapis.com {
    			# agy sends a placeholder key as this header (never as ?key=);
    			# it is replaced here.
    			header_up X-Goog-Api-Key {env.GEMINI_API_KEY}
    			header_up -Authorization
    		}
    	}

    	handle {
    		respond 403
    	}
    }
  '';

  start = pkgs.writeShellApplication {
    name = "gemini-key-proxy";
    runtimeInputs = [pkgs.caddy];
    text = ''
      GEMINI_API_KEY="$(< "$CREDENTIALS_DIRECTORY/key")"
      export GEMINI_API_KEY
      exec caddy run --adapter caddyfile --config ${caddyfile}
    '';
  };
in {
  options.configured.geminiKeyProxy = {
    enable = mkEnableOption ''
      a local reverse proxy to the Gemini API that adds the API key. The key
      is readable only by root and this service's own dynamic user, so
      nothing running as a login user (hey-computer's automated agent and
      its tools included) can read or leak it. Local programs can still
      spend it through the proxy
    '';

    port = mkOption {
      type = types.port;
      default = 8765;
      description = "Port on 127.0.0.1 the proxy listens on.";
    };

    keyFile = mkOption {
      type = types.path;
      description = ''
        File holding the Gemini API key, readable by root only (an agenix
        secret with owner root, mode 0400). systemd hands it to the service
        through LoadCredential.
      '';
    };
  };

  config = mkIf cfg.enable {
    systemd.services.gemini-key-proxy = {
      description = "Gemini API proxy that adds the API key";
      wantedBy = ["multi-user.target"];
      # Binds 127.0.0.1 and proxies lazily on request; no need to block boot on network-online.
      after = ["network.target"];
      environment = {
        # Caddy wants somewhere to write; nothing secret goes there.
        HOME = "/var/lib/gemini-key-proxy";
        XDG_CONFIG_HOME = "/var/lib/gemini-key-proxy";
        XDG_DATA_HOME = "/var/lib/gemini-key-proxy";
      };
      serviceConfig = {
        ExecStart = getExe start;
        DynamicUser = true;
        StateDirectory = "gemini-key-proxy";
        LoadCredential = "key:${cfg.keyFile}";
        Restart = "on-failure";
        RestartSec = 2;

        UMask = "0077";
        CapabilityBoundingSet = "";
        NoNewPrivileges = true;
        PrivateDevices = true;
        PrivateTmp = true;
        ProtectSystem = "strict";
        ProtectHome = true;
        ProtectProc = "invisible";
        ProcSubset = "pid";
        ProtectClock = true;
        ProtectHostname = true;
        ProtectKernelLogs = true;
        ProtectKernelModules = true;
        ProtectKernelTunables = true;
        ProtectControlGroups = true;
        RestrictNamespaces = true;
        RestrictRealtime = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        MemoryDenyWriteExecute = true;
        RestrictAddressFamilies = ["AF_INET" "AF_INET6" "AF_UNIX"];
        SystemCallArchitectures = "native";
        SystemCallFilter = ["@system-service" "~@privileged @resources"];
      };
    };
  };
}
