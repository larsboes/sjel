/** The page of one room. Links to it are full page loads, because a page keeps the policy that it was loaded with. */
export const ROOM_ROUTE = '/rooms/[flat]/[stamp]';
/** Its trained splat. `v` in the address is the training, which is also the ETag. */
export const SPLAT_ROUTE = `${ROOM_ROUTE}/splat`;

/** The renderer for photoreal rooms has WebAssembly and starts its worker from a blob. No script from elsewhere, and no `eval`. */
export function roomPolicy(policy: string): string {
	return `${policy.replace(/script-src [^;]+/, "$& 'wasm-unsafe-eval'")}; worker-src 'self' blob:`;
}
