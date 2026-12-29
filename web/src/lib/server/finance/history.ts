import type { Database } from 'bun:sqlite';
import type { FinanceSnapshot } from '../overview/finance.js';

/** What the securities were worth on one day, and what the units held on that day had cost. */
export type ValueDay = { day: string; value_eur: string; cost_eur: string | null; accounts: string };

/**
 * Keeps one line for the day on which a broker last valued the securities, not for the day of the upload.
 * So a week without broker data adds nothing. A later upload for the same day replaces the line.
 */
export function recordDay(db: Database, { net_worth }: FinanceSnapshot, now = new Date()): void {
	const line = net_worth?.securities;
	if (!line?.as_of || !line.accounts.length) return;
	db.query(
		`insert into securities_days values (?, ?, ?, ?, ?) on conflict (day) do update
		set value_eur = excluded.value_eur, cost_eur = excluded.cost_eur, accounts = excluded.accounts, saved_at = excluded.saved_at`
	).run(line.as_of, line.value_eur, line.cost_eur, JSON.stringify(line.accounts), now.toISOString());
}

export function valueHistory(db: Database): ValueDay[] {
	return db.query<ValueDay, []>('select day, value_eur, cost_eur, accounts from securities_days order by day').all();
}
