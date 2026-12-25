import React, { useMemo, useState } from 'react';
import {
  Cloud,
  Database,
  Download,
  FileSpreadsheet,
  Filter,
  Grid3X3,
  LayoutDashboard,
  Lock,
  Play,
  Search,
  Sparkles,
  Terminal,
  Upload,
} from 'lucide-react';
import {
  applyBatchCategoryInSQLite,
  buildDemoDataset,
  exportModifiedSQLite,
  exportRowsToCSV,
  extractDatasetFromSQLite,
  getActiveSQLiteDB,
  loadDatasetFromFile,
  pullFromSyncRelay,
  runSafeReadOnlySQL,
} from './dataLoader';
import type { DashboardDataset } from './types';

type TabKey = 'overview' | 'workbench' | 'pivot' | 'sql';

function fmtYuan(minor: number): string {
  return `¥${(minor / 100).toLocaleString('zh-CN', { minimumFractionDigits: 2, maximumFractionDigits: 2 })}`;
}

function toYearMonth(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}`;
}

function toDateStr(ms: number): string {
  const d = new Date(ms);
  return `${d.getFullYear()}-${String(d.getMonth() + 1).padStart(2, '0')}-${String(d.getDate()).padStart(2, '0')}`;
}

export default function App() {
  const [dataset, setDataset] = useState<DashboardDataset>(() => buildDemoDataset());
  const [activeTab, setActiveTab] = useState<TabKey>('overview');
  const [showConnectModal, setShowConnectModal] = useState(false);
  const [statusMsg, setStatusMsg] = useState<string | null>(null);
  const [errorMsg, setErrorMsg] = useState<string | null>(null);

  // Workbench filters & batch edit
  const [searchText, setSearchText] = useState('');
  const [kindFilter, setKindFilter] = useState<string>('all');
  const [categoryFilter, setCategoryFilter] = useState<string>('all');
  const [selectedIDs, setSelectedIDs] = useState<Set<string>>(new Set());
  const [batchCategoryID, setBatchCategoryID] = useState<string>('');

  // Cloud Sync Relay form
  const [relayURL, setRelayURL] = useState('');
  const [relayRoom, setRelayRoom] = useState('');
  const [relayLedgerID, setRelayLedgerID] = useState('');
  const [relayToken, setRelayToken] = useState('');
  const [relayE2EE, setRelayE2EE] = useState('');
  const [isPulling, setIsPulling] = useState(false);

  // SQL Lab
  const [sqlText, setSqlText] = useState(
    `SELECT COALESCE(merchant, '未填商户') AS 商户, ROUND(SUM(amount_minor)/100.0, 2) AS 支出元, COUNT(*) AS 笔数\nFROM transactions\nWHERE kind = 'expense' AND deleted_at IS NULL\nGROUP BY 商户\nORDER BY SUM(amount_minor) DESC\nLIMIT 20`
  );
  const [sqlResult, setSqlResult] = useState<{ columns: string[]; rows: string[][] } | null>(null);

  const categoryMap = useMemo(() => {
    const m = new Map<string, string>();
    dataset.categories.forEach((c) => m.set(c.id, c.name));
    return m;
  }, [dataset.categories]);

  const accountMap = useMemo(() => {
    const m = new Map<string, string>();
    dataset.accounts.forEach((a) => m.set(a.id, a.name));
    return m;
  }, [dataset.accounts]);

  const stats = useMemo(() => {
    let totalExpense = 0;
    let totalIncome = 0;
    const byMonth = new Map<string, { expense: number; income: number }>();
    const byCategory = new Map<string, number>();
    const byMerchant = new Map<string, { amount: number; count: number }>();

    for (const tx of dataset.transactions) {
      const ym = toYearMonth(tx.occurred_at);
      const entry = byMonth.get(ym) ?? { expense: 0, income: 0 };
      if (tx.kind === 'expense') {
        totalExpense += tx.amount_minor;
        entry.expense += tx.amount_minor;
        const cname = (tx.category_id && categoryMap.get(tx.category_id)) || '未分类';
        byCategory.set(cname, (byCategory.get(cname) ?? 0) + tx.amount_minor);
        const mname = tx.merchant?.trim() || '未填商户';
        const curM = byMerchant.get(mname) ?? { amount: 0, count: 0 };
        curM.amount += tx.amount_minor;
        curM.count += 1;
        byMerchant.set(mname, curM);
      } else if (tx.kind === 'income') {
        totalIncome += tx.amount_minor;
        entry.income += tx.amount_minor;
      }
      byMonth.set(ym, entry);
    }

    const months = Array.from(byMonth.entries()).sort((a, b) => a[0].localeCompare(b[0]));
    const categories = Array.from(byCategory.entries()).sort((a, b) => b[1] - a[1]);
    const merchants = Array.from(byMerchant.entries()).sort((a, b) => b[1].amount - a[1].amount).slice(0, 8);

    const holdingMarketMinor = dataset.holdings.reduce(
      (sum, h) => sum + Math.round((h.units_micros * h.latest_price_micros) / 1_000_000),
      0
    );
    const loanDebtMinor = dataset.loans.reduce((sum, l) => sum + l.remaining_principal_minor, 0);

    return {
      totalExpense,
      totalIncome,
      netSavings: totalIncome - totalExpense,
      savingsRate: totalIncome > 0 ? Math.round(((totalIncome - totalExpense) / totalIncome) * 100) : 0,
      months,
      categories,
      merchants,
      holdingMarketMinor,
      loanDebtMinor,
    };
  }, [dataset, categoryMap]);

  // Pivot Matrix: Category x Month
  const pivotData = useMemo(() => {
    const monthsSet = new Set<string>();
    const cellMap = new Map<string, number>();
    const catTotals = new Map<string, number>();

    for (const tx of dataset.transactions) {
      if (tx.kind !== 'expense') continue;
      const ym = toYearMonth(tx.occurred_at);
      const cat = (tx.category_id && categoryMap.get(tx.category_id)) || '未分类';
      monthsSet.add(ym);
      const key = `${cat}__${ym}`;
      cellMap.set(key, (cellMap.get(key) ?? 0) + tx.amount_minor);
      catTotals.set(cat, (catTotals.get(cat) ?? 0) + tx.amount_minor);
    }

    const months = Array.from(monthsSet).sort();
    const categories = Array.from(catTotals.entries())
      .sort((a, b) => b[1] - a[1])
      .map((x) => x[0]);
    const maxCell = Math.max(1, ...Array.from(cellMap.values()));

    return { months, categories, cellMap, catTotals, maxCell };
  }, [dataset.transactions, categoryMap]);

  const filteredTx = useMemo(() => {
    const q = searchText.trim().toLowerCase();
    return dataset.transactions.filter((tx) => {
      if (kindFilter !== 'all' && tx.kind !== kindFilter) return false;
      if (categoryFilter !== 'all' && (tx.category_id ?? 'uncat') !== categoryFilter) return false;
      if (q) {
        const hay = `${tx.merchant ?? ''} ${tx.note ?? ''} ${categoryMap.get(tx.category_id ?? '') ?? ''} ${accountMap.get(tx.account_id) ?? ''}`.toLowerCase();
        if (!hay.includes(q)) return false;
      }
      return true;
    });
  }, [dataset.transactions, searchText, kindFilter, categoryFilter, categoryMap, accountMap]);

  async function handleFileDrop(file: File) {
    setErrorMsg(null);
    setStatusMsg(null);
    try {
      const loaded = await loadDatasetFromFile(file);
      setDataset(loaded);
      setSelectedIDs(new Set());
      setStatusMsg(`已离线加载 ${file.name}（共 ${loaded.transactions.length} 笔流水，数据未离开本机）。`);
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : String(err));
    }
  }

  async function handleCloudPull(e: React.FormEvent) {
    e.preventDefault();
    setIsPulling(true);
    setErrorMsg(null);
    setStatusMsg(null);
    try {
      const loaded = await pullFromSyncRelay({
        baseURL: relayURL,
        roomCode: relayRoom,
        ledgerID: relayLedgerID,
        token: relayToken,
        e2eePassphrase: relayE2EE,
      });
      setDataset(loaded);
      setShowConnectModal(false);
      setStatusMsg(`云端同步拉取成功：共 ${loaded.transactions.length} 笔交易。`);
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : String(err));
    } finally {
      setIsPulling(false);
    }
  }

  function handleBatchRecategorize() {
    if (!selectedIDs.size || !batchCategoryID) return;
    const ids = Array.from(selectedIDs);
    const resolvedCat = batchCategoryID === 'uncat' ? null : batchCategoryID;
    if (dataset.hasSQLiteHandle && getActiveSQLiteDB()) {
      applyBatchCategoryInSQLite(ids, resolvedCat);
      setDataset(extractDatasetFromSQLite(getActiveSQLiteDB()!, dataset.sourceLabel));
    } else {
      setDataset((prev) => ({
        ...prev,
        transactions: prev.transactions.map((tx) =>
          selectedIDs.has(tx.id) ? { ...tx, category_id: resolvedCat } : tx
        ),
      }));
    }
    setSelectedIDs(new Set());
    setStatusMsg(`已批量更新 ${ids.length} 笔流水的分类。`);
  }

  function handleRunSQL() {
    setErrorMsg(null);
    try {
      setSqlResult(runSafeReadOnlySQL(sqlText));
    } catch (err) {
      setErrorMsg(err instanceof Error ? err.message : String(err));
    }
  }

  const maxMonthVal = Math.max(
    1,
    ...stats.months.map(([, v]) => Math.max(v.expense, v.income))
  );

  return (
    <div className="app-shell">
      <header className="topbar">
        <div className="brand">
          <div className="brand-dot" />
          <div>
            <h1>JiZhang 桌面财务工作台</h1>
            <p className="subtitle">{dataset.sourceLabel} · {dataset.transactions.length} 笔流水</p>
          </div>
        </div>

        <div className="topbar-actions">
          <label className="btn btn-primary" style={{ cursor: 'pointer' }}>
            <Upload size={15} />
            导入 .jizhangbackup / .sqlite
            <input
              type="file"
              accept=".jizhangbackup,.sqlite,.db,.zip"
              style={{ display: 'none' }}
              onChange={(e) => {
                const f = e.target.files?.[0];
                if (f) void handleFileDrop(f);
              }}
            />
          </label>
          <button className="btn btn-ghost" onClick={() => setShowConnectModal(true)}>
            <Cloud size={15} />
            连接云端 E2EE 中继
          </button>
          {dataset.hasSQLiteHandle && (
            <button className="btn btn-ghost" onClick={exportModifiedSQLite}>
              <Download size={15} />
              导出清洗后 SQLite
            </button>
          )}
        </div>
      </header>

      <nav className="tabbar">
        <button className={activeTab === 'overview' ? 'tab active' : 'tab'} onClick={() => setActiveTab('overview')}>
          <LayoutDashboard size={15} /> 大盘概览
        </button>
        <button className={activeTab === 'workbench' ? 'tab active' : 'tab'} onClick={() => setActiveTab('workbench')}>
          <FileSpreadsheet size={15} /> 流水与批量清洗
        </button>
        <button className={activeTab === 'pivot' ? 'tab active' : 'tab'} onClick={() => setActiveTab('pivot')}>
          <Grid3X3 size={15} /> 分类×月份透视表
        </button>
        <button className={activeTab === 'sql' ? 'tab active' : 'tab'} onClick={() => setActiveTab('sql')}>
          <Terminal size={15} /> 只读 SQL 实验室
        </button>
      </nav>

      {statusMsg && <div className="banner banner-ok">{statusMsg}</div>}
      {errorMsg && <div className="banner banner-err">{errorMsg}</div>}

      <main className="content">
        {activeTab === 'overview' && (
          <div className="stack">
            <div className="kpi-grid">
              <div className="glass-card kpi">
                <span>累计总支出</span>
                <strong className="neg">{fmtYuan(stats.totalExpense)}</strong>
              </div>
              <div className="glass-card kpi">
                <span>累计总收入</span>
                <strong className="pos">{fmtYuan(stats.totalIncome)}</strong>
              </div>
              <div className="glass-card kpi">
                <span>净结余（储蓄率 {stats.savingsRate}%）</span>
                <strong>{fmtYuan(stats.netSavings)}</strong>
              </div>
              <div className="glass-card kpi">
                <span>持仓市值 / 贷款剩余</span>
                <strong>{fmtYuan(stats.holdingMarketMinor)} / {fmtYuan(stats.loanDebtMinor)}</strong>
              </div>
            </div>

            <div className="two-col">
              <section className="glass-card">
                <h2>月度收支趋势对比</h2>
                <div className="bar-chart">
                  {stats.months.map(([ym, v]) => (
                    <div key={ym} className="bar-col">
                      <div className="bar-pair">
                        <div
                          className="bar bar-inc"
                          style={{ height: `${Math.max(4, (v.income / maxMonthVal) * 150)}px` }}
                          title={`收入 ${fmtYuan(v.income)}`}
                        />
                        <div
                          className="bar bar-exp"
                          style={{ height: `${Math.max(4, (v.expense / maxMonthVal) * 150)}px` }}
                          title={`支出 ${fmtYuan(v.expense)}`}
                        />
                      </div>
                      <span className="bar-label">{ym.slice(2)}</span>
                    </div>
                  ))}
                </div>
              </section>

              <section className="glass-card">
                <h2>分类支出排行</h2>
                <div className="rank-list">
                  {stats.categories.slice(0, 8).map(([name, amt]) => {
                    const pct = stats.totalExpense > 0 ? Math.round((amt / stats.totalExpense) * 100) : 0;
                    return (
                      <div key={name} className="rank-item">
                        <div className="rank-head">
                          <span>{name}</span>
                          <span>{fmtYuan(amt)} ({pct}%)</span>
                        </div>
                        <div className="progress-track">
                          <div className="progress-fill" style={{ width: `${pct}%` }} />
                        </div>
                      </div>
                    );
                  })}
                </div>
              </section>
            </div>

            <section className="glass-card">
              <h2>Top 消费商户榜</h2>
              <div className="merchant-grid">
                {stats.merchants.map(([name, info]) => (
                  <div key={name} className="merchant-pill">
                    <div>
                      <strong>{name}</strong>
                      <small>{info.count} 笔</small>
                    </div>
                    <span>{fmtYuan(info.amount)}</span>
                  </div>
                ))}
              </div>
            </section>
          </div>
        )}

        {activeTab === 'workbench' && (
          <section className="glass-card stack">
            <div className="toolbar-row">
              <div className="search-box">
                <Search size={15} />
                <input
                  placeholder="搜索商户、备注、分类、账户…"
                  value={searchText}
                  onChange={(e) => setSearchText(e.target.value)}
                />
              </div>
              <select value={kindFilter} onChange={(e) => setKindFilter(e.target.value)}>
                <option value="all">全部类型</option>
                <option value="expense">支出</option>
                <option value="income">收入</option>
                <option value="transfer">转账</option>
                <option value="refund">退款</option>
              </select>
              <select value={categoryFilter} onChange={(e) => setCategoryFilter(e.target.value)}>
                <option value="all">全部分类</option>
                <option value="uncat">未分类</option>
                {dataset.categories.map((c) => (
                  <option key={c.id} value={c.id}>{c.name}</option>
                ))}
              </select>
              <button
                className="btn btn-ghost"
                onClick={() =>
                  exportRowsToCSV(
                    ['日期', '类型', '分类', '账户', '商户', '金额(元)', '备注'],
                    filteredTx.map((t) => [
                      toDateStr(t.occurred_at),
                      t.kind,
                      (t.category_id && categoryMap.get(t.category_id)) || '未分类',
                      accountMap.get(t.account_id) ?? '',
                      t.merchant ?? '',
                      (t.amount_minor / 100).toFixed(2),
                      t.note ?? '',
                    ]),
                    `jizhang-export-${new Date().toISOString().slice(0, 10)}.csv`
                  )
                }
              >
                <Download size={14} /> 导出 CSV ({filteredTx.length})
              </button>
            </div>

            {selectedIDs.size > 0 && (
              <div className="batch-bar">
                <Filter size={14} />
                <span>已勾选 {selectedIDs.size} 笔流水</span>
                <select value={batchCategoryID} onChange={(e) => setBatchCategoryID(e.target.value)}>
                  <option value="">选择目标分类…</option>
                  <option value="uncat">清除分类</option>
                  {dataset.categories.map((c) => (
                    <option key={c.id} value={c.id}>{c.name}</option>
                  ))}
                </select>
                <button className="btn btn-primary" onClick={handleBatchRecategorize} disabled={!batchCategoryID}>
                  批量改分类
                </button>
              </div>
            )}

            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th style={{ width: 32 }}>
                      <input
                        type="checkbox"
                        checked={filteredTx.length > 0 && selectedIDs.size === filteredTx.length}
                        onChange={(e) =>
                          setSelectedIDs(e.target.checked ? new Set(filteredTx.map((t) => t.id)) : new Set())
                        }
                      />
                    </th>
                    <th>日期</th>
                    <th>类型</th>
                    <th>分类</th>
                    <th>商户</th>
                    <th>账户</th>
                    <th>意图</th>
                    <th className="num">金额</th>
                    <th>备注</th>
                  </tr>
                </thead>
                <tbody>
                  {filteredTx.slice(0, 300).map((tx) => (
                    <tr key={tx.id}>
                      <td>
                        <input
                          type="checkbox"
                          checked={selectedIDs.has(tx.id)}
                          onChange={(e) => {
                            const next = new Set(selectedIDs);
                            if (e.target.checked) next.add(tx.id);
                            else next.delete(tx.id);
                            setSelectedIDs(next);
                          }}
                        />
                      </td>
                      <td className="mono">{toDateStr(tx.occurred_at)}</td>
                      <td>{tx.kind}</td>
                      <td>{(tx.category_id && categoryMap.get(tx.category_id)) || '未分类'}</td>
                      <td>{tx.merchant || '-'}</td>
                      <td>{accountMap.get(tx.account_id) || '-'}</td>
                      <td>{tx.spend_intent || '-'}</td>
                      <td className={`num mono ${tx.kind === 'income' ? 'pos' : 'neg'}`}>
                        {tx.kind === 'income' ? '+' : '-'}{fmtYuan(tx.amount_minor)}
                      </td>
                      <td>{tx.note || '-'}</td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        )}

        {activeTab === 'pivot' && (
          <section className="glass-card stack">
            <h2>分类 × 月份 交叉支出热力透视表</h2>
            <div className="table-wrap">
              <table>
                <thead>
                  <tr>
                    <th>分类</th>
                    {pivotData.months.map((m) => (
                      <th key={m} className="num mono">{m}</th>
                    ))}
                    <th className="num">行合计</th>
                  </tr>
                </thead>
                <tbody>
                  {pivotData.categories.map((cat) => (
                    <tr key={cat}>
                      <td><strong>{cat}</strong></td>
                      {pivotData.months.map((m) => {
                        const v = pivotData.cellMap.get(`${cat}__${m}`) ?? 0;
                        const alpha = v > 0 ? 0.08 + (v / pivotData.maxCell) * 0.42 : 0;
                        return (
                          <td
                            key={m}
                            className="num mono"
                            style={{ background: v > 0 ? `rgba(59, 130, 246, ${alpha.toFixed(2)})` : 'transparent' }}
                          >
                            {v > 0 ? fmtYuan(v) : '-'}
                          </td>
                        );
                      })}
                      <td className="num mono"><strong>{fmtYuan(pivotData.catTotals.get(cat) ?? 0)}</strong></td>
                    </tr>
                  ))}
                </tbody>
              </table>
            </div>
          </section>
        )}

        {activeTab === 'sql' && (
          <section className="glass-card stack">
            <div className="toolbar-row" style={{ justifyContent: 'space-between' }}>
              <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
                <Database size={16} />
                <h2>本地 WASM SQLite 只读 SQL 实验室</h2>
              </div>
              <button className="btn btn-primary" onClick={handleRunSQL}>
                <Play size={14} /> 执行只读查询
              </button>
            </div>
            <textarea
              className="sql-editor"
              rows={5}
              value={sqlText}
              onChange={(e) => setSqlText(e.target.value)}
            />
            {sqlResult && (
              <div className="table-wrap">
                <table>
                  <thead>
                    <tr>
                      {sqlResult.columns.map((c) => (
                        <th key={c}>{c}</th>
                      ))}
                    </tr>
                  </thead>
                  <tbody>
                    {sqlResult.rows.map((r, i) => (
                      <tr key={i}>
                        {r.map((cell, j) => (
                          <td key={j} className="mono">{cell}</td>
                        ))}
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        )}
      </main>

      {showConnectModal && (
        <div className="modal-backdrop" onClick={() => setShowConnectModal(false)}>
          <form className="glass-card modal" onClick={(e) => e.stopPropagation()} onSubmit={handleCloudPull}>
            <div style={{ display: 'flex', alignItems: 'center', gap: 8 }}>
              <Lock size={16} />
              <h2>连接自建云端同步中继（支持 E2EE 本地解密）</h2>
            </div>
            <input required placeholder="中继地址（如 https://jizhang-sync.xxx.workers.dev）" value={relayURL} onChange={(e) => setRelayURL(e.target.value)} />
            <input required placeholder="空间邀请码（如 COUPLE-8848）" value={relayRoom} onChange={(e) => setRelayRoom(e.target.value)} />
            <input required placeholder="账本 UUID（从 iOS 邀请配置复制）" value={relayLedgerID} onChange={(e) => setRelayLedgerID(e.target.value)} />
            <input required type="password" placeholder="SYNC_AUTH_TOKEN" value={relayToken} onChange={(e) => setRelayToken(e.target.value)} />
            <input type="password" placeholder="E2EE 房间加密口令（若 iOS 开启了 E2EE 必填）" value={relayE2EE} onChange={(e) => setRelayE2EE(e.target.value)} />
            <div style={{ display: 'flex', justifyContent: 'flex-end', gap: 10 }}>
              <button type="button" className="btn btn-ghost" onClick={() => { setDataset(buildDemoDataset()); setShowConnectModal(false); }}>
                <Sparkles size={14} /> 切回演示数据
              </button>
              <button type="button" className="btn btn-ghost" onClick={() => setShowConnectModal(false)}>取消</button>
              <button type="submit" className="btn btn-primary" disabled={isPulling}>
                {isPulling ? '拉取并解密中…' : '拉取账本'}
              </button>
            </div>
          </form>
        </div>
      )}
    </div>
  );
}
