import test from "node:test";
import assert from "node:assert/strict";
import { GUIDES, CATEGORIES, searchGuides } from "../docs.mjs";

test("guides cover setup, practice, shortcuts, privacy and troubleshooting", () => {
  assert.deepEqual(CATEGORIES, ["Setup", "Practice", "Shortcuts", "Privacy", "Troubleshooting"]);
  for (const cat of CATEGORIES) assert.ok(GUIDES.some((g) => g.category === cat), cat);
  assert.equal(new Set(GUIDES.map((g) => g.id)).size, GUIDES.length, "unique ids");
});

test("explains Windows offline replay vs. what Chrome actually saves", () => {
  const g = GUIDES.find((x) => x.id === "practice-offline-vs-chrome");
  const text = g.body.join(" ");
  assert.match(text, /offline replay/i);
  assert.match(text, /simulated/i);
  assert.match(text, /native Save button/);
  assert.match(text, /Saved locally/);
});

test("search filters instantly, case-insensitive, all terms must match", () => {
  assert.equal(searchGuides("").length, GUIDES.length);
  assert.ok(searchGuides("OFFLINE replay").some((g) => g.id === "practice-offline-vs-chrome"));
  assert.deepEqual(searchGuides("ctrl shift space").map((g) => g.id), ["shortcuts"]);
  assert.ok(searchGuides("privacy").some((g) => g.id === "privacy"));
  assert.ok(searchGuides("unsigned").some((g) => g.id === "setup-windows"));
  assert.ok(searchGuides("troubleshooting").some((g) => g.id === "troubleshooting"));
  assert.deepEqual(searchGuides("zzz-no-match"), []);
  assert.deepEqual(searchGuides("chrome windows mac banana"), []);
});
