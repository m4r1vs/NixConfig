---
name: home-lights
description: Maps the user's flat (Marius and roommate Tjark) to Philips Hue rooms, lights, scenes, all-day smart scenes, and English/German aliases, plus the `hue-lights` helper for all-day scenes, all-off, and relative dimming. Always load alongside `openhue` when controlling home lights.
---

# Home Philips Hue Map

## Household & Scope

- **User:** Marius — *"my room"*, *"my lights"*, *"my desk"* → **`Marius' Room`** only.
- **Roommate:** Tjark (*"my mate"*, *"roommate"*, *"Mitbewohner"*) → **`Tjark's Room`**.
- **"All lights" / "Alle Lichter":** the entire flat (all 6 rooms).

## Rooms, Lights & Scenes

- **`Marius' Room`** *(my room, bedroom, mein Zimmer)*
  - Lights:
    - `Desk` *(desk light / lamp, Schreibtisch, Schreibtischlampe)* — dimmable white only
    - `Corner` *(corner lamp, floor lamp, Stehlampe, Ecklampe)* — color + CT
    - `Ceiling` *(ceiling light, main light, Deckenlampe)* — color + CT
  - Smart scene: `All-day scene`
  - Scenes: `Relax`, `Energize`, `Nightlight`, `Dreamy dusk`, `Savanna sunset`, `Forest adventure`, `Crocus`, `Ruby romance`
- **`Tjark's Room`** *(my mate's room, roommate's room, Tjarks Zimmer)*
  - Lights: `Ceiling` — dimmable white only
  - Smart scene: `All-day scene`
  - Scenes: `Bright`, `Dimmed`, `Nightlight`
- **`Living Room`** *(Wohnzimmer)*
  - Lights: `Ceiling` — dimmable white only
  - Smart scenes / scenes: none
- **`Kitchen`** *(Küche)*
  - Lights:
    - `Worktop Light` *(counter, worktop, kitchen strip, Arbeitsplatte)* — color + CT
    - `Ambient Ceiling` *(kitchen ceiling, Deckenlampe)* — dimmable white only
  - Smart scenes: `Time Based Cooking` *(cooking / Kochen)*, `Time Based Ambient` *(ambient / chill)*
  - Scenes: `Daytime Cooking`, `Evening Cooking`, `Nighttime Cooking`, `Daytime Chill`, `Evening Chill`, `Nighttime Chill`, `Full Blast`
- **`Bathroom`** *(Bad, Badezimmer)*
  - Physically **one fixture** made of three bulbs (`Bathroom Spot Left`, `Bathroom Spot Center`, `Bathroom Spot Right` — color + CT). **Always control `Bathroom` as a room**, never individual spots unless explicitly asked.
  - Smart scene: `All-day scene`
  - Scenes: `Bathroom Daytime`, `Bathroom Dimmed`, `Bathroom Nighttime`, `Bathroom Blast`, `Blossom`, `Sunset`
- **`Hallway`** *(Flur, Gang, Eingang)*
  - Lights: `Ceiling` — dimmable white only
  - Smart scene: `All-day scene`
  - Scenes: `Bright`, `Dimmed`, `Nightlight`

## Fast 1-Command Patterns

```bash
# Turning a room ON -> prefer its All-day smart scene by default (falls back to --on for Living Room)
hue-lights smart-scene "Marius' Room"
hue-lights smart-scene "Kitchen" "Time Based Cooking"
hue-lights smart-scene "Kitchen" "Time Based Ambient"

# Turning a room OFF
openhue set room "Tjark's Room" --off
hue-lights all-off                                       # turn off every lit room in the flat

# Individual lights (always pass --room)
openhue set light --room "Marius' Room" "Desk" --on
openhue set light --room "Marius' Room" "Desk" --off
openhue set light --room "Marius' Room" "Corner" --on --brightness 50 --color warm_white

# Relative dimming / brightening (default +/-20 if no amount is stated)
hue-lights step room "Marius' Room" -20
hue-lights step light "Marius' Room" "Desk" +20

# Regular scenes (always pass --room)
openhue set scene --room "Marius' Room" "Relax"
```

## Rules

- When asked simply to turn a **room** on (with no specific brightness, color, or scene), call `hue-lights smart-scene "<Room>"` so rooms with an `All-day scene` turn on with their time-of-day schedule.
- When a specific brightness, color, or color temperature is requested for a room, use `openhue set room "<Room>" --on ...` directly.
- If a requested room, light, or scene is not listed above (e.g. newly added or renamed on the bridge), query live state with `openhue get rooms`, `openhue get lights`, `openhue get scenes`, or `hue-lights smart-scenes`.
