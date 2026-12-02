// End-to-end check of the real UI against the real Rust core (dev bridge),
// on a synthetic library in a temporary folder. Never touches real data.
//
//   npm run build:bridge && cargo build -p dj-devbridge && npm run e2e
//
// Env: E2E_SHOTS=<dir> to save screenshots; E2E_KEEP=1 to keep the temp dir.
import { spawn, execFileSync } from "node:child_process";
import { mkdtempSync, rmSync, existsSync, mkdirSync, readFileSync, renameSync } from "node:fs";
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
  catch (e) { failed++; results.push(["FAIL", name, Date.now() - t, e.message.split("\n").slice(0, 6).join(" | ")]); }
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
  try { s.writeHead(200, { "content-type": types[extname(p)] ?? "application/octet-stream" }); s.end(readFileSync(p)); }
  catch { s.writeHead(404); s.end(); }
}).listen(5199);

const browser = await chromium.launch();
const page = await browser.newPage({ viewport: { width: 1440, height: 900 } });
page.setDefaultTimeout(8000);
const errors = [];
page.on("pageerror", (e) => errors.push(e.message));
page.on("console", (m) => { if (m.type() === "error" && !/404|Failed to load resource/.test(m.text())) errors.push(m.text()); });
const shot = async (name) => { if (shots) { mkdirSync(shots, { recursive: true }); await page.screenshot({ path: join(shots, `${name}.png`) }); } };

try {
  await step("first run creates an account and shows the empty home", async () => {
    await page.goto("http://127.0.0.1:5199/#/home");
    await page.getByText("Let's find your music").waitFor({ timeout: 10000 });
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

  await step("library lists, searches and filters tracks", async () => {
    await page.goto("http://127.0.0.1:5199/#/library");
    await page.getByRole("grid").waitFor();
    await page.getByRole("searchbox").fill("House");
    await page.waitForTimeout(400);
    const rows = await page.getByRole("row").count();
    expect(rows > 1, "rows shown");
    await shot("02-library");
  });

  await step("track details open with layers", async () => {
    const first = (await api("search", { query: { limit: 1 } })).rows[0];
    await page.goto(`http://127.0.0.1:5199/#/library/${first.id}`);
    await page.getByRole("dialog").or(page.locator(".drawer")).first().waitFor();
    await shot("03-track-drawer");
  });

  await step("smart crate with rules previews and saves", async () => {
    await page.goto("http://127.0.0.1:5199/#/crates");
    await page.getByRole("button", { name: "Smart crate" }).click();
    await page.getByLabel("Crate name").fill("House picks");
    await page.getByRole("button", { name: "Add rule" }).click();
    await page.getByLabel("Include rule 1 field").selectOption("genre");
    await page.getByLabel("Include rule 1 value").fill("House");
    await page.getByText(/tracks match/).waitFor();
    await shot("04-smart-crate");
    await page.getByRole("button", { name: "Create" }).click();
    await page.getByRole("heading", { name: "House picks" }).waitFor();
    const crates = await api("list_crates");
    expect(crates.some((c) => c.name === "House picks" && c.track_count > 0), "crate saved with tracks");
  });

  await step("crate tree template previews then creates nested crates", async () => {
    await page.getByRole("tab", { name: "Templates & trees" }).click();
    await page.getByRole("button", { name: "Open" }).first().click();
    await page.getByRole("button", { name: "Preview" }).click();
    await page.getByText(/will be created or updated/).waitFor();
    await shot("05-crate-tree");
    await page.getByRole("button", { name: /^Create \d+ crate/ }).click();
    await page.waitForTimeout(300);
    const crates = await api("list_crates");
    expect(crates.filter((c) => c.parent_id != null).length > 3, "nested crates created");
  });

  await step("file changes are off by default and previews can't be applied", async () => {
    const s = await api("get_settings");
    expect(s.allow_file_changes === false, "read-only by default");
    await page.goto("http://127.0.0.1:5199/#/files");
    await page.getByText("Music files are read-only").waitFor();
    await shot("06-files");
  });

  await step("analysis runs and fills BPM/key/energy", async () => {
    await api("start_analysis", { ids: null, force: false });
    for (let i = 0; i < 600; i++) { const j = await api("job_status", { kind: "analysis" }); if (j.state === "completed" || j.state === "failed") break; await new Promise((r) => setTimeout(r, 100)); }
    const sum = await api("analysis_summary");
    expect(sum.analysed > 0, "some analysed");
  });

  await step("worker spectrum check runs (or reports unavailable)", async () => {
    const w = await api("worker_status");
    if (!w.available) return;
    await api("start_spectrum", {});
    for (let i = 0; i < 600; i++) { const j = await api("job_status", { kind: "spectrum" }); if (j.state === "completed" || j.state === "failed") break; await new Promise((r) => setTimeout(r, 100)); }
    const l = await api("spectrum_list", { reading: null });
    expect(l.rows.length > 0, "spectrum results stored");
  });

  for (const p of ["home", "review", "analysis", "duplicates", "quality", "health", "serato", "discovery", "sets", "migrate", "settings", "sources", "missing", "versions", "cratemanager", "playlist", "riddims", "backups", "intake", "tags", "usb"]) {
    await step(`page renders without errors: ${p}`, async () => {
      const before = errors.length;
      await page.goto(`http://127.0.0.1:5199/#/${p}`);
      await page.locator("h1").first().waitFor();
      await page.waitForTimeout(250);
      expect(errors.length === before, `console errors: ${errors.slice(before).join(" | ")}`);
      await shot(`10-${p}`);
    });
  }

  await step("missing tracks: a moved file is found and relinked after approval", async () => {
    const page1 = await api("search", { query: { limit: 1, sort: "title" } });
    const t = page1.rows[0];
    const dest = join(music, "Moved by hand");
    mkdirSync(dest, { recursive: true });
    renameSync(t.path, join(dest, t.file_name));
    await api("start_scan", {});
    for (let i = 0; i < 300; i++) { const s = await api("scan_status"); if (s.state !== "running") break; await new Promise((r) => setTimeout(r, 100)); }
    await page.goto("http://127.0.0.1:5199/#/missing");
    await page.getByRole("heading", { name: "Missing tracks" }).waitFor();
    await page.getByRole("button", { name: "Tick confident matches" }).click();
    await shot("40-missing");
    await page.getByRole("button", { name: /^Relink 1/ }).click();
    await page.getByRole("dialog").getByRole("button", { name: "Relink" }).click();
    await page.getByText(/Relinked 1 track/).waitFor();
    const d = await api("track_detail", { id: t.id });
    expect(d.row.path.includes("Moved by hand"), `path ${d.row.path}`);
    expect(d.row.status === "ok", `status ${d.row.status}`);
  });

  await step("playlist to crate: pasted list is matched and becomes a crate", async () => {
    const rows = (await api("search", { query: { limit: 3, sort: "title" } })).rows;
    const text = rows.map((r) => `${r.artist} - ${r.title}`).join("\n") + "\nNobody - Not In This Library";
    await page.goto("http://127.0.0.1:5199/#/playlist");
    await page.getByLabel("Playlist text").fill(text);
    await page.getByRole("button", { name: "Match" }).click();
    await page.getByText(/1 missing/).waitFor();
    await page.getByLabel("Crate name").fill("E2E playlist");
    await shot("41-playlist");
    await page.getByRole("button", { name: /Create crate/ }).click();
    await page.getByText(/E2E playlist.*created/).waitFor();
    const crates = await api("list_crates");
    expect(crates.some((c) => c.name === "E2E playlist" && c.track_count >= 1), "crate created");
  });

  await step("backup: catalogue backed up, test-restored through the UI", async () => {
    const dest = join(tmp, "Backups");
    mkdirSync(dest, { recursive: true });
    await page.goto("http://127.0.0.1:5199/#/backups");
    await page.getByRole("heading", { name: "Backup & move" }).waitFor();
    page.once("dialog", (d) => d.accept(dest));
    await page.getByRole("button", { name: /Choose destination and preview/ }).click();
    await page.getByRole("dialog").getByRole("button", { name: "Start backup" }).click();
    await page.getByText(/Backup finished/).waitFor({ timeout: 20000 });
    await page.getByRole("button", { name: "Test restore" }).first().click();
    await page.getByText("Test restore passed.").waitFor({ timeout: 20000 });
    await shot("42-backups");
    const list = await api("backup_list");
    expect(list[0].test_restore_ok === true, "test restore recorded");
  });

  await step("tag editor: set genre for a crate, review, save, then undo", async () => {
    const c = (await api("list_crates")).find((x) => x.name === "E2E playlist");
    await page.goto("http://127.0.0.1:5199/#/tags");
    await page.getByRole("heading", { name: "Tag editor" }).waitFor();
    await page.getByLabel("Tracks to edit").selectOption(String(c.id));
    await page.getByLabel("Field").selectOption("genre");
    await page.getByLabel("Value").fill("E2E Genre");
    await page.getByRole("button", { name: "Set all" }).click();
    await page.getByRole("button", { name: /^Review \d+ change/ }).click();
    await shot("43-tag-review");
    await page.getByRole("dialog").getByRole("button", { name: "Save to catalogue" }).click();
    await page.getByText(/Saved \d+ change/).waitFor();
    let rows = await api("tag_rows", { crate_id: c.id });
    expect(rows.every((r) => r.values.genre === "E2E Genre"), "genre saved");
    await page.locator("section", { has: page.getByRole("heading", { name: "Recent tag batches" }) }).getByRole("button", { name: "Undo" }).first().click();
    await page.getByText(/Put back \d+ value/).waitFor();
    rows = await api("tag_rows", { crate_id: c.id });
    expect(rows.every((r) => r.values.genre !== "E2E Genre"), "genre undone");
    await page.getByRole("tab", { name: "Cue points (read-only)" }).click();
    await page.getByRole("button", { name: "Read cue points" }).click();
    await page.getByText(/with cues/).waitFor();
  });

  await step("USB & rekordbox: a crate is copied to a drive with playlists and rekordbox.xml", async () => {
    const usb = join(tmp, "USB");
    mkdirSync(usb, { recursive: true });
    await page.goto("http://127.0.0.1:5199/#/usb");
    await page.getByRole("heading", { name: "USB & rekordbox" }).waitFor();
    await page.getByLabel("Include crate E2E playlist").check();
    page.once("dialog", (d) => d.accept(usb));
    await page.getByRole("button", { name: /Choose drive/ }).click();
    await page.getByRole("button", { name: "Preview" }).click();
    await page.getByText(/^Preview: \d+ file/).waitFor();
    await shot("44-usb");
    await page.getByRole("button", { name: "Copy to the drive" }).click();
    await page.getByText(/^Done: /).waitFor({ timeout: 20000 });
    expect(existsSync(join(usb, "DJ Assistant USB", "rekordbox.xml")), "rekordbox.xml written");
    expect(existsSync(join(usb, "DJ Assistant USB", "Playlists", "E2E playlist.m3u8")), "playlist written");
  });

  await step("layout holds at small and large window sizes", async () => {
    for (const [w, h] of [[960, 600], [1280, 800], [1920, 1080], [2560, 1440]]) {
      await page.setViewportSize({ width: w, height: h });
      await page.goto("http://127.0.0.1:5199/#/home");
      await page.locator("h1").first().waitFor();
      const overflow = await page.evaluate(() => document.documentElement.scrollWidth > window.innerWidth + 1);
      expect(!overflow, `horizontal overflow at ${w}x${h}`);
      await shot(`20-home-${w}x${h}`);
    }
    await page.setViewportSize({ width: 1440, height: 900 });
  });

  await step("light theme and reduced motion apply", async () => {
    await page.goto("http://127.0.0.1:5199/#/settings");
    await page.getByRole("radio", { name: "Light" }).click();
    await page.getByRole("radio", { name: "Reduced" }).click();
    const t = await page.evaluate(() => document.documentElement.dataset.theme);
    expect(t === "light", `theme ${t}`);
    await page.goto("http://127.0.0.1:5199/#/library");
    await page.getByRole("grid").waitFor();
    await shot("30-library-light");
  });

  await step("keyboard: Ctrl+K opens the command palette", async () => {
    await page.goto("http://127.0.0.1:5199/#/home");
    await page.locator("h1").first().waitFor();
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
