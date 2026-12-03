{
  pkgs,
  helpers,
  ...
}: {
  mediaplayer-wrapper = helpers.mkScript {
    name = "mediaplayer-wrapper";
    text = ''
      ${pkgs.waybar-mpris}/bin/waybar-mpris --autofocus --play "󰐊" --pause "󰏤" --order "SYMBOL:TITLE:ARTIST" \
        | ${pkgs.jq}/bin/jq --unbuffered -R -c 'fromjson? | if .text == "󰐊 " then {} else . end'
    '';
  };
}
