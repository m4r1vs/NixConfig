{
  pkgs,
  lib,
  host,
  scripts ? {},
  ...
}: let
  inherit (host) isDarwin;
  isDesktop = host.isDesktop or (!isDarwin);
  playerctlPath = lib.optionalString (isDesktop && !isDarwin) "${pkgs.playerctl}/bin/playerctl";
  hyprctlPath = lib.optionalString (isDesktop && !isDarwin) "${pkgs.hyprland}/bin/hyprctl";
  spotifyPlayerLaunch =
    if isDesktop && !isDarwin
    then
      scripts.launch-once {
        command = "${lib.getExe pkgs.ghostty} --font-size=9.6 --class=ghostty.spotify_player -e ${pkgs.spotify-player}/bin/spotify_player";
        grep = "ghostty.spotify_player";
        processGrep = "(--class=ghostty\\.spotify_player|(^|/)spotify_player$)";
      }
    else "";
  spotifyPlayerLaunchPath = lib.optionalString (isDesktop && !isDarwin) (toString spotifyPlayerLaunch);
in {
  spotify-player-launch = spotifyPlayerLaunch;
  spotify-ctl =
    pkgs.writers.writePython3 "spotify-ctl" {
      flakeIgnore = ["E501" "W503"];
    } ''
      import argparse
      import json
      import os
      import signal
      import socket
      import subprocess
      import sys
      import time

      signal.signal(signal.SIGPIPE, signal.SIG_DFL)

      SPOTIFY_PLAYER_BIN = os.environ.get("SPOTIFY_PLAYER_BIN", "${pkgs.spotify-player}/bin/spotify_player")
      PLAYERCTL_BIN = os.environ.get("PLAYERCTL_BIN", "${playerctlPath}")
      HYPRCTL_BIN = os.environ.get("HYPRCTL_BIN", "${hyprctlPath}")
      SPOTIFY_PLAYER_LAUNCH = os.environ.get("SPOTIFY_PLAYER_LAUNCH", "${spotifyPlayerLaunchPath}")
      IS_DARWIN = ${
        if isDarwin
        then "True"
        else "False"
      }
      LOCAL_HOSTNAME = os.environ.get("SPOTIFY_CTL_HOSTNAME", socket.gethostname())


      def run_cmd(argv, timeout=8):
          return subprocess.run(argv, capture_output=True, text=True, timeout=timeout)


      def get_key_json(key, timeout=8):
          res = run_cmd([SPOTIFY_PLAYER_BIN, "get", "key", key], timeout=timeout)
          if res.returncode != 0:
              detail = (res.stderr or res.stdout or "").strip()
              raise RuntimeError(f"spotify_player get key {key} failed: {detail}")
          raw = res.stdout.strip()
          if not raw:
              return None
          return json.loads(raw)


      def list_devices():
          data = get_key_json("devices", timeout=8)
          if isinstance(data, dict) and isinstance(data.get("devices"), list):
              return data["devices"]
          if isinstance(data, list):
              return data
          return []


      def pick_local_device(devices, target_name):
          needle = (target_name or "").strip().lower()
          if not needle:
              return None
          exact = [d for d in devices if (d.get("name") or "").strip().lower() == needle]
          if exact:
              computers = [d for d in exact if (d.get("type") or "").strip().lower() == "computer"]
              return computers[0] if computers else exact[0]
          partial = [d for d in devices if needle in (d.get("name") or "").strip().lower()]
          if partial:
              computers = [d for d in partial if (d.get("type") or "").strip().lower() == "computer"]
              return computers[0] if computers else partial[0]
          return None


      def pick_target_device(devices, target):
          t = (target or "").strip()
          if not t:
              return None
          for d in devices:
              if (d.get("id") or "") == t:
                  return d
          return pick_local_device(devices, t)


      def connect_device(device):
          dev_id = device.get("id")
          if not dev_id:
              raise RuntimeError(f"Device has no id: {device}")
          res = run_cmd([SPOTIFY_PLAYER_BIN, "connect", "--id", str(dev_id)], timeout=8)
          if res.returncode != 0:
              detail = (res.stderr or res.stdout or "").strip()
              raise RuntimeError(f"Failed connecting Spotify device {device.get('name')}: {detail}")
          time.sleep(0.4)


      def hypr_env():
          env = os.environ.copy()
          if not HYPRCTL_BIN or not os.path.exists(HYPRCTL_BIN):
              return env
          res = run_cmd([HYPRCTL_BIN, "instances", "-j"], timeout=3)
          if res.returncode != 0 or not res.stdout.strip():
              return env
          try:
              instances = json.loads(res.stdout)
          except Exception:
              return env
          if not isinstance(instances, list) or not instances:
              return env
          cur_sig = env.get("HYPRLAND_INSTANCE_SIGNATURE", "")
          cur_wl = env.get("WAYLAND_DISPLAY", "")
          sig = next((i.get("instance") for i in instances if i.get("instance") == cur_sig), None)
          if not sig and cur_wl:
              sig = next((i.get("instance") for i in instances if i.get("wl_socket") == cur_wl), None)
          if not sig:
              sig = instances[0].get("instance")
          if sig:
              env["HYPRLAND_INSTANCE_SIGNATURE"] = sig
          return env


      def launch_local_player():
          if IS_DARWIN:
              subprocess.Popen(["/usr/bin/open", "-a", "Spotify"], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
              return True
          if HYPRCTL_BIN and os.path.exists(HYPRCTL_BIN) and SPOTIFY_PLAYER_LAUNCH:
              lua_cmd = f"hl.dsp.exec_cmd({json.dumps(SPOTIFY_PLAYER_LAUNCH)})"
              subprocess.Popen(
                  [HYPRCTL_BIN, "dispatch", lua_cmd],
                  env=hypr_env(),
                  stdout=subprocess.DEVNULL,
                  stderr=subprocess.DEVNULL,
              )
              return True
          return False


      def cmd_ensure_device(args):
          devices = list_devices()
          if args.device:
              target = pick_target_device(devices, args.device)
              if not target:
                  msg = f"No Spotify device matching '{args.device}' found."
                  if args.json:
                      print(json.dumps({"status": "not_found", "message": msg, "devices": devices}, ensure_ascii=False))
                  else:
                      print(msg, file=sys.stderr)
                  return 1
              if not target.get("is_active"):
                  connect_device(target)
                  status = "connected"
              else:
                  status = "already_active"
              payload = {"status": status, "device": target}
              print(json.dumps(payload, ensure_ascii=False) if args.json else f"{status}: {target.get('name')} ({target.get('type')})")
              return 0

          active = next((d for d in devices if d.get("is_active")), None)
          if active and not args.here:
              payload = {"status": "already_active", "device": active}
              print(json.dumps(payload, ensure_ascii=False) if args.json else f"already_active: {active.get('name')} ({active.get('type')})")
              return 0

          local_dev = pick_local_device(devices, LOCAL_HOSTNAME)
          if local_dev is None and launch_local_player():
              deadline = time.time() + 6.0
              while time.time() < deadline:
                  time.sleep(0.75)
                  devices = list_devices()
                  local_dev = pick_local_device(devices, LOCAL_HOSTNAME)
                  if local_dev is not None:
                      break

          if local_dev is None:
              msg = f"No active Spotify device and local host '{LOCAL_HOSTNAME}' is not registered in Spotify Connect."
              if args.json:
                  print(json.dumps({"status": "unavailable", "message": msg, "devices": devices}, ensure_ascii=False))
              else:
                  print(msg, file=sys.stderr)
              return 1

          if not local_dev.get("is_active"):
              connect_device(local_dev)
              status = "connected"
          else:
              status = "already_active"
          payload = {"status": status, "device": local_dev}
          print(json.dumps(payload, ensure_ascii=False) if args.json else f"{status}: {local_dev.get('name')} ({local_dev.get('type')})")
          return 0


      def query_mpris():
          if IS_DARWIN or not PLAYERCTL_BIN or not os.path.exists(PLAYERCTL_BIN):
              return None
          st_res = run_cmd([PLAYERCTL_BIN, "status"], timeout=3)
          if st_res.returncode != 0:
              return None
          st_raw = st_res.stdout.strip().lower()
          if st_raw not in ("playing", "paused"):
              return None
          meta_res = run_cmd(
              [PLAYERCTL_BIN, "metadata", "--format", "{{playerName}}|||{{title}}|||{{artist}}|||{{album}}|||{{xesam:url}}"],
              timeout=3,
          )
          if meta_res.returncode != 0:
              return None
          parts = meta_res.stdout.rstrip("\n").split("|||")
          while len(parts) < 5:
              parts.append("")
          player, title, artist, album, url = [p.strip() for p in parts[:5]]
          if not title:
              return None
          return {
              "status": st_raw,
              "is_playing": st_raw == "playing",
              "source": f"mpris:{player}" if player else "mpris",
              "track": title,
              "artists": [artist] if artist else [],
              "artist": artist,
              "album": album,
              "release_date": "",
              "track_number": None,
              "disc_number": None,
              "duration_s": None,
              "progress_s": None,
              "popularity": None,
              "spotify_id": "",
              "spotify_url": url if "spotify.com" in url else "",
              "album_id": "",
              "album_url": "",
              "device_name": LOCAL_HOSTNAME,
              "device_type": "MPRIS",
          }


      def query_spotify_playback():
          try:
              pb = get_key_json("playback", timeout=6)
          except Exception:
              return None
          if not isinstance(pb, dict):
              return None
          item = pb.get("item")
          if not isinstance(item, dict) or not item.get("name"):
              return None
          artists = [a.get("name", "").strip() for a in (item.get("artists") or []) if a.get("name")]
          alb = item.get("album") or {}
          dev = pb.get("device") or {}
          dur_ms = item.get("duration_ms") or 0
          prog_ms = pb.get("progress_ms") or 0
          tid = item.get("id") or ""
          aid = alb.get("id") or ""
          is_playing = bool(pb.get("is_playing"))
          return {
              "status": "playing" if is_playing else "paused",
              "is_playing": is_playing,
              "source": "spotify",
              "track": item.get("name", ""),
              "artists": artists,
              "artist": ", ".join(artists),
              "album": alb.get("name", ""),
              "album_type": alb.get("album_type", ""),
              "release_date": alb.get("release_date", ""),
              "track_number": item.get("track_number"),
              "disc_number": item.get("disc_number"),
              "duration_s": round(dur_ms / 1000) if dur_ms else None,
              "progress_s": round(prog_ms / 1000) if prog_ms is not None else None,
              "popularity": item.get("popularity"),
              "spotify_id": tid,
              "spotify_url": (item.get("external_urls") or {}).get("spotify") or (f"https://open.spotify.com/track/{tid}" if tid else ""),
              "album_id": aid,
              "album_url": (alb.get("external_urls") or {}).get("spotify") or (f"https://open.spotify.com/album/{aid}" if aid else ""),
              "device_name": dev.get("name", ""),
              "device_type": dev.get("type", ""),
          }


      def cmd_now(args):
          sp = query_spotify_playback()
          chosen = sp
          if not sp or not sp.get("is_playing"):
              mpris = query_mpris()
              if mpris and (mpris.get("is_playing") or not sp):
                  chosen = mpris
          if not chosen:
              chosen = {"status": "stopped", "is_playing": False, "source": "none"}

          if args.json:
              print(json.dumps(chosen, ensure_ascii=False, indent=2))
          else:
              if chosen["status"] == "stopped":
                  print("Nothing currently playing.")
              else:
                  print(f"[{chosen['status']}] {chosen['artist']} — {chosen['track']} ({chosen['album']}) on {chosen['device_name']}")
          return 0


      def cmd_taste(args):
          limit = max(1, min(args.limit, 50))
          top_tracks = []
          followed_artists = []
          playlists = []

          try:
              tt = get_key_json("user-top-tracks", timeout=10)
              items = tt.get("items", []) if isinstance(tt, dict) else (tt if isinstance(tt, list) else [])
              for tr in items[:limit]:
                  if not isinstance(tr, dict) or not tr.get("name"):
                      continue
                  arts = ", ".join(a.get("name", "") for a in (tr.get("artists") or []) if a.get("name"))
                  alb = (tr.get("album") or {}).get("name", "")
                  top_tracks.append({"track": tr.get("name"), "artist": arts, "album": alb})
          except Exception:
              pass

          try:
              fa = get_key_json("user-followed-artists", timeout=10)
              items = []
              if isinstance(fa, dict):
                  if isinstance(fa.get("artists"), dict):
                      items = fa["artists"].get("items", [])
                  elif isinstance(fa.get("items"), list):
                      items = fa["items"]
              elif isinstance(fa, list):
                  items = fa
              for art in items[:80]:
                  if isinstance(art, dict) and art.get("name"):
                      followed_artists.append({"name": art["name"], "genres": (art.get("genres") or [])[:4]})
          except Exception:
              pass

          try:
              pl_res = run_cmd([SPOTIFY_PLAYER_BIN, "playlist", "list"], timeout=10)
              if pl_res.returncode == 0:
                  for line in pl_res.stdout.splitlines():
                      s = line.strip()
                      if not s or ":" not in s:
                          continue
                      pid, pname = s.split(":", 1)
                      playlists.append({"id": pid.strip(), "name": pname.strip()})
          except Exception:
              pass

          payload = {
              "top_tracks": top_tracks,
              "followed_artists": followed_artists,
              "playlists": playlists[:40],
          }
          if args.json:
              print(json.dumps(payload, ensure_ascii=False, indent=2))
          else:
              print(f"Top tracks ({len(top_tracks)}):")
              for t in top_tracks:
                  print(f"- {t['artist']} — {t['track']}" + (f" ({t['album']})" if t["album"] else ""))
              print(f"\nFollowed artists ({len(followed_artists)}): " + ", ".join(a["name"] for a in followed_artists))
              print(f"\nPlaylists ({len(playlists[:40])}): " + ", ".join(p["name"] for p in playlists[:40]))
          return 0


      def build_parser():
          p = argparse.ArgumentParser(prog="spotify-ctl", description="Safe spotify_player control, playback metadata, and taste helpers.")
          sub = p.add_subparsers(dest="cmd", required=True)

          p_ens = sub.add_parser("ensure-device", help="Keep active Spotify Connect device by default, or wake/connect local host if none active.")
          p_ens.add_argument("--device", help="Explicit device name or ID to target")
          p_ens.add_argument("--here", action="store_true", help="Force routing playback to local host")
          p_ens.add_argument("--json", action="store_true", help="Output JSON")
          p_ens.set_defaults(func=cmd_ensure_device)

          p_now = sub.add_parser("now", help="Inspect current Spotify playback with local MPRIS fallback.")
          p_now.add_argument("--json", action="store_true", help="Output JSON")
          p_now.set_defaults(func=cmd_now)

          p_taste = sub.add_parser("taste", help="Compact taste snapshot (top tracks, followed artists, playlists).")
          p_taste.add_argument("--limit", type=int, default=25, help="Max top tracks (default 25)")
          p_taste.add_argument("--json", action="store_true", help="Output JSON")
          p_taste.set_defaults(func=cmd_taste)

          return p


      def main():
          parser = build_parser()
          args = parser.parse_args()
          try:
              sys.exit(args.func(args))
          except Exception as exc:
              if getattr(args, "json", False):
                  print(json.dumps({"status": "error", "message": str(exc)}, ensure_ascii=False))
              else:
                  print(f"error: {exc}", file=sys.stderr)
              sys.exit(1)


      if __name__ == "__main__":
          main()
    '';
}
