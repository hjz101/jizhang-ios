export interface LedgerRow {
  id: string;
  name: string;
  kind: string;
  currency_code: string;
}

export interface CategoryRow {
  id: string;
  ledger_id: string;
  name: string;
  direction: string;
}

export interface AccountRow {
  id: string;
  ledger_id: string;
  name: string;
  type: string;
}

export interface TransactionRow {
  id: string;
  ledger_id: string;
  kind: string;
  amount_minor: number;
  currency_code: string;
  occurred_at: number;
  account_id: string;
  category_id: string | null;
  merchant: string | null;
  note: string | null;
  spend_intent: string | null;
  tags_json: string | null;
}

export interface HoldingSummaryRow {
  id: string;
  symbol: string;
  name: string;
  asset_class: string;
  units_micros: number;
  avg_cost_micros: number;
  latest_price_micros: number;
}

export interface LoanSummaryRow {
  id: string;
  title: string;
  loan_type: string;
  remaining_principal_minor: number;
  annual_rate_bps: number;
  total_months: number;
  paid_months: number;
}

export interface DashboardDataset {
  sourceLabel: string;
  ledgers: LedgerRow[];
  categories: CategoryRow[];
  accounts: AccountRow[];
  transactions: TransactionRow[];
  holdings: HoldingSummaryRow[];
  loans: LoanSummaryRow[];
  hasSQLiteHandle: boolean;
}
