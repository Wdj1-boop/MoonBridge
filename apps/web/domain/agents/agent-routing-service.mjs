import { json, text } from '../../common/utils.mjs';
const execution = agent => json(agent.config_json ?? agent.config, {}).execution ?? {};

export class AgentRoutingService {
  constructor(store, knowledge, access, config = {}) { this.store = store; this.knowledge = knowledge; this.access = access; this.config = config; }
  async route(user, task) {
    const content = text(task, 4000); const agents = (await this.store.agents()).filter(agent => agent.status === 'active');
    const bases = await this.knowledge.list(user); const genericKnowledge = /制度|规定|政策|流程|手册|文档|知识|请假|报销|审批|差旅|规范|合同|条款/.test(content);
    const candidates = bases.filter(base => base.chunkCount > 0).map(base => {
      const haystack = `${base.name} ${base.description}`.toLowerCase(); const words = content.toLowerCase().match(/[a-z0-9_]+|[\u3400-\u9fff]{2,}/g) ?? [];
      const overlap = words.filter(word => word.length >= 2 && haystack.includes(word)).length;
      return { base, score: overlap + (genericKnowledge ? 0.25 : 0) };
    }).filter(item => item.score > 0).sort((a, b) => b.score - a.score);
    const allowedAgents = agents.filter(agent => this.access.isAdmin(user) || agent.department_id === user.departmentId);
    if (/什么大模型|哪个大模型|模型是什么|模型版本|底层模型|使用的模型|什么模型|你是谁/i.test(content)) {
      const modelAgent = allowedAgents.filter(agent => execution(agent).provider !== 'deterministic').sort((a, b) => this.agentScore(b, content) - this.agentScore(a, content))[0];
      if (modelAgent) return { agent: modelAgent, knowledgeBaseIds: [], routingMode: 'auto', routingReason: `模型信息查询 · ${modelAgent.name}` };
    }

    let selectedBases = candidates.map(item => item.base);
    let selectedAgent = null;
    if (selectedBases.length) {
      const departments = new Set(selectedBases.map(base => base.departmentId ?? base.department_id));
      const matching = agents.filter(agent => departments.has(agent.department_id) && (this.access.isAdmin(user) || agent.department_id === user.departmentId));
      selectedAgent = matching.sort((a, b) => this.agentScore(b, content) - this.agentScore(a, content))[0] ?? null;
      if (selectedAgent) selectedBases = selectedBases.filter(base => base.departmentId === selectedAgent.department_id);
    }
    if (!selectedAgent) {
      const coordinator = agents.find(agent => agent.id === this.config.defaultAgentId && (this.access.isAdmin(user) || agent.department_id === user.departmentId));
      const taskAgents = allowedAgents.filter(agent => /工具|创建|新增|修改|删除|调用|办理|执行|查询|订单|出货|利润|ERP/.test(content));
      selectedAgent = taskAgents.sort((a, b) => this.agentScore(b, content) - this.agentScore(a, content))[0] ?? coordinator ?? allowedAgents[0] ?? agents.find(agent => agent.id === this.config.defaultAgentId) ?? agents[0];
      if (selectedAgent) selectedBases = selectedBases.filter(base => base.departmentId === selectedAgent.department_id);
    }
    if (!selectedAgent) throw new Error('当前没有权限内可用的执行 Agent，请联系管理员配置。');
    return { agent: selectedAgent, knowledgeBaseIds: selectedBases.map(base => base.id), routingMode: 'auto', routingReason: selectedBases.length ? `自动匹配 ${selectedBases.length} 个权限内知识库 · ${selectedAgent.name}` : `按任务类型自动路由 · ${selectedAgent.name}` };
  }
  agentScore(agent, task) {
    let score = 0; if (/knowledge|知识|检索/.test(`${agent.id} ${agent.name}`) && /制度|知识|文档|请假|报销|审批|检索/.test(task)) score += 4;
    if (agent.role === 'reader' && /制度|知识|文档|请假|报销|审批/.test(task)) score += 3;
    if (agent.role === 'reader' && (/ERP|订单|出货|发货|利润|财务/i.test(task) || (/客户/i.test(task) && /查询|查一下|看下|统计/i.test(task) && !/删除|新增|修改|创建/i.test(task)))) score += 6;
    if (agent.role === 'writer' && /创建|新增|修改|删除|办理/.test(task)) score += 3;
    if (agent.role === 'coordinator') score += 1;
    if (execution(agent).provider !== 'deterministic') score += 1;
    return score;
  }
}
