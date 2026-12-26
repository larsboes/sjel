/** `1 project`, `2 projects`. */
export function counted(n: number, one: string, many = `${one}s`): string {
	return `${n.toLocaleString('en-GB')} ${n === 1 ? one : many}`;
}

/** The first names of a long list, such as `a, b, c and 4 more`. */
export function someOf(names: string[], limit = 3): string {
	if (names.length <= limit + 1) return names.join(', ');
	return `${names.slice(0, limit).join(', ')} and ${names.length - limit} more`;
}
