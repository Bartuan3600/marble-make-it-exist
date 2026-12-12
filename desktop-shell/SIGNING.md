# Windows portable signing and checks

**Pending real verification.** No signing identity or timestamp authority has been approved. The tests use text files and a stub signer. They cannot establish a publisher, Windows trust, a timestamp, or a successful launch. Keep real signing and distribution on hold.

These checks cover the stock portable folder and its ZIP. The #95 NSIS installer and self-extracting portable executable have separate payloads and need their own verification.

## Local work

From `desktop-shell` on Windows, run the following for the headless checks.

```powershell
npm ci --prefer-offline
node --test test/signing.test.mjs
```

`npm run portable` still builds the **unsigned** offline practice folder in `dist\Pip-win32-<arch>`. It ignores signing settings. The existing `judge` workflow uses this unsigned build and opens windows. Neither workflow produces evidence of a Pip signature. An upstream Electron signature, if present, only identifies that executable.

## Opt in only after approval

Use a clean checkout of the reviewed commit on a dedicated Windows build host. Install the locked dependencies as above. Put the original, unmodified Electron archive in `desktop-shell\dist\electron-v<version>-win32-<arch>.zip`. Use the version pinned in `package.json` and the Node architecture, for example `electron-v45.7.0-win32-x64.zip`. The builder checks it against the installed Electron package's checksum for that version and architecture. This keeps local runtime edits and stray files out of the signing input.

Have the operator supply these **public settings** in the build process environment only. There are no defaults.

| Variable | Required value |
| --- | --- |
| `PIP_SIGNTOOL` | Absolute local path to the approved Windows SDK `signtool.exe` |
| `PIP_SIGN_THUMBPRINT` | Exact 40-hex thumbprint of the approved code-signing certificate in the current user's Personal store, with noninteractive private key access |
| `PIP_SIGN_PUBLISHER` | Exact full approved certificate subject as Windows reports it, including case and punctuation |
| `PIP_SIGN_TIMESTAMP_URL` | Separately approved HTTPS RFC 3161 endpoint without credentials, tokens, query or fragment |

Keep the private key in its approved provider. Never put keys, PFX files, passwords or tokens in the source tree, command line, terminal logs or package. SignTool receives the public thumbprint and endpoint as arguments. Keep the ZIP and record in ignored `dist`. Do not upload them. The real signing step contacts the approved timestamp authority. Windows trust checks may also require network access.

Once approved, run `npm run portable -- --sign`. The builder assembles a fresh copy, signs only `Pip.exe`, creates a ZIP, extracts it to a new folder and checks the extracted EXE. The thumbprint selects the certificate. Both the file and timestamp use SHA-256. [SignTool](https://learn.microsoft.com/en-us/windows/win32/seccrypto/signtool) verifies all signatures under Authenticode policy with timestamp warnings enabled. Any warning or error stops the build. [Get-AuthenticodeSignature](https://learn.microsoft.com/en-us/powershell/module/microsoft.powershell.security/get-authenticodesignature?view=powershell-5.1) must report a valid embedded signature, the pinned publisher and thumbprint, and a timestamp certificate that passes current chain validation.

The builder compares every extracted file with the staged bytes and rechecks the ZIP digest. Only then does it place the ZIP and adjacent `.zip.json` record in `dist\Pip-Practice-Windows-<arch>-<first 12 commit digits>\`. Existing output is never reused. If a check fails, resolve the reported prerequisite and use a clean build directory. Never substitute the unsigned folder.

**The signature covers the EXE only.** The ZIP and separate files under `resources\app` are unsigned. The record gives the full source commit, architecture, filename, EXE SHA-256 and SHA-256 of every byte of the final ZIP. A record delivered alongside an untrusted ZIP can be replaced too. Compare against an independently authenticated copy of the record and independently approved publisher details. Repacking or changing resources invalidates the archive comparison.

## Independent check on clean Windows (pending)

Before calling a build signed, have a tester verify the real download separately. Use a disposable standard-user profile on a second clean Windows machine. A fresh profile on the build host counts only as a **same-host** test. Use normal Windows security policy. Preserve download warnings, record the exact prompt and displayed publisher or “none”, and stop on a block or unexpected prompt. Do not bypass warnings or install a trust root.

1. Check the trusted record's source commit and architecture against the intended build. In Windows PowerShell, from the folder containing the unopened ZIP, fill in the public values below from that trusted source. Use the approved publisher and thumbprint independently of the download. Stop on any error.

   ```powershell
   & {
     $ErrorActionPreference = 'Stop'
     $arch = 'x64'  # Match the intended build
     $archiveHash = '<archiveSha256>'
     $exeHash = '<exeSha256>'
     $publisher = '<approved full subject>'
     $thumbprint = '<approved 40-hex thumbprint>'
     $zip = ".\Pip-Practice-Windows-$arch.zip"
     if ((Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash -ne $archiveHash) {
       throw 'ZIP mismatch. Do not extract.'
     }
     $out = Join-Path $PWD ([guid]::NewGuid().ToString())
     Expand-Archive -LiteralPath $zip -DestinationPath $out
     $exe = Join-Path $out "Pip-win32-$arch\Pip.exe"
     if ((Get-FileHash -LiteralPath $exe -Algorithm SHA256).Hash -ne $exeHash) {
       throw 'Extracted EXE mismatch.'
     }
     $sig = Get-AuthenticodeSignature -LiteralPath $exe
     if ($sig.Status -ne 'Valid' -or $sig.SignatureType -ne 'Authenticode' -or
         $sig.SignerCertificate.Subject -cne $publisher -or
         $sig.SignerCertificate.Thumbprint -ne $thumbprint -or
         !$sig.TimeStamperCertificate -or !$sig.TimeStamperCertificate.Verify()) {
       throw 'Signature, publisher or timestamp check failed. Do not launch.'
     }
     $sig | Format-List Status,SignatureType,SignerCertificate,TimeStamperCertificate
     $exe
   }
   ```

2. Keep the entire freshly extracted folder intact. Confirm `resources\app\package.json` is present. After trust checks, test first launch **offline** from Explorer as a standard user. No SDK, developer tools, Node, Python, Docker, external service, account or keys are needed at runtime. Pip uses its own loopback service.
3. Expect the welcome screen. Choose **Set up Pip → Continue → Click only → Try a practice run**. Check **Offline replay** and Watch off. Select **INV-204**, choose **Read latest reply**, and confirm no offer until you turn on Watch and read again. Pause for at least 600 ms.
4. Open the green face, inspect the quote, edit the follow-up date to **2026-12-17** and choose **Run** once. Expect one **Simulated** receipt with the edited date and the invoice still open. Choose **Undo** and verify the field is empty again. Finish the tour and quit Pip.
5. Record the machine type (second machine or same host), Windows version and architecture, source commit, both full hashes, signer, timestamp result, extraction, prompts, launch, setup, edited approval and Undo. Mark any unrun checks pending. Discard the disposable profile when finished.
