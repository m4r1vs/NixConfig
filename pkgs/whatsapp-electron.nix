{whatsapp-electron}:
# Drop the "[Default Account] :: " account-name prefix from notification titles
whatsapp-electron.overrideAttrs (oldAttrs: {
  postPatch =
    (oldAttrs.postPatch or "")
    + ''
      substituteInPlace src/main.js \
        --replace-fail 'title: `[''${this.instances[data.id].name}] :: ''${data.title}`,' 'title: data.title,'
    '';
})
