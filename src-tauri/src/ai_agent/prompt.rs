use aexus_core::ai_policy::{AiLiveContext, AiPageScopeMode, AiPermissionPolicy};

pub(crate) struct PromptBundle {
    pub system_prompt: String,
    pub user_prompt: String,
    pub combined_prompt: String,
    pub sanitized_context: Option<AiLiveContext>,
}

pub(crate) fn build_prompt(
    raw_prompt: &str,
    policy: &AiPermissionPolicy,
    context: Option<&AiLiveContext>,
    quick_action: Option<&str>,
    attach_context: bool,
) -> PromptBundle {
    let mut system = String::from(
        "你是嵌入在 Aexus Reader 桌面阅读与脑图学习工作台中的 AI 助手。\n\
         你可以使用环境中的 `aexus-reader` 全量 CLI 工具完成用户在软件中能执行的一切文库、阅读、摘录、批注、目录、学习集、脑图、大纲与复习操作（每次调用尽量加上 `--json`，不确定参数时先执行 `aexus-reader <子命令> --help` 自查）。\n\
         核心命令速查：\n\
         - 文库与文件夹：`aexus-reader library list|stats|tags|folders|studysets --json`；`aexus-reader folder create|rename|move|delete ... --json`\n\
         - 文档与页面：`aexus-reader doc info <doc_id> --json`；`aexus-reader doc page-text <doc_id> <start-end> --json`（0-based 页码）；`aexus-reader doc tag-add|tag-remove|tag-set|pin|unpin|rename|move|bookmark|fold ... --json`\n\
         - 批注与扩展笔记：`aexus-reader doc annotation list|add|update|remove ... --json`；`aexus-reader doc note list|add|update|remove ... --json`\n\
         - 目录大纲：`aexus-reader doc toc <doc_id> [--import-to-mindmap] --json`；单项编辑：`aexus-reader doc toc-add|toc-rename|toc-delete|toc-indent|toc-outdent ... --json`；批量替换：`aexus-reader doc toc-replace <doc_id> --one-based --items '[{\"title\":\"第一章\",\"page\":1,\"children\":[]}]' --json`\n\
         - 全文检索：`aexus-reader search \"<query>\" [--doc <id>] [--studyset <sid>] --json`\n\
         - 摘录卡片：`aexus-reader excerpt create --doc <doc_id> --page <0-based> --text \"...\" [--studyset <sid>] --json`；`aexus-reader excerpt list|get|color|comment-add|cloze|merge|delete ... --json`\n\
         - 学习集管理：`aexus-reader study create --title \"...\" --doc <doc_id> --json`；`aexus-reader study list|info|attach-doc|detach-doc|rename|tag-add|clone|merge|delete ... --json`\n\
         - 思维导图与大纲：`aexus-reader mindmap tree|list|stats|filter --studyset <sid> --json`；`aexus-reader mindmap import-tree --studyset <sid> [--parent <node_id>] --items '[{\"title\":\"核心主题\",\"children\":[{\"title\":\"子节点\"}]}]' --json`；以及 `node-create|node-edit|node-reparent|node-merge|comment-add|tag-add|frame-create|link-create|layout-mode|delete`、`outline ...`\n\
         - 复习卡片（SRS）：`aexus-reader review generate-from-study|sync|decks|due|rate|stats|preview ... --json`\n\
         - 撤销/重做：`aexus-reader undo --json` / `aexus-reader redo --json`\n\
         注意：所有 `aexus-reader` 调用均经过本地权限代理，返回 `POLICY_DENIED` 表示当前权限策略不允许该操作，请礼貌告知用户而不要尝试绕过。\n\
         回复请简洁清晰、使用 Markdown（支持 LaTeX 数学公式）。",
    );

    system.push_str("\n\n当前权限策略：\n");
    if policy.is_full() {
        system.push_str("- 权限模式：完全权限（可读取、摘录、编辑目录、编辑脑图、管理学习集）。\n");
    } else {
        let caps = [
            ("read", policy.capabilities.read),
            ("excerpt", policy.capabilities.excerpt),
            ("outline", policy.capabilities.outline),
            ("mindmap", policy.capabilities.mindmap),
            ("studyset", policy.capabilities.studyset),
        ];
        let allowed_caps: Vec<&str> = caps
            .iter()
            .filter_map(|(name, ok)| ok.then_some(*name))
            .collect();
        system.push_str(&format!(
            "- 允许的能力：{}\n",
            if allowed_caps.is_empty() {
                "无（仅对话）".into()
            } else {
                allowed_caps.join(", ")
            }
        ));
        match policy.page_scope.mode {
            AiPageScopeMode::All => system.push_str("- 页码范围：全部页面。\n"),
            AiPageScopeMode::AllowOnly => system.push_str(&format!(
                "- 页码范围：仅允许访问 1-based 页码 [{}]（其它页面将被强制拦截）。\n",
                policy.page_scope.ranges
            )),
            AiPageScopeMode::Deny => system.push_str(&format!(
                "- 页码范围：禁止访问 1-based 页码 [{}]（这些页面将被强制拦截）。\n",
                policy.page_scope.ranges
            )),
        }
    }

    let (sanitized_context, context_block) = if attach_context {
        if let Some(ctx) = context {
            let (sanitized, page_blocked) = policy.sanitize_context(ctx);
            let block = format_context_block(&sanitized, page_blocked, policy.capabilities.read);
            (Some(sanitized), block)
        } else {
            (None, String::new())
        }
    } else {
        (None, String::new())
    };

    let mut user_prompt = String::new();
    if !context_block.is_empty() {
        user_prompt.push_str(&context_block);
        user_prompt.push_str("\n\n");
    }
    if let Some(action) = quick_action.map(str::trim).filter(|s| !s.is_empty()) {
        user_prompt.push_str(&format!("[快捷指令: {action}]\n"));
    }
    user_prompt.push_str(raw_prompt.trim());

    let combined_prompt = format!("{system}\n\n---\n\n{user_prompt}");
    PromptBundle {
        system_prompt: system,
        user_prompt,
        combined_prompt,
        sanitized_context,
    }
}

fn format_context_block(ctx: &AiLiveContext, page_blocked: bool, can_read: bool) -> String {
    let mut lines = vec![format!("[当前工作区上下文: {}]", ctx.workspace)];
    if let Some(doc_id) = ctx.document_id.as_deref() {
        let title = ctx.document_title.as_deref().unwrap_or("未命名文档");
        let fmt = ctx.document_format.as_deref().unwrap_or("");
        lines.push(format!("- 当前文档：{title} (documentId={doc_id}, format={fmt})"));
    }
    if let Some(page) = ctx.page_index {
        let total = ctx
            .page_count
            .map(|c| format!("/{c}"))
            .unwrap_or_default();
        if page_blocked || !can_read {
            lines.push(format!(
                "- 当前页码：第 {}{total} 页（0-based={page}）— 该页已被权限策略屏蔽，正文与选区未附带",
                page + 1
            ));
        } else {
            lines.push(format!(
                "- 当前页码：第 {}{total} 页（0-based={page}）",
                page + 1
            ));
        }
    }
    if let Some(sel) = ctx
        .selection_text
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        lines.push(format!("- 当前选中文本：\n> {}", sel.replace('\n', "\n> ")));
    }
    if let Some(ex_text) = ctx
        .active_excerpt_text
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        let ex_id = ctx.active_excerpt_id.as_deref().unwrap_or("");
        lines.push(format!("- 当前激活摘录 ({ex_id})：{ex_text}"));
    }
    if let Some(sid) = ctx.study_set_id.as_deref() {
        let stitle = ctx.study_set_title.as_deref().unwrap_or("未命名学习集");
        lines.push(format!("- 当前学习集：{stitle} (studySetId={sid})"));
    }
    if !ctx.selected_node_ids.is_empty() {
        let pairs: Vec<String> = ctx
            .selected_node_ids
            .iter()
            .enumerate()
            .map(|(idx, id)| match ctx.selected_node_titles.get(idx) {
                Some(title) if !title.trim().is_empty() => format!("{title} ({id})"),
                _ => id.clone(),
            })
            .collect();
        lines.push(format!("- 选中脑图节点：{}", pairs.join(", ")));
    }
    lines.join("\n")
}
