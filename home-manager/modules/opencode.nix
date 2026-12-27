{
  lib,
  config,
  pkgs,
  inputs,
  systemArgs,
  host,
  ...
}:
with lib; let
  cfg = config.programs.configured.opencode;
  hasMeetovo = systemArgs ? gitlab;

  # Transform programs.mcp.servers into OpenCode v2's `mcp.servers` schema
  # instead of Home Manager's built-in `enableMcpIntegration`, which currently
  # emits deprecated v1 top-level keys, drops `oauth`, and passes raw `{file:...}`
  # tokens without stripping trailing newlines.
  toOpencodeV2McpServer = name: server: let
    isRemote = (server.url or null) != null;
    enabled = lib.hm.mcp.resolveEnabled server;
    wrapped =
      if isRemote
      then server
      else lib.hm.mcp.wrapEnvFilesCommand {inherit pkgs name;} server;
    oauth = server.oauth or null;
    renderedOAuth =
      if oauth == null
      then null
      else if builtins.isBool oauth
      then oauth
      else
        filterAttrs (_: v: v != null) {
          client_id = oauth.clientId or null;
          client_secret = oauth.clientSecret or null;
          scope = oauth.scopes or (oauth.scope or null);
          callback_port = oauth.callbackPort or null;
          redirect_uri =
            if (oauth.redirectUri or null) != null
            then oauth.redirectUri
            else if (oauth.callbackPort or null) != null
            then "http://127.0.0.1:${toString oauth.callbackPort}/callback"
            else null;
          auth_server_metadata_url = oauth.authServerMetadataUrl or null;
        };
  in
    optionalAttrs (enabled == false) {disabled = true;}
    // (
      if isRemote
      then
        {
          type = "remote";
          inherit (server) url;
        }
        // optionalAttrs ((server.headers or {}) != {}) {inherit (server) headers;}
        // optionalAttrs (renderedOAuth != null) {oauth = renderedOAuth;}
      else
        {
          type = "local";
          command = [(toString wrapped.command)] ++ (wrapped.args or []);
        }
        // optionalAttrs ((wrapped.env or {}) != {}) {environment = wrapped.env;}
    );

  mcpServers =
    if config.programs.mcp.enable
    then mapAttrs toOpencodeV2McpServer config.programs.mcp.servers
    else {};

  # Skills auto-discovered from ~/.claude/skills/ that rely on Claude Desktop /
  # claude.ai connectors, artifacts, or memory tools unavailable in OpenCode,
  # plus the uppercase APFS duplicate of `hunk` (already registered below).
  deniedClaudeSkills = [
    "built-in-browser"
    "chrome-browser"
    "computer-use"
    "docs"
    "google-workspace"
    "import-memory"
    "morning"
    "HUNK"
  ];
in {
  options.programs.configured.opencode = {
    enable = mkEnableOption "Multi-provider AI coding CLI";
  };

  config = mkIf cfg.enable {
    programs.opencode = {
      enable = true;
      mutableSettings = true;
      validateFiles = {
        config = true;
        cli = true;
      };
      context =
        ''
          # Architectural & Design Decisions

          Do not silently commit to non-trivial structural decisions when multiple valid designs exist or requirements are underspecified. Pause and propose concise options with trade-offs before implementing when choosing:

          - **Data structures & state ownership:** core in-memory representations, domain models, caching/indexing strategies, and where mutable state lives.
          - **Schemas & persistence:** database tables/migrations, wire/config file formats, and serialization contracts.
          - **Boundaries & abstractions:** public APIs, module splits, new dependencies, or concurrency/error-handling models.

          Proceed directly on local, easily reversible implementation details (helpers, formatting, straightforward bug fixes, or patterns already established in the codebase).

          # Shell & Environment

          - **zsh (no word-splitting):** Shell commands run in `zsh` without `SH_WORD_SPLIT`. Never write `cmd="git status"; $cmd` or `for f in $lines` — use zsh arrays (`cmd=(git status); $cmd`), `''${=var}`, or `bash -c`.
          - **`ls` is aliased to `lsd`:** Use `command ls` (or `find`/`stat`) when standard `ls` output or flags are needed${
            if host.isDarwin
            then " (macOS ships BSD `ls`, which lacks GNU flags like `--time-style`)"
            else " (NixOS ships GNU `ls`)"
          }.
          - **Nix / direnv:** Repo runtimes (`node`, `python3`, `psql`, `dev`) come from `.envrc` / Nix shells. If a binary is missing on `PATH` (especially in worktrees), prefix with `direnv exec <checkout>`.
        ''
        + optionalString host.isLinux ''
          - **`/tmp` is tmpfs:** Wiped on reboot; store durable workflow scripts or scratch state inside the current repo's gitignored working directory, not `/tmp`.
        ''
        + optionalString (hasMeetovo && config.programs.configured.claude-code.enable) ''

          # Personal Meetovo Context

          When working inside `~/Projects/meetovo/`, read `~/Projects/meetovo/CLAUDE.md` for personal observability (Grafana VictoriaLogs/LogsQL), GitLab/NetBird VPN, and Linear QA sub-ticket conventions.
        '';
      skills = {
        # Read from the source tree: referencing the built package forces a
        # bun2nix IFD, which breaks evaluating Linux hosts from darwin.
        hunk = "${inputs.hunk}/packages/hunk/skills/hunk-review/SKILL.md";
        m3-expressive = "${inputs.m3-expressive}/skills/m3-expressive";
      };
      settings =
        {
          update = "disable";
          share = "disabled";
          permissions = [
            {
              action = "*";
              resource = "*";
              effect = "allow";
            }
            {
              action = "shell";
              resource = "npm test*";
              effect = "ask";
            }
            {
              action = "shell";
              resource = "npm run test:cov*";
              effect = "ask";
            }
            {
              action = "shell";
              resource = "git push --force*";
              effect = "ask";
            }
            {
              action = "shell";
              resource = "git push -f*";
              effect = "ask";
            }
          ];
          policies =
            map (skill: {
              action = "skill.use";
              resource = skill;
              effect = "deny";
            })
            deniedClaudeSkills;
        }
        // optionalAttrs (mcpServers != {}) {
          mcp.servers = mcpServers;
        };
      cli = {
        theme = {
          name = "system";
          mode = "system";
        };
        attention = {
          notifications = true;
          sound = false;
        };
        terminal = {
          title = true;
        };
        session = {
          permissions = "prompt";
        };
        highlights = false;
      };
    };
  };
}
