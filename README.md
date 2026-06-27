# AmmoPerClick Auto Farm

Auto farm for **[2x] +1 Ammo Per Click** (Roblox, PlaceId `139907538117897`).

## Loadstring

```lua
loadstring(game:HttpGet("https://raw.githubusercontent.com/ELcocoYEET/AmmoPerClickAutoFarm/main/AmmoPerClickAutoFarm.luau"))()
```

Press **RightShift** to hide/show the panel.

## Features

| Toggle | What it does |
|---|---|
| **Auto Train Target** | Fires `KickService.AddKick` for every target you can access each tick. The server throttle is per-target-name, so all your targets stack — measured ~2.9× faster than a single target, and it scales as you unlock more. |
| **Target** | `All accessible (fastest)` by default, or pick a single target. Shows each target's multiplier and unlock requirement. |
| **Auto Farm Wins 🏆** | Drives the game's built-in AFK wall-breaker (walks wall-by-wall, lowest-HP first, claims each stage's trophy). Also fires `BreakWallService.ResetWalls` after every trophy claim so the walls re-arm and the farm keeps re-claiming. |
| **Auto Hatch Eggs** | Single `OpenEgg` (triple is gamepass-locked). Egg picker shows live Win prices. |
| **Auto Spin Wheel** | Spins the free wheel and claims the reward. |
| **Auto Rebirth** | Rebirths whenever affordable. |
| **Auto Roll Titles** | Rolls titles as fast as the server allows (skips the in-game spin animation) and keeps your best owned title equipped. |
| **Auto Equip Best Pet** | Equips the top pets by multiplier (fills all pet slots), re-running so newly hatched pets get equipped. |
| **WalkSpeed** | Set a custom walk speed. |

## Notes

- Built and tested against the live game; remote behaviour is verified, not guessed.
- Rolling titles costs Wins, so it competes with egg hatching — run **Auto Farm Wins** alongside to keep Wins topped up.
- Use at your own risk; exploit scripts can violate Roblox ToS.
