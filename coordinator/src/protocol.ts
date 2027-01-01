// Shared message shapes between the coordinator and Mac nodes.
// Keep in sync with app/Sources/SuperGrid/Protocol.swift.

export const TIERS = ["tiny", "fast", "smart", "best"] as const;
export type Tier = (typeof TIERS)[number];

export interface ChatMessage {
  role: "system" | "user" | "assistant";
  content: string;
}

export interface ServedModel {
  tier: Tier;
  model: string; // Hugging Face repo id, e.g. mlx-community/Qwen2.5-7B-Instruct-4bit
}

// Node -> coordinator
export type NodeMessage =
  | { type: "hello"; models: ServedModel[]; accepting: boolean; app_version?: string }
  | { type: "status"; accepting: boolean }
  | { type: "token"; job_id: string; text: string }
  | { type: "done"; job_id: string; tokens: number }
  | { type: "error"; job_id: string; message: string };

// Coordinator -> node
export type CoordinatorMessage =
  | { type: "welcome"; node_id: string }
  | {
      type: "job";
      job_id: string;
      model: string;
      messages: ChatMessage[];
      max_tokens: number;
      temperature: number;
    }
  | { type: "cancel"; job_id: string };

// Coordinator -> chat client, one JSON object per SSE `data:` line
export type StreamEvent =
  | { type: "start"; job_id: string; tier: Tier; model: string }
  | { type: "token"; text: string }
  | { type: "done"; tokens: number; credits: number }
  | { type: "error"; message: string };
