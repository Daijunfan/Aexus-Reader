use super::AexusDatabase;
use crate::ai_policy::{AiLiveContext, AiPermissionPolicy};
use anyhow::{anyhow, ensure, Result};
use rusqlite::{params, OptionalExtension};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiDeepLink {
    pub kind: String,
    pub label: String,
    #[serde(default)]
    pub document_id: Option<String>,
    #[serde(default)]
    pub page_index: Option<i32>,
    #[serde(default)]
    pub study_set_id: Option<String>,
    #[serde(default)]
    pub node_id: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiToolCall {
    pub id: String,
    pub name: String,
    pub summary: String,
    #[serde(default)]
    pub command: Option<String>,
    #[serde(default)]
    pub output: Option<String>,
    pub status: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiSession {
    pub id: String,
    pub title: String,
    pub scope_kind: String,
    pub scope_id: Option<String>,
    pub engine_id: String,
    pub model: Option<String>,
    pub native_session_id: Option<String>,
    pub permission: AiPermissionPolicy,
    pub created_at: String,
    pub updated_at: String,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AiMessage {
    pub id: String,
    pub session_id: String,
    pub role: String,
    pub content: String,
    pub reasoning: Option<String>,
    pub status: String,
    pub error: Option<String>,
    pub context_snapshot: Option<AiLiveContext>,
    pub tool_calls: Vec<AiToolCall>,
    pub deep_links: Vec<AiDeepLink>,
    pub created_at: String,
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CreateAiSessionInput {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub scope_kind: Option<String>,
    #[serde(default)]
    pub scope_id: Option<String>,
    #[serde(default)]
    pub engine_id: Option<String>,
    #[serde(default)]
    pub model: Option<String>,
    #[serde(default)]
    pub permission: Option<AiPermissionPolicy>,
}

fn deserialize_some_option<'de, D, T>(deserializer: D) -> std::result::Result<Option<Option<T>>, D::Error>
where
    D: serde::Deserializer<'de>,
    T: Deserialize<'de>,
{
    Option::<T>::deserialize(deserializer).map(Some)
}

#[derive(Debug, Clone, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateAiSessionPatch {
    #[serde(default)]
    pub title: Option<String>,
    #[serde(default)]
    pub scope_kind: Option<String>,
    #[serde(default, deserialize_with = "deserialize_some_option")]
    pub scope_id: Option<Option<String>>,
    #[serde(default)]
    pub engine_id: Option<String>,
    #[serde(default, deserialize_with = "deserialize_some_option")]
    pub model: Option<Option<String>>,
    #[serde(default)]
    pub permission: Option<AiPermissionPolicy>,
}

pub fn now_iso8601_utc() -> String {
    chrono::Utc::now().to_rfc3339_opts(chrono::SecondsFormat::Millis, true)
}

pub fn is_default_ai_session_title(title: &str) -> bool {
    let trimmed = title.trim();
    trimmed.is_empty() || trimmed == "新对话" || trimmed.eq_ignore_ascii_case("New Chat")
}

pub fn derive_auto_session_title(prompt: &str) -> Option<String> {
    let collapsed = prompt.split_whitespace().collect::<Vec<_>>().join(" ");
    let title: String = collapsed.chars().take(28).collect();
    let trimmed = title.trim();
    if trimmed.is_empty() {
        None
    } else {
        Some(trimmed.to_owned())
    }
}

fn validate_scope_kind(kind: &str) -> Result<&str> {
    match kind {
        "global" | "document" | "study" => Ok(kind),
        other => Err(anyhow!("unsupported ai session scope kind: {other}")),
    }
}

fn row_to_session(row: &rusqlite::Row<'_>) -> rusqlite::Result<AiSession> {
    let permission_raw: String = row.get(7)?;
    let permission: AiPermissionPolicy =
        serde_json::from_str(&permission_raw).map_err(|err| {
            rusqlite::Error::FromSqlConversionFailure(
                7,
                rusqlite::types::Type::Text,
                Box::new(err),
            )
        })?;
    Ok(AiSession {
        id: row.get(0)?,
        title: row.get(1)?,
        scope_kind: row.get(2)?,
        scope_id: row.get(3)?,
        engine_id: row.get(4)?,
        model: row.get(5)?,
        native_session_id: row.get(6)?,
        permission,
        created_at: row.get(8)?,
        updated_at: row.get(9)?,
    })
}

fn row_to_message(row: &rusqlite::Row<'_>) -> rusqlite::Result<AiMessage> {
    let tool_calls_raw: String = row.get(5)?;
    let deep_links_raw: String = row.get(6)?;
    let context_raw: Option<String> = row.get(7)?;
    let tool_calls = serde_json::from_str(&tool_calls_raw).unwrap_or_default();
    let deep_links = serde_json::from_str(&deep_links_raw).unwrap_or_default();
    let context_snapshot = context_raw
        .as_deref()
        .and_then(|s| serde_json::from_str::<AiLiveContext>(s).ok());
    Ok(AiMessage {
        id: row.get(0)?,
        session_id: row.get(1)?,
        role: row.get(2)?,
        content: row.get(3)?,
        reasoning: row.get(4)?,
        tool_calls,
        deep_links,
        context_snapshot,
        status: row.get(8)?,
        error: row.get(9)?,
        created_at: row.get(10)?,
    })
}

impl AexusDatabase {
    pub fn list_ai_sessions(
        &self,
        scope_kind: Option<&str>,
        scope_id: Option<&str>,
    ) -> Result<Vec<AiSession>> {
        if let Some(kind) = scope_kind {
            validate_scope_kind(kind)?;
        }
        self.with_conn(|conn| {
            let mut sql = String::from(
                "SELECT id, title, scope_kind, scope_id, engine_id, model, native_session_id, permission_json, created_at, updated_at
                 FROM ai_sessions WHERE 1=1",
            );
            let mut args: Vec<&dyn rusqlite::ToSql> = Vec::new();
            if let Some(kind) = &scope_kind {
                sql.push_str(" AND scope_kind = ?");
                args.push(kind);
            }
            if let Some(sid) = &scope_id {
                sql.push_str(" AND scope_id = ?");
                args.push(sid);
            }
            sql.push_str(" ORDER BY updated_at DESC, rowid DESC");
            let mut stmt = conn.prepare_cached(&sql)?;
            let rows = stmt.query_map(args.as_slice(), row_to_session)?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn get_ai_session(&self, id: &str) -> Result<Option<AiSession>> {
        self.with_conn(|conn| {
            Ok(conn
                .query_row(
                    "SELECT id, title, scope_kind, scope_id, engine_id, model, native_session_id, permission_json, created_at, updated_at
                     FROM ai_sessions WHERE id = ?1",
                    [id],
                    row_to_session,
                )
                .optional()?)
        })
    }

    pub fn create_ai_session(
        &self,
        input: CreateAiSessionInput,
        fallback_engine_id: &str,
    ) -> Result<AiSession> {
        let scope_kind = validate_scope_kind(input.scope_kind.as_deref().unwrap_or("global"))?
            .to_owned();
        let scope_id = if scope_kind == "global" {
            None
        } else {
            input
                .scope_id
                .map(|s| s.trim().to_owned())
                .filter(|s| !s.is_empty())
        };
        let title = input
            .title
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("新对话")
            .to_owned();
        let engine_id = input
            .engine_id
            .as_deref()
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(fallback_engine_id)
            .to_owned();
        let model = input
            .model
            .map(|s| s.trim().to_owned())
            .filter(|s| !s.is_empty());
        let permission = input.permission.unwrap_or_else(AiPermissionPolicy::full);
        permission
            .validate()
            .map_err(|msg| anyhow!("invalid permission policy: {msg}"))?;
        let now = now_iso8601_utc();
        let session = AiSession {
            id: uuid::Uuid::new_v4().to_string(),
            title,
            scope_kind,
            scope_id,
            engine_id,
            model,
            native_session_id: None,
            permission,
            created_at: now.clone(),
            updated_at: now,
        };
        let perm_json = serde_json::to_string(&session.permission)?;
        self.with_transaction(|conn| {
            conn.execute(
                "INSERT INTO ai_sessions (id, title, scope_kind, scope_id, engine_id, model, native_session_id, permission_json, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10)",
                params![
                    session.id,
                    session.title,
                    session.scope_kind,
                    session.scope_id,
                    session.engine_id,
                    session.model,
                    session.native_session_id,
                    perm_json,
                    session.created_at,
                    session.updated_at,
                ],
            )?;
            Ok(session)
        })
    }

    pub fn update_ai_session(&self, id: &str, patch: UpdateAiSessionPatch) -> Result<AiSession> {
        self.with_transaction(|conn| {
            let mut session = conn
                .query_row(
                    "SELECT id, title, scope_kind, scope_id, engine_id, model, native_session_id, permission_json, created_at, updated_at
                     FROM ai_sessions WHERE id = ?1",
                    [id],
                    row_to_session,
                )
                .optional()?
                .ok_or_else(|| anyhow!("AI 会话不存在: {id}"))?;

            if let Some(title) = patch.title {
                let trimmed = title.trim();
                ensure!(!trimmed.is_empty(), "会话标题不能为空");
                session.title = trimmed.to_owned();
            }
            if let Some(scope_kind) = patch.scope_kind {
                session.scope_kind = validate_scope_kind(&scope_kind)?.to_owned();
                if session.scope_kind == "global" {
                    session.scope_id = None;
                }
            }
            if let Some(scope_id) = patch.scope_id {
                session.scope_id = if session.scope_kind == "global" {
                    None
                } else {
                    scope_id
                        .map(|s| s.trim().to_owned())
                        .filter(|s| !s.is_empty())
                };
            }
            if let Some(engine_id) = patch.engine_id {
                let trimmed = engine_id.trim();
                ensure!(!trimmed.is_empty(), "引擎 ID 不能为空");
                if session.engine_id != trimmed {
                    session.engine_id = trimmed.to_owned();
                    session.native_session_id = None;
                }
            }
            if let Some(model) = patch.model {
                session.model = model
                    .map(|s| s.trim().to_owned())
                    .filter(|s| !s.is_empty());
            }
            if let Some(permission) = patch.permission {
                permission
                    .validate()
                    .map_err(|msg| anyhow!("invalid permission policy: {msg}"))?;
                if session.permission != permission {
                    session.permission = permission;
                    session.native_session_id = None;
                }
            }
            session.updated_at = now_iso8601_utc();
            let perm_json = serde_json::to_string(&session.permission)?;
            conn.execute(
                "UPDATE ai_sessions
                 SET title = ?2, scope_kind = ?3, scope_id = ?4, engine_id = ?5, model = ?6,
                     native_session_id = ?7, permission_json = ?8, updated_at = ?9
                 WHERE id = ?1",
                params![
                    session.id,
                    session.title,
                    session.scope_kind,
                    session.scope_id,
                    session.engine_id,
                    session.model,
                    session.native_session_id,
                    perm_json,
                    session.updated_at,
                ],
            )?;
            Ok(session)
        })
    }

    pub fn set_ai_session_native_id_if_matches(
        &self,
        session_id: &str,
        expected_engine_id: &str,
        expected_permission_json: &str,
        native_session_id: Option<&str>,
    ) -> Result<bool> {
        let now = now_iso8601_utc();
        self.with_transaction(|conn| {
            let updated = conn.execute(
                "UPDATE ai_sessions
                 SET native_session_id = ?2, updated_at = ?3
                 WHERE id = ?1 AND engine_id = ?4 AND permission_json = ?5",
                params![
                    session_id,
                    native_session_id,
                    now,
                    expected_engine_id,
                    expected_permission_json,
                ],
            )?;
            Ok(updated > 0)
        })
    }

    pub fn auto_title_ai_session_if_default(
        &self,
        session_id: &str,
        prompt: &str,
    ) -> Result<Option<String>> {
        let Some(candidate) = derive_auto_session_title(prompt) else {
            return Ok(None);
        };
        let now = now_iso8601_utc();
        self.with_transaction(|conn| {
            let current: Option<String> = conn
                .query_row(
                    "SELECT title FROM ai_sessions WHERE id = ?1",
                    [session_id],
                    |row| row.get(0),
                )
                .optional()?;
            let Some(current_title) = current else {
                return Ok(None);
            };
            if !is_default_ai_session_title(&current_title) {
                return Ok(None);
            }
            conn.execute(
                "UPDATE ai_sessions SET title = ?2, updated_at = ?3 WHERE id = ?1",
                params![session_id, candidate, now],
            )?;
            Ok(Some(candidate))
        })
    }

    pub fn delete_ai_session(&self, id: &str) -> Result<bool> {
        self.with_transaction(|conn| {
            let deleted = conn.execute("DELETE FROM ai_sessions WHERE id = ?1", [id])?;
            Ok(deleted > 0)
        })
    }

    pub fn list_ai_messages(&self, session_id: &str) -> Result<Vec<AiMessage>> {
        self.with_conn(|conn| {
            let mut stmt = conn.prepare_cached(
                "SELECT id, session_id, role, content, reasoning, tool_calls_json, deep_links_json, context_json, status, error_text, created_at
                 FROM ai_messages WHERE session_id = ?1 ORDER BY created_at ASC, rowid ASC",
            )?;
            let rows = stmt.query_map([session_id], row_to_message)?;
            Ok(rows.collect::<rusqlite::Result<Vec<_>>>()?)
        })
    }

    pub fn insert_ai_message(&self, msg: &AiMessage) -> Result<()> {
        let tool_calls_json = serde_json::to_string(&msg.tool_calls)?;
        let deep_links_json = serde_json::to_string(&msg.deep_links)?;
        let context_json = msg
            .context_snapshot
            .as_ref()
            .map(serde_json::to_string)
            .transpose()?;
        let updated_at = now_iso8601_utc();
        self.with_transaction(|conn| {
            conn.execute(
                "INSERT INTO ai_messages (id, session_id, role, content, reasoning, tool_calls_json, deep_links_json, context_json, status, error_text, created_at, updated_at)
                 VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
                params![
                    msg.id,
                    msg.session_id,
                    msg.role,
                    msg.content,
                    msg.reasoning,
                    tool_calls_json,
                    deep_links_json,
                    context_json,
                    msg.status,
                    msg.error,
                    msg.created_at,
                    updated_at,
                ],
            )?;
            conn.execute(
                "UPDATE ai_sessions SET updated_at = ?2 WHERE id = ?1",
                params![msg.session_id, updated_at],
            )?;
            Ok(())
        })
    }

    pub fn update_ai_message(&self, msg: &AiMessage) -> Result<()> {
        let tool_calls_json = serde_json::to_string(&msg.tool_calls)?;
        let deep_links_json = serde_json::to_string(&msg.deep_links)?;
        let context_json = msg
            .context_snapshot
            .as_ref()
            .map(serde_json::to_string)
            .transpose()?;
        let updated_at = now_iso8601_utc();
        self.with_transaction(|conn| {
            conn.execute(
                "UPDATE ai_messages
                 SET content = ?2, reasoning = ?3, tool_calls_json = ?4, deep_links_json = ?5,
                     context_json = ?6, status = ?7, error_text = ?8, updated_at = ?9
                 WHERE id = ?1",
                params![
                    msg.id,
                    msg.content,
                    msg.reasoning,
                    tool_calls_json,
                    deep_links_json,
                    context_json,
                    msg.status,
                    msg.error,
                    updated_at,
                ],
            )?;
            conn.execute(
                "UPDATE ai_sessions SET updated_at = ?2 WHERE id = ?1",
                params![msg.session_id, updated_at],
            )?;
            Ok(())
        })
    }

    pub fn prepare_ai_turn<F>(
        &self,
        session_id: &str,
        model_override: Option<Option<String>>,
        auto_title_prompt: &str,
        build_messages: F,
    ) -> Result<(AiSession, Option<String>, AiMessage, AiMessage)>
    where
        F: FnOnce(&AiSession) -> Result<(AiMessage, AiMessage)>,
    {
        let now = now_iso8601_utc();
        self.with_transaction(|conn| {
            let mut session = conn
                .query_row(
                    "SELECT id, title, scope_kind, scope_id, engine_id, model, native_session_id, permission_json, created_at, updated_at
                     FROM ai_sessions WHERE id = ?1",
                    [session_id],
                    row_to_session,
                )
                .optional()?
                .ok_or_else(|| anyhow!("AI 会话不存在: {session_id}"))?;

            let mut updated_title: Option<String> = None;
            let mut session_dirty = false;

            if let Some(model_opt) = model_override {
                let normalized = model_opt
                    .map(|s| s.trim().to_owned())
                    .filter(|s| !s.is_empty());
                if session.model != normalized {
                    session.model = normalized;
                    session_dirty = true;
                }
            }

            if is_default_ai_session_title(&session.title) {
                if let Some(candidate) = derive_auto_session_title(auto_title_prompt) {
                    session.title = candidate.clone();
                    updated_title = Some(candidate);
                    session_dirty = true;
                }
            }

            if session_dirty {
                session.updated_at = now.clone();
                conn.execute(
                    "UPDATE ai_sessions SET title = ?2, model = ?3, updated_at = ?4 WHERE id = ?1",
                    params![session.id, session.title, session.model, session.updated_at],
                )?;
            }

            let (user_message, assistant_message) = build_messages(&session)?;
            for msg in [&user_message, &assistant_message] {
                let tool_calls_json = serde_json::to_string(&msg.tool_calls)?;
                let deep_links_json = serde_json::to_string(&msg.deep_links)?;
                let context_json = msg
                    .context_snapshot
                    .as_ref()
                    .map(serde_json::to_string)
                    .transpose()?;
                conn.execute(
                    "INSERT INTO ai_messages (id, session_id, role, content, reasoning, tool_calls_json, deep_links_json, context_json, status, error_text, created_at, updated_at)
                     VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12)",
                    params![
                        msg.id,
                        msg.session_id,
                        msg.role,
                        msg.content,
                        msg.reasoning,
                        tool_calls_json,
                        deep_links_json,
                        context_json,
                        msg.status,
                        msg.error,
                        msg.created_at,
                        now,
                    ],
                )?;
            }
            conn.execute(
                "UPDATE ai_sessions SET updated_at = ?2 WHERE id = ?1",
                params![session.id, now],
            )?;

            Ok((session, updated_title, user_message, assistant_message))
        })
    }

    pub fn reconcile_interrupted_streaming_messages(
        &self,
        session_id: Option<&str>,
    ) -> Result<usize> {
        self.reconcile_interrupted_streaming_messages_if(session_id, || true)
    }

    /// Reconciles orphaned `streaming` rows inside a SQLite write transaction after checking
    /// `should_reconcile` while holding the transaction lock, eliminating any race with a
    /// concurrently starting turn that reserves active ownership before writing to SQLite.
    pub fn reconcile_interrupted_streaming_messages_if(
        &self,
        session_id: Option<&str>,
        should_reconcile: impl FnOnce() -> bool,
    ) -> Result<usize> {
        let now = now_iso8601_utc();
        self.with_transaction(|conn| {
            if !should_reconcile() {
                return Ok(0);
            }
            let updated = match session_id {
                Some(sid) => conn.execute(
                    "UPDATE ai_messages
                     SET status = 'error',
                         error_text = COALESCE(NULLIF(TRIM(error_text), ''), 'Interrupted before completion'),
                         updated_at = ?2
                     WHERE session_id = ?1 AND status = 'streaming'",
                    params![sid, now],
                )?,
                None => conn.execute(
                    "UPDATE ai_messages
                     SET status = 'error',
                         error_text = COALESCE(NULLIF(TRIM(error_text), ''), 'Interrupted before completion'),
                         updated_at = ?1
                     WHERE status = 'streaming'",
                    params![now],
                )?,
            };
            Ok(updated)
        })
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::ai_policy::{AiCapabilities, AiPageScope, AiPageScopeMode, AiPermissionPreset};

    #[test]
    fn ai_sessions_and_messages_crud_with_cascade_and_engine_switch() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let session = db.create_ai_session(
            CreateAiSessionInput {
                title: Some("Paper Reading".into()),
                scope_kind: Some("document".into()),
                scope_id: Some("doc-123".into()),
                engine_id: Some("claude".into()),
                model: Some("sonnet".into()),
                permission: None,
            },
            "codex",
        )?;
        assert_eq!(session.title, "Paper Reading");
        assert_eq!(session.engine_id, "claude");
        assert!(session.permission.is_full());

        let full_perm_json = serde_json::to_string(&session.permission)?;
        assert!(db.set_ai_session_native_id_if_matches(
            &session.id,
            "claude",
            &full_perm_json,
            Some("native-claude-abc"),
        )?);
        let loaded = db.get_ai_session(&session.id)?.unwrap();
        assert_eq!(loaded.native_session_id.as_deref(), Some("native-claude-abc"));

        let scoped_policy = AiPermissionPolicy {
            preset: AiPermissionPreset::Scoped,
            page_scope: AiPageScope {
                mode: AiPageScopeMode::AllowOnly,
                ranges: "1-10".into(),
                document_id: Some("doc-123".into()),
            },
            capabilities: AiCapabilities::read_only(),
        };
        let updated = db.update_ai_session(
            &session.id,
            UpdateAiSessionPatch {
                engine_id: Some("codex".into()),
                permission: Some(scoped_policy.clone()),
                ..Default::default()
            },
        )?;
        assert_eq!(updated.engine_id, "codex");
        assert!(
            updated.native_session_id.is_none(),
            "switching engines must atomically clear native_session_id"
        );
        assert_eq!(updated.permission, scoped_policy);

        let user_msg = AiMessage {
            id: uuid::Uuid::new_v4().to_string(),
            session_id: session.id.clone(),
            role: "user".into(),
            content: "Summarize pages 1-10".into(),
            reasoning: None,
            status: "completed".into(),
            error: None,
            context_snapshot: Some(AiLiveContext {
                workspace: "document".into(),
                document_id: Some("doc-123".into()),
                page_index: Some(0),
                ..Default::default()
            }),
            tool_calls: vec![],
            deep_links: vec![],
            created_at: now_iso8601_utc(),
        };
        db.insert_ai_message(&user_msg)?;

        let mut assistant_msg = AiMessage {
            id: uuid::Uuid::new_v4().to_string(),
            session_id: session.id.clone(),
            role: "assistant".into(),
            content: String::new(),
            reasoning: Some("Thinking...".into()),
            status: "streaming".into(),
            error: None,
            context_snapshot: None,
            tool_calls: vec![AiToolCall {
                id: "t1".into(),
                name: "doc page-text".into(),
                summary: "读取第 1–10 页".into(),
                command: Some("aexus-reader doc page-text doc-123 0-9 --json".into()),
                output: Some("ok".into()),
                status: "success".into(),
            }],
            deep_links: vec![AiDeepLink {
                kind: "document".into(),
                label: "跳至 P.1".into(),
                document_id: Some("doc-123".into()),
                page_index: Some(0),
                study_set_id: None,
                node_id: None,
            }],
            created_at: now_iso8601_utc(),
        };
        db.insert_ai_message(&assistant_msg)?;
        assistant_msg.content = "Done summary.".into();
        assistant_msg.status = "completed".into();
        db.update_ai_message(&assistant_msg)?;

        let msgs = db.list_ai_messages(&session.id)?;
        assert_eq!(msgs.len(), 2);
        assert_eq!(msgs[1].content, "Done summary.");
        assert_eq!(msgs[1].tool_calls.len(), 1);
        assert_eq!(msgs[1].deep_links.len(), 1);

        let scoped_list = db.list_ai_sessions(Some("document"), Some("doc-123"))?;
        assert_eq!(scoped_list.len(), 1);

        assert!(db.delete_ai_session(&session.id)?);
        assert!(db.get_ai_session(&session.id)?.is_none());
        assert!(db.list_ai_messages(&session.id)?.is_empty());
        Ok(())
    }

    #[test]
    fn patch_explicit_null_clears_model_and_permission_change_clears_native_session_id() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let session = db.create_ai_session(
            CreateAiSessionInput {
                title: Some("Model Reset".into()),
                scope_kind: Some("document".into()),
                scope_id: Some("doc-1".into()),
                engine_id: Some("claude".into()),
                model: Some("opus".into()),
                permission: None,
            },
            "claude",
        )?;
        let perm_json = serde_json::to_string(&session.permission)?;
        assert!(db.set_ai_session_native_id_if_matches(
            &session.id,
            "claude",
            &perm_json,
            Some("native-thread-1"),
        )?);

        let patch_clear: UpdateAiSessionPatch =
            serde_json::from_str(r#"{"model": null, "scopeId": null}"#)?;
        assert_eq!(patch_clear.model, Some(None));
        assert_eq!(patch_clear.scope_id, Some(None));
        let cleared = db.update_ai_session(&session.id, patch_clear)?;
        assert!(cleared.model.is_none());
        assert!(cleared.scope_id.is_none());
        assert_eq!(cleared.native_session_id.as_deref(), Some("native-thread-1"));

        let patch_omitted: UpdateAiSessionPatch = serde_json::from_str(r#"{"title":"Renamed"}"#)?;
        assert_eq!(patch_omitted.model, None);
        let renamed = db.update_ai_session(&session.id, patch_omitted)?;
        assert_eq!(renamed.title, "Renamed");

        let perm_updated = db.update_ai_session(
            &session.id,
            UpdateAiSessionPatch {
                permission: Some(AiPermissionPolicy::read_only()),
                ..Default::default()
            },
        )?;
        assert!(
            perm_updated.native_session_id.is_none(),
            "changing permission must clear native_session_id"
        );

        db.with_conn(|conn| {
            conn.execute(
                "UPDATE ai_sessions SET permission_json = '{corrupt' WHERE id = ?1",
                [&session.id],
            )?;
            Ok(())
        })?;
        assert!(
            db.get_ai_session(&session.id).is_err(),
            "corrupt permission_json must fail closed, never escalate to Full"
        );
        Ok(())
    }

    #[test]
    fn auto_title_persists_only_for_default_session_titles() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let default_zh = db.create_ai_session(CreateAiSessionInput::default(), "claude")?;
        assert_eq!(default_zh.title, "新对话");

        let updated = db.auto_title_ai_session_if_default(
            &default_zh.id,
            "  Reply with ONLY\n one word PONG  ",
        )?;
        assert_eq!(updated.as_deref(), Some("Reply with ONLY one word PON"));
        assert_eq!(
            db.get_ai_session(&default_zh.id)?.unwrap().title,
            "Reply with ONLY one word PON"
        );

        let unchanged = db.auto_title_ai_session_if_default(&default_zh.id, "Second prompt")?;
        assert!(unchanged.is_none());
        assert_eq!(
            db.get_ai_session(&default_zh.id)?.unwrap().title,
            "Reply with ONLY one word PON"
        );

        let default_en = db.create_ai_session(
            CreateAiSessionInput {
                title: Some("New chat".into()),
                ..Default::default()
            },
            "claude",
        )?;
        let updated_en = db.auto_title_ai_session_if_default(&default_en.id, "HelloSessionTwo")?;
        assert_eq!(updated_en.as_deref(), Some("HelloSessionTwo"));
        assert_eq!(
            db.get_ai_session(&default_en.id)?.unwrap().title,
            "HelloSessionTwo"
        );
        Ok(())
    }

    #[test]
    fn native_session_id_update_rejects_stale_engine_or_permission() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let session = db.create_ai_session(
            CreateAiSessionInput {
                title: Some("Mid-Run Switch".into()),
                engine_id: Some("codex".into()),
                ..Default::default()
            },
            "codex",
        )?;
        let launch_perm_json = serde_json::to_string(&session.permission)?;

        // Simulate user switching engine from codex -> claude mid-run.
        db.update_ai_session(
            &session.id,
            UpdateAiSessionPatch {
                engine_id: Some("claude".into()),
                ..Default::default()
            },
        )?;
        assert!(
            !db.set_ai_session_native_id_if_matches(
                &session.id,
                "codex",
                &launch_perm_json,
                Some("stale-codex-thread"),
            )?,
            "stale codex turn must not write thread id into claude session"
        );
        assert!(db.get_ai_session(&session.id)?.unwrap().native_session_id.is_none());

        // Matching engine & permission succeeds.
        assert!(db.set_ai_session_native_id_if_matches(
            &session.id,
            "claude",
            &launch_perm_json,
            Some("claude-thread-1"),
        )?);
        assert_eq!(
            db.get_ai_session(&session.id)?.unwrap().native_session_id.as_deref(),
            Some("claude-thread-1")
        );

        // Simulate user switching permission mid-run.
        db.update_ai_session(
            &session.id,
            UpdateAiSessionPatch {
                permission: Some(AiPermissionPolicy::read_only()),
                ..Default::default()
            },
        )?;
        assert!(
            !db.set_ai_session_native_id_if_matches(
                &session.id,
                "claude",
                &launch_perm_json,
                Some("stale-full-claude-thread"),
            )?,
            "stale full-permission turn must not overwrite read-only session native_session_id"
        );
        assert!(db.get_ai_session(&session.id)?.unwrap().native_session_id.is_none());
        Ok(())
    }

    #[test]
    fn reconcile_interrupted_streaming_messages_transitions_phantom_rows_to_error() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let s1 = db.create_ai_session(CreateAiSessionInput::default(), "claude")?;
        let s2 = db.create_ai_session(CreateAiSessionInput::default(), "claude")?;

        let make_msg = |id: &str, sid: &str, status: &str, error: Option<&str>| AiMessage {
            id: id.into(),
            session_id: sid.into(),
            role: "assistant".into(),
            content: "partial".into(),
            reasoning: None,
            status: status.into(),
            error: error.map(str::to_owned),
            context_snapshot: None,
            tool_calls: Vec::new(),
            deep_links: Vec::new(),
            created_at: now_iso8601_utc(),
        };
        db.insert_ai_message(&make_msg("m1", &s1.id, "streaming", None))?;
        db.insert_ai_message(&make_msg("m2", &s1.id, "streaming", Some("Existing err")))?;
        db.insert_ai_message(&make_msg("m3", &s1.id, "completed", None))?;
        db.insert_ai_message(&make_msg("m4", &s2.id, "streaming", None))?;

        assert_eq!(db.reconcile_interrupted_streaming_messages(Some(&s1.id))?, 2);
        let s1_msgs = db.list_ai_messages(&s1.id)?;
        assert_eq!(s1_msgs[0].status, "error");
        assert_eq!(
            s1_msgs[0].error.as_deref(),
            Some("Interrupted before completion")
        );
        assert_eq!(s1_msgs[1].status, "error");
        assert_eq!(s1_msgs[1].error.as_deref(), Some("Existing err"));
        assert_eq!(s1_msgs[2].status, "completed");

        // s2 must remain untouched until global reconcile runs.
        assert_eq!(db.list_ai_messages(&s2.id)?[0].status, "streaming");
        assert_eq!(db.reconcile_interrupted_streaming_messages(None)?, 1);
        assert_eq!(db.list_ai_messages(&s2.id)?[0].status, "error");
        assert_eq!(
            db.list_ai_messages(&s2.id)?[0].error.as_deref(),
            Some("Interrupted before completion")
        );
        Ok(())
    }

    #[test]
    fn prepare_ai_turn_atomically_updates_model_and_rolls_back_on_error() -> Result<()> {
        let db = AexusDatabase::open_in_memory()?;
        let session = db.create_ai_session(
            CreateAiSessionInput {
                engine_id: Some("codex".into()),
                model: Some("old-model".into()),
                ..Default::default()
            },
            "codex",
        )?;

        let make_pair = |sid: &str, text: &str| {
            let now = now_iso8601_utc();
            let u = AiMessage {
                id: uuid::Uuid::new_v4().to_string(),
                session_id: sid.into(),
                role: "user".into(),
                content: text.into(),
                reasoning: None,
                status: "completed".into(),
                error: None,
                context_snapshot: None,
                tool_calls: Vec::new(),
                deep_links: Vec::new(),
                created_at: now.clone(),
            };
            let a = AiMessage {
                id: uuid::Uuid::new_v4().to_string(),
                session_id: sid.into(),
                role: "assistant".into(),
                content: String::new(),
                reasoning: None,
                status: "streaming".into(),
                error: None,
                context_snapshot: None,
                tool_calls: Vec::new(),
                deep_links: Vec::new(),
                created_at: now,
            };
            (u, a)
        };

        // Atomic model update + auto-title + message insert in one transaction.
        let (updated, auto_title, _, _) = db.prepare_ai_turn(
            &session.id,
            Some(Some("nn".into())),
            "Atomic Prompt",
            |s| {
                assert_eq!(s.model.as_deref(), Some("nn"));
                Ok(make_pair(&s.id, "Atomic Prompt"))
            },
        )?;
        assert_eq!(updated.model.as_deref(), Some("nn"));
        assert_eq!(auto_title.as_deref(), Some("Atomic Prompt"));
        assert_eq!(db.list_ai_messages(&session.id)?.len(), 2);

        // Explicit clear (Some(None)) sets model to None.
        let (cleared, _, _, _) = db.prepare_ai_turn(
            &session.id,
            Some(None),
            "Second Prompt",
            |s| Ok(make_pair(&s.id, "Second Prompt")),
        )?;
        assert!(cleared.model.is_none());
        assert_eq!(db.get_ai_session(&session.id)?.unwrap().model, None);

        // Trigger failure during message insert must roll back model update cleanly.
        db.with_conn(|conn| {
            conn.execute_batch(
                "CREATE TRIGGER fail_msg_insert BEFORE INSERT ON ai_messages
                 BEGIN SELECT RAISE(ABORT, 'injected_db_failure'); END;",
            )?;
            Ok(())
        })?;
        let err = db.prepare_ai_turn(
            &session.id,
            Some(Some("should-rollback".into())),
            "Failing Prompt",
            |s| Ok(make_pair(&s.id, "Failing Prompt")),
        );
        assert!(err.is_err());
        assert_eq!(
            db.get_ai_session(&session.id)?.unwrap().model,
            None,
            "failed turn transaction must roll back model override"
        );
        assert_eq!(
            db.list_ai_messages(&session.id)?.len(),
            4,
            "failed turn transaction must insert zero messages"
        );
        Ok(())
    }
}
