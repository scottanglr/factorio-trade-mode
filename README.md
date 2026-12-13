# Factorio Trade Mode

Trade-focused multiplayer economy for Factorio 2.1, with or without Space Age:

- Team-wide Buy For limits and Sell For prices
- Optional shops on ordinary chests and stationary cargo wagons
- Sink Chests that consume priced goods and pay one third of RRP by default
- Global contracts with assign/unassign and creator-authorized payout
- Team-shared force wallets that still allow cross-team trading
- Automatic payment at pickup, subject to team limits and available funds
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

### Trading in 0.5

Start a new game. Old orders and saves are not migrated.

1. Open Economy and choose **Sell For**. Select an item, enter a unit price or use RRP, then save. Prices apply across the team.
2. Open an ordinary chest or cargo wagon and tick **Allow other teams to purchase**. Stock it through the shop controls or with inserters. Untick the box to restore the ordinary inventory interface.
3. Browse stocked locations in **Market**. Nearby buyers can choose a quantity and pay the displayed total without a standing buy limit. Only normal-quality items are listed.
4. For automation, add an item and maximum price under **Buy For**. A buyer-owned inserter pays the asking price at pickup when affordable and within that limit. Same-team transfers are free. Stop wagons before trading.
5. **Wanted** shows team purchase limits. A limit does not reserve money or place a delivery order.

Friendly teams can open, fast-transfer items, and use inserters with each other's unlisted chests and cargo wagons. Other player teams need an enabled shop to buy stock.

Deposit goods into a **Sink Chest** by hand or inserter. The chest owner's team receives the payout. Items without an RRP stay in the chest. Fractional gold carries across the team's sinks.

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
- [Wallet API for Other Mods](docs/wallet-api.md)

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
