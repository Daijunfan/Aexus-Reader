import type { MindMapTemplateInfo } from "../../types/aexus";

const zhTemplateTitles: Record<string, string> = {
  "mixed-launch-plan": "多结构发布计划",
  "zh-project-planning": "项目规划与交付",
  "project-plan": "项目计划",
  "sprint-planning": "迭代冲刺规划",
  "meeting-agenda": "会议议程",
  "event-planning": "活动策划",
  "release-checklist": "发布检查清单",
  "brainstorm": "头脑风暴",
  "scamper": "SCAMPER 创新法",
  "six-thinking-hats": "六顶思考帽",
  "concept-map": "概念图",
  "decision-map": "决策分析图",
  "product-discovery": "产品探索",
  "user-journey": "用户旅程图",
  "feature-prioritization": "功能优先级排序",
  "product-roadmap": "产品路线图",
  "product-requirements": "产品需求文档",
  "swot": "SWOT 分析",
  "business-model": "商业模式画布",
  "okr": "OKR 目标与关键结果",
  "competitive-analysis": "竞品分析",
  "risk-register": "风险登记册",
  "study-plan": "学习计划",
  "cornell-notes": "康奈尔笔记",
  "lesson-plan": "课程教案",
  "research-paper": "学术论文大纲",
  "book-notes": "读书笔记",
  "weekly-planner": "每周计划",
  "personal-goals": "个人目标",
  "travel-plan": "旅行规划",
  "habit-review": "习惯复盘",
  "home-project": "居家项目",
  "root-cause": "根因分析",
  "five-whys": "五问法（5 Whys）",
  "incident-retrospective": "故障复盘",
  "process-map": "流程图谱",
  "quality-checklist": "质量检查清单",
  "organization-chart": "组织架构图",
  "stakeholder-map": "利益相关者图谱",
  "team-charter": "团队章程",
  "raci": "RACI 职责矩阵",
  "retrospective": "团队复盘",
};

export function localizedTemplateTitle(
  item: Pick<MindMapTemplateInfo, "id" | "name" | "skeleton">,
  isZh: boolean,
  structureTitle: (skeletonKey: string) => string,
): string {
  if (!isZh) return item.name;
  if (Object.hasOwn(zhTemplateTitles, item.id)) return zhTemplateTitles[item.id];
  if (item.id.startsWith("structure-")) return structureTitle(item.skeleton);
  return item.name;
}
