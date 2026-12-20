const latest = rows => rows.reduce((value, row) => {
  const timestamp = Date.parse(row.updated_at ?? row.created_at ?? 0);
  return Number.isFinite(timestamp) && timestamp > value ? timestamp : value;
}, 0);

export class SetupProgressService {
  constructor(store, middleware, databaseStatus) { this.store = store; this.middleware = middleware; this.databaseStatus = databaseStatus; }
  async get(user) {
    const [baseRows, interfaces, runs] = await Promise.all([
      this.store.baseData(), this.store.interfaces(), this.store.all('SELECT * FROM integration_runs WHERE user_id=? ORDER BY created_at DESC LIMIT 10', [user.id]),
    ]);
    const categories = ['business_type', 'risk_level', 'interface_action', 'http_method'];
    const baseReady = categories.every(category => baseRows.some(item => item.category === category && item.active));
    const integrationInterfaces = interfaces.filter(item => item.enabled && item.integration_enabled);
    const interfacesReady = integrationInterfaces.length > 0;
    const baseUpdated = latest(baseRows); const interfacesUpdated = latest(integrationInterfaces);
    const interfacesStale = interfacesReady && baseUpdated > interfacesUpdated;
    const serviceIds = [...new Set(integrationInterfaces.filter(item => item.connector_json?.includes('"http"')).map(item => item.service_id).filter(Boolean))];
    const credentials = [];
    for (const serviceId of serviceIds) {
      const row = await this.store.get('SELECT * FROM integration_credentials WHERE user_id=? AND service_id=? AND status=\'active\'', [user.id, serviceId]);
      const testedAt = Date.parse(row?.last_tested_at ?? 0) || 0;
      credentials.push({ serviceId, configured: Boolean(row), valid: Boolean(row?.last_test_status === 'ready'), testedAt, stale: Boolean(row && (!testedAt || testedAt < interfacesUpdated)) });
    }
    const credentialsReady = credentials.every(item => item.configured && item.valid && !item.stale);
    const validationTime = credentials.reduce((value, item) => Math.max(value, item.testedAt), 0);
    const lastRun = runs[0] ?? null; const lastRunTime = Date.parse(lastRun?.completed_at ?? lastRun?.created_at ?? 0) || 0;
    const verificationStale = Boolean(lastRun && lastRunTime < Math.max(validationTime, interfacesUpdated));
    const integrationReady = interfacesReady && !interfacesStale && credentialsReady;
    const verificationReady = integrationReady && lastRun?.status === 'completed' && !verificationStale;
    const states = [
      { id: 'environment', title: '运行环境', route: 'middleware', complete: this.databaseStatus.status === 'ready', stale: false, description: '数据库与本地运行组件可用', actionLabel: '检查运行环境', reason: '数据库或运行组件尚未就绪' },
      { id: 'baseData', title: '基础信息', route: 'baseData', complete: baseReady, stale: false, description: '业务类型、风险等级、接口动作和 HTTP 方法已配置', actionLabel: '检查基础信息', reason: '请先补齐接口登记所需的基础字典' },
      { id: 'interfaces', title: '接口与能力', route: 'interfaces', complete: interfacesReady && !interfacesStale, stale: interfacesStale, description: `${integrationInterfaces.length} 个接口已启用集成编排`, actionLabel: '管理接口能力', reason: interfacesStale ? '基础信息已变化，请复核接口合同' : '至少启用一个集成接口' },
      { id: 'credentials', title: '服务认证', route: 'serviceAuth', complete: credentialsReady, stale: credentials.some(item => item.configured && item.stale), description: `${credentials.filter(item => item.valid && !item.stale).length} / ${serviceIds.length} 个服务认证有效`, actionLabel: '配置并测试认证', reason: !interfacesReady || interfacesStale ? '请先完成接口与能力配置' : credentials.some(item => item.stale) ? '接口已变化，请重新测试服务认证' : '请配置服务凭证并通过连接测试' },
      { id: 'verification', title: '集成验证', route: 'integration', complete: verificationReady, stale: verificationStale, description: lastRun ? `最近任务：${lastRun.status}` : '尚未执行验证任务', actionLabel: verificationReady ? '重新验证' : '执行验证任务', reason: '完成有效服务认证后即可执行集成验证', lastRun: lastRun ? { id: lastRun.id, status: lastRun.status, completedAt: lastRun.completed_at } : null },
    ];
    let previousComplete = true;
    for (const step of states) {
      step.status = step.complete ? 'complete' : step.stale ? 'stale' : previousComplete ? 'current' : 'locked';
      step.locked = !step.complete && !previousComplete;
      if (step.locked) step.reason = `请先完成“${states[states.indexOf(step) - 1]?.title}”`;
      previousComplete = previousComplete && step.complete;
    }
    const completed = states.filter(step => step.complete).length;
    const current = states.find(step => !step.complete) ?? states.at(-1);
    return { steps: states, completed, total: states.length, percent: Math.round(completed / states.length * 100), currentStep: current.id,
      readiness: { integration: integrationReady, verification: verificationReady, interfaces: interfacesReady && !interfacesStale, credentials: credentialsReady },
      services: { required: serviceIds.length, configured: credentials.filter(item => item.configured).length, valid: credentials.filter(item => item.valid && !item.stale).length } };
  }
}
