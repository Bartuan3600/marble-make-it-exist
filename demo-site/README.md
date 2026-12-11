# Pip invoice desk

Run the judge experience with two synthetic invoices. Watch starts off. All changes live in this tab until reset or reload. The shared mock runs in memory. There is no sign-in, API, model, email transport, telemetry, screen capture or control of other apps.

## Try this branch in a fresh directory

Use Node 22.12+ and npm. The following commands start from a clean checkout of this private branch. If you already have this branch, start at the first npm command from the repo root.

```sh
git clone --single-branch --branch issue/33 https://github.com/Bartuan3600/marble-make-it-exist.git pip-judge
cd pip-judge
npm --prefix demo-site ci --prefer-offline
npm --prefix demo-site run build
npm --prefix demo-site start
```

Open [the loopback desk](http://127.0.0.1:4178/) and stop with Ctrl+C. For a different port, use `npm --prefix demo-site start -- 4180`. The server only serves the built page. You can also directly open `demo-site/dist/index.html` in a browser with the network disconnected. No other files are required at runtime.

## One-minute walkthrough

1. Choose **Guide** for optional hints. Turn on **Watch**. Read the latest reply from Fern Workshop, then pause. To test quiet behavior first, start editing a reminder, wait while focused, then click outside the field.
2. Select **Review** in Pip’s pill for INV-204. Check the highlighted quote and change the proposed 14 December follow-up to 16 December. Save, check the receipt, then choose **Next invoice**.
3. Read Alder Studio’s reply on INV-118. Review and edit the reminder before saving it. The only confirmation keeps a local draft. There is no send action.
4. Switch between the two invoices to check the saved values. **Undo** reopens one case. **Esc** dismisses an offer for this invoice until **Reset**, which restores both and turns Watch off.

## Test from the repo root

After installing the locked development tools, install the matching Playwright Chromium once if absent. This is only needed for browser tests.

```sh
cd demo-site
npx playwright install chromium
cd ..
npm --prefix demo-site test
bash scripts/check.sh
```

Use Git Bash on Windows for the last command. The repo check is separate from the demo suite. The suite rebuilds the production file, replays both fixtures against the shared schemas and runs isolated Chromium contexts at 1440 × 900 and 390 × 844 with touch. It checks editing, the guide, quiet time, stale results, draft confirmation, duplicate submissions, failed verification, Undo, reset and conflicting owners. It blocks unexpected requests, checks console and page errors, writes twelve ignored PNGs in `demo-site/screenshots` and closes its loopback server. A direct-file smoke test runs offline at five more sizes. Phone checks emulate Chromium. Real devices and the installed extension are outside this suite.

### Recheck against main

The branch started from `9c8afb99d489619214b5eb028cf67478e47a658a` with #26. The site was also tested on `0b464c4102b4953d55f623bd030fb7a2d0a69327` with #20. Before the demo merges, use this branch for the site. To exercise the current shared modules in isolation, run these commands from a clone that has an origin remote. Pick an unused directory for the new checkout.

```sh
git fetch origin main:refs/remotes/origin/main issue/33:refs/remotes/origin/issue/33
git worktree add --detach ../pip-main-compat origin/main
cd ../pip-main-compat
git rev-parse HEAD
git restore --source=origin/issue/33 --worktree -- demo-site
npm --prefix demo-site ci --prefer-offline
npm --prefix demo-site test
```

Use the restore line only in this fresh checkout before the site merges. Once merged, test the site from main directly. For a teammate’s agent, ask it to report the main SHA, both receipt values, unexpected network calls, errors and screenshot paths. Keep testing local and stop any server it starts.

## Scope and future hosting

- The build allowlists shared browser notice and ghost modules, the desktop mock and pill view, two synthetic case records and the inline German Shepherd Pip drawing (Soft Ambient palette, generated at build time). It checks the reference desk, trace provenance and shared schemas. No live client is bundled. The path strings used by the mock are in-process dispatch keys.
- The desk date is fixed to 7 December 2026. Amounts and due dates are invented display details. The shared desktop mock supplies the proposals. Only the two supported examples are exercised. Receipt verification reads the local rendered record and checks the case, run and edited value. This does not verify a real payment, email or computer-use run.
- For a separately approved release, run the tests and copy **only** `demo-site/dist/index.html` into an empty static site directory. Serve as UTF-8 HTML at the root or any subdirectory. Keep the file bytes intact so its script hash matches. Disable HTML rewriting, script injection and analytics. No build-time secrets, runtime environment variables, API proxy or router are needed.
- Smoke-test Watch, both edited receipts, Undo and draft confirmation on the hosted copy after authorization. Check the network log contains only the document. Until approval keep the file local. The noindex tag is not access control.
