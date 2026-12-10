import { invoke } from "@tauri-apps/api/core";

export const topicFileLinkApi = {
  topicFileUrl: (path: string) => invoke<string>("topic_file_url", { path }),
  openTopicFileLink: (url: string) =>
    invoke<void>("open_topic_file_link", { url }),
};
