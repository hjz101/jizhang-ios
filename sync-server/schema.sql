CREATE TABLE IF NOT EXISTS sync_changes (
  seq INTEGER PRIMARY KEY AUTOINCREMENT,
  room_code TEXT NOT NULL,
  ledger_id TEXT NOT NULL,
  change_id TEXT NOT NULL UNIQUE,
  origin_device_id TEXT NOT NULL,
  entity_type TEXT NOT NULL,
  entity_id TEXT NOT NULL,
  operation TEXT NOT NULL,
  payload_json TEXT NOT NULL,
  created_at INTEGER NOT NULL
);

CREATE INDEX IF NOT EXISTS idx_sync_changes_room_ledger_seq
  ON sync_changes(room_code, ledger_id, seq);
