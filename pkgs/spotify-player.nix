{
  cacert,
  spotify-player,
  isDesktop,
}:
# Add title, add playing animation and fix podcasts not loading
(spotify-player.override (
  {withSixel = false;}
  // (
    if isDesktop
    then {withAudioBackend = "pulseaudio";}
    else {
      withAudioBackend = "";
      withStreaming = false;
      withDaemon = false;
      withMediaControl = false;
      withNotify = false;
    }
  )
))
.overrideAttrs (old: {
  # Its tests create HTTP clients, which fail without CA certificates
  nativeCheckInputs = (old.nativeCheckInputs or []) ++ [cacert];
})
