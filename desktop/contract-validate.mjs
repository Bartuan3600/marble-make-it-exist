// Tiny JSON-Schema (draft 2020-12 subset) validator for contracts/schemas.json.
// Zero dependencies so it runs in the browser and under \`node --test\`.
// Supports: $ref (#/$defs/*), type (incl. arrays + "null"), enum, required, properties,
// additionalProperties (schema or false), items, minimum, maximum, maxLength.

function typeOk(t, v) {
  switch (t) {
    case "null": return v === null;
    case "string": return typeof v === "string";
    case "boolean": return typeof v === "boolean";
    case "number": return typeof v === "number" && Number.isFinite(v);
    case "integer": return Number.isInteger(v);
    case "array": return Array.isArray(v);
    case "object": return v !== null && typeof v === "object" && !Array.isArray(v);
    default: return true;
  }
}

function resolve(root, node) {
  let n = node;
  let guard = 0;
  while (n && n.$ref) {
    if (!n.$ref.startsWith("#/$defs/")) throw new Error("Unsupported $ref: " + n.$ref);
    n = root.$defs[n.$ref.slice("#/$defs/".length)];
    if (!n) throw new Error("Unknown $ref: " + node.$ref);
    if (++guard > 20) throw new Error("$ref loop");
  }
  return n;
}

function check(root, node, val, path, errs) {
  const n = resolve(root, node);
  if (!n) return;
  if (n.type !== undefined) {
    const types = [].concat(n.type);
    if (!types.some((t) => typeOk(t, val))) {
      errs.push(path + ": expected " + types.join("|") + ", got " + (val === null ? "null" : Array.isArray(val) ? "array" : typeof val));
      return;
    }
  }
  if (n.enum && !n.enum.includes(val)) errs.push(path + ": " + JSON.stringify(val) + " not in enum " + JSON.stringify(n.enum));
  if (typeof val === "number") {
    if (n.minimum !== undefined && val < n.minimum) errs.push(path + ": below minimum " + n.minimum);
    if (n.maximum !== undefined && val > n.maximum) errs.push(path + ": above maximum " + n.maximum);
  }
  if (typeof val === "string" && n.maxLength !== undefined && [...val].length > n.maxLength) {
    errs.push(path + ": longer than maxLength " + n.maxLength);
  }
  if (typeOk("object", val)) {
    for (const key of n.required || []) {
      if (!(key in val)) errs.push(path + ": missing required '" + key + "'");
    }
    const props = n.properties || {};
    for (const [key, v] of Object.entries(val)) {
      if (props[key]) check(root, props[key], v, path + "." + key, errs);
      else if (n.additionalProperties === false) errs.push(path + ": unexpected property '" + key + "'");
      else if (n.additionalProperties && typeof n.additionalProperties === "object") {
        check(root, n.additionalProperties, v, path + "." + key, errs);
      }
    }
  }
  if (Array.isArray(val) && n.items) val.forEach((item, i) => check(root, n.items, item, path + "[" + i + "]", errs));
}

/** Validate \`value\` against \`schemas.$defs[defName]\`. Returns an array of error strings (empty = valid). */
export function validateDef(schemas, defName, value) {
  if (!schemas || !schemas.$defs || !schemas.$defs[defName]) throw new Error("Unknown schema def: " + defName);
  const errs = [];
  check(schemas, schemas.$defs[defName], value, defName, errs);
  return errs;
}

/** Which contract def each endpoint sends and receives (mirrors contracts/openapi.yaml). */
export const ENDPOINT_DEFS = Object.freeze({
  "/api/v1/notice": { request: "NoticeEvent", response: "Proposal" },
  "/api/v1/execute": { request: "ExecutionRequest", response: "ExecutionReceipt" },
  "/api/v1/confirm-send": { request: "ConfirmSendRequest", response: "ExecutionReceipt" },
  "/api/v1/undo": { request: "UndoRequest", response: "ExecutionReceipt" },
  "/api/v1/outcome": { request: "OutcomeEvent", response: "OutcomeResponse" },
});
