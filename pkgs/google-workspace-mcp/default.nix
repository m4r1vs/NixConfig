{
  lib,
  fetchFromGitHub,
  python3Packages,
}:
python3Packages.buildPythonApplication (finalAttrs: {
  pname = "google-workspace-mcp";
  version = "1.30.1";
  pyproject = true;

  src = fetchFromGitHub {
    owner = "taylorwilsdon";
    repo = "google_workspace_mcp";
    tag = "v${finalAttrs.version}";
    hash = "sha256-VFPDLdno/N3UdznpQQZGtr0PpLGvhA8AqY3lVOQuXW8=";
  };

  build-system = with python3Packages; [
    setuptools
    wheel
  ];

  # In stdio mode, Python's webbrowser.open() spawns xdg-open via
  # BackgroundBrowser without redirecting stdout/stderr, so browsers
  # like Chromium/Brave write "Opening in existing browser session."
  # directly onto the MCP JSON-RPC stdout pipe, crashing the server
  # and killing its localhost:8000 OAuth callback listener before the
  # browser redirects. Launch the browser with stdin/stdout/stderr
  # attached to DEVNULL instead.
  postPatch = ''
    python3 ${./patch-stdio-browser.py}
  '';

  pythonRelaxDeps = true;

  dependencies = with python3Packages; [
    cryptography
    defusedxml
    email-validator
    fastapi
    # fastmcp 3.4.7 requires mcp < 2 (nixos-26.11 bumped default mcp to 2.x, marking fastmcp-slim broken)
    (fastmcp.override {
      fastmcp-slim = fastmcp-slim.override {mcp = mcp_1;};
    })
    google-api-python-client
    google-auth-httplib2
    google-auth-oauthlib
    httpx
    markdown-it-py
    py-key-value-aio
    pyjwt
    pypdf
    python-dotenv
    pytz
    pyyaml
    tzdata
    urllib3
  ];

  # Tests rely on network access and optional GCS/Valkey backends.
  doCheck = false;

  meta = {
    description = "Model Context Protocol (MCP) server for Google Workspace (Calendar, Gmail, Drive, Docs, Sheets)";
    homepage = "https://github.com/taylorwilsdon/google_workspace_mcp";
    license = lib.licenses.mit;
    mainProgram = "workspace-mcp";
  };
})
