// End-to-end check of the real UI against the real Rust core (dev bridge),
// on a synthetic library in a temporary folder. Never touches real data.
//
//   npm run build:bridge && cargo build -p dj-devbridge && npm run e2e
//
// Env: E2E_SHOTS=<dir> to save screenshots; E2E_KEEP=1 to keep the temp dir.
import { spawn, execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, existsSync, mkdirSync, readFileSync } from "node:fs";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { join, extname, resolve } from "node:path";
import { chromium } from "playwright";

const root = resolve(import.meta.dirname, "..");
const tmp = mkdtempSync(join(tmpdir(), "djnext-e2e-"));
const music = join(tmp, "Music");
const shots = process.env.E2E_SHOTS;
const port = 7878;
const results = [];
let failed = 0;

async function step(name, fn) {
  const t = Date.now();
  try { await fn(); results.push(["PASS", name, Date.now() - t]); }
  catch (e) { failed++; results.push(["FAIL", name, Date.now() - t, e.message.split("\n")[0]]); }
}
const expect = (cond, msg) => { if (!cond) throw new Error(msg); };

execFileSync("python3", [join(root, "scripts/synth_library.py"), music, "--tracks", "80"], { stdio: "inherit" });

const exe = join(root, "target/debug/dj-devbridge" + (process.platform === "win32" ? ".exe" : ""));
expect(existsSync(exe), "build the bridge first: cargo build -p dj-devbridge");
process.on("exit", () => { try { bridge.kill(); } catch {} });
const bridge = spawn(exe, ["--data", join(tmp, "data"), "--port", String(port), "--worker", join(root, "worker")], { stdio: ["ignore", "inherit", "inherit"] });
const api = async (cmd, args = {}) => {
  const r = await fetch(`http://127.0.0.1:${port}`, { method: "POST", body: JSON.stringify({ cmd, args }) });
  const b = await r.json();
  if (b.error) throw new Error(`${cmd}: ${b.error}`);
  return b.ok;
};
for (let i = 0; i < 100; i++) { try { await api("accounts"); break; } catch { await new Promise((r) => setTimeout(r, 100)); } }

// Static server for the bridge build of the UI.
const dist = join(root, "ui", "dist-bridge");
expect(existsSync(dist), "build the UI first: npm run build:bridge");
const types = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".woff2": "font/woff2", ".svg": "image/svg+xml", ".png": "image/png" };
const web = createServer((q, s) => {
  const p = join(dist, decodeURIComponent((q.url ?? "/").split("?")[0]).replace(/^\/$/, "/index.html"));
  try { const body = readFileSync(p); s.writeHead(200, { "content-type": types[extname(p)] ?? "application/octet-stream" }); s.end(body); }
  catch { s.writeHead(404); s.end(); }
}).listen(5199);

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
page.setDefaultTimeout(8000);
const errors = [];
page.on("pageerror", (e) => errors.push(e.message));
page.on("console", (m) => { if (m.type() === "error" && !/404|Failed to load resource/.test(m.text())) errors.push(m.text()); });
const shot = async (name) => { if (shots) { mkdirSync(shots, { recursive: true }); await page.screenshot({ path: join(shots, `${name}.png`) }); } };

const goTo = async (id, opts = {}) => {
  await page.evaluate(([v, o]) => window.__djGo(v, o), [id, opts]);
  await page.waitForTimeout(150);
};

try {
  await step("first run creates an account and shows the 2.x home", async () => {
    await page.goto("http://127.0.0.1:5199/");
    await page.getByText("No tracks yet. Add a music folder to start.").waitFor({ timeout: 10000 });
    const a = await api("accounts");
    expect(a.accounts.length === 1, "one account");
    await shot("01-home-empty");
  });

  await step("add a folder and scan (read-only)", async () => {
    await api("add_root", { path: music });
    await api("start_scan", { root_ids: null });
    for (let i = 0; i < 200; i++) { const s = await api("scan_status"); if (s.state === "completed") break; await new Promise((r) => setTimeout(r, 100)); }
    const st = await api("stats");
    expect(st.tracks === 80, `80 tracks, got ${st.tracks}`);
  });

  await step("file settings match 2.x: tags written to files, no extra backups, Organise mode off", async () => {
    const s = await api("settings_v2");
    expect(s.sync_to_files === true, "writes tags to files by default (2.x)");
    expect(s.write_backups === false, "extra backups off by default (2.x)");
    expect(s.allow_file_changes === false, "Organise Files mode off by default");
  });

  await step("library lists, searches and filters tracks", async () => {
    await goTo("library");
    // the first read can wait behind the automatic analysis that follows the scan
    await page.locator(".libtable .tr").first().waitFor({ timeout: 30000 });
    await page.getByPlaceholder("Search your library (title, artist, etc.)").fill("House");
    await page.waitForTimeout(500);
    expect((await page.locator(".libtable .tr").count()) > 0, "rows shown");
    await shot("02-library");
    await page.getByPlaceholder("Search your library (title, artist, etc.)").fill("");
    await page.waitForTimeout(400);
  });

  await step("track details open beside the table", async () => {
    await page.locator(".libtable .tr").first().click();
    await page.locator(".detailpane").waitFor();
    await shot("03-track-detail");
  });

  await step("smart crate with rules previews and saves", async () => {
    await goTo("crates");
    await page.getByRole("button", { name: "New crate" }).click();
    const d = page.getByRole("dialog");
    await d.getByLabel("Name").fill("House picks");
    await d.getByRole("radio", { name: "Smart — rules pick tracks" }).click();
    await d.getByRole("button", { name: "Add condition" }).click();
    await d.locator(".field.dense input").first().fill("House");
    await d.getByText(/match now/).waitFor();
    await shot("04-smart-crate");
    await d.getByRole("button", { name: "Create crate" }).click();
    await page.waitForTimeout(400);
    const crates = await api("list_crates");
    expect(crates.some((c) => c.name === "House picks" && c.track_count > 0), "crate saved with tracks");
  });

  await step("crate template previews the tree", async () => {
    await goTo("templates");
    await page.getByText(/Nothing is written until you press Write to Serato/).waitFor();
    await shot("05-crate-template");
  });

  for (const p of ["home", "serato", "templates", "crates", "library", "analyse", "suggestions", "health", "activity", "settings", "backups"]) {
    await step(`page renders without errors: ${p}`, async () => {
      const before = errors.length;
      await goTo(p);
      await page.locator(".page").first().waitFor();
      await page.waitForTimeout(300);
      expect(errors.length === before, `console errors: ${errors.slice(before).join(" | ")}`);
      await shot(`10-${p}`);
    });
  }

  await step("layout holds at small and large window sizes", async () => {
    for (const [w, h] of [[960, 600], [1280, 800], [1920, 1080], [2560, 1440]]) {
      await page.setViewportSize({ width: w, height: h });
      await goTo("home");
      await page.locator(".bento").waitFor();
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth + 1);
      expect(!overflow, `horizontal overflow at ${w}x${h}`);
      await shot(`20-home-${w}x${h}`);
    }
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await step("light theme applies", async () => {
    await goTo("settings");
    await page.getByRole("radio", { name: "Light" }).click();
    await page.waitForTimeout(400);
    const t = await page.evaluate(() => document.documentElement.dataset.theme);
    expect(t === "light", `theme ${t}`);
    await goTo("library");
    await page.locator(".libtable .tr").first().waitFor();
    await shot("30-library-light");
  });

  await step("keyboard: Ctrl+K opens Go to", async () => {
    await goTo("home");
    await page.locator(".bento").waitFor();
    await page.keyboard.press("Control+k");
    await page.getByRole("dialog").waitFor();
    await page.keyboard.press("Escape");
  });
} finally {
  await browser.close();
  bridge.kill();
  web.close();
  if (!process.env.E2E_KEEP) rmSync(tmp, { recursive: true, force: true });
}

for (const r of results) console.log(r[0], `${r[2]}ms`.padStart(7), r[1], r[3] ? `— ${r[3]}` : "");
console.log(`${results.length - failed}/${results.length} passed`);
process.exit(failed ? 1 : 0);
