import initSqlJs, { type Database } from 'sql.js';
import { unzipSync } from 'fflate';
import { decryptE2EEPayload, isEncryptedPayload } from './e2ee';
import type {
  AccountRow,
  CategoryRow,
  DashboardDataset,
  HoldingSummaryRow,
  LedgerRow,
  LoanSummaryRow,
  TransactionRow,
} from './types';

let activeSQLiteDB: Database | null = null;

export function getActiveSQLiteDB(): Database | null {
  return activeSQLiteDB;
}

function rowsToObjects<T>(db: Database, sql: string): T[] {
  try {
    const res = db.exec(sql);
    if (!res.length) return [];
    const { columns, values } = res[0];
    return values.map((row) => {
      const obj: Record<string, unknown> = {};
      columns.forEach((col, i) => {
        obj[col] = row[i];
      });
      return obj as T;
    });
  } catch {
    return [];
  }
}

export async function loadDatasetFromFile(file: File): Promise<DashboardDataset> {
  const buf = new Uint8Array(await file.arrayBuffer());
  let sqliteBytes: Uint8Array = buf;

  // Detect ZIP magic header (PK\x03\x04) for .jizhangbackup or .zip
  if (buf.length >= 4 && buf[0] === 0x50 && buf[1] === 0x4b && buf[2] === 0x03 && buf[3] === 0x04) {
    const entries = unzipSync(buf);
    const dbKey = Object.keys(entries).find(
      (k) => k.endsWith('.sqlite') || k.endsWith('.db')
    );
    if (!dbKey) {
      throw new Error('压缩包内未找到 ledger.sqlite 数据库文件。');
    }
    sqliteBytes = entries[dbKey];
  }

  const SQL = await initSqlJs({
    locateFile: () => '/sql-wasm.wasm',
  });

  if (activeSQLiteDB) {
    activeSQLiteDB.close();
  }
  const db = new SQL.Database(sqliteBytes);
  activeSQLiteDB = db;

  return extractDatasetFromSQLite(db, `本地文件：${file.name}`);
}

export function extractDatasetFromSQLite(db: Database, sourceLabel: string): DashboardDataset {
  const ledgers = rowsToObjects<LedgerRow>(
    db,
    `SELECT id, name, kind, currency_code FROM ledgers WHERE deleted_at IS NULL ORDER BY created_at ASC`
  );
  const categories = rowsToObjects<CategoryRow>(
    db,
    `SELECT id, ledger_id, name, direction FROM categories WHERE deleted_at IS NULL ORDER BY sort_order ASC`
  );
  const accounts = rowsToObjects<AccountRow>(
    db,
    `SELECT id, ledger_id, name, type FROM accounts WHERE deleted_at IS NULL ORDER BY sort_order ASC`
  );
  const transactions = rowsToObjects<TransactionRow>(
    db,
    `SELECT id, ledger_id, kind, amount_minor, currency_code, occurred_at, account_id, category_id, merchant, note, spend_intent, tags_json
     FROM transactions
     WHERE deleted_at IS NULL
     ORDER BY occurred_at DESC`
  );
  const holdings = rowsToObjects<HoldingSummaryRow>(
    db,
    `SELECT id, symbol, name, asset_class, units_micros, avg_cost_micros, latest_price_micros
     FROM investment_holdings WHERE is_archived = 0`
  );
  const loans = rowsToObjects<LoanSummaryRow>(
    db,
    `SELECT id, title, loan_type, remaining_principal_minor, annual_rate_bps, total_months, paid_months
     FROM loan_mortgages WHERE is_archived = 0`
  );

  return {
    sourceLabel,
    ledgers,
    categories,
    accounts,
    transactions,
    holdings,
    loans,
    hasSQLiteHandle: true,
  };
}

export function applyBatchCategoryInSQLite(txIDs: string[], newCategoryID: string | null): void {
  if (!activeSQLiteDB || !txIDs.length) return;
  const now = Date.now();
  const stmt = activeSQLiteDB.prepare(
    `UPDATE transactions SET category_id = ?, updated_at = ? WHERE id = ?`
  );
  for (const id of txIDs) {
    stmt.run([newCategoryID, now, id]);
  }
  stmt.free();
}

export function exportModifiedSQLite(): void {
  if (!activeSQLiteDB) return;
  const bytes = activeSQLiteDB.export();
  const copy = new Uint8Array(bytes.length);
  copy.set(bytes);
  const blob = new Blob([copy.buffer], { type: 'application/x-sqlite3' });
  triggerDownload(blob, `ledger-cleaned-${new Date().toISOString().slice(0, 10)}.sqlite`);
}

export function runSafeReadOnlySQL(rawSQL: string): { columns: string[]; rows: string[][] } {
  if (!activeSQLiteDB) {
    throw new Error('请先拖入本地 .jizhangbackup 或 .sqlite 文件以启用 SQL 实验室。');
  }
  const sql = rawSQL.trim().replace(/;+\s*$/, '');
  if (!sql) throw new Error('请输入 SQL 查询。');
  if (sql.includes(';') || sql.includes('--') || sql.includes('/*')) {
    throw new Error('安全沙盒拦截：禁止分号多语句或注释。');
  }
  const upper = sql.toUpperCase();
  if (!upper.startsWith('SELECT') && !upper.startsWith('WITH')) {
    throw new Error('安全沙盒拦截：仅允许 SELECT / WITH 只读查询。');
  }
  const forbidden = /\b(INSERT|UPDATE|DELETE|DROP|ALTER|CREATE|REPLACE|PRAGMA|ATTACH|DETACH|VACUUM)\b/i;
  if (forbidden.test(sql)) {
    throw new Error('安全沙盒拦截：检测到写操作或危险指令。');
  }

  const res = activeSQLiteDB.exec(`SELECT * FROM (${sql}) LIMIT 300`);
  if (!res.length) return { columns: [], rows: [] };
  return {
    columns: res[0].columns,
    rows: res[0].values.map((r) => r.map((v) => (v == null ? '-' : String(v)))),
  };
}

export async function pullFromSyncRelay(params: {
  baseURL: string;
  roomCode: string;
  ledgerID: string;
  token: string;
  e2eePassphrase?: string;
}): Promise<DashboardDataset> {
  const base = params.baseURL.trim().replace(/\/+$/, '');
  const resp = await fetch(`${base}/v1/sync/pull`, {
    method: 'POST',
    headers: {
      'content-type': 'application/json',
      authorization: `Bearer ${params.token.trim()}`,
      'x-room-code': params.roomCode.trim(),
      'x-device-id': 'web-dashboard-readonly',
    },
    body: JSON.stringify({
      room_code: params.roomCode.trim(),
      ledger_id: params.ledgerID.trim().toUpperCase(),
      device_id: 'web-dashboard-readonly',
      since_cursor: null,
    }),
  });

  if (!resp.ok) {
    throw new Error(`同步服务器返回 HTTP ${resp.status}`);
  }
  const data = (await resp.json()) as {
    remote_changes: Array<{
      entity_type: string;
      entity_id: string;
      payload_json: string;
    }>;
  };

  const ledgerMap = new Map<string, LedgerRow>();
  const categoryMap = new Map<string, CategoryRow>();
  const accountMap = new Map<string, AccountRow>();
  const txMap = new Map<string, TransactionRow>();

  for (const ch of data.remote_changes || []) {
    let raw = ch.payload_json;
    if (isEncryptedPayload(raw)) {
      if (!params.e2eePassphrase?.trim()) {
        throw new Error('远端数据已启用端到端加密（E2EE），请填写房间加密口令。');
      }
      raw = await decryptE2EEPayload(raw, params.e2eePassphrase.trim(), params.roomCode.trim());
    }
    const obj = JSON.parse(raw);
    if (obj.deleted_at != null) {
      if (ch.entity_type === 'transaction') txMap.delete(ch.entity_id);
      continue;
    }
    if (ch.entity_type === 'ledger') ledgerMap.set(obj.id, obj);
    else if (ch.entity_type === 'category') categoryMap.set(obj.id, obj);
    else if (ch.entity_type === 'account') accountMap.set(obj.id, obj);
    else if (ch.entity_type === 'transaction') txMap.set(obj.id, obj);
  }

  activeSQLiteDB = null;
  return {
    sourceLabel: `云端中继：${params.roomCode} (${params.e2eePassphrase ? 'E2EE 已解密' : '明文'})`,
    ledgers: Array.from(ledgerMap.values()),
    categories: Array.from(categoryMap.values()),
    accounts: Array.from(accountMap.values()),
    transactions: Array.from(txMap.values()).sort((a, b) => b.occurred_at - a.occurred_at),
    holdings: [],
    loans: [],
    hasSQLiteHandle: false,
  };
}

export function buildDemoDataset(): DashboardDataset {
  activeSQLiteDB = null;
  const ledgerID = 'DEMO-LEDGER-001';
  const categories: CategoryRow[] = [
    { id: 'c-food', ledger_id: ledgerID, name: '餐饮', direction: 'expense' },
    { id: 'c-shop', ledger_id: ledgerID, name: '购物', direction: 'expense' },
    { id: 'c-house', ledger_id: ledgerID, name: '住房', direction: 'expense' },
    { id: 'c-trans', ledger_id: ledgerID, name: '交通', direction: 'expense' },
    { id: 'c-fun', ledger_id: ledgerID, name: '娱乐', direction: 'expense' },
    { id: 'c-sal', ledger_id: ledgerID, name: '工资', direction: 'income' },
  ];
  const accounts: AccountRow[] = [
    { id: 'a-wx', ledger_id: ledgerID, name: '微信零钱', type: 'digital_wallet' },
    { id: 'a-zfb', ledger_id: ledgerID, name: '支付宝', type: 'digital_wallet' },
    { id: 'a-ccb', ledger_id: ledgerID, name: '建设银行储蓄卡', type: 'debit_card' },
  ];

  const merchants: Array<[string, string, number, string]> = [
    ['山姆会员商店', 'c-shop', 68900, 'essential'],
    ['美团外卖', 'c-food', 4850, 'impulse'],
    ['瑞幸咖啡', 'c-food', 1990, 'joy'],
    ['滴滴出行', 'c-trans', 3600, 'essential'],
    ['自如房租', 'c-house', 420000, 'essential'],
    ['海底捞火锅', 'c-food', 26800, 'social'],
    ['Steam 游戏', 'c-fun', 19800, 'joy'],
    ['京东自营', 'c-shop', 32900, 'essential'],
  ];

  const transactions: TransactionRow[] = [];
  const baseDate = new Date('2026-12-20T12:00:00+08:00');
  let seq = 1;
  for (let mOffset = 0; mOffset < 6; mOffset++) {
    const d = new Date(baseDate);
    d.setMonth(d.getMonth() - mOffset);
    transactions.push({
      id: `tx-inc-${seq++}`,
      ledger_id: ledgerID,
      kind: 'income',
      amount_minor: 1850000,
      currency_code: 'CNY',
      occurred_at: d.getTime(),
      account_id: 'a-ccb',
      category_id: 'c-sal',
      merchant: '公司发薪',
      note: '月度实发工资',
      spend_intent: null,
      tags_json: '["工资"]',
    });

    for (const [idx, [merchant, catId, amt, intent]] of merchants.entries()) {
      const td = new Date(d);
      td.setDate(Math.max(1, 25 - idx * 3));
      const jitter = Math.round(amt * (0.85 + ((mOffset + idx) % 4) * 0.1));
      transactions.push({
        id: `tx-exp-${seq++}`,
        ledger_id: ledgerID,
        kind: 'expense',
        amount_minor: jitter,
        currency_code: 'CNY',
        occurred_at: td.getTime(),
        account_id: idx % 2 === 0 ? 'a-wx' : 'a-zfb',
        category_id: catId,
        merchant,
        note: intent === 'impulse' ? '深夜加餐' : null,
        spend_intent: intent,
        tags_json: idx === 0 ? '["超市","囤货"]' : null,
      });
    }
  }

  return {
    sourceLabel: '内置 6 个月演示账本',
    ledgers: [{ id: ledgerID, name: '个人主账本（演示）', kind: 'personal', currency_code: 'CNY' }],
    categories,
    accounts,
    transactions: transactions.sort((a, b) => b.occurred_at - a.occurred_at),
    holdings: [
      { id: 'h1', symbol: '510300', name: '沪深300 ETF', asset_class: 'etf', units_micros: 20000000, avg_cost_micros: 38500, latest_price_micros: 42100 },
      { id: 'h2', symbol: 'AU9999', name: '积存金', asset_class: 'gold', units_micros: 500000, avg_cost_micros: 5800000, latest_price_micros: 6350000 },
    ],
    loans: [
      { id: 'l1', title: '首套房商贷', loan_type: 'mortgage_commercial', remaining_principal_minor: 85000000, annual_rate_bps: 345, total_months: 360, paid_months: 24 },
    ],
    hasSQLiteHandle: false,
  };
}

export function exportRowsToCSV(headers: string[], rows: string[][], filename: string): void {
  const esc = (v: string) => `"${v.replace(/"/g, '""')}"`;
  const csv = [headers.map(esc).join(','), ...rows.map((r) => r.map(esc).join(','))].join('\r\n');
  const blob = new Blob(['\uFEFF' + csv], { type: 'text/csv;charset=utf-8;' });
  triggerDownload(blob, filename);
}

function triggerDownload(blob: Blob, filename: string): void {
  const url = URL.createObjectURL(blob);
  const a = document.createElement('a');
  a.href = url;
  a.download = filename;
  document.body.appendChild(a);
  a.click();
  a.remove();
  URL.revokeObjectURL(url);
}
