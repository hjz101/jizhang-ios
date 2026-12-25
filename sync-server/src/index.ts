export interface Env {
  SYNC_DB: D1Database;
  SYNC_AUTH_TOKEN: string;
}

interface OutboxChange {
  id: string;
  ledger_id: string;
  entity_type: string;
  entity_id: string;
  operation: string;
  payload_json: string;
  created_at: number;
  attempt_count?: number;
  last_error?: string | null;
  synced_at?: number | null;
}

interface PushBody {
  room_code: string;
  ledger_id: string;
  device_id: string;
  changes: OutboxChange[];
}

interface PullBody {
  room_code: string;
  ledger_id: string;
  device_id: string;
  since_cursor?: string | null;
}

const CORS_HEADERS: Record<string, string> = {
  "access-control-allow-origin": "*",
  "access-control-allow-methods": "GET, POST, OPTIONS",
  "access-control-allow-headers": "content-type, authorization, x-device-id, x-room-code",
};

function json(data: unknown, status = 200): Response {
  return new Response(JSON.stringify(data), {
    status,
    headers: {
      "content-type": "application/json; charset=utf-8",
      ...CORS_HEADERS,
    },
  });
}

function timingSafeEqual(a: string, b: string): boolean {
  if (a.length !== b.length) return false;
  let diff = 0;
  for (let i = 0; i < a.length; i++) {
    diff |= a.charCodeAt(i) ^ b.charCodeAt(i);
  }
  return diff === 0;
}

function isAuthorized(req: Request, env: Env): boolean {
  const expected = (env.SYNC_AUTH_TOKEN || "").trim();
  if (!expected) return false;
  const header = req.headers.get("authorization") || "";
  if (!header.startsWith("Bearer ")) return false;
  return timingSafeEqual(header.slice(7).trim(), expected);
}

export default {
  async fetch(request: Request, env: Env): Promise<Response> {
    if (request.method === "OPTIONS") {
      return new Response(null, { status: 204, headers: CORS_HEADERS });
    }
    const url = new URL(request.url);

    if (request.method === "GET" && url.pathname === "/health") {
      return json({ status: "ok", service: "jizhang-sync-relay" });
    }

    if (!isAuthorized(request, env)) {
      return json({ error: "unauthorized" }, 401);
    }

    if (request.method === "POST" && url.pathname === "/v1/sync/push") {
      const body = (await request.json()) as PushBody;
      const room = (body.room_code || "").trim();
      const ledgerID = (body.ledger_id || "").trim().toUpperCase();
      const deviceID = (body.device_id || "").trim();
      if (!room || !ledgerID || !deviceID || !Array.isArray(body.changes)) {
        return json({ error: "invalid_push_payload" }, 400);
      }

      const acknowledged: string[] = [];
      for (const ch of body.changes) {
        if (!ch?.id || (ch.ledger_id || "").toUpperCase() !== ledgerID) continue;
        await env.SYNC_DB.prepare(
          `INSERT OR IGNORE INTO sync_changes
           (room_code, ledger_id, change_id, origin_device_id, entity_type, entity_id, operation, payload_json, created_at)
           VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)`
        )
          .bind(
            room,
            ledgerID,
            ch.id,
            deviceID,
            ch.entity_type,
            ch.entity_id,
            ch.operation,
            ch.payload_json,
            ch.created_at
          )
          .run();
        acknowledged.push(ch.id);
      }

      const latest = await env.SYNC_DB.prepare(
        `SELECT MAX(seq) AS max_seq FROM sync_changes WHERE room_code = ? AND ledger_id = ?`
      )
        .bind(room, ledgerID)
        .first<{ max_seq: number | null }>();

      return json({
        acknowledged_change_ids: acknowledged,
        new_cursor: latest?.max_seq != null ? String(latest.max_seq) : null,
      });
    }

    if (request.method === "POST" && url.pathname === "/v1/sync/pull") {
      const body = (await request.json()) as PullBody;
      const room = (body.room_code || "").trim();
      const ledgerID = (body.ledger_id || "").trim().toUpperCase();
      const deviceID = (body.device_id || "").trim();
      if (!room || !ledgerID || !deviceID) {
        return json({ error: "invalid_pull_payload" }, 400);
      }

      const sinceSeq = body.since_cursor ? Number.parseInt(body.since_cursor, 10) || 0 : 0;
      const rows = await env.SYNC_DB.prepare(
        `SELECT seq, change_id, ledger_id, origin_device_id, entity_type, entity_id, operation, payload_json, created_at
         FROM sync_changes
         WHERE room_code = ? AND ledger_id = ? AND seq > ?
         ORDER BY seq ASC
         LIMIT 200`
      )
        .bind(room, ledgerID, sinceSeq)
        .all<{
          seq: number;
          change_id: string;
          ledger_id: string;
          origin_device_id: string;
          entity_type: string;
          entity_id: string;
          operation: string;
          payload_json: string;
          created_at: number;
        }>();

      const results = rows.results || [];
      const nextCursor = results.length > 0 ? String(results[results.length - 1].seq) : (body.since_cursor ?? null);
      const remoteChanges: OutboxChange[] = results
        .filter((r) => r.origin_device_id !== deviceID)
        .map((r) => ({
          id: r.change_id,
          ledger_id: r.ledger_id,
          entity_type: r.entity_type,
          entity_id: r.entity_id,
          operation: r.operation,
          payload_json: r.payload_json,
          created_at: r.created_at,
          attempt_count: 0,
        }));

      return json({
        remote_changes: remoteChanges,
        next_cursor: nextCursor,
      });
    }

    return json({ error: "not_found" }, 404);
  },
};
