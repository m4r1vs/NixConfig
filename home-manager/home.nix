{
  systemArgs,
  lib,
  config,
  osConfig,
  scripts,
  host,
  ...
}: let
  usesBrowser = name: host.isDesktop && builtins.elem name config.programs.configured.browser.installed;
in {
  imports = [
    ./modules
    ./packages.nix
  ];

  home = {
    inherit (systemArgs) username;
    activation.initTheme = lib.hm.dag.entryAfter ["writeBoundary"] ''
      if [ ! -f "$HOME/.theme/palette.json" ]; then
        run ${scripts.custom-wallpaper-theme} "default"
      fi
    '';
    # Colors and shapes of the rofi views, the bar and the notifications. On every
    # activation, as an update can bring new ones; custom-wallpaper-theme writes
    # them otherwise
    activation.materialTheme = lib.mkIf host.isDesktop (
      lib.hm.dag.entryBetween ["reloadSystemd"] ["writeBoundary" "initTheme"] ''
        run ${scripts.material-theme} || true
      ''
    );
    stateVersion = "26.11";
  };

  services = {
    configured = {
      darkman.enable = host.isDesktop;
      kdeconnect.enable = host.isDesktop;
      auto-power-management.enable = host.hasPowerProfiles;
      battery-notify.enable = lib.mkDefault host.hasPowerProfiles;
      auto-upgrade.enable = host.isDesktop || host.isDarwin;
      sd-card-automount.enable = lib.mkDefault host.isDesktop;
    };
    awww.enable = host.windowManager == "hyprland";
    blueman-applet.enable = host.isDesktop && osConfig.services.blueman.enable;
    mpris-proxy.enable = host.isDesktop;
    network-manager-applet.enable = host.isDesktop;
    polkit-gnome.enable = host.isDesktop;
  };

  dconf.settings = lib.mkIf host.isDesktop (
    {
      "org/virt-manager/virt-manager/connections" = {
        autoconnect = ["qemu:///system"];
        uris = ["qemu:///system"];
      };
    }
    // lib.optionalAttrs config.services.blueman-applet.enable {
      # Disable Blueman's AutoConnect plugin: it polls powered-off headsets
      # every 60s (waking the BT radio, spamming bluetoothd, and triggering
      # libdbusmenu warnings in waybar). Modern headsets reconnect on their own.
      "org/blueman/general".plugin-list = ["!AutoConnect"];
      "org/blueman/plugins/autoconnect".services = lib.hm.gvariant.mkEmptyArray (
        lib.hm.gvariant.type.tupleOf [
          lib.hm.gvariant.type.string
          lib.hm.gvariant.type.string
        ]
      );
    }
  );

  programs = {
    configured = {
      airdrop.enable = (!host.isDarwin) && (osConfig.configured.owly.enable or false);
      antigravity-cli.enable = host.isDev;
      bat.enable = true;
      browser-integration.enable = lib.mkDefault host.isGraphical;
      claude-code.enable = host.isDev;
      direnv.enable = true;
      docker-darwin.enable = host.isDarwin;
      fastfetch.enable = true;
      fzf.enable = true;
      galaxy-buds.enable = host.isDev && host.isDesktop && osConfig.services.blueman.enable;
      ghostty.enable = host.isGraphical || host.isWSL;
      git.enable = true;
      helium.enable = usesBrowser "helium";
      # Linux workstations default to local "daemon" mode unless a host overrides
      # it (worknix sets "node"); macOS (nixbook) defaults to a thin Host Node.
      hey-computer = {
        enable =
          (host.isDev && host.hasSttServer && host.windowManager == "hyprland")
          || host.isDarwin;
        mode = lib.mkDefault (
          if host.isDarwin
          then "node"
          else "daemon"
        );
      };
      hunk.enable = host.isDev;
      hyprland = {
        enable = host.windowManager == "hyprland";
        gameMode.enable = host.isDev && host.isX86;
      };
      hyprlock.enable = host.windowManager == "hyprland";
      lazygit.enable = true;
      mcp.enable = host.isDev;
      mpv.enable = host.isGraphical;
      neovim = {
        enable = true;
        profile =
          if host.isDev
          then "full"
          else if host.isServer
          then "minimal"
          else "base";
      };
      newsboat = {
        enable = host.isGraphical;
        starterUrls = lib.mkIf host.isDev ''
          https://www.ndr.de/nachrichten/hamburg/index~rss2.xml "~NDR Hamburg" hamburg news
          https://rss.nytimes.com/services/xml/rss/nyt/HomePage.xml "~NYT: Top Stories" nyt news
          https://rss.nytimes.com/services/xml/rss/nyt/World.xml "~NYT: World" nyt news world
          https://rss.nytimes.com/services/xml/rss/nyt/Magazine.xml "~NYT Magazine" nyt weekend longread
          https://rss.nytimes.com/services/xml/rss/nyt/MostEmailed.xml "~NYT: Most Emailed" nyt weekend longread
          https://rss.nytimes.com/services/xml/rss/nyt/Upshot.xml "~NYT: The Upshot" nyt analysis longread
          https://rss.nytimes.com/services/xml/rss/nyt/Science.xml "~NYT: Science" nyt science longread
          https://rss.nytimes.com/services/xml/rss/nyt/Books/Review.xml "~NYT: Book Review" nyt books longread
          https://www.nytimes.com/svc/collections/v1/publish/https://www.nytimes.com/section/opinion/rss.xml "~NYT: Opinion" nyt opinion weekend
          https://rss.nytimes.com/services/xml/rss/nyt/Europe.xml "~NYT: Europe" nyt news europe weekend
          https://rss.nytimes.com/services/xml/rss/nyt/Technology.xml "~NYT: Technology" nyt tech
          https://rss.nytimes.com/services/xml/rss/nyt/Arts.xml "~NYT: Arts" nyt culture
          https://rss.nytimes.com/services/xml/rss/nyt/MostViewed.xml "~NYT: Most Viewed" nyt news
          https://rss.nytimes.com/services/xml/rss/nyt/DiningandWine.xml "~NYT: Food" nyt food
          https://cooking.nytimes.com/next/api/v1/rss/recipes "~NYT Cooking" nyt cooking recipes
          https://www.theverge.com/rss/index.xml "~The Verge" tech news
          https://www.theverge.com/rss/features/index.xml "~The Verge: Features" tech longread weekend
          https://netzpolitik.org/feed/ "~netzpolitik.org" news
          https://taz.de/!p4608;rss/ "~taz (die tageszeitung)" news
          https://www.deutschlandfunk.de/nachrichten-100.rss "~Deutschlandfunk – Die Nachrichten" news
          https://www.theguardian.com/international/rss "~The Guardian (International)" news
          https://www.theguardian.com/us-news/rss "~The Guardian (US News)" news
          https://restofworld.org/feed/latest "~Rest of World" news
          https://pluralistic.net/feed/ "~Pluralistic (Cory Doctorow)" news
          https://www.youtube.com/feeds/videos.xml?channel_id=UCt7fwAhXDy3oNFTAzF2o8Pw "~theneedledrop" youtube music fantano
          https://daily.bandcamp.com/feed "~Bandcamp Daily" music music-reads
          https://pitchfork.com/feed/feed-album-reviews/rss "~Pitchfork: Album Reviews" music
          https://pitchfork.com/feed/feed-features/rss "~Pitchfork: Features" music music-reads longread
          https://thequietus.com/feed/ "~The Quietus" music music-reads longread
          https://stereogum.com/feed "~Stereogum" music
        '';
      };
      npu-dictate.enable = host.isDesktop && host.hasSttServer;
      oh-my-posh.enable = true;
      opencode.enable = host.isDev;
      openhue.enable = host.isGraphical;
      remarkable.enable = lib.mkDefault host.isGraphical;
      rofi.enable = host.isGraphical;
      spotify-player.enable = host.isGraphical || host.isWSL;
      ssh.enable = true;
      swappy.enable = host.isDesktop;
      swayimg.enable = host.isDesktop;
      tmux.enable = true;
      waybar.enable = lib.mkDefault (host.isDarwin || host.windowManager == "hyprland");
      yazi.enable = lib.mkDefault (host.isGraphical || host.isDev);
      zen.enable = usesBrowser "zen" || host.isDarwin;
      zsh.enable = true;
    };
    home-manager.enable = true;
    k9s.enable = host.isDev;
    obs-studio.enable = host.isDesktop;
    zoxide.enable = true;
  };

  configured = {
    gtk.enable = host.isDesktop;
    qt.enable = host.isDesktop;
    xdg.enable = host.isDesktop;
    hushlogin.enable = host.isDarwin;
  };

  fonts.fontconfig.enable = host.isDesktop;
}
