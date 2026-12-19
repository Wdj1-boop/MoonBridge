import { safeJson } from '../common/utils.mjs';

export class DeterministicAgentModel {
  constructor(config) { this.config = config; this.provider = 'deterministic'; this.model = 'deterministic-dag'; }
  async init() {}
  async health() { return { provider: this.provider, model: this.model, externalLLM: false, capabilities: ['permission-constrained tool planning', 'deterministic summary'] }; }
  async close() {}
}
export class OpenAICompatibleAgentModel {
  constructor(config) { this.config = config; this.provider = 'openai-compatible'; this.model = config.model; }
  endpoint(pathname) { const base = this.config.baseUrl.replace(/\/$/, ''); const root = base.endsWith('/v1') ? base : `${base}/v1`; const version = this.config.settings?.apiVersion ? `?api-version=${encodeURIComponent(this.config.settings.apiVersion)}` : ''; return `${root}${pathname}${version}`; }
  async request(pathname, options = {}) {
    const response = await fetch(this.endpoint(pathname), { ...options, headers: { 'content-type': 'application/json', authorization: `Bearer ${this.config.apiKey}`, ...(this.config.settings?.headers ?? {}), ...(options.headers ?? {}) }, signal: AbortSignal.timeout(this.config.timeoutMillis) });
    if (!response.ok) throw new Error(`Agent model HTTP ${response.status}: ${(await response.text()).slice(0, 200)}`);
    return response.json();
  }
  async listModels(applyAllowed = true) {
    const payload = await this.request('/models');
    const available = (payload.data ?? []).map(item => item.id).filter(Boolean);
    const allowed = String(this.config.allowedModels ?? '').split(',').map(value => value.trim()).filter(Boolean);
    return applyAllowed && allowed.length ? available.filter(model => allowed.includes(model)) : available;
  }
  configuredModels() { return String(this.config.allowedModels ?? this.config.model).split(',').map(value => value.trim()).filter(Boolean); }
  async init() { this.models = this.config.modelDiscovery === false ? this.configuredModels() : await this.listModels(); }
  async chat(messages, temperature = 0, model = this.model) {
    const payload = await this.request('/chat/completions', { method: 'POST', body: safeJson({ model, messages, temperature, max_tokens: 700 }) });
    const content = payload.choices?.[0]?.message?.content;
    if (typeof content !== 'string' || !content.trim()) throw new Error('Agent 模型返回了空内容或兼容格式不正确');
    return content.trim();
  }
  async health() { const models = this.config.modelDiscovery === false ? this.configuredModels() : await this.listModels(); return { provider: this.provider, model: this.model, modelsEndpoint: this.config.modelDiscovery !== false, availableModels: models, remoteContentAllowed: this.config.allowRemoteContent === true, modelListed: models.includes(this.model) }; }
  async close() {}
}
