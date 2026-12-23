# com.apple.symbolichotkeys AppleSymbolicHotKeys, generated from the live system.
# CustomUserPreferences replaces this dict as a whole, so every entry is listed:
# an entry left out falls back to the macOS default.
# parameters = [charCode keyCode modifierMask]; masks: 0x20000 shift, 0x40000 ctrl,
# 0x80000 opt, 0x100000 cmd, 0x800000 function-key flag (arrows, F-keys).
# The Space hotkeys (79, 81, 118-126) sit on ctrl+opt+shift+cmd, which skhd sends for
# left Command (modules/yabai.nix): a mask cannot tell left from right Command, and
# cmd+1..9 and cmd+arrows belong to the apps.
{
  "7" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 120 8650752];
    };
  }; # move focus to menu bar
  "8" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 99 8650752];
    };
  }; # move focus to Dock
  "9" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 48 262144];
    };
  }; # move focus to active/next window
  "10" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 96 8650752];
    };
  }; # move focus to window toolbar
  "11" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 97 8650752];
    };
  }; # move focus to floating window
  "12" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 122 8650752];
    };
  }; # turn keyboard access on/off
  "13" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 98 8650752];
    };
  }; # change the way Tab moves focus
  "15" = {enabled = false;}; # accessibility: zoom on/off
  "16" = {enabled = false;};
  "17" = {enabled = false;}; # zoom in
  "18" = {enabled = false;};
  "19" = {enabled = false;}; # zoom out
  "20" = {enabled = false;};
  "21" = {enabled = false;}; # invert colours
  "22" = {enabled = false;};
  "23" = {enabled = false;}; # smoothing
  "24" = {enabled = false;};
  "25" = {enabled = false;}; # contrast up
  "26" = {enabled = false;}; # contrast down
  "27" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 48 262144];
    };
  }; # move focus to next window
  "28" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [51 20 1179648];
    };
  }; # save picture of screen as file
  "29" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [51 20 1441792];
    };
  }; # copy picture of screen
  "30" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [115 1 1310720];
    };
  }; # save picture of selected area as file (⌃⌘S, skhd runs OCR on it)
  "31" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [115 1 1179648];
    };
  }; # copy picture of selected area
  "33" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 99 8388608];
    };
  }; # application windows (F3, skhd toggles the side browser)
  "34" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [65535 99 131072];
    };
  }; # Mission Control (slow)
  "35" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 99 8519680];
    };
  }; # application windows (slow) (⇧F3)
  "36" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 103 8388608];
    };
  }; # show Desktop
  "45" = {enabled = false;};
  "46" = {enabled = false;};
  "52" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [100 2 1572864];
    };
  }; # Dock hiding on/off
  "57" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 100 8650752];
    };
  }; # move focus to status menus
  "60" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [32 49 262144];
    };
  }; # select previous input source
  "61" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [32 49 1048576];
    };
  }; # select next input source
  "64" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [32 49 524288];
    };
  }; # Spotlight search
  "65" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [32 49 1572864];
    };
  }; # Finder search window
  "79" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [65535 123 10354688];
    };
  }; # move left a space
  "80" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 123 9568256];
    };
  }; # move left a space (slow) (⇧⌘ arrows select text)
  "81" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [65535 124 10354688];
    };
  }; # move right a space
  "82" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 124 9568256];
    };
  }; # move right a space (slow) (⇧⌘ arrows select text)
  "118" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [49 18 1966080];
    };
  }; # switch to Desktop 1
  "119" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [50 19 1966080];
    };
  }; # switch to Desktop 2
  "120" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [51 20 1966080];
    };
  }; # switch to Desktop 3
  "121" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [52 21 1966080];
    };
  }; # switch to Desktop 4
  "122" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [53 23 1966080];
    };
  }; # switch to Desktop 5
  "123" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [54 22 1966080];
    };
  }; # switch to Desktop 6
  "124" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [55 26 1966080];
    };
  }; # switch to Desktop 7
  "125" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [56 28 1966080];
    };
  }; # switch to Desktop 8
  "126" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [57 25 1966080];
    };
  }; # switch to Desktop 9
  "127" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 29 262144];
    };
  }; # switch to Desktop 10
  "159" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 36 262144];
    };
  };
  "163" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [99 8 1966080];
    };
  }; # show Notification Center (⌃⌥⇧⌘C; skhd forwards lcmd+shift-c like SUPER+SHIFT+C on Hyprland)
  "164" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  };
  "175" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # Do Not Disturb
  "176" = {
    enabled = false;
    value = {
      type = "SAE1.0";
      parameters = [32 54 1048592];
    };
  }; # Siri / Apple Intelligence (right ⌘)
  "184" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [115 1 655360];
    };
  }; # screenshot and recording options
  "190" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [113 12 8388608];
    };
  }; # Quick Note
  "222" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  };
  "223" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  };
  "224" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  };
  "233" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [109 46 1048576];
    };
  }; # window tiling
  "235" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # window tiling
  "237" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 126 9437184];
    };
  }; # tile: fill
  "238" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [102 3 1310720];
    };
  }; # window tiling
  "239" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [103 5 1310720];
    };
  }; # window tiling
  "240" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [104 4 1179648];
    };
  }; # window tiling
  "241" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [108 37 1179648];
    };
  }; # window tiling
  "242" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [107 40 1179648];
    };
  }; # window tiling
  "243" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [106 38 1179648];
    };
  }; # window tiling
  "244" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # window tiling
  "245" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # window tiling
  "246" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # window tiling
  "247" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 65535 0];
    };
  }; # window tiling
  "248" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [104 4 1310720];
    };
  }; # window tiling
  "249" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [108 37 1310720];
    };
  }; # window tiling
  "250" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [107 40 1310720];
    };
  }; # window tiling
  "251" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [106 38 1310720];
    };
  }; # window tiling
  "256" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [117 32 1310720];
    };
  };
  "257" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 48 1310720];
    };
  };
  "258" = {
    enabled = false;
    value = {
      type = "standard";
      parameters = [65535 48 1441792];
    };
  };
  "260" = {
    enabled = true;
    value = {
      type = "standard";
      parameters = [103 5 1179648];
    };
  };
}
