import { SCOPES, type Scope } from './ontology.js';

/**
 * The scope and the view of Explore that this device used last. A cookie and no storage of the browser, because the
 * server draws the page with it, so nothing jumps after the start. It never holds a record.
 */
export const COOKIE = 'sjel-explore';
const VIEWS = ['graph', 'space', 'list'] as const;
export type Choice = { scope: Scope; view: (typeof VIEWS)[number] };

export function readChoice(value: string | undefined): Choice | undefined {
	const [scope, view] = (value ?? '').split('.');
	const known = { scope: SCOPES.find((one) => one === scope), view: VIEWS.find((one) => one === view) };
	return known.scope && known.view ? (known as Choice) : undefined;
}
export function keepChoice({ scope, view }: Choice): void {
	document.cookie = `${COOKIE}=${scope}.${view}; Path=/explore; Max-Age=31536000; SameSite=Strict`;
}
