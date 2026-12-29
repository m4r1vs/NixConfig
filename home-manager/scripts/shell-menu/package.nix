# The library of the menus that are written in Python, for `libraries` of writePython3
{pkgs}: let
  python = pkgs.python3Packages;
in
  python.toPythonModule (pkgs.runCommandLocal "shell-menu" {nativeBuildInputs = [python.flake8];} ''
    # As writePython3 does it for the programs
    flake8 --ignore E501,W503 ${./shell_menu.py}
    install -Dm644 ${./shell_menu.py} $out/${pkgs.python3.sitePackages}/shell_menu.py
  '')
