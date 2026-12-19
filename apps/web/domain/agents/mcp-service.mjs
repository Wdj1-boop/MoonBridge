import { assert, id, safeJson } from '../../common/utils.mjs';

export class McpService {
  constructor(config, access) { this.config = config; this.access = access; this.cache = new Map(); }
  async request(server, method, params) {
    const response = await fetch(server.baseUrl, { method: 'POST', headers: { 'content-type': 'application/json', ...(server.apiKey ? { authorization: `Bearer ${server.apiKey}` } : {}) },
      body: safeJson({ jsonrpc: '2.0', id: 1, method, params }), signal: AbortSignal.timeout(server.timeoutMillis ?? 5000) });
    if (!response.ok) throw new Error(`MCP ${server.id} HTTP ${response.status}`);
    const payload = await response.json(); if (payload.error) throw new Error(payload.error.message ?? 'MCP 调用失败'); return payload.result;
  }
  async available(user) {
    const output = [];
    for (const server of this.config.capabilities?.mcpServers ?? []) {
      if (server.enabled === false) continue;
      try {
        const cached = this.cache.get(server.id); if (cached && cached.expires > Date.now()) { output.push(...cached.tools); continue; }
        const result = await this.request(server, 'tools/list', {});
        const tools = (result?.tools ?? []).filter(tool => !server.allowedTools?.length || server.allowedTools.includes(tool.name)).map(tool => ({ id: `mcp:${server.id}:${tool.name}`, kind: 'mcp', serverId: server.id, name: tool.name, description: tool.description ?? '', inputSchema: tool.inputSchema ?? {}, projectId: server.projectId ?? 'project-default', version: tool.version ?? '1' }));
        this.cache.set(server.id, { expires: Date.now() + 60000, tools }); for (const tool of tools) if ((await this.access.authorize(user, 'tool.execute', { projectId: tool.projectId })).allowed) output.push(tool);
      } catch { /* unavailable servers are not advertised as usable tools */ }
    }
    return output;
  }
  async execute(user, definition, input) {
    const server = (this.config.capabilities?.mcpServers ?? []).find(item => item.id === definition.serverId && item.enabled !== false);
    assert(server, 404, 'MCP_SERVER_NOT_FOUND', 'MCP 服务不存在或已停用');
    await this.access.require(user, 'tool.execute', { projectId: definition.projectId });
    assert(!server.allowedTools?.length || server.allowedTools.includes(definition.name), 403, 'MCP_TOOL_NOT_ALLOWED', '该 MCP 工具不在允许列表中');
    return this.request(server, 'tools/call', { name: definition.name, arguments: input ?? {}, requestId: id('mcp') });
  }
}
