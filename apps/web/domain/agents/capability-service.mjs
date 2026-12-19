import { text } from '../../common/utils.mjs';

export class CapabilityService {
  constructor(store, access, permissions, knowledge, mcp, tools, models) { this.store = store; this.access = access; this.permissions = permissions; this.knowledge = knowledge; this.mcp = mcp; this.tools = tools; this.models = models; }
  isModelQuestion(content) { return /什么大模型|哪个大模型|模型是什么|模型版本|底层模型|使用的模型|什么模型|你是谁/i.test(String(content ?? '')); }
  async responsible(user) {
    const manager = await this.store.get('SELECT * FROM department_managers WHERE department_id=? LIMIT 1', [user.departmentId]);
    if (manager) { const owner = await this.store.user(manager.user_id); if (owner && owner.id !== user.id) return `请联系本部门负责人（${owner.display_name}）申请相应权限`;
      return '请联系系统管理员申请更高权限，不要自行修改角色或配置'; }
    return '请联系系统管理员或本部门负责人申请相应权限';
  }
  async describeModel(agent) {
    const info = this.models.describe(agent);
    if (info.provider === 'deterministic') return '当前任务由本地确定性规则执行器处理，不调用外部大模型。它仍会执行知识检索、权限校验和接口调用，不会虚构模型身份。';
    return `当前任务由「${info.providerName ?? info.providerId}」的「${info.model}」处理，具体部署版本以平台配置为准。模型只负责推理，不会改变你的数据与接口权限。`;
  }
  async accessDenied(user, error = {}) {
    const code = error.code ?? 'ACCESS_DENIED';
    return `当前操作未获授权（${code}）。${await this.responsible(user)}，负责人审批后才能继续。你也可以先告诉我具体要查询或办理的内容，我会帮你确认当前可访问范围。`;
  }
  async noCapability(user) {
    return `当前没有匹配到权限内的知识或工具。${await this.responsible(user)}，或者先告诉我你的具体业务需求，我会帮你确认是否已有可访问能力。`;
  }
  async normalizeAnswer(user, agent, answer) {
    const info = this.models.describe(agent); const actual = `${info.providerName ?? ''} ${info.model}`.toLowerCase();
    let normalized = String(answer ?? '');
    const guidance = !this.access.isAdmin(user) && /模型配置页|管理端查看|管理页面|前往模型配置|在模型配置/.test(normalized) ? await this.responsible(user) : null;
    for (const claim of ['claude', 'anthropic', 'chatgpt', 'openai']) {
      if (!actual.includes(claim)) normalized = normalized.split('\n').map(line => line.toLowerCase().includes(claim) ? '当前模型信息以平台配置为准。' : line).join('\n');
    }
    if (guidance && !normalized.includes(guidance)) normalized += `\n${guidance}`;
    if (/没有可检索知识或权限内工具/.test(normalized)) return this.noCapability(user);
    return normalized;
  }
  isCapabilityQuestion(content) { return /你能做什么|你会什么|可以做什么|能做什么|能查什么|可以查什么|有什么功能|有哪些功能|使用说明|帮助|help|capabilities|你能帮我/i.test(String(content ?? '')); }
  async describe(user) {
    const [view, effective, bases, mcpTools, department] = await Promise.all([this.access.access(user), this.permissions.effective(user), this.knowledge.list(user), this.mcp.available(user), this.store.department(user.departmentId)]);
    const allowed = effective.filter(item => item.effect === 'allow'); const roleNames = user.role === 'admin' ? ['系统管理员'] : view.roles.map(role => role.name);
    const lines = [`你好，${user.displayName}。你当前的角色是 **${roleNames.join(' / ') || '普通成员'}**，数据范围是 **${department?.name ?? user.departmentId}**。我可以根据你的实时权限自动选择知识和工具，帮你完成以下任务：`];
    if (allowed.length) {
      lines.push('\n**1. 业务查询与办理**');
      const labels = { read: '查询', search: '语义检索', create: '新增', update: '修改', delete: '删除', permission: '权限查询' };
      const capabilities = [...new Map(allowed.map(item => [`${item.interfaceName}（${labels[item.interfaceCode?.split('.').at(-1)] ?? '执行'}）`, item.interfaceCode])).entries()].map(([label, code]) => `- ${label} · \`${code}\``);
      lines.push(...capabilities.slice(0, 10));
    }
    if (bases.length) lines.push(`\n**2. 权限内知识问答**\n我可以自动匹配并检索 ${bases.length} 个可访问知识库，例如：${bases.slice(0, 3).map(base => `「${base.name}」`).join('、')}，回答时附上来源引用。`);
    else lines.push('\n**2. 权限内知识问答**\n当前没有可访问的知识库，因此我不会编造制度答案；你可以向我询问业务记录或权限内其他任务。');
    const agentTasks = ['自动选择 Agent、Skill 和接口工具', '保留会话上下文并自动压缩历史', '查看知识引用、工具执行和权限拦截证据'];
    if (mcpTools.length) agentTasks.push(`调用已配置的 MCP 工具：${mcpTools.slice(0, 3).map(tool => tool.name).join('、')}`);
    lines.push(`\n**3. Agent 与工具**\n${agentTasks.map(item => `- ${item}`).join('\n')}`);
    const management = [];
    if (view.permissions.includes('iam.user.assign_role')) management.push('调整本部门普通成员的角色和接口权限（不能跨部门、不能修改管理员或自己）');
    if (view.permissions.includes('iam.role.manage')) management.push('创建、修改自定义角色及权限范围');
    if (view.permissions.includes('knowledge.base.manage')) management.push('创建知识库、导入文档并执行向量化');
    if (view.permissions.includes('model.provider.manage')) management.push('配置模型供应商和模型');
    if (view.permissions.includes('tool.approve')) management.push('审批临时工具升级为项目工具');
    if (management.length) lines.push(`\n**4. 管理能力**\n${management.map(item => `- ${item}`).join('\n')}`);
    lines.push('\n**你可以直接这样问我：**', '- “你能做什么？”', '- “查询 CUS-001”', '- “请假需要经过哪些审批？”', '- “新增一条客户信息”', '- “查看我的有效权限”');
    lines.push('\n所有操作仍会执行实时权限校验；没有权限的知识、接口和数据不会被访问。');
    return lines.join('\n');
  }
}
