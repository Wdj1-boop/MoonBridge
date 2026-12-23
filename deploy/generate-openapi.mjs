import fs from "node:fs";
import { createRequire } from "node:module";
import { verifyRouteCoverage } from "./route-coverage.mjs";

const require = createRequire(new URL("../apps/console/package.json", import.meta.url));
const YAML = require("yaml");
const file = new URL("./openapi.yaml", import.meta.url);
const document = YAML.parse(fs.readFileSync(file, "utf8"));
const routes = JSON.parse(fs.readFileSync(new URL("./openapi-routes.json", import.meta.url), "utf8"));
for (const [method, path, summary, asynchronous = false] of routes) {
  const pathItem = document.paths[path] ||= {};
  const operation = pathItem[method] ||= { responses: {} };
  operation.summary = summary;
  if (asynchronous) operation["x-async"] = true;
  if (method === "post") {
    operation["x-idempotent"] = true;
    operation.parameters ||= [{ $ref: "#/components/parameters/idempotency" }];
    operation.requestBody ||= {
      required: true,
      content: { "application/json": { schema: { type: "object", additionalProperties: true } } },
    };
    operation.responses["200"] ||= { description: "操作完成或返回当前状态" };
    if (asynchronous) operation.responses["202"] ||= { description: "任务已持久化，可轮询原任务" };
    operation.responses["400"] ||= { $ref: "#/components/responses/Error" };
    operation.responses["409"] ||= { $ref: "#/components/responses/Error" };
    operation.responses["422"] ||= { $ref: "#/components/responses/Error" };
  } else {
    operation.responses["200"] ||= { description: "查询成功" };
    operation.responses["401"] ||= { $ref: "#/components/responses/Error" };
    operation.responses["403"] ||= { $ref: "#/components/responses/Error" };
    operation.responses["404"] ||= { $ref: "#/components/responses/Error" };
  }
}
const coverage = verifyRouteCoverage(document);
const output = YAML.stringify(document, { lineWidth: 0 });
if (process.argv.includes("--check")) {
  const normalize = value => value.replaceAll("\r\n", "\n");
  if (normalize(fs.readFileSync(file, "utf8")) !== normalize(output)) throw Error("OpenAPI is stale; run node deploy/generate-openapi.mjs");
  console.log("OpenAPI complete and current:", Object.keys(document.paths).length, "paths", JSON.stringify(coverage));
} else {
  fs.writeFileSync(file, output);
  console.log("OpenAPI generated:", Object.keys(document.paths).length, "paths");
}
