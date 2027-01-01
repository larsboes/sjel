/** The colour of a thing in the 3D model, from the words of its record. English and German, because shops use both. */
type Row = [words: string, colour: string];

/** A wood names the surface better than the colour beside it: "walnut effect, brown". So the first list wins. */
const WOODS: Row[] = [
	['walnut|nu(?:ss|ß)baum', '#6f4c36'],
	['oak|eiche', '#c19a6b'],
	['birch|birke', '#dcc49c'],
	['beech|buche', '#cf9f72'],
	['pine(?!\\p{L})|kiefer', '#d9b27c'],
	['ash(?!\\p{L})|esche', '#d5c09c'],
	['teak', '#9a6238'],
	['bamboo|bambus', '#d3b073'],
	['rattan|wicker|cane(?!\\p{L})|korbgeflecht', '#c9a26d'],
	['mahogany|mahagoni|cherry|kirschbaum', '#8a4b32']
];
const PLAIN: Row[] = [
	['white|wei(?:ss|ß)', '#f6f5f1'],
	['cream|ivory|beige|sand(?!\\p{L})|creme', '#e3d7bf'],
	['black(?!out)|schwarz', '#26282a'],
	['anthracite|anthrazit|charcoal', '#3f4447'],
	['gr[ea]y|grau', '#9a9d9d'],
	['brown|braun', '#7a5740'],
	['red(?!\\p{L})|rot(?:e[rnms]?)?(?!\\p{L})', '#b2413a'],
	['orange', '#d98239'],
	['yellow|gelb|mustard|senf', '#dcb448'],
	['green(?!house)|grün|olive?n?(?!\\p{L})|sage|salbei', '#6f8f6a'],
	['turquoise|türkis|teal(?!\\p{L})|petrol', '#3d8583'],
	['blue|blau|navy', '#456a94'],
	['pink|rosa|rosé', '#dba5a8'],
	['purple|violet|lila|violett', '#84669b'],
	['brass|messing|gold', '#c2a15a'],
	['copper|kupfer', '#b4714c'],
	['steel|stahl|chrome|chrom|silver|silber|alumini?um', '#b9c0c2']
];
const ANY_WOOD: Row[] = [['wood|holz', '#b98a5c']];

/** A word may carry "light" or "dark" before it, and a German one may be joined to it. */
const SHADE = '(?<![\\p{L}])(?:(?<light>light|pale|hell)|(?<dark>dark|deep|dunk(?:el|l)))?(?:e[rnms]?)?[ -]?';
const LISTS = [WOODS, PLAIN, ANY_WOOD].map((rows) => rows.map(([words, colour]) => ({ find: new RegExp(`${SHADE}(?:${words})`, 'iu'), colour })));

const mix = (colour: string, other: number, share: number) =>
	`#${[1, 3, 5].map((i) => Math.round(parseInt(colour.slice(i, i + 2), 16) * (1 - share) + other * share).toString(16).padStart(2, '0')).join('')}`;

/** An empty text when the words name no colour. Then the thing keeps the look of its kind. */
export function tintOf(text: string): string {
	const exact = /#[\da-f]{6}(?![\da-f])/i.exec(text);
	if (exact) return exact[0].toLowerCase();
	for (const rows of LISTS) {
		const found = rows
			.flatMap(({ find, colour }) => {
				const match = find.exec(text);
				return match ? [{ at: match.index, colour, shade: match.groups! }] : [];
			})
			.sort((a, b) => a.at - b.at)[0];
		if (!found) continue;
		if (found.shade.light) return mix(found.colour, 255, 0.35);
		return found.shade.dark ? mix(found.colour, 0, 0.35) : found.colour;
	}
	return '';
}
