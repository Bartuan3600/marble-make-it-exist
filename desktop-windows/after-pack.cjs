const { join } = require("node:path");
const { realpathSync, rmSync } = require("node:fs");

// electronDist is an unpacked, pinned runtime. electron-builder leaves its
// sample app behind for custom distributions. Never include a second entry.
module.exports = ({ appOutDir, packager }) => {
  const resources = join(realpathSync(__dirname), "dist", "win-unpacked", "resources");
  if (realpathSync(join(appOutDir, "resources")) !== resources) throw new Error("Unexpected Windows output");
  rmSync(join(resources, "default_app.asar"), { force: true });
  // The pinned portable target lacks NSIS's packElevateHelper option. Disable
  // the same helper for both targets before electron-builder creates archives.
  packager.info.framework.isCopyElevateHelper = false;
};
