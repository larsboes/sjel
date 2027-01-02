declare global {
	namespace App {
		interface Locals {
			/** The Tailscale login that passed the access check. */
			login: string;
		}
		interface PageState {
			/** The record that the page before deleted, for its undo. */
			deleted?: { name: string; batch: string };
			/** The search asked for a new trip, item or place. */
			create?: boolean;
			/** The name that the search already has for it. */
			name?: string;
		}
	}
}

export {};
