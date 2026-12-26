const money = new Intl.NumberFormat('en-GB', {
	style: 'currency',
	currency: 'EUR',
	trailingZeroDisplay: 'stripIfInteger'
});
export const euro = (amount: number) => money.format(amount);

/** `84 g`, `1.3 kg`. */
export const weight = (grams: number) =>
	grams >= 1000
		? `${(grams / 1000).toLocaleString('en-GB', { maximumFractionDigits: 1 })} kg`
		: `${grams} g`;
