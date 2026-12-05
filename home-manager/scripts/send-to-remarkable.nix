{
  helpers,
  scripts,
  ...
}: {
  send-to-remarkable = helpers.mkScript {
    name = "send-to-remarkable";
    text = ''
      exec ${scripts.rofi-remarkable} send-web "$@"
    '';
  };
}
