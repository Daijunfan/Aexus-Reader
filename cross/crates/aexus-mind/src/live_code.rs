//! Live-code editing keeps parsing, identity reconciliation, and output formatting separate.

mod parsing;
mod reconciliation;
mod serialization;
mod syntax;

use self::parsing::{markdown_sheet_inputs, parse_markdown, parse_mermaid};
use crate::model::Sheet;
use serde::{Deserialize, Serialize};

pub use self::parsing::parse_markdown_workbook;
pub(crate) use self::parsing::{parse_markdown_roots, parse_mermaid_roots};
pub use self::serialization::serialize_live_code;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LiveCodeFormat {
    Markdown,
    Mermaid,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveCodeResult {
    pub sheet: Sheet,
    pub format: LiveCodeFormat,
    pub warnings: Vec<String>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LiveCodeTemplate {
    pub id: &'static str,
    pub name: &'static str,
    pub format: LiveCodeFormat,
    pub code: &'static str,
}

pub const LIVE_CODE_TEMPLATES: &[LiveCodeTemplate] = &[
    LiveCodeTemplate {
        id: "active-reading",
        name: "主动精读与认知重构",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: tree\n---\n\n# 主动精读与认知重构\n\n## 认知科学与主动精读体系\n- 一、流畅性错觉与主动学习实证 (哈佛实验, 重点)\n  > 2019 年哈佛大学物理学实验表明：主动学习组的客观测试成绩比传统讲座组高出近一个标准差。\n- 二、合意困难与 FSRS 稳定性演化 (FSRS, 公式)\n  > $R(t, S) = (1 + \\frac{19}{81} \\cdot t / S)^{-0.5}$\n  - 四档评分动态校准下次复习\n    > 重来 (1) · 困难 (2) · 良好 (3) · 简单 (4)\n- 三、卡片树状重构与跨源综合 (结构化, 脑图框)\n",
    },
    LiveCodeTemplate {
        id: "mermaid-architecture",
        name: "Mermaid 系统架构脑图",
        format: LiveCodeFormat::Mermaid,
        code: "%% skeleton: mindmap\n%% theme: aurora\nmindmap\n  root((Aexus-Reader-cross))\n    Rust 核心引擎\n      SQLite WAL + FTS5\n      PDFium 离屏瓦片\n      FSRS v5 调度器\n    多骨架脑图\n      23 种结构骨架\n      Canvas 2D 高帧率渲染\n      Live Code 双向同步\n    跨平台体验\n      macOS Apple Silicon\n      Windows x64 原生\n",
    },
    LiveCodeTemplate {
        id: "fishbone-rca",
        name: "鱼骨图根因分析",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: fishboneRight\ntheme: classic\n---\n\n# 知识留存率偏低原因\n\n## 输入方式\n- 被动通读未切分卡片\n- 缺少跨文档对照\n\n## 复习策略\n- 临时抱佛脚集中复习\n- 未使用间隔重复曲线\n",
    },
    LiveCodeTemplate {
        id: "org-roadmap",
        name: "组织架构与里程碑",
        format: LiveCodeFormat::Markdown,
        code: "---\nskeleton: organization\ntheme: business\n---\n\n# 2026 研究计划\n\n## 文献精读\n- 核心论文拆解\n- 关键公式推导\n\n## 实验复现\n- 基准数据集整理\n- 消融实验记录\n\n## 论文撰写\n- 初稿大纲\n- 图表与审稿回复\n",
    },
];

/// Parses Markdown or Mermaid live code into an updated `Sheet`, reconciling existing topic IDs
/// and styles from `base` so canvas metadata, excerpt links, boundaries, and relationships survive live edits.
pub fn parse_live_code(
    code: &str,
    format: LiveCodeFormat,
    base: Option<&Sheet>,
) -> LiveCodeResult {
    let mut result = match format {
        LiveCodeFormat::Markdown => {
            let sections = markdown_sheet_inputs(code);
            if sections.len() > 1 {
                let sheet = base.cloned().unwrap_or_else(|| parse_markdown(&sections[0], None).sheet);
                return LiveCodeResult { sheet, format, warnings: vec![format!(
                    "检测到 {} 张画布。当前编辑器每次编辑一张画布，请使用 Markdown 工作簿导入以保留全部画布。", sections.len())] };
            }
            parse_markdown(sections.first().map_or(code, String::as_str), base)
        },
        LiveCodeFormat::Mermaid => parse_mermaid(code, base),
    };
    if let Some(previous) = base {
        reconciliation::reconcile_sheet(&mut result.sheet, previous, format);
    }
    result
}

#[cfg(test)]
mod tests;
