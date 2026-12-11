import type { TaskInfo, Topic } from "../../types/aexus";
import { taskProgressPercent } from "./TaskProgressValue";

export interface TopicTaskProgressRequest { id: string; progress: number }
export interface TopicTaskProgressSummary { total: number; count: number }
const emptyTask = (): TaskInfo => ({ progress: 0, assignee: "" });

/** Equal-weight terminal tasks; untracked intermediate topics do not hide descendants. */
export function topicTaskProgressState(roots: readonly Topic[], request?: TopicTaskProgressRequest) {
  const nodes: { topic: Topic; cascading: boolean }[] = [], seen = new Set<string>();
  const pending = [...roots].reverse().map(topic => ({ topic, cascading: false }));
  while (pending.length) {
    const next = pending.pop();
    if (!next || seen.has(next.topic.id)) continue;
    seen.add(next.topic.id);
    const cascading = next.cascading || next.topic.id === request?.id;
    nodes.push({ topic: next.topic, cascading });
    for (let index = next.topic.children.length - 1; index >= 0; index--) {
      pending.push({ topic: next.topic.children[index], cascading });
    }
  }
  const summaries = new Map<string, TopicTaskProgressSummary>(), updates = new Map<string, TaskInfo>();
  for (let index = nodes.length - 1; index >= 0; index--) {
    const { topic, cascading } = nodes[index], result = { total: 0, count: 0 };
    for (const child of topic.children) {
      const value = summaries.get(child.id);
      if (value) { result.total += value.total; result.count += value.count; }
    }
    if (result.count) {
      const progress = Math.floor(result.total / result.count);
      if (topic.task && topic.task.progress !== progress) updates.set(topic.id, { ...topic.task, progress });
    } else if (topic.task) {
      const progress = cascading && request ? request.progress : topic.task.progress;
      if (cascading && topic.task.progress !== progress) updates.set(topic.id, { ...topic.task, progress });
      result.total = taskProgressPercent(progress); result.count = 1;
    } else if (request && topic.id === request.id) {
      updates.set(topic.id, { ...emptyTask(), progress: request.progress });
      result.total = taskProgressPercent(request.progress); result.count = 1;
    }
    summaries.set(topic.id, result);
  }
  return { summaries, updates };
}
