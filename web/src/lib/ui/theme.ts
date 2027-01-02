import { SCREEN_AGENT } from '#lib/screens/embedded.js';

/** The theme choice, from the pattern in gatherings/packages/ui. Without a choice the device decides. */
export const THEMES = ['system', 'light', 'dark'] as const;
export type Theme = (typeof THEMES)[number];
const KEY = 'theme';

/** The body size of iOS at its usual setting. */
const IOS_BODY = 17;
/** The pages stay usable up to this size. iOS goes on to three times. */
const LARGEST_TEXT = 2;

/**
 * Safari has no `text-scale`, so this reads the text size of the iPhone from its own body style. Every size in the app is in
 * `rem`, so the root is enough. Somebody can change the setting while the page is away.
 */
const textSize = `if (CSS.supports('-webkit-touch-callout', 'none')) {
	const { style } = document.documentElement;
	const follow = () => {
		style.font = '-apple-system-body';
		const scale = Math.min(parseFloat(getComputedStyle(document.documentElement).fontSize) / ${IOS_BODY}, ${LARGEST_TEXT});
		style.font = '';
		if (scale > 0 && scale !== 1) style.fontSize = scale * 100 + '%';
	};
	follow();
	document.addEventListener('visibilitychange', follow);
}`;

const bootstrap = `try {
	const saved = localStorage.getItem(${JSON.stringify(KEY)});
	// Inside the Swift apps, the app decides.
	if ((saved === 'light' || saved === 'dark') && !navigator.userAgent.includes(${JSON.stringify(SCREEN_AGENT)})) document.documentElement.dataset.theme = saved;
} catch {}
${textSize}`;

/** `app.html` supplies the nonce. The script runs before the first paint, without a second request. */
export function injectThemeBootstrap({ html }: { html: string }): string {
	return html.replace('/* look-bootstrap */', bootstrap);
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
