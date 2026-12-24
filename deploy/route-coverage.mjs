import fs from "node:fs";

const routeFile = new URL("./openapi-routes.json", import.meta.url);
const backendRoutes = new URL("../backend/routes.mbt", import.meta.url);
const backendServer = new URL("../backend/server.mbt", import.meta.url);

function segments(text) {
  return text.split(",").map(part => part.trim()).filter(Boolean).map(part => {
    if (part === "id") return "{id}";
    if (part === "action") return "{action}";
    const match = /^"([^"]+)"$/.exec(part);
    return match ? match[1] : "";
  });
}

function extractRoutes() {
  const source = fs.readFileSync(backendRoutes, "utf8");
  const commandStart = source.indexOf("fn command(");
  const sections = [
    ["get", source.slice(source.indexOf("fn read_route("), commandStart)],
    ["post", source.slice(commandStart)],
  ];
  const routes = new Set();
  for (const [method, section] of sections) {
    for (const match of section.matchAll(/^\s*(\[[^\n\]]+\])\s*(?:if[^\n]*)?=>/gm)) {
      const parts = segments(match[1].slice(1, -1));
      if (!parts[0] || parts[0] === "kind") continue;
      routes.add(`${method} /api/v1/${parts.join("/")}`);
    }
  }
  const server = fs.readFileSync(backendServer, "utf8");
  for (const match of server.matchAll(/routePath == "(\/api\/v1\/[^"]+)"\s*&&\s*req\.meth == Post/g)) {
    routes.add(`post ${match[1]}`);
  }
  const special = server.match(/let output = match routePath([\s\S]*?)\n\s*\(if/);
  if (special) {
    for (const match of special[1].matchAll(/"(\/api\/v1\/[^"]+)"\s*=>/g)) routes.add(`post ${match[1]}`);
  }
  for (const match of server.matchAll(/\[((?:"\/api\/v1\/[^"]+",?\s*)+)\]\.contains\(routePath\) && req\.meth == Post/g)) {
    for (const path of match[1].matchAll(/"(\/api\/v1\/[^"]+)"/g)) routes.add(`post ${path[1]}`);
  }
  const oidcMethods = new Map([
    ["/api/v1/auth/oidc/login", "get"],
    ["/api/v1/auth/oidc/callback", "get"],
    ["/api/v1/auth/oidc/logout", "post"],
  ]);
  for (const match of server.matchAll(/routePath == "(\/api\/v1\/auth\/oidc\/[^"]+)"/g)) {
    const method = oidcMethods.get(match[1]);
    if (!method) throw Error(`Unknown OIDC route method: ${match[1]}`);
    routes.add(`${method} ${match[1]}`);
  }
  if (server.includes('path == "/.well-known/oauth-protected-resource/mcp"')) {
    routes.add("get /.well-known/oauth-protected-resource/mcp");
  }
  return routes;
}

export function verifyRouteCoverage(document) {
  const documented = new Set();
  for (const [path, item] of Object.entries(document.paths || {})) {
    for (const method of Object.keys(item || {})) documented.add(`${method} ${path}`);
  }
  const missing = [...extractRoutes()].filter(route => !documented.has(route)).sort();
  if (missing.length) throw Error("OpenAPI route coverage missing:\n" + missing.join("\n"));
  const declared = JSON.parse(fs.readFileSync(routeFile, "utf8"));
  for (const [method, path] of declared) {
    if (!documented.has(`${method} ${path}`)) throw Error(`OpenAPI generation missing: ${method} ${path}`);
  }
  return { covered: extractRoutes().size, documented: documented.size };
}
