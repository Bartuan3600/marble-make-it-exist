/** Minimal JSON-Schema (2020-12 subset) validator for contracts/schemas.json - enough for the Pip contracts. */
export function createValidator(schemas) {
  const resolve = (ref) => {
    const m = ref.match(/^#\/\$defs\/(\w+)$/);
    if (!m || !schemas.$defs[m[1]]) throw new Error("unresolvable $ref " + ref);
    return schemas.$defs[m[1]];
  };
  const typeOf = (v) => (v === null ? "null" : Array.isArray(v) ? "array" : Number.isInteger(v) ? "integer" : typeof v);
  function check(schema, v, path, errs) {
    if (schema.$ref) return check(resolve(schema.$ref), v, path, errs);
    if (schema.type) {
      const types = Array.isArray(schema.type) ? schema.type : [schema.type];
      const t = typeOf(v);
      const ok = types.some((x) => x === t || (x === "number" && t === "integer"));
      if (!ok) return void errs.push(path + ": expected " + types.join("|") + ", got " + t);
    }
    if (schema.enum && !schema.enum.includes(v)) errs.push(path + ": " + JSON.stringify(v) + " not in enum " + JSON.stringify(schema.enum));
    if (typeof v === "number") {
      if (schema.minimum !== undefined && v < schema.minimum) errs.push(path + ": below minimum " + schema.minimum);
      if (schema.maximum !== undefined && v > schema.maximum) errs.push(path + ": above maximum " + schema.maximum);
    }
    if (typeof v === "string" && schema.maxLength !== undefined && v.length > schema.maxLength) errs.push(path + ": longer than " + schema.maxLength);
    if (Array.isArray(v) && schema.items) v.forEach((x, i) => check(schema.items, x, path + "[" + i + "]", errs));
    if (v && typeof v === "object" && !Array.isArray(v)) {
      for (const r of schema.required || []) if (!(r in v)) errs.push(path + ": missing required '" + r + "'");
      for (const [k, sub] of Object.entries(schema.properties || {})) if (k in v) check(sub, v[k], path + "." + k, errs);
      if (schema.additionalProperties && typeof schema.additionalProperties === "object") {
        for (const [k, x] of Object.entries(v)) if (!(k in (schema.properties || {}))) check(schema.additionalProperties, x, path + "." + k, errs);
      }
    }
  }
  return (name, value) => {
    const errs = [];
    check({ $ref: "#/$defs/" + name }, value, name, errs);
    return errs;
  };
}
