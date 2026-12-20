{pkg}:
# Upstream's flake keeps a stale npmDepsHash (last bumped 2026-10-25, package-lock.json
# changed since). Only swap in the right hash while upstream still ships the stale one,
# so a fixed upstream flake takes over on its own.
if pkg.npmDeps.outputHash == "sha256-rxVqWV00i85MVaiRrNZ3PANu0htwv1N2h2KRdNLBh3M="
then
  pkg.overrideAttrs (oldAttrs: {
    npmDeps = oldAttrs.npmDeps.overrideAttrs {
      outputHash = "sha256-/jKqxbLxL4mSsBbzlGsaFXOK8aYihYm/+PZ7H8MeR4U=";
    };
  })
else pkg
