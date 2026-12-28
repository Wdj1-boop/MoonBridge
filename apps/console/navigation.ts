export const navGroups = [
  { title: "工作空间", items: ["AI 助手", "报表中心", "业务办理", "审批与异常", "知识库", "任务编排", "动态工具"] },
  { title: "接入与集成", items: ["接入向导", "服务与接口", "基础组件"] },
  { title: "模型与能力", items: ["模型服务", "能力契约"] },
  { title: "组织与权限", items: ["组织与授权", "授权诊断"] },
  { title: "运行与审计", items: ["运行监控", "审计中心"] },
];

export const pageNames: string[] = navGroups.flatMap(group => [...group.items]);

const catalogTabs = new Set(["接入向导", "服务与接口", "组织与授权", "基础组件", "能力契约", "模型服务"]);
const operateTabs = new Set(["运行监控"]);
const auditTabs = new Set(["审计中心"]);

export const isCatalogTab = (tab: string) => catalogTabs.has(tab);
export const isOperateTab = (tab: string) => operateTabs.has(tab);
export const isAuditTab = (tab: string) => auditTabs.has(tab);
export const allowedTabs = (catalog: boolean, operate: boolean, audit: boolean, orgManage = false) =>
  pageNames.filter(tab =>
    tab === "组织与授权"
      ? catalog || orgManage
      : isCatalogTab(tab)
        ? catalog
      : isOperateTab(tab)
        ? operate
        : isAuditTab(tab)
          ? audit
          : true,
  );
