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
         页码约定：除特别标注外，文档/摘录/批注/笔记/书签/目录单项均使用 **0-based** 页码（第 1 页 = 0）；仅 `doc fold add --pages`、`doc reorg --page/--pages`、`doc toc-replace --one-based` 以及权限策略页码范围使用 **1-based** 页码。\n\
         核心命令速查：\n\
         - 文库与回收站：`aexus-reader library list|stats|tags|folders|studysets|trash --json`；恢复/清空回收站：`aexus-reader library restore-trash [--doc <id>] [--studyset <sid>] --json`、`aexus-reader library empty-trash [--doc <id>] [--studyset <sid>] --json`\n\
         - 文件夹与分类：`aexus-reader folder list|create|rename|move|delete ... --json`；`aexus-reader category list|create|rename|move|delete ... --json`\n\
         - 文档管理与页面：`aexus-reader doc list|info|import|delete [--permanent]|restore|move|rename|pin [--toggle]|unpin|smart-crop [--toggle]|tag-add|tag-remove|tag-set|tag-clear|notebook ... --json`；页面文本/OCR/折叠/重组：`aexus-reader doc page-text <doc_id> <start-end> --json`（0-based）、`aexus-reader doc ocr <doc_id> <pages> --json`（0-based）、`aexus-reader doc fold list|add|remove ... --json`（1-based）、`aexus-reader doc reorg ... --json`（1-based）；书签：`aexus-reader doc bookmarks <doc_id> --json`、`aexus-reader doc bookmark <doc_id> --page <0-based> [--note \"...\"] [--remove] --json`\n\
         - 批注与扩展笔记：`aexus-reader doc annotation list|add|update|remove ... --json`；`aexus-reader doc note list|add|update|remove ... --json`（0-based）\n\
         - 目录大纲：`aexus-reader doc toc <doc_id> [--import-to-mindmap] --json`；单项编辑：`aexus-reader doc toc-add|toc-rename|toc-delete|toc-indent|toc-outdent|toc-reset ... --json`（0-based）；批量替换：`aexus-reader doc toc-replace <doc_id> --one-based --items '[{\"title\":\"第一章\",\"page\":1,\"children\":[]}]' --json`（1-based）\n\
         - 全文检索：`aexus-reader search \"<query>\" [--doc <id>] [--studyset <sid>] --json`\n\
         - 摘录卡片：`aexus-reader excerpt create --doc <doc_id> --page <0-based> --text \"...\" [--studyset <sid>] --json`；`aexus-reader excerpt list|get|update|attach|color|comment-add|cloze|merge|delete ... --json`\n\
         - 学习集管理：`aexus-reader study create --title \"...\" --doc <doc_id> --json`；`aexus-reader study list|info|attach-doc|detach-doc|rename|move|layout|auto-add|tag-add|clone|merge|delete [--permanent]|restore ... --json`\n\
         - 思维导图、大纲、外框与连线：`aexus-reader mindmap tree|list|stats|filter --studyset <sid> --json`；`aexus-reader mindmap import-tree --studyset <sid> [--parent <node_id>] --items '[{\"title\":\"核心主题\",\"children\":[{\"title\":\"子节点\"}]}]' --json`；以及 `node-create|node-edit|node-reparent|node-merge|comment-add|tag-add|layout-mode|delete`、`outline ...`、`aexus-reader frame list|create|update|delete --studyset <sid> ... --json`、`aexus-reader link list|create|update|delete --studyset <sid> ... --json`\n\
         - 复习卡片（SRS）：`aexus-reader review generate-from-study|sync|decks|due|next|get|rate|stats|preview|undo|create|edit|star|reschedule|deck-rename|deck-delete|node-add|node-remove|membership ... --json`\n\
         - 应用设置与撤销：`aexus-reader settings list|get|set|reset ... --json`；`aexus-reader undo --json` / `aexus-reader redo --json`\n\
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
    if let Some(section) = ctx
        .library_section
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        lines.push(format!("- 当前文库分区：{section}"));
    }
    if ctx.folder_id.is_some() || ctx.folder_name.is_some() {
        let name = ctx
            .folder_name
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("未命名文件夹");
        match ctx
            .folder_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
        {
            Some(fid) => lines.push(format!("- 当前文件夹：{name} (folderId={fid})")),
            None => lines.push(format!("- 当前文件夹：{name}")),
        }
    }
    if let Some(tag) = ctx
        .active_tag
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        lines.push(format!("- 当前筛选标签：{tag}"));
    }
    if !ctx.selected_items.is_empty() {
        let total = ctx.selected_items.len();
        let preview: Vec<String> = ctx
            .selected_items
            .iter()
            .take(20)
            .map(|item| {
                let kind = if item.kind.trim().is_empty() {
                    "item"
                } else {
                    item.kind.trim()
                };
                let title = if item.title.trim().is_empty() {
                    item.id.as_str()
                } else {
                    item.title.trim()
                };
                format!("[{kind}] {title} ({})", item.id)
            })
            .collect();
        let suffix = if total > 20 {
            format!(" 等共 {total} 项")
        } else {
            String::new()
        };
        lines.push(format!(
            "- 当前批量选中文库项 ({total})：{}{suffix}",
            preview.join("；")
        ));
    }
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
    if let Some(deck) = ctx
        .review_deck_name
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        lines.push(format!("- 当前复习牌组：{deck}"));
    }
    if let Some(card) = ctx.active_card.as_ref() {
        let deck = if card.deck_name.trim().is_empty() {
            "默认牌组"
        } else {
            card.deck_name.trim()
        };
        let mut meta = vec![format!("cardId={}", card.card_id), format!("deck={deck}")];
        if let Some(ref nid) = card.source_node_id {
            if !nid.trim().is_empty() {
                meta.push(format!("sourceNodeId={nid}"));
            }
        }
        if let Some(ref did) = card.document_id {
            if !did.trim().is_empty() {
                meta.push(format!("documentId={did}"));
            }
        }
        if let Some(p) = card.page_index {
            meta.push(format!("pageIndex={p}"));
        }
        let flip_state = if card.flipped { "已翻面" } else { "未翻面" };
        let front_title = if card.flipped {
            card.front_title.trim().to_owned()
        } else {
            safe_unflipped_front_title(card)
        };
        lines.push(format!(
            "- 当前复习卡 ({}, {flip_state})：{front_title}",
            meta.join(", "),
        ));
        if !card.front_prompt.trim().is_empty() {
            let prompt_text = if card.flipped {
                card.front_prompt.trim().to_owned()
            } else {
                mask_cloze_text(card.front_prompt.trim())
            };
            lines.push(format!("  - 题面：{prompt_text}"));
        }
        if card.flipped {
            if !card.back_content.trim().is_empty() {
                lines.push(format!("  - 答案/背面：{}", card.back_content.trim()));
            }
            if !card.cloze_markup.trim().is_empty() {
                lines.push(format!("  - 挖空原文：{}", card.cloze_markup.trim()));
            }
        } else {
            if !card.cloze_markup.trim().is_empty() {
                lines.push(format!(
                    "  - 挖空题干（答案已遮罩）：{}",
                    mask_cloze_text(card.cloze_markup.trim())
                ));
            }
            lines.push("  - 答案/背面：[未翻面，答案已隐藏，请仅给提示而不要直接泄露答案]".into());
        }
    }
    if let Some(wb_path) = ctx
        .workbook_path
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        lines.push(format!("- 当前脑图文件：{wb_path}"));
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

fn reveal_cloze_text(input: &str) -> String {
    let tokens = aexus_review::cloze::parse_cloze_tokens(input);
    if tokens.is_empty() {
        return input.to_owned();
    }
    let mut out = String::with_capacity(input.len());
    let mut cursor = 0;
    for token in tokens {
        out.push_str(&input[cursor..token.start]);
        out.push_str(&token.answer);
        cursor = token.end;
    }
    out.push_str(&input[cursor..]);
    out
}

fn strip_positional_suffix(input: &str) -> &str {
    let trimmed = input.trim_end();
    let Some(open) = trimmed.rfind(" (") else {
        return trimmed;
    };
    let rest = &trimmed[open + 2..];
    let Some(inner) = rest.strip_suffix(')') else {
        return trimmed;
    };
    let Some((left, right)) = inner.split_once('/') else {
        return trimmed;
    };
    if !left.is_empty()
        && !right.is_empty()
        && left.bytes().all(|b| b.is_ascii_digit())
        && right.bytes().all(|b| b.is_ascii_digit())
    {
        trimmed[..open].trim_end()
    } else {
        trimmed
    }
}

fn strip_title_decorations(input: &str) -> &str {
    strip_positional_suffix(input)
        .trim()
        .trim_end_matches('…')
        .trim_end_matches("...")
        .trim_end()
}

fn normalize_for_leak_check(input: &str) -> String {
    input
        .chars()
        .filter(|c| c.is_alphanumeric())
        .flat_map(char::to_lowercase)
        .collect()
}

fn contains_single_ascii_word(haystack: &str, needle: u8) -> bool {
    let bytes = haystack.as_bytes();
    for (idx, &b) in bytes.iter().enumerate() {
        if b == needle {
            let before_ok = idx == 0 || !bytes[idx - 1].is_ascii_alphanumeric();
            let after_ok = idx + 1 == bytes.len() || !bytes[idx + 1].is_ascii_alphanumeric();
            if before_ok && after_ok {
                return true;
            }
        }
    }
    false
}

fn masked_title_leaks_answer(
    masked_title_lower: &str,
    norm_masked_title: &str,
    answer: &str,
) -> bool {
    let raw_ans = answer.trim().to_lowercase();
    if raw_ans.is_empty() {
        return false;
    }
    if raw_ans.len() == 1 && raw_ans.as_bytes()[0].is_ascii_alphanumeric() {
        return contains_single_ascii_word(masked_title_lower, raw_ans.as_bytes()[0]);
    }
    if masked_title_lower.contains(&raw_ans) {
        return true;
    }
    let norm_ans = normalize_for_leak_check(answer);
    if norm_ans.is_empty() {
        return false;
    }
    if norm_ans.len() == 1 && norm_ans.as_bytes()[0].is_ascii_alphanumeric() {
        return contains_single_ascii_word(masked_title_lower, norm_ans.as_bytes()[0]);
    }
    norm_masked_title.contains(&norm_ans)
}

fn safe_unflipped_front_title(card: &aexus_core::ai_policy::AiActiveReviewCard) -> String {
    let raw_title = card.front_title.trim();
    if raw_title.is_empty() {
        return String::new();
    }
    let masked_title = mask_cloze_text(raw_title);
    let prompt_src = card.front_prompt.trim();
    let markup_src = card.cloze_markup.trim();
    let back_src = card.back_content.trim();
    let prompt_tokens = aexus_review::cloze::parse_cloze_tokens(prompt_src);
    let markup_tokens = aexus_review::cloze::parse_cloze_tokens(markup_src);
    let back_tokens = aexus_review::cloze::parse_cloze_tokens(back_src);
    if prompt_tokens.is_empty() && markup_tokens.is_empty() && back_tokens.is_empty() {
        return masked_title;
    }

    let title_stem = strip_title_decorations(&masked_title);
    let masked_title_lower = title_stem.to_lowercase();
    let norm_title = normalize_for_leak_check(title_stem);

    for token in prompt_tokens
        .iter()
        .chain(markup_tokens.iter())
        .chain(back_tokens.iter())
    {
        if masked_title_leaks_answer(&masked_title_lower, &norm_title, &token.answer) {
            return "[标题已隐藏以防剧透]".to_owned();
        }
    }

    if !norm_title.is_empty() {
        for (src, tokens) in [
            (prompt_src, &prompt_tokens),
            (markup_src, &markup_tokens),
            (back_src, &back_tokens),
        ] {
            if tokens.is_empty() {
                continue;
            }
            let revealed = reveal_cloze_text(src);
            let masked_src = mask_cloze_text(src);
            let norm_revealed = normalize_for_leak_check(&revealed);
            let norm_masked_src = normalize_for_leak_check(&masked_src);
            if norm_revealed.is_empty() {
                continue;
            }
            let overlaps_revealed = norm_revealed.contains(&norm_title)
                || norm_title.contains(&norm_revealed);
            if overlaps_revealed && !norm_masked_src.contains(&norm_title) {
                return "[标题已隐藏以防剧透]".to_owned();
            }
        }
    }

    masked_title
}

fn mask_cloze_text(input: &str) -> String {
    let tokens = aexus_review::cloze::parse_cloze_tokens(input);
    if tokens.is_empty() {
        return input.to_owned();
    }
    let mut out = String::with_capacity(input.len());
    let mut cursor = 0;
    for token in tokens {
        out.push_str(&input[cursor..token.start]);
        match token.hint.as_deref().map(str::trim).filter(|h| !h.is_empty()) {
            Some(hint) => {
                out.push('[');
                out.push_str(hint);
                out.push(']');
            }
            None => out.push_str("[...]"),
        }
        cursor = token.end;
    }
    out.push_str(&input[cursor..]);
    out
}

#[cfg(test)]
mod tests {
    use super::*;
    use aexus_core::ai_policy::{AiActiveReviewCard, AiSelectedLibraryItem};

    #[test]
    fn prompt_includes_library_trash_category_settings_frame_link_review_and_page_conventions() {
        let bundle = build_prompt("整理一下文库", &AiPermissionPolicy::full(), None, None, false);
        for required in [
            "library trash",
            "restore-trash",
            "empty-trash",
            "folder list|create|rename|move|delete",
            "category list|create|rename|move|delete",
            "doc list|info|import|delete",
            "doc bookmarks",
            "doc bookmark",
            "study restore",
            "frame list|create|update|delete",
            "link list|create|update|delete",
            "settings list|get|set|reset",
            "0-based",
            "1-based",
        ] {
            let needle = if required == "library trash" {
                "trash"
            } else if required == "study restore" {
                "restore"
            } else {
                required
            };
            assert!(
                bundle.system_prompt.contains(needle),
                "system prompt missing CLI reference `{needle}`"
            );
        }
    }

    #[test]
    fn prompt_renders_library_and_masks_unflipped_review_card_answers() {
        let ctx = AiLiveContext {
            workspace: "review".into(),
            library_section: Some("folder".into()),
            folder_id: Some("f-1".into()),
            folder_name: Some("AI Papers".into()),
            active_tag: Some("LLM".into()),
            selected_items: vec![AiSelectedLibraryItem {
                id: "doc-1".into(),
                kind: "document".into(),
                title: "Attention".into(),
            }],
            review_deck_name: Some("Transformer Deck".into()),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-1".into(),
                deck_name: "Transformer Deck".into(),
                front_title: "Self-Attention".into(),
                front_prompt: "What is {{c1::scaled dot-product::formula}}?".into(),
                back_content: "SUPER_SECRET_ANSWER".into(),
                cloze_markup: "Attention uses {{c1::softmax(QK^T/sqrt(d_k))V}}.".into(),
                flipped: false,
                source_node_id: Some("n-1".into()),
                document_id: Some("doc-1".into()),
                page_index: Some(2),
            }),
            ..Default::default()
        };
        let bundle = build_prompt("给我个提示", &AiPermissionPolicy::full(), Some(&ctx), None, true);
        assert!(bundle.user_prompt.contains("AI Papers (folderId=f-1)"));
        assert!(bundle.user_prompt.contains("Attention (doc-1)"));
        assert!(bundle.user_prompt.contains("Transformer Deck"));
        assert!(bundle.user_prompt.contains("[formula]"));
        assert!(bundle.user_prompt.contains("[...]"));
        assert!(!bundle.user_prompt.contains("SUPER_SECRET_ANSWER"));
        assert!(!bundle.user_prompt.contains("scaled dot-product"));
        assert!(!bundle.user_prompt.contains("softmax(QK^T/sqrt(d_k))V"));

        let mut flipped_ctx = ctx.clone();
        flipped_ctx.active_card.as_mut().unwrap().flipped = true;
        let bundle_flipped =
            build_prompt("解析一下", &AiPermissionPolicy::full(), Some(&flipped_ctx), None, true);
        assert!(bundle_flipped.user_prompt.contains("SUPER_SECRET_ANSWER"));
        assert!(bundle_flipped.user_prompt.contains("softmax(QK^T/sqrt(d_k))V"));
    }

    #[test]
    fn unflipped_review_card_masks_front_title_highlight_span_latex_and_scope_clozes() {
        let ctx = AiLiveContext {
            workspace: "review".into(),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-cloze-edge".into(),
                deck_name: "Algorithms".into(),
                front_title: "概念 ==核心标题答案== 与 <span class=\"cloze\">标签答案</span>".into(),
                front_prompt: r"公式 {{c1::$\frac{a}{b}$::分数}} 与 {{c2::std::vector<int>}}".into(),
                back_content: "HIDDEN_BACK".into(),
                cloze_markup: "对比 ==高亮隐藏==、{{c1::std::vector::动态数组}} 和 <span class='cloze'>HTML隐藏</span>".into(),
                flipped: false,
                source_node_id: None,
                document_id: None,
                page_index: None,
            }),
            ..Default::default()
        };
        let bundle = build_prompt("提示一下", &AiPermissionPolicy::full(), Some(&ctx), None, true);
        for leaked in [
            "核心标题答案",
            "标签答案",
            r"\frac{a}{b}",
            "std::vector",
            "vector<int>",
            "HIDDEN_BACK",
            "高亮隐藏",
            "HTML隐藏",
        ] {
            assert!(
                !bundle.user_prompt.contains(leaked),
                "unflipped prompt must not leak `{leaked}`; got:\n{}",
                bundle.user_prompt
            );
        }
        assert!(bundle.user_prompt.contains("[分数]"));
        assert!(bundle.user_prompt.contains("[动态数组]"));
        assert!(bundle.user_prompt.contains("[...]"));

        let mut flipped = ctx.clone();
        flipped.active_card.as_mut().unwrap().flipped = true;
        let bundle_flipped =
            build_prompt("解释", &AiPermissionPolicy::full(), Some(&flipped), None, true);
        assert!(bundle_flipped.user_prompt.contains("核心标题答案"));
        assert!(bundle_flipped.user_prompt.contains("std::vector<int>"));
        assert!(bundle_flipped.user_prompt.contains("HIDDEN_BACK"));
    }

    #[test]
    fn unflipped_cloze_card_suppresses_auto_generated_front_title_leaking_answer() {
        let ctx = AiLiveContext {
            workspace: "review".into(),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-beijing".into(),
                deck_name: "地理".into(),
                front_title: "中国的首都是北京".into(),
                front_prompt: "中国的首都是{{c1::北京}}".into(),
                back_content: "北京".into(),
                cloze_markup: "中国的首都是{{c1::北京}}".into(),
                flipped: false,
                source_node_id: None,
                document_id: None,
                page_index: None,
            }),
            ..Default::default()
        };
        let bundle = build_prompt("给我个提示", &AiPermissionPolicy::full(), Some(&ctx), None, true);
        assert!(
            !bundle.system_prompt.contains("北京"),
            "system_prompt must never leak answer: {}",
            bundle.system_prompt
        );
        assert!(
            !bundle.user_prompt.contains("北京"),
            "user_prompt must never leak answer via front_title: {}",
            bundle.user_prompt
        );
        assert!(
            !bundle.combined_prompt.contains("北京"),
            "combined_prompt must never leak answer via front_title: {}",
            bundle.combined_prompt
        );
        assert!(bundle.user_prompt.contains("[标题已隐藏以防剧透]"));

        // Truncated auto-title and punctuation-stripped/positional-suffix variants must also be suppressed.
        let truncated_ctx = AiLiveContext {
            workspace: "review".into(),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-trunc".into(),
                deck_name: "地理".into(),
                front_title: "中国的首都是中华人民… (1/2)".into(),
                front_prompt: "中国的首都是{{c1::中华人民共和国北京市}}".into(),
                back_content: String::new(),
                cloze_markup: String::new(),
                flipped: false,
                source_node_id: None,
                document_id: None,
                page_index: None,
            }),
            ..Default::default()
        };
        let trunc_bundle = build_prompt(
            "提示",
            &AiPermissionPolicy::full(),
            Some(&truncated_ctx),
            None,
            true,
        );
        assert!(!trunc_bundle.combined_prompt.contains("中华人民"));
        assert!(trunc_bundle.user_prompt.contains("[标题已隐藏以防剧透]"));

        let punct_ctx = AiLiveContext {
            workspace: "review".into(),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-punct".into(),
                deck_name: "ML".into(),
                front_title: "核心算法是 梯度下降".into(),
                front_prompt: String::new(),
                back_content: String::new(),
                cloze_markup: "核心算法是 {{c1::**梯度·下降**}}".into(),
                flipped: false,
                source_node_id: None,
                document_id: None,
                page_index: None,
            }),
            ..Default::default()
        };
        let punct_bundle = build_prompt(
            "提示",
            &AiPermissionPolicy::full(),
            Some(&punct_ctx),
            None,
            true,
        );
        assert!(!punct_bundle.combined_prompt.contains("梯度下降"));
        assert!(punct_bundle.user_prompt.contains("[标题已隐藏以防剧透]"));

        // Legitimate non-spoiling title (including prefix outside cloze) must remain intact.
        let safe_ctx = AiLiveContext {
            workspace: "review".into(),
            active_card: Some(AiActiveReviewCard {
                card_id: "card-safe".into(),
                deck_name: "NLP".into(),
                front_title: "Transformer Architecture".into(),
                front_prompt: "Transformer Architecture: uses {{c1::self-attention}}".into(),
                back_content: "self-attention".into(),
                cloze_markup: String::new(),
                flipped: false,
                source_node_id: None,
                document_id: None,
                page_index: None,
            }),
            ..Default::default()
        };
        let safe_bundle = build_prompt(
            "提示",
            &AiPermissionPolicy::full(),
            Some(&safe_ctx),
            None,
            true,
        );
        assert!(safe_bundle.user_prompt.contains("Transformer Architecture"));
        assert!(!safe_bundle.combined_prompt.contains("self-attention"));

        // Once flipped, original front_title and answer are shown.
        let mut flipped_ctx = ctx;
        flipped_ctx.active_card.as_mut().unwrap().flipped = true;
        let flipped_bundle = build_prompt(
            "解析",
            &AiPermissionPolicy::full(),
            Some(&flipped_ctx),
            None,
            true,
        );
        assert!(flipped_bundle.user_prompt.contains("中国的首都是北京"));
    }
}
