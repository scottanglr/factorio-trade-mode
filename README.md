# Factorio Trade Mode

Trade-focused multiplayer economy for Factorio 2.1, with or without Space Age:

- Multi-item Trade Boxes that settle buy orders automatically
- Multi-item Sell Chests with hand checkout and inserter purchases
- Sink Chests that consume goods and pay one third of their suggested price by default
- Global contracts with assign/unassign and creator-authorized payout
- Team-shared force wallets that still allow cross-team trading
- Automatic inserter price acceptance at setup, with approval for offers below the accepted minimum and locked prices for deliveries in flight
- UBI tied to recent raw ore throughput, with a default base rate of zero
- Admin observability commands for money flow, UBI, orders, and contracts
- Inserter lifetime payout tracking with player-facing stats

## Install

### Windows installer and updater

1. Download `trade-mode-bundle_<version>.zip` from [GitHub Releases](../../releases/latest) or get a copy from the host.
2. Close Factorio, extract the bundle in Downloads, and double-click `update-trade-mode.bat`. It installs and enables Trade Mode and Factorio Charts in `%AppData%\Factorio\mods`.
3. For future updates, close Factorio and run `update-trade-mode.bat` from the `mods` folder. It installs both mods from the latest GitHub release.

For a portable Windows install, open PowerShell in the extracted bundle and run `.\update-trade-mode.bat -ModsDir "C:\path\to\Factorio\mods"`. Future runs from that `mods` folder keep using the same location.

### Manual install

Extract the outer bundle and copy its two mod ZIPs into your Factorio `mods` folder. Leave both inner ZIPs intact. Enable **Factorio Trade Mode** and **Factorio Charts** in Factorio's Mods menu. Space Age is optional.

### Build a distribution

On Windows, run `powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\scripts\build-dist.ps1` to build the bundle and both mod ZIPs in `dist`.

The GitHub release workflow builds each pushed commit into its own folder inside the **dist** Actions artifact. The current tip of `main` also gets a GitHub release with the installer bundle and the individual mod ZIPs.

## For Players

### What this mod adds

- `Trade Box`: a dedicated chest for buy orders and tracked deliveries.
- Global market panel for buy orders and Sell Chest listings.
- Global contracts panel for assign/unassign/payout flows.
- Economy panel showing trade and UBI activity.
- Optional chart tags for active trade boxes.

### Basic use

1. Craft and place a `Trade Box`.
2. Open it and set a price for each requested item. Click **Add item** to create another order.
3. Other players can deliver manually or by inserter. In the inserter panel, **Set filter and accept** selects an item and records the current minimum or maximum price.
4. The configured buyer pays automatically when the delivery settles.

### Opening the main panel

- Keyboard shortcut: `Ctrl + T`
- Alternate shortcut: `Shift + T`
- Bottom-left HUD button near character controls: `Economy`

### Admin commands

- `/trade_status`
- `/trade_money_last_minute`
- `/trade_ubi_last_minute`
- `/trade_orders`
- `/trade_contracts`

## Documentation

- [Feature Guide](docs/guide/README.md)
- [Architecture Notes](docs/architecture.md)
- [Factorio API Notes](docs/factorio-api-notes.md)
- [Test Scenarios](docs/test-scenarios.md)

## For Modders

- Install the Node-side tooling:
  - `npm install`
- Build the mod into the local Factorio portable install:
  - `npm run build:mod`
- Run the Lua validator plus the deterministic Factorio scenario suite:
  - `npm test`
- Run only the headless Factorio scenario suite:
  - `npm run test:factorio`

`npm test` expects a portable Factorio install under `factorio-game/`, builds the mod into `factorio-game/mods`, converts the deterministic scenario into a save with `--scenario2map`, then runs that save with `--load-game --until-tick`. The structured scenario report is emitted to stdout, which makes it safe to run headlessly without GUI prompts.

Local builds use a Factorio 2.0 manifest when the build target contains Factorio 2.0 game data. The build keeps the enabled mod list, so enable the DLC in the test installation to test with Space Age.

Run the player-backed Factorio 2.1 and Space Age scenarios with a Factorio 2.1.24+ executable that includes Space Age data and a Factorio Charts 1.3.0 directory or ZIP:

```text
npm run test:factorio:2.1 -- "<Factorio executable>" "<Factorio Charts directory or ZIP>"
```

The release workflow runs Lua validation before publishing. Set `RUN_FACTORIO_GAME_TESTS` to `'true'` in the workflow to also run the scenarios and load the packaged ZIP. The workflow adds the run number to the patch version in the staged manifest and changelog, then tags the release with that version.
