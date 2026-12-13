import fs from "node:fs/promises";
import path from "node:path";
import { fileURLToPath } from "node:url";
import luaparse from "luaparse";

const __filename = fileURLToPath(import.meta.url);
const __dirname = path.dirname(__filename);
const repoRoot = path.resolve(__dirname, "..");
const gameRoot = path.resolve(repoRoot, process.env.FACTORIO_GAME_ROOT ?? "factorio-game");
const modsRoot = path.join(gameRoot, "mods");
const coverageEnabled = process.env.FACTORIO_ENABLE_COVERAGE === "1";

const excludedNames = new Set([
  ".git",
  ".github",
  ".npm-cache",
  "dist",
  "test-results",
  "factorio-game",
  "installer",
  "node_modules",
  "vendor",
]);

async function readInfo() {
  const infoPath = path.join(repoRoot, "info.json");
  const raw = await fs.readFile(infoPath, "utf8");
  return JSON.parse(raw);
}

async function readJsonIfPresent(filePath) {
  try {
    return JSON.parse(await fs.readFile(filePath, "utf8"));
  } catch (error) {
    if (error.code !== "ENOENT") {
      throw error;
    }
    return undefined;
  }
}

async function ensureCleanDir(dirPath) {
  await fs.rm(dirPath, { recursive: true, force: true });
  await fs.mkdir(dirPath, { recursive: true });
}

function isCoverageTarget(relativePath) {
  if (!relativePath.endsWith(".lua")) {
    return false;
  }
  return relativePath === "control.lua" || relativePath.startsWith("trade_mode/");
}

function collectStatementLines(ast) {
  const statementLines = new Set();

  function visit(node) {
    if (!node || typeof node !== "object") {
      return;
    }

    if (Array.isArray(node)) {
      for (const child of node) {
        visit(child);
      }
      return;
    }

    for (const [key, value] of Object.entries(node)) {
      if (key === "body" && Array.isArray(value)) {
        for (const statement of value) {
          if (statement?.loc?.start?.line) {
            statementLines.add(statement.loc.start.line);
          }
          visit(statement);
        }
        continue;
      }

      if (value && typeof value === "object") {
        visit(value);
      }
    }
  }

  visit(ast);

  return [...statementLines].sort((left, right) => left - right);
}

function instrumentLuaSource(source, relativePath) {
  const ast = luaparse.parse(source, {comments: false, locations: true, ranges: true, luaVersion: "5.2"});
  const statements = new Map();
  function visit(node) {
    if (!node || typeof node !== "object") return;
    if (Array.isArray(node)) { node.forEach(visit); return; }
    if (Array.isArray(node.body)) {
      for (const statement of node.body) {
        if (statement.range) statements.set(statement.range[0], statement.loc.start.line);
      }
    }
    Object.values(node).forEach(visit);
  }
  visit(ast);
  for (const [offset, line] of [...statements].sort((a, b) => b[0] - a[0])) {
    source = source.slice(0, offset) + '__factorio_trade_mode_coverage.hit(' + JSON.stringify(relativePath) + ', ' + line + '); ' + source.slice(offset);
  }
  return 'local __factorio_trade_mode_coverage = require("tests.coverage")\n' + source;
}

async function copyEntry(sourcePath, destinationPath, relativePath) {
  const stat = await fs.stat(sourcePath);
  if (stat.isDirectory()) {
    await fs.mkdir(destinationPath, { recursive: true });
    const entries = await fs.readdir(sourcePath, { withFileTypes: true });
    for (const entry of entries) {
      const childSourcePath = path.join(sourcePath, entry.name);
      const childDestinationPath = path.join(destinationPath, entry.name);
      const childRelativePath = relativePath === "" ? entry.name : `${relativePath}/${entry.name}`;
      await copyEntry(childSourcePath, childDestinationPath, childRelativePath);
    }
    return;
  }

  if (coverageEnabled && isCoverageTarget(relativePath)) {
    const source = await fs.readFile(sourcePath, "utf8");
    const instrumented = instrumentLuaSource(source, relativePath);
    await fs.writeFile(destinationPath, instrumented, "utf8");
    return;
  }

  await fs.copyFile(sourcePath, destinationPath);
}

async function build() {
  const info = await readInfo();
  const base = await readJsonIfPresent(path.join(gameRoot, "data", "base", "info.json"));
  if (base?.version.startsWith("2.0.")) {
    info.factorio_version = "2.0";
    info.dependencies = ["base >= 2.0.0", "factorio-charts >= 1.0.0", "? space-age"];
  }
  const target = path.join(modsRoot, `${info.name}_${info.version}`);

  await fs.mkdir(modsRoot, { recursive: true });
  await ensureCleanDir(target);

  const entries = await fs.readdir(repoRoot, { withFileTypes: true });
  for (const entry of entries) {
    if (excludedNames.has(entry.name)) {
      continue;
    }

    const sourcePath = path.join(repoRoot, entry.name);
    const destinationPath = path.join(target, entry.name);
    await copyEntry(sourcePath, destinationPath, entry.name);
  }

  const modListPath = path.join(modsRoot, "mod-list.json");
  await fs.writeFile(path.join(target, "info.json"), JSON.stringify(info, null, 2) + "\n", "utf8");
  const modList = (await readJsonIfPresent(modListPath)) ?? { mods: [] };
  for (const name of ["base", "factorio-charts", info.name]) {
    const entry = modList.mods.find((mod) => mod.name === name);
    if (entry) {
      entry.enabled = true;
    } else {
      modList.mods.push({ name, enabled: true });
    }
  }
  await fs.writeFile(modListPath, JSON.stringify(modList, null, 2), "utf8");

  if (coverageEnabled) {
    console.log(`Built instrumented mod to ${target}`);
  } else {
    console.log(`Built mod to ${target}`);
  }
}

build().catch((error) => {
  console.error(error instanceof Error ? error.stack : error);
  process.exitCode = 1;
});
