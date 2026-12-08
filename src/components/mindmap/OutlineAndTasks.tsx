import React from "react";
import { CheckCircle2, ChevronDown, ChevronRight, Circle, Plus } from "lucide-react";
import type { Sheet, Topic } from "../../types/aexus";

export const OutlineView: React.FC<{
  sheet: Sheet;
  selectedTopicId: string | null;
  onSelect: (id: string) => void;
  onRename: (id: string, title: string) => void;
  onAddChild: (parentId: string) => void;
  onToggleCollapse: (id: string) => void;
}> = ({ sheet, selectedTopicId, onSelect, onRename, onAddChild, onToggleCollapse }) => {
  const renderTopic = (topic: Topic, depth: number) => (
    <div key={topic.id} style={{ paddingLeft: depth === 0 ? 0 : 20 }}>
      <div
        onClick={() => onSelect(topic.id)}
        style={{
          display: "flex",
          alignItems: "center",
          gap: 6,
          padding: "6px 8px",
          borderRadius: 6,
          background: selectedTopicId === topic.id ? "var(--selection-fill)" : "transparent",
          marginBottom: 2,
        }}
      >
        <button
          className="icon-btn"
          style={{ width: 20, height: 20 }}
          onClick={(e) => {
            e.stopPropagation();
            onToggleCollapse(topic.id);
          }}
        >
          {topic.children.length > 0 ? (
            topic.collapsed ? <ChevronRight size={13} /> : <ChevronDown size={13} />
          ) : (
            <span style={{ width: 6, height: 6, borderRadius: "50%", background: "var(--muted-text)" }} />
          )}
        </button>
        <input
          value={topic.title}
          onChange={(e) => onRename(topic.id, e.target.value)}
          style={{
            flex: 1,
            border: "none",
            background: "transparent",
            color: "var(--primary-text)",
            fontWeight: depth === 0 ? 700 : depth === 1 ? 600 : 400,
            fontSize: depth === 0 ? 15 : 13,
            outline: "none",
          }}
        />
        <button
          className="icon-btn"
          title="添加子主题"
          onClick={(e) => {
            e.stopPropagation();
            onAddChild(topic.id);
          }}
        >
          <Plus size={13} />
        </button>
      </div>
      {topic.notes && (
        <div style={{ paddingLeft: 32, paddingBottom: 6, fontSize: 12, color: "var(--secondary-text)" }}>
          {topic.notes}
        </div>
      )}
      {!topic.collapsed && topic.children.map((c) => renderTopic(c, depth + 1))}
    </div>
  );

  return (
    <div style={{ width: "100%", height: "100%", overflowY: "auto", padding: 20, background: "var(--mindmap-bg)" }}>
      <div
        style={{
          maxWidth: 740,
          margin: "0 auto",
          background: "var(--card-bg)",
          border: "1px solid var(--divider)",
          borderRadius: 10,
          padding: 18,
        }}
      >
        {renderTopic(sheet.root, 0)}
      </div>
    </div>
  );
};

export const TaskBoardView: React.FC<{
  sheet: Sheet;
  onToggleTask: (topicId: string, progress: number) => void;
}> = ({ sheet, onToggleTask }) => {
  const flat: Topic[] = [];
  const walk = (t: Topic) => {
    if (t.id !== sheet.root.id) flat.push(t);
    t.children.forEach(walk);
  };
  walk(sheet.root);

  const todo = flat.filter((t) => (t.task?.progress ?? 0) === 0);
  const doing = flat.filter((t) => (t.task?.progress ?? 0) > 0 && (t.task?.progress ?? 0) < 100);
  const done = flat.filter((t) => (t.task?.progress ?? 0) >= 100);

  const renderCol = (title: string, items: Topic[], targetProgress: number) => (
    <div
      style={{
        flex: 1,
        background: "var(--card-bg)",
        border: "1px solid var(--divider)",
        borderRadius: 10,
        padding: 12,
        display: "flex",
        flexDirection: "column",
        gap: 8,
      }}
    >
      <div style={{ fontWeight: 600, fontSize: 12.5, marginBottom: 4 }}>
        {title} ({items.length})
      </div>
      {items.map((t) => (
        <div
          key={t.id}
          onClick={() => onToggleTask(t.id, targetProgress)}
          style={{
            padding: "9px 10px",
            borderRadius: 7,
            background: "var(--subtle-surface)",
            cursor: "pointer",
            display: "flex",
            alignItems: "center",
            gap: 8,
          }}
        >
          {(t.task?.progress ?? 0) >= 100 ? (
            <CheckCircle2 size={15} color="var(--status-success)" />
          ) : (
            <Circle size={15} color="var(--muted-text)" />
          )}
          <span style={{ fontSize: 12.5 }}>{t.title}</span>
        </div>
      ))}
    </div>
  );

  return (
    <div style={{ width: "100%", height: "100%", overflow: "auto", padding: 18, background: "var(--mindmap-bg)" }}>
      <div style={{ display: "flex", gap: 14, minHeight: "100%" }}>
        {renderCol("待处理", todo, 50)}
        {renderCol("进行中", doing, 100)}
        {renderCol("已完成", done, 0)}
      </div>
    </div>
  );
};
