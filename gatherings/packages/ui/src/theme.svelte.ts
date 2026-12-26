import { createContext, onMount } from 'svelte';
import { readTheme, THEME_KEY, type Theme } from './theme.js';

type ThemePreference = {
	readonly preference: Theme;
	set(theme: Theme): void;
};

export const [useTheme, setThemeContext] = createContext<ThemePreference>();

export function provideTheme() {
	let preference = $state<Theme>('system');

	onMount(() => {
		preference = readTheme(document.documentElement.dataset.theme);
	});

	setThemeContext({
		get preference() {
			return preference;
		},
		set(theme) {
			preference = theme;
			const { dataset } = document.documentElement;
			if (theme === 'system') delete dataset.theme;
			else dataset.theme = theme;

			try {
				if (theme === 'system') localStorage.removeItem(THEME_KEY);
				else localStorage.setItem(THEME_KEY, theme);
			} catch {
				// If storage is unavailable, the current page can still change appearance.
			}
		}
	});
}
