import test from "node:test";
import assert from "node:assert/strict";
import { existsSync, readFileSync } from "node:fs";
import { DOWNLOADS, isAllowedHref, REPO, DEMO_URL } from "../downloads.mjs";

test("Windows x64 (#35), Chrome kit (#37) and macOS (#38) with honest statuses", () => {
  assert.deepEqual(DOWNLOADS.map((d) => [d.id, d.issue]), [["windows", 35], ["chrome", 37], ["macos", 38]]);
  const win = DOWNLOADS[0];
  assert.match(win.label, /Unsigned Windows preview/);
  assert.equal(win.artifact, "Pip-Practice-Windows-x64.zip");
  assert.match(DOWNLOADS[2].label, /#38/);
});

test("no fabricated checksums or direct binary links", () => {
  const src = readFileSync(new URL("../downloads.mjs", import.meta.url), "utf8") + readFileSync(new URL("../index.html", import.meta.url), "utf8");
  assert.equal(/\b[a-f0-9]{64}\b/i.test(src), false, "no SHA-256 until an approved artifact is published");
  for (const d of DOWNLOADS) {
    assert.equal(d.checksum, null);
    for (const l of d.links) {
      assert.ok(isAllowedHref(l.href), l.href);
      assert.equal(/\.(zip|exe|dmg|crx)$/i.test(l.href), false, "no direct binary link: " + l.href);
    }
  }
});

test("artifact names and build commands exist in the repo", () => {
  const judge = readFileSync(new URL("../../desktop-shell/judge.mjs", import.meta.url), "utf8");
  assert.match(judge, /"Pip-Practice-Windows-" \+ process\.arch \+ "\.zip"/);
  assert.ok(JSON.parse(readFileSync(new URL("../../desktop-shell/package.json", import.meta.url), "utf8")).scripts.judge);
  assert.match(readFileSync(new URL("../../chrome-extension/package.py", import.meta.url), "utf8"), /dist\/pip\.zip/);
  assert.ok(existsSync(new URL("../../chrome-extension/demo.py", import.meta.url)));
  assert.ok(REPO.endsWith("/marble-make-it-exist"));
  assert.equal(DEMO_URL, "https://pip-desk.pages.dev/");
});
