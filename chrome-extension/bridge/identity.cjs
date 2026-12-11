// Public extension identity only. No signing material is needed for an unpacked build.
const { createHash } = require("node:crypto");
const key = "MIIBIjANBgkqhkiG9w0BAQEFAAOCAQ8AMIIBCgKCAQEA2WtrMr2qHDip9u4v3JXfkYdp00DQDTrm7i+GoWQv7uVeGCxcGv/ZfUJwaq5yWRn70t4Cp+k8MqhGtKh9xX9ntzcSGEG7l7aoXm4sIAo/8HSJil0Lf8Z6EVj68vj+x7sliXLYswqW9X1SdQcCsULIzTz0BHKssxpSV2XF6lL6Bg3gcxKC5NEz/R3ldRkORianFinlKmg8mkxojuVCCmRcZDjtaQt6YxZKWKisTwPc7BNV7WHi+oQ6XqijFBYVvCyhhb2m54nvirOsRyZI/69oiGT5o1766l3rrY009JjHqqhBbFYyri/yjFFeZU/fCjUXCNNrZ2CsxrUf5G4rx785RwIDAQAB";
const id = createHash("sha256").update(Buffer.from(key, "base64")).digest("hex").slice(0, 32)
  .replace(/./g, c => String.fromCharCode(97 + parseInt(c, 16)));

module.exports = {
  key, origin: "chrome-extension://" + id, host: "org.marble.pip_practice",
  sessionFile: require("node:path").resolve(__dirname, "../dist/bridge-session.json")
};
