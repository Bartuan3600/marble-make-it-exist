import { spawnSync } from "node:child_process";
import { win32 } from "node:path";

// Keep paths and subjects out of PowerShell source. SignTool checks the signature
// and timestamp together. Also require an embedded (not catalog) signature from
// the approved certificate and a currently trusted timestamp certificate.
const inspect = `
  $ErrorActionPreference = 'Stop'
  [Console]::OutputEncoding = [Text.UTF8Encoding]::new($false)
  $sig = Get-AuthenticodeSignature -LiteralPath $env:PIP_VERIFY_FILE
  $tsa = $sig.TimeStamperCertificate
  [pscustomobject]@{
    status = [string]$sig.Status
    type = [string]$sig.SignatureType
    publisher = $sig.SignerCertificate.Subject
    thumbprint = $sig.SignerCertificate.Thumbprint
    timestampTrusted = ($null -ne $tsa -and $tsa.Verify())
  } | ConvertTo-Json -Compress
`;

export function windowsSigner(env, run = spawnSync) {
  const { PIP_SIGN_THUMBPRINT: thumbprint, PIP_SIGN_PUBLISHER: publisher,
    PIP_SIGN_TIMESTAMP_URL: timestamp, PIP_SIGNTOOL: tool, SystemRoot } = env;
  if (!/^[a-f0-9]{40}$/i.test(thumbprint ?? "")) {
    throw new Error("Missing or invalid approved signing identity (PIP_SIGN_THUMBPRINT).");
  }
  if (!publisher?.trim()) throw new Error("Set PIP_SIGN_PUBLISHER to the approved full certificate subject.");
  if (!URL.canParse(timestamp) || !/^https:\/\//i.test(timestamp) || /[\s@?#\\]/.test(timestamp)) {
    throw new Error("Set PIP_SIGN_TIMESTAMP_URL to an approved HTTPS timestamp URL without credentials or query.");
  }
  if (!/^[a-z]:\\/i.test(tool ?? "") || win32.basename(tool).toLowerCase() !== "signtool.exe") {
    throw new Error("Set PIP_SIGNTOOL to the absolute local path of the approved Windows SDK SignTool.exe.");
  }

  function invoke(command, args, failure, extraEnv) {
    // Never echo tool diagnostics, command lines or the parent environment.
    let result;
    try {
      result = run(command, args, {
        windowsHide: true, timeout: 120_000, encoding: "utf8", stdio: ["ignore", "pipe", "pipe"],
        env: { SystemRoot, ...extraEnv },
      });
    } catch { throw new Error(failure); }
    if (result.error?.code === "ENOENT") throw new Error("Missing Windows signing tool: " + win32.basename(command));
    if (result.error || result.status !== 0) throw new Error(failure); // Includes SignTool warnings.
    return result.stdout;
  }

  return {
    sign(exe) {
      invoke(tool, ["sign", "/q", "/s", "My", "/sha1", thumbprint, "/fd", "SHA256",
        "/tr", timestamp, "/td", "SHA256", exe],
        "Signing or timestamp failed. Check the approved CurrentUser\\My identity, private key access and timestamp service.");
    },
    verify(exe) {
      invoke(tool, ["verify", "/q", "/pa", "/all", "/tw", exe],
        "Authenticode verification failed. Check file integrity, trust and timestamp.");
      const output = invoke(win32.join(SystemRoot, "System32/WindowsPowerShell/v1.0/powershell.exe"),
        ["-NoLogo", "-NoProfile", "-NonInteractive", "-Command", inspect],
        "Windows could not verify the publisher and timestamp.", { PIP_VERIFY_FILE: exe });
      let sig;
      try { sig = JSON.parse(output); }
      catch { throw new Error("Invalid Authenticode inspection result."); }
      if (sig?.status !== "Valid" || sig.type !== "Authenticode") {
        throw new Error("Pip.exe has no trusted, intact embedded Authenticode signature.");
      }
      if (sig.publisher !== publisher || sig.thumbprint !== thumbprint.toUpperCase()) {
        throw new Error("Unexpected publisher or signing certificate on Pip.exe.");
      }
      if (sig.timestampTrusted !== true) throw new Error("Missing or untrusted timestamp on Pip.exe.");
    },
  };
}
