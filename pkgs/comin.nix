# GitOps on our servers. CI writes the store path of the system it built into
# .comin/<host> of the deploy branch (ci/advance-deploy-branch.sh). With the
# patch, comin downloads that system instead of evaluating the whole flake,
# which takes over a minute there. Without the file it evaluates as usual.
{comin}:
comin.overrideAttrs (old: {
  patches = (old.patches or []) ++ [../patches/comin-0.14.0-prebuilt-system.patch];
})
