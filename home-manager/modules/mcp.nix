{
  lib,
  config,
  osConfig,
  pkgs,
  systemArgs,
  ...
}:
with lib; let
  cfg = config.programs.configured.mcp;
  inherit (cfg) gitlab slack context7 grafana linear;
  ageSecrets = osConfig.age.secrets or {};
  hasNetbird =
    (osConfig.services.netbird.enable or false)
    || any (b: (b.name or b) == "netbirdio/tap/netbird") (osConfig.homebrew.brews or []);

  slackReadonlyTools = [
    "channels_list"
    "channels_me"
    "conversations_history"
    "conversations_replies"
    "conversations_search_messages"
    "conversations_unreads"
    "users_search"
    "usergroups_list"
    "usergroups_me"
    "saved_list"
    "attachment_get_data"
  ];
  slackModifyTools =
    slackReadonlyTools
    ++ [
      "conversations_add_message"
      "reactions_add"
      "reactions_remove"
      "conversations_mark"
      "saved_update"
      "saved_clear_completed"
    ];

  slackAuthEnv =
    if slack.authMode == "xoxc"
    then {
      SLACK_MCP_XOXC_TOKEN.file =
        if ageSecrets ? slack-mcp-xoxc
        then ageSecrets.slack-mcp-xoxc.path
        else "${slack.tokenDir}/xoxc";
      SLACK_MCP_XOXD_TOKEN.file =
        if ageSecrets ? slack-mcp-xoxd
        then ageSecrets.slack-mcp-xoxd.path
        else "${slack.tokenDir}/xoxd";
    }
    else if slack.authMode == "xoxp"
    then {
      SLACK_MCP_XOXP_TOKEN.file = "${slack.tokenDir}/xoxp";
    }
    else {
      SLACK_MCP_XOXB_TOKEN.file = "${slack.tokenDir}/xoxb";
    };

  slackToolEnv =
    if slack.permissionMode == "readonly"
    then {
      SLACK_MCP_ENABLED_TOOLS = concatStringsSep "," slackReadonlyTools;
    }
    else if slack.permissionMode == "modify"
    then {
      SLACK_MCP_ENABLED_TOOLS = concatStringsSep "," slackModifyTools;
      SLACK_MCP_ADD_MESSAGE_TOOL = "true";
      SLACK_MCP_REACTION_TOOL = "true";
    }
    else {
      SLACK_MCP_ADD_MESSAGE_TOOL = "true";
      SLACK_MCP_REACTION_TOOL = "true";
      SLACK_MCP_ATTACHMENT_TOOL = "true";
    };

  # Antigravity CLI hardcodes `https://antigravity.google/oauth-callback` for
  # manual `oauth` credentials, which Dex's loopback-only `mcp-cli` client
  # rejects. This helper runs a one-off loopback PKCE login against Dex and
  # writes an independent token entry (with `refresh_token`) into `agy`'s
  # `mcp_oauth_tokens.json` (supporting separate stores for interactive `agy`
  # and `hey-computer` so rotating Dex refresh tokens never contend).
  grafanaMcpAuth = pkgs.writeScriptBin "grafana-mcp-auth" ''
    #!${pkgs.python3}/bin/python3
    import argparse
    import base64
    import datetime
    import hashlib
    import html
    import http.server
    import json
    import os
    import secrets
    import sys
    import urllib.error
    import urllib.parse
    import urllib.request
    import webbrowser

    DEFAULT_URL = ${builtins.toJSON grafana.url}
    DEFAULT_METADATA_URL = ${builtins.toJSON grafana.authServerMetadataUrl}
    DEFAULT_CLIENT_ID = ${builtins.toJSON grafana.clientId}
    DEFAULT_PORT = ${toString grafana.callbackPort}
    DEFAULT_SCOPES = ${builtins.toJSON grafana.scopes}
    DEFAULT_TOKEN_FILE = os.path.expanduser("~/.gemini/antigravity-cli/mcp_oauth_tokens.json")
    HEY_COMPUTER_TOKEN_FILE = os.path.expanduser(
        "${config.xdg.stateHome}/hey-computer/agy/antigravity-cli/mcp_oauth_tokens.json"
    )


    def fetch_json(url, data=None, headers=None):
        req = urllib.request.Request(url, data=data, headers=headers or {})
        with urllib.request.urlopen(req, timeout=15) as resp:
            return json.loads(resp.read().decode("utf-8"))


    def load_tokens(path):
        if not os.path.exists(path):
            return {}
        with open(path, "r", encoding="utf-8") as f:
            return json.load(f)


    def save_tokens_atomic(path, data):
        os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
        tmp = f"{path}.tmp.{os.getpid()}"
        fd = os.open(tmp, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        try:
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(data, f, indent=2)
                f.write("\n")
            os.replace(tmp, path)
        except Exception:
            try:
                os.unlink(tmp)
            except OSError:
                pass
            raise


    def show_status(token_file, server_url):
        tokens = load_tokens(token_file)
        entry = tokens.get(server_url)
        if not entry:
            print(f"No token stored for {server_url} in {token_file}")
            return 1
        tok = entry.get("token") or {}
        print(f"Server:        {server_url}")
        print(f"Client ID:     {entry.get('client_id')}")
        print(f"Token URL:     {entry.get('token_url')}")
        print(f"Expiry:        {tok.get('expiry')}")
        print(f"Refresh token: {'present' if tok.get('refresh_token') else 'missing'}")
        return 0


    def run_oauth(args):
        meta = fetch_json(args.metadata_url)
        auth_endpoint = meta["authorization_endpoint"]
        token_endpoint = meta["token_endpoint"]

        code_verifier = secrets.token_urlsafe(64)
        code_challenge = (
            base64.urlsafe_b64encode(hashlib.sha256(code_verifier.encode("ascii")).digest())
            .rstrip(b"=")
            .decode("ascii")
        )
        state = secrets.token_urlsafe(24)
        redirect_uri = f"http://127.0.0.1:{args.port}/callback"

        result = {"code": None, "error": None}

        class CallbackHandler(http.server.BaseHTTPRequestHandler):
            def do_GET(self):
                parsed = urllib.parse.urlparse(self.path)
                if parsed.path != "/callback":
                    self.send_response(404)
                    self.end_headers()
                    return
                params = urllib.parse.parse_qs(parsed.query)
                if "error" in params:
                    err = params["error"][0]
                    desc = params.get("error_description", [""])[0]
                    result["error"] = f"{err}: {desc}" if desc else err
                    body = f"<h2>Authentication failed</h2><p>{html.escape(result['error'])}</p>"
                    status = 400
                elif params.get("state", [None])[0] != state:
                    result["error"] = "OAuth state mismatch"
                    body = "<h2>Authentication failed</h2><p>State mismatch.</p>"
                    status = 400
                elif "code" not in params:
                    result["error"] = "Missing authorization code"
                    body = "<h2>Authentication failed</h2><p>Missing code.</p>"
                    status = 400
                else:
                    result["code"] = params["code"][0]
                    body = "<h2>Authenticated</h2><p>Token saved for Antigravity CLI. You can close this tab.</p>"
                    status = 200
                self.send_response(status)
                self.send_header("Content-Type", "text/html; charset=utf-8")
                self.end_headers()
                self.wfile.write(body.encode("utf-8"))

            def log_message(self, fmt, *a):
                return

        server = http.server.HTTPServer(("127.0.0.1", args.port), CallbackHandler)
        server.timeout = 180

        auth_params = {
            "client_id": args.client_id,
            "response_type": "code",
            "redirect_uri": redirect_uri,
            "scope": args.scopes,
            "state": state,
            "code_challenge": code_challenge,
            "code_challenge_method": "S256",
            "resource": args.url,
        }
        auth_url = f"{auth_endpoint}?{urllib.parse.urlencode(auth_params)}"

        print(f"Listening on {redirect_uri}")
        print(f"Authorize URL:\n  {auth_url}\n")
        if not args.no_browser:
            webbrowser.open(auth_url)

        while result["code"] is None and result["error"] is None:
            server.handle_request()
        server.server_close()

        if result["error"]:
            print(f"Error: {result['error']}", file=sys.stderr)
            return 1

        token_payload = {
            "grant_type": "authorization_code",
            "client_id": args.client_id,
            "code": result["code"],
            "redirect_uri": redirect_uri,
            "code_verifier": code_verifier,
            "resource": args.url,
        }
        try:
            tok = fetch_json(
                token_endpoint,
                data=urllib.parse.urlencode(token_payload).encode("utf-8"),
                headers={"Content-Type": "application/x-www-form-urlencoded", "Accept": "application/json"},
            )
        except urllib.error.HTTPError as e:
            err_body = e.read().decode("utf-8", errors="replace")
            print(f"Token exchange failed ({e.code}): {err_body}", file=sys.stderr)
            return 1

        expires_in = int(tok.get("expires_in", 3600))
        expiry = (
            datetime.datetime.now(datetime.timezone.utc)
            + datetime.timedelta(seconds=expires_in)
        ).isoformat().replace("+00:00", "Z")

        tokens = load_tokens(args.token_file)
        tokens[args.url] = {
            "client_id": args.client_id,
            "token": {
                "access_token": tok["access_token"],
                "token_type": (tok.get("token_type") or "bearer").lower(),
                "refresh_token": tok.get("refresh_token", ""),
                "expiry": expiry,
                "expires_in": expires_in,
            },
            "token_url": token_endpoint,
            "auth_style": 1,
        }
        save_tokens_atomic(args.token_file, tokens)

        print(f"Saved token for {args.url} -> {args.token_file}")
        print(f"Expiry: {expiry} | Refresh token: {'present' if tok.get('refresh_token') else 'missing'}")

        # Quick sanity ping against the MCP endpoint.
        try:
            init_body = json.dumps({
                "jsonrpc": "2.0",
                "id": 1,
                "method": "initialize",
                "params": {
                    "protocolVersion": "2025-06-18",
                    "capabilities": {},
                    "clientInfo": {"name": "grafana-mcp-auth", "version": "1.0"},
                },
            }).encode("utf-8")
            req = urllib.request.Request(
                args.url,
                data=init_body,
                headers={
                    "Authorization": f"Bearer {tok['access_token']}",
                    "Content-Type": "application/json",
                    "Accept": "application/json, text/event-stream",
                },
            )
            with urllib.request.urlopen(req, timeout=15) as resp:
                print(f"MCP initialize probe: HTTP {resp.status} OK")
        except Exception as e:
            print(f"Warning: MCP initialize probe failed: {e}", file=sys.stderr)

        print("Reload MCP in agy (/mcp -> Reload) or restart agy/hey-computer to pick up the token.")
        return 0


    def resolve_token_files(args):
        if args.token_file:
            return [("custom", os.path.expanduser(args.token_file))]
        if args.target == "interactive":
            return [("interactive", DEFAULT_TOKEN_FILE)]
        if args.target == "hey-computer":
            return [("hey-computer", HEY_COMPUTER_TOKEN_FILE)]
        return [
            ("interactive", DEFAULT_TOKEN_FILE),
            ("hey-computer", HEY_COMPUTER_TOKEN_FILE),
        ]


    def main():
        p = argparse.ArgumentParser(description="Seed Antigravity CLI MCP OAuth tokens via loopback PKCE.")
        p.add_argument("--status", action="store_true", help="Show stored token metadata and exit")
        p.add_argument(
            "--target",
            choices=("interactive", "hey-computer", "all"),
            default="interactive",
            help="Which agy token store to target (ignored when --token-file is set)",
        )
        p.add_argument("--url", default=DEFAULT_URL, help="MCP server URL")
        p.add_argument("--metadata-url", default=DEFAULT_METADATA_URL, help="OIDC discovery URL")
        p.add_argument("--client-id", default=DEFAULT_CLIENT_ID, help="OAuth client_id")
        p.add_argument("--port", type=int, default=DEFAULT_PORT, help="Loopback callback port")
        p.add_argument("--scopes", default=DEFAULT_SCOPES, help="Space-separated OAuth scopes")
        p.add_argument("--token-file", default=None, help="Explicit path to agy mcp_oauth_tokens.json")
        p.add_argument("--no-browser", action="store_true", help="Print URL without opening browser")
        args = p.parse_args()
        targets = resolve_token_files(args)
        rc = 0
        for label, token_file in targets:
            if len(targets) > 1:
                print(f"=== {label} ({token_file}) ===")
            if args.status:
                rc = max(rc, show_status(token_file, args.url))
            else:
                args.token_file = token_file
                rc = max(rc, run_oauth(args))
        sys.exit(rc)


    if __name__ == "__main__":
        main()
  '';
in {
  options.programs.configured.mcp = {
    enable = mkEnableOption "Configuration of Model Context Protocol servers";

    gitlab = {
      enable = mkOption {
        type = types.bool;
        default = systemArgs ? gitlab;
        description = ''
          Whether to expose the GitLab MCP server (OAuth2 authenticated).
          Defaults to `systemArgs ? gitlab` so hosts without a configured work
          GitLab instance (or NetBird VPN) do not spawn it.
        '';
      };

      apiUrl = mkOption {
        type = types.str;
        default = "${systemArgs.gitlab.url or "https://gitlab.tools.meetovo.dev"}/api/v4";
        example = "https://gitlab.example.com/api/v4";
        description = ''
          GitLab API v4 endpoint. The OAuth endpoints are derived from it by
          stripping the `/api/v4` suffix.
        '';
      };

      permissionMode = mkOption {
        type = types.enum ["readonly" "modify" "full"];
        default = "modify";
        description = "Which subset of the GitLab MCP tools is exposed.";
      };

      clientId = mkOption {
        type = types.str;
        default = "4fa10a200cd268c5ef6be43a16f28a46c3dac7b0048b36930152a4b3e16c7cdf";
        description = ''
          Application ID of the GitLab OAuth application. Public
          (non-confidential) OAuth clients use PKCE, so this ID is not a secret.
        '';
      };

      redirectUri = mkOption {
        type = types.str;
        default = "http://127.0.0.1:8888/callback";
        description = ''
          Redirect URI registered with the GitLab OAuth application. The server
          listens on its port while completing the browser flow.
        '';
      };

      tokenPath = mkOption {
        type = types.str;
        default = "${config.xdg.stateHome}/gitlab-mcp/token.json";
        description = ''
          Where the OAuth access/refresh token is cached (mode 0600). The
          server does not create missing parent directories, so this module
          does it during activation.
        '';
      };
    };

    slack = {
      enable = mkOption {
        type = types.bool;
        default = systemArgs.useWorkProfileByDefault;
        description = ''
          Whether to expose the Slack MCP server (korotovsky/slack-mcp-server).
          Defaults to `systemArgs.useWorkProfileByDefault` so non-work and
          downstream hosts do not fail startup when no token files are present.
        '';
      };

      authMode = mkOption {
        type = types.enum ["xoxc" "xoxp" "xoxb"];
        default = "xoxc";
        description = ''
          Slack credential mode:
          - `xoxc`: browser session token (`xoxc`) + `d` cookie (`xoxd`); requires no Slack app install or workspace admin approval.
          - `xoxp`: User OAuth token (`xoxp`) from a Slack app.
          - `xoxb`: Bot token (`xoxb`) from a Slack app (no search or DMs).
        '';
      };

      tokenDir = mkOption {
        type = types.str;
        default = "${config.xdg.stateHome}/slack-mcp";
        description = ''
          Directory (mode 0700) containing mode 0600 token file(s) read at
          startup by the Home Manager env-file wrapper (`xoxc` + `xoxd`,
          `xoxp`, or `xoxb` depending on `authMode`).
        '';
      };

      permissionMode = mkOption {
        type = types.enum ["readonly" "modify" "full"];
        default = "readonly";
        description = ''
          Which subset of Slack MCP tools is exposed:
          - `readonly`: read/search/list/unreads/saved_list/attachments only.
          - `modify`: adds posting messages, reactions, mark-as-read, and saved items updates.
          - `full`: all tools including channel join/leave and usergroup management.
        '';
      };

      enterpriseTls = mkOption {
        type = types.bool;
        default = false;
        description = "Enable custom browser-mimicking TLS handshake (`SLACK_MCP_CUSTOM_TLS`) for strict Enterprise Slack workspaces.";
      };
    };

    context7 = {
      enable = mkOption {
        type = types.bool;
        default = true;
        description = "Whether to expose the Context7 documentation MCP server (`pkgs.context7-mcp`).";
      };
    };

    grafana = {
      enable = mkOption {
        type = types.bool;
        default = hasNetbird;
        description = ''
          Whether to expose the Meetovo Grafana MCP server (read-only metrics,
          logs, and traces; VPN-only behind NetBird `grafana-users`, authenticated
          via Dex OIDC). Defaults to hosts with NetBird configured.
        '';
      };

      url = mkOption {
        type = types.str;
        default = "https://grafana.tools.meetovo.dev/mcp";
        description = "Streamable HTTP endpoint for the Grafana MCP server.";
      };

      authServerMetadataUrl = mkOption {
        type = types.str;
        default = "https://dex.tools.meetovo.dev/.well-known/openid-configuration";
        description = "OIDC discovery document URL used for OAuth authentication.";
      };

      clientId = mkOption {
        type = types.str;
        default = "mcp-cli";
        description = "Static public OAuth client ID registered in Dex.";
      };

      callbackPort = mkOption {
        type = types.port;
        default = 33418;
        description = "Local OAuth callback port used by Claude Code.";
      };

      scopes = mkOption {
        type = types.str;
        default = "openid email profile groups offline_access";
        description = "Space-separated OAuth scopes requested from Dex.";
      };
    };

    linear = {
      enable = mkOption {
        type = types.bool;
        default = systemArgs.useWorkProfileByDefault || (systemArgs ? gitlab) || hasNetbird;
        description = ''
          Whether to expose the Linear MCP server (`https://mcp.linear.app/mcp`).
          Defaults to work hosts (those with `useWorkProfileByDefault`, `gitlab`,
          or NetBird configured).
        '';
      };

      url = mkOption {
        type = types.str;
        default = "https://mcp.linear.app/mcp";
        description = "Streamable HTTP endpoint for the Linear MCP server.";
      };
    };
  };

  config = mkIf cfg.enable {
    home.packages = optional grafana.enable grafanaMcpAuth;

    home.activation =
      optionalAttrs gitlab.enable {
        gitlabMcpTokenDir = hm.dag.entryAfter ["writeBoundary"] ''
          run install -d -m 700 ${escapeShellArg (dirOf gitlab.tokenPath)}
        '';
      }
      // optionalAttrs slack.enable {
        slackMcpTokenDir = hm.dag.entryAfter ["writeBoundary"] ''
          run install -d -m 700 ${escapeShellArg slack.tokenDir}
        '';
      };

    programs.mcp = {
      enable = true;
      servers =
        {
          nixos = {
            # Pinned via the unstable overlay instead of `nix run github:...`,
            # which fetched and built it on every agent start
            command = getExe pkgs.mcp-nixos;
            enabled = true;
          };
        }
        // optionalAttrs linear.enable {
          linear = {
            inherit (linear) url;
          };
        }
        // optionalAttrs context7.enable {
          context7 = {
            command = getExe pkgs.context7-mcp;
            enabled = true;
          };
        }
        // optionalAttrs gitlab.enable {
          gitlab = {
            command = getExe pkgs.gitlab-mcp;
            enabled = true;
            env = {
              GITLAB_API_URL = gitlab.apiUrl;
              GITLAB_PERMISSION_MODE = gitlab.permissionMode;
              GITLAB_USE_OAUTH = "true";
              GITLAB_OAUTH_CLIENT_ID = gitlab.clientId;
              GITLAB_OAUTH_REDIRECT_URI = gitlab.redirectUri;
              GITLAB_OAUTH_TOKEN_PATH = gitlab.tokenPath;
            };
          };
        }
        // optionalAttrs slack.enable {
          slack = {
            command = getExe pkgs.slack-mcp-server;
            args = ["--transport" "stdio"];
            enabled = true;
            env =
              slackAuthEnv
              // slackToolEnv
              // optionalAttrs slack.enterpriseTls {
                SLACK_MCP_CUSTOM_TLS = "true";
              };
          };
        }
        // optionalAttrs grafana.enable {
          grafana = {
            inherit (grafana) url;
            oauth = {
              inherit (grafana) clientId callbackPort authServerMetadataUrl scopes;
            };
          };
        };
    };
  };
}
