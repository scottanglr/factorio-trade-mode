import { execFile } from "node:child_process";
import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import { promisify } from "node:util";

const run = promisify(execFile);
const repoRoot = fileURLToPath(new URL("../", import.meta.url));
const mod = JSON.parse(await fs.readFile(path.join(repoRoot, "info.json"), "utf8"));
const [executable, charts, releaseZip] = process.argv.slice(2);
const testEntries = ["control.lua", "data.lua", "data-updates.lua", "info.json", "settings.lua",
  "locale", "prototypes", "scenarios", "tests", "trade_mode"];
const expansionMods = ["elevated-rails", "quality", "recycler", "space-age"];
const reportPrefix = "TRADE_MODE_TEST_REPORT ";

if (!executable || !charts) {
  throw new Error("Usage: npm run test:factorio:2.1 -- <factorio executable> <Factorio Charts directory or ZIP> [release ZIP]");
}

const outputDir = path.join(repoRoot, "dist");
await fs.mkdir(outputDir, { recursive: true });
const runDir = await fs.mkdtemp(path.join(outputDir, "factorio-test-"));
console.log(`Factorio logs: ${runDir}`);

async function runWithMode(mode, spaceAge, extraArgs, archive) {
  const target = path.join(runDir, mode);
  const modsDir = path.join(target, "mods");
  await fs.mkdir(modsDir, { recursive: true });
  const chartsPath = path.resolve(charts);
  const chartsName = (await fs.stat(chartsPath)).isDirectory() ? "factorio-charts" : path.basename(chartsPath);
  await fs.cp(chartsPath, path.join(modsDir, chartsName), { recursive: true });

  if (archive) {
    await fs.copyFile(path.resolve(archive), path.join(modsDir, path.basename(archive)));
  } else {
    const modDir = path.join(modsDir, `${mod.name}_${mod.version}`);
    await fs.mkdir(modDir);
    await Promise.all(testEntries.map((entry) =>
      fs.cp(path.join(repoRoot, entry), path.join(modDir, entry), { recursive: true })
    ));
  }

  const mods = [
    ...["base", "factorio-charts", mod.name].map((name) => ({ name, enabled: true })),
    ...expansionMods.map((name) => ({ name, enabled: spaceAge })),
  ];
  await fs.writeFile(path.join(modsDir, "mod-list.json"), JSON.stringify({ mods }));
  const config = path.join(target, "config.ini");
  await fs.writeFile(config, `[path]\nread-data=__PATH__executable__/../../data\nwrite-data=${target.split(path.sep).join("/")}\n`);

  const args = ["--config", config, "--mod-directory", modsDir, "--disable-audio", ...extraArgs];
  const logPath = path.join(target, "factorio-current.log");
  try {
    await run(path.resolve(executable), args, { windowsHide: true, timeout: 180_000 });
  } catch (error) {
    const log = await fs.readFile(logPath, "utf8").catch(() => error.stderr || error.message);
    throw new Error(`${mode} exited unsuccessfully.\n${log.split("\n").slice(-24).join("\n")}`);
  }
  return fs.readFile(logPath, "utf8");
}

const vanillaLog = await runWithMode("vanilla", false, ["--test-scenario", `${mod.name}/trade-tests`, "--test-ticks", "1200"]);
const reportLine = vanillaLog.split(/\r?\n/).findLast((line) => line.includes(reportPrefix));
if (!reportLine) {
  throw new Error("The vanilla scenario did not emit its test report.");
}
const report = JSON.parse(reportLine.slice(reportLine.indexOf(reportPrefix) + reportPrefix.length));
const { passed, failed, skipped } = report.summary;
console.log(`Vanilla suite: ${passed} passed, ${failed} failed, ${skipped} skipped.`);
if (failed !== 0 || skipped !== 0) {
  for (const scenario of report.scenarios.filter((entry) => !entry.ok)) {
    console.error(scenario.name, scenario.details);
  }
  throw new Error("The player-backed Factorio suite must pass every check.");
}

const spaceAgeLog = await runWithMode("space-age", true, ["--test-scenario", `${mod.name}/space-age-tests`, "--test-ticks", "3"]);
if (!spaceAgeLog.includes("SPACE_AGE_TRADE_TESTS_PASSED")) {
  throw new Error("The Space Age scenario did not emit its success marker.");
}
console.log("Space Age scenario passed.");

if (releaseZip) {
  const smokeSave = path.join(runDir, "release-smoke.zip");
  const releaseLog = await runWithMode("release", false, ["--create", smokeSave], releaseZip);
  if (!releaseLog.includes(`Loading mod ${mod.name} `)) {
    throw new Error("Factorio did not load the release archive.");
  }
  await fs.access(smokeSave);
  console.log("Release archive created a new save.");
}
