import {
	flag,
	integer,
	list,
	nullable,
	number,
	object,
	optional,
	text,
	type Of
} from '../shape.js';

const gap = object({ text });

const netWorth = object({
	as_of: text,
	complete: flag,
	total_eur: text,
	assets_eur: text,
	debts_eur: text,
	by_kind: list(
		object({
			kind: text,
			total_eur: text,
			share_pct: nullable(text)
		})
	),
	accounts: list(
		object({
			id: text,
			name: text,
			kind: text,
			value_eur: nullable(text),
			as_of: nullable(text),
			days_old: nullable(integer),
			source: text,
			stale: flag,
			institution: optional(nullable(text), null)
		})
	),
	gaps: list(object({ account: text, reason: text, text })),
	companies: list(
		object({
			name: text,
			value_eur: nullable(text),
			share_pct: nullable(text),
			gain_eur: nullable(text),
			positions: integer
		})
	),
	positions: list(
		object({
			name: text,
			isin: text,
			account: text,
			company: text,
			value_eur: nullable(text),
			gain_eur: nullable(text),
			share_pct: nullable(text)
		})
	),
	securities: optional(
		nullable(
			object({
				as_of: nullable(text),
				value_eur: text,
				cost_eur: nullable(text),
				accounts: list(text),
				missing: list(text)
			})
		),
		null
	)
});

const policy = object({
	ready: flag,
	blockers: list(text),
	decided: nullable(
		object({
			tolerable_loss_eur: text,
			review_by: text,
			reserve_eur: text,
			monthly_eur: text,
			targets: list(object({ name: text, weight_pct: text })),
			goals: list(object({ name: text, needed_by: text, amount_eur: nullable(text) }))
		})
	)
});

const risk = object({
	as_of: text,
	complete: flag,
	securities_eur: text,
	net_worth_eur: text,
	effective_holdings: nullable(text),
	companies: list(
		object({
			name: text,
			value_eur: text,
			share_pct: nullable(text),
			exposure_eur: text,
			exposure_pct: nullable(text),
			fund: flag
		})
	),
	derivatives: list(
		object({
			name: text,
			isin: text,
			company: text,
			value_eur: text,
			exposure_eur: text,
			leverage: text,
			knock_out_fall_pct: text,
			stale: flag
		})
	),
	crashes: list(
		object({
			fall_pct: text,
			securities_after_eur: text,
			loss_eur: text,
			loss_pct: nullable(text),
			net_worth_after_eur: text,
			knocked_out: list(text)
		})
	),
	single_falls: list(
		object({
			name: text,
			fall_pct: text,
			loss_eur: text,
			loss_pct: nullable(text),
			knocked_out: list(text)
		})
	),
	gaps: list(gap)
});

const rule = object({
	account: text,
	target_eur: text,
	have_eur: nullable(text),
	missing_eur: nullable(text)
});

const candle = object({
	start: text,
	low_eur: text,
	high_eur: text,
	close_eur: text,
	average_eur: nullable(text)
});

const guide = object({
	as_of: text,
	limit_pct: nullable(text),
	money: nullable(
		object({
			reserve: nullable(rule),
			keep: nullable(rule),
			liquid_eur: text,
			bills_eur: text,
			bills_exceed_keep: flag,
			free_eur: nullable(text)
		})
	),
	over_limit: optional(
		nullable(list(object({ company: text, exposure_pct: nullable(text) }))),
		null
	),
	positions: list(
		object({
			name: text,
			company: text,
			isin: text,
			certificate: flag,
			quantity: text,
			unit_eur: nullable(text),
			value_eur: nullable(text),
			cost_eur: nullable(text),
			gain_eur: nullable(text),
			exposure_pct: nullable(text),
			over_limit_eur: nullable(text),
			after_steps_pct: nullable(text),
			chart: object({
				name: text,
				price_eur: nullable(text),
				price_at: nullable(text),
				high_eur: nullable(text),
				low_eur: nullable(text),
				below_high_pct: nullable(text),
				averages: list(object({ weeks: integer, eur: text })),
				average_weeks: integer,
				knock_out_eur: nullable(text),
				weeks: list(candle),
				months: list(candle)
			}),
			trades: list(
				object({
					date: text,
					side: text,
					quantity: text,
					price_eur: text
				})
			),
			steps: list(
				object({
					when: text,
					price_eur: text,
					away_pct: nullable(text),
					quantity: nullable(text),
					unit_eur: nullable(text),
					proceeds_eur: nullable(text),
					gain_eur: nullable(text),
					state: text,
					reached: nullable(flag),
					note: nullable(text)
				})
			)
		})
	),
	gaps: list(gap)
});

const taxYear = object({
	year: integer,
	as_of: text,
	complete: flag,
	allowance_eur: nullable(text),
	ordered_eur: text,
	used_eur: text,
	unassigned_eur: nullable(text),
	institutions: list(
		object({
			name: text,
			interest_eur: nullable(text),
			dividends_eur: nullable(text),
			tax_booked_eur: nullable(text),
			income_to: nullable(text),
			order_eur: nullable(text),
			used_eur: nullable(text),
			left_eur: nullable(text),
			stock_loss_eur: nullable(text),
			other_loss_eur: nullable(text),
			status_as_of: nullable(text),
			months: list(
				object({
					month: text,
					interest_eur: text,
					dividends_eur: text
				})
			)
		})
	),
	gaps: list(object({ institution: nullable(text), text }))
});

const taxReturns = object({
	as_of: text,
	returns: list(
		object({
			year: integer,
			duty: text,
			state: text,
			next: nullable(text),
			filed_on: nullable(text),
			due: nullable(text),
			days_left: nullable(integer),
			voluntary_until: text,
			documents: list(object({ name: text, from: nullable(text), state: text })),
			missing: integer
		})
	)
});

const plan = object({
	as_of: text,
	from: text,
	decisions: list(
		object({
			id: text,
			title: text,
			state: text,
			due: nullable(text),
			days_left: nullable(integer),
			choice: nullable(text),
			note: nullable(text),
			options: list(
				object({
					name: text,
					recommended: flag,
					pros: list(text),
					cons: list(text)
				})
			)
		})
	),
	gaps: list(gap)
});

const overview = object({
	categories: optional(
		list(
			object({
				category: text,
				monthly_avg: text,
				total: text,
				change_pct: optional(nullable(text), null)
			})
		),
		[]
	),
	upcoming: optional(
		list(
			object({
				description: text,
				next_date: text,
				last_eur: text
			})
		),
		[]
	)
});

/** The last complete months for the chart. A month without rows is not in the ledger, which is not the same as zero. */
const year = list(object({ month: text, income: text, spending: text, net: text, rows: integer, statement_checked: flag }));

const shares = object({ unknown_pct: nullable(text), rows: list(object({ name: text, exposure_pct: nullable(text), isins: list(text) })) });

const allocation = object({
	/** What the securities depend on, with leverage. An older upload does not have it. */
	depends: optional(nullable(object({ sector: shares, region: shares, currency: shares })), null),
	as_of: text,
	securities_eur: text,
	unmapped_pct: nullable(text),
	drift_pp: nullable(text),
	classes: list(object({ name: text, target_pct: nullable(text), actual_pct: nullable(text), drift_pp: nullable(text) })),
	cost: object({ known_pct: nullable(text), known_annual_eur: nullable(text), weighted_pct: nullable(text) })
});

/** `rules-check`, `month-plan` and `sale-steps` of finance/. The Mac calculates and words them. */
const rules = object({
	as_of: text,
	rules: list(
		object({
			kind: text,
			state: text,
			/** Holds the text {limit} at the place of the limit. */
			rule: text,
			unit: text,
			value: nullable(text),
			limit: nullable(text),
			company: nullable(text),
			since: nullable(text),
			since_or_earlier: flag,
			note: nullable(text)
		})
	),
	not_set: list(object({ key: text, text, where: text }))
});

const month = object({
	as_of: text,
	missing: list(object({ key: text, text })),
	problems: list(text),
	gaps: list(text),
	amounts: nullable(
		object({
			monthly_eur: text,
			to_reserve_eur: text,
			to_invest_eur: text,
			fees_eur: text,
			unspent_eur: text,
			drift_before_pp: nullable(text),
			drift_after_pp: nullable(text),
			classes: list(object({ name: text, amount_eur: text, actual_pct: nullable(text), after_pct: text, target_pct: text }))
		})
	),
	unchecked: list(text),
	model: text
});

const sales = object({
	as_of: text,
	problem: nullable(text),
	model: text,
	positions: list(
		object({
			name: text,
			problem: nullable(text),
			notes: list(text),
			steps: list(
				object({
					share_pct: integer,
					proceeds_eur: text,
					gain_eur: text,
					tax_eur: text,
					after_tax_eur: text,
					order_left_eur: text,
					mix: list(object({ name: text, actual_pct: nullable(text), after_pct: text, target_pct: nullable(text) }))
				})
			)
		})
	)
});

/** `themes` of finance/: how a public fund moved when world shares fell. It holds no figure of the owner. */
const themes = object({
	as_of: nullable(text),
	model: text,
	years: integer,
	/** The month of the first figure in each `returns`, which holds hundredths of a percent a month. */
	first_month: nullable(text),
	base: nullable(object({ name: text, since: text, crashes: list(text), returns: list(integer) })),
	crashes: list(object({ name: text, from: text, to: text })),
	themes: list(
		object({
			key: text, name: text, stand_in: text, sector: nullable(text), region: nullable(text), since: text,
			crashes: list(nullable(text)), correlation: nullable(text),
			returns: list(nullable(integer))
		})
	),
	gaps: list(text)
});

const flows = {
	deposits: integer, withdrawals: integer, moved_in: integer, moved_out: integer,
	dividends: integer, interest: integer, fees: integer, taxes: integer, trades: integer, other: integer
};
const unitAdjustment = object({ factor: integer, extra: integer });
const brokerReturns = object({
	statements: optional(nullable(object({
		count: integer, latest: nullable(text), state: text, checked: nullable(text), attempt: nullable(text)
	})), null),
	reconciliation: optional(nullable(object({
		through: text, reviewed: nullable(text), posted: integer, implied: integer,
		changes: list(object({
			day: text, change: integer, gap: integer, taxes: integer, refunds: integer,
			interest: integer, remaining: integer, reviewed: flag, transfer: flag
		}))
	})), null),
	portfolio: optional(list(object({ day: text, broker: integer })), []),
	daily: optional(nullable(object({ day: text, state: text, stage: text })), null),
	estimates: optional(nullable(object({
		instruments: integer, priced: integer, missing_months: list(text),
		values: list(object({
			day: text, cash: integer, securities: integer,
			possible_basis: optional(nullable(unitAdjustment), null),
			verified_adjustments: optional(list(unitAdjustment), [])
		}))
	})), null),
	account: nullable(text), ready: flag, rejected_days: list(text),
	points: list(object({
		day: text, series: text, since: text, cash: integer, securities: integer, gain: nullable(integer),
		pairs: integer, unresolved: integer, continuous: flag, ...flows
	})),
	books: list(object({ source: text, months: list(object({ month: text, ...flows })) }))
});

export type BrokerReturns = Of<typeof brokerReturns>;

export const finance = object({
	schema_version: (value: unknown, path: string) => {
		if (value !== 1) throw new Error(`${path}: expected schema_version 1`);
		return 1 as const;
	},
	generated: text,
	broker_returns: optional(nullable(brokerReturns), null),
	net_worth: optional(nullable(netWorth), null),
	risk: optional(nullable(risk), null),
	guide: optional(nullable(guide), null),
	tax_year: optional(nullable(taxYear), null),
	tax_returns: optional(nullable(taxReturns), null),
	plan: optional(nullable(plan), null),
	policy: optional(nullable(policy), null),
	allocation: optional(nullable(allocation), null),
	overview: optional(nullable(overview), null),
	rules: optional(nullable(rules), null),
	month: optional(nullable(month), null),
	sales: optional(nullable(sales), null),
	themes: optional(nullable(themes), null),
	year: optional(nullable(year), null)
});

export type FinanceSnapshot = Of<typeof finance>;
export type FinanceNetWorth = Of<typeof netWorth>;
export type FinanceRisk = Of<typeof risk>;
export type FinanceGuide = Of<typeof guide>;
export type FinanceTaxReturn = Of<typeof taxReturns>['returns'][number];
export type FinanceRules = Of<typeof rules>;
export type FinanceMonth = Of<typeof month>;
export type FinanceSales = Of<typeof sales>;
export type FinanceThemes = Of<typeof themes>;
export type Depends = NonNullable<Of<typeof allocation>['depends']>;
export type FinanceYear = Of<typeof year>;
export type FinancePolicy = Of<typeof policy>;
export type GuidePosition = FinanceGuide['positions'][number];
export type NetWorthPosition = FinanceNetWorth['positions'][number];

/** One deduplicated holding row combining risk exposure, portfolio market value/gain, and guide price steps. */
export type UnifiedHolding = {
	name: string;
	fund: boolean;
	valueEur: string | null;
	exposureEur: string | null;
	exposurePct: string | null;
	sharePct: string | null;
	gainEur: string | null;
	leveragedExtra: number;
	reachedSteps: number;
	overLimit: boolean;
	positions: (NetWorthPosition & { accountName: string })[];
	guides: GuidePosition[];
};

const num = (value: string | null | undefined): number | null => {
	if (value == null || value === '') return null;
	const parsed = Number(value);
	return Number.isFinite(parsed) ? parsed : null;
};

/**
 * Merges `risk.companies`, `net_worth.companies`/`positions`, and `guide.positions`
 * into a single list so each company appears once instead of three times.
 */
export function mergeHoldings(
	snapshot: Pick<FinanceSnapshot, 'net_worth' | 'risk' | 'guide'>
): UnifiedHolding[] {
	const map = new Map<string, UnifiedHolding>();
	const accountNames = new Map(
		(snapshot.net_worth?.accounts ?? []).map((a) => [a.id, a.name])
	);

	const getOrCreate = (name: string): UnifiedHolding => {
		const key = name.toLowerCase();
		let entry = map.get(key);
		if (!entry) {
			entry = {
				name,
				fund: false,
				valueEur: null,
				exposureEur: null,
				exposurePct: null,
				sharePct: null,
				gainEur: null,
				leveragedExtra: 0,
				reachedSteps: 0,
				overLimit: false,
				positions: [],
				guides: []
			};
			map.set(key, entry);
		}
		return entry;
	};

	for (const company of snapshot.risk?.companies ?? []) {
		const entry = getOrCreate(company.name);
		entry.fund = company.fund;
		entry.valueEur = company.value_eur;
		entry.exposureEur = company.exposure_eur;
		entry.exposurePct = company.exposure_pct;
		entry.sharePct = company.share_pct;
		const val = num(company.value_eur) ?? 0;
		const exp = num(company.exposure_eur) ?? 0;
		entry.leveragedExtra = Math.max(0, exp - val);
	}

	for (const company of snapshot.net_worth?.companies ?? []) {
		const entry = getOrCreate(company.name);
		if (entry.valueEur == null) entry.valueEur = company.value_eur;
		if (entry.sharePct == null) entry.sharePct = company.share_pct;
		entry.gainEur = company.gain_eur;
	}

	for (const pos of snapshot.net_worth?.positions ?? []) {
		const entry = getOrCreate(pos.company);
		entry.positions.push({
			...pos,
			accountName: accountNames.get(pos.account) ?? pos.account
		});
	}

	// A partial snapshot can carry a limit breach without a chart or a portfolio row.
	for (const breach of snapshot.guide?.over_limit ?? []) {
		const entry = getOrCreate(breach.company);
		entry.overLimit = true;
		entry.exposurePct ??= breach.exposure_pct;
	}

	for (const guidePos of snapshot.guide?.positions ?? []) {
		const entry = getOrCreate(guidePos.company);
		entry.guides.push(guidePos);
		entry.reachedSteps += guidePos.steps.filter((s) => s.reached === true).length;
	}

	return [...map.values()].sort((a, b) => {
		const aScore = num(a.exposureEur) ?? num(a.valueEur) ?? 0;
		const bScore = num(b.exposureEur) ?? num(b.valueEur) ?? 0;
		return bScore - aScore;
	});
}
