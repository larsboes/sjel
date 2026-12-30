import { SCREEN_AGENT } from '#lib/screens/embedded.js';

/** The theme choice, from the pattern in gatherings/packages/ui. Without a choice the device decides. */
export const THEMES = ['system', 'light', 'dark'] as const;
export type Theme = (typeof THEMES)[number];
const KEY = 'theme';

const bootstrap = `try {
	const saved = localStorage.getItem(${JSON.stringify(KEY)});
	// Inside the Swift apps, the app decides.
	if ((saved === 'light' || saved === 'dark') && !navigator.userAgent.includes(${JSON.stringify(SCREEN_AGENT)})) document.documentElement.dataset.theme = saved;
} catch {}`;

/** `app.html` supplies the nonce. The script runs before the first paint, without a second request. */
export function injectThemeBootstrap({ html }: { html: string }): string {
	return html.replace('/* theme-bootstrap */', bootstrap);
}

export function currentTheme(): Theme {
	return THEMES.find((theme) => theme === document.documentElement.dataset.theme) ?? 'system';
}

export function applyTheme(theme: Theme): void {
	const { dataset } = document.documentElement;
	if (theme === 'system') delete dataset.theme;
	else dataset.theme = theme;
	try {
		if (theme === 'system') localStorage.removeItem(KEY);
		else localStorage.setItem(KEY, theme);
	} catch {
		// Without storage the choice lasts until the page is closed.
	}
}
