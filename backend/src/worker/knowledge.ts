import type { AIMode } from "../contracts/api.ts";
import { findModelNumbers } from "../knowledge/models.ts";
import { buildSearchQuery, MAX_EXCERPTS, shouldRetrieve, type RetrievedChunk } from "../knowledge/retrieval.ts";
import type { ChatTurn } from "../providers/types.ts";
import type { Db } from "./supabase.ts";

/**
 * Retrieval for one chat turn. Model numbers mentioned in recent user turns are kept,
 * so "what does the defrost board jumper do?" after naming a model still finds that
 * model's documents. A retrieval failure never blocks the answer: the model is then
 * told, truthfully, that no documentation was retrieved.
 */
export async function retrieveForChat(
  admin: Db,
  p: { mode: AIMode; research: boolean; text: string; turns: ChatTurn[]; requestId: string },
): Promise<RetrievedChunk[]> {
  if (!shouldRetrieve(p)) return [];
  const recentUserText = p.turns.filter((t) => t.role === "user").slice(-3)
    .flatMap((t) => t.content.flatMap((c) => (c.type === "text" ? [c.text] : []))).join("\n");
  const models = [...new Set([...findModelNumbers(p.text, 5), ...findModelNumbers(recentUserText, 5)])].slice(0, 8);
  const query = buildSearchQuery(p.text);
  if (!query && models.length === 0) return [];
  try {
    const rows = await admin.rpc<RetrievedChunk[]>("retrieve_document_chunks", {
      query_text: query, filter_model_numbers: models.length ? models : null, match_count: MAX_EXCERPTS,
    });
    return Array.isArray(rows) ? rows : [];
  } catch (e) {
    console.error(JSON.stringify({ level: "error", request_id: p.requestId, where: "retrieval", error: e instanceof Error ? e.name : "unknown" }));
    return [];
  }
}
