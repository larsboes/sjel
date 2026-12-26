/** A request that the caller must change. The API answers with its status and message. */
export class RequestError extends Error {
	constructor(
		readonly status: number,
		message: string
	) {
		super(message);
	}
}

/** The bytes of a JSON body, up to `limit`. */
export async function readJsonBytes(request: Request, limit: number): Promise<Uint8Array> {
	const type = request.headers.get('content-type')?.split(';')[0]?.trim().toLowerCase();
	if (type !== 'application/json')
		throw new RequestError(415, 'Send the body as application/json.');
	return readBytes(request, limit);
}

/** The bytes of a body. Stops at `limit`, also when the request does not state its length. */
export async function readBytes(request: Request, limit: number): Promise<Uint8Array> {
	const tooLarge = () => new RequestError(413, `The body is larger than ${limit} bytes.`);
	if (Number(request.headers.get('content-length')) > limit) throw tooLarge();
	const chunks: Uint8Array[] = [];
	let size = 0;
	const reader = request.body?.getReader();
	while (reader) {
		const { done, value } = await reader.read();
		if (done) break;
		size += value.byteLength;
		if (size > limit) {
			await reader.cancel();
			throw tooLarge();
		}
		chunks.push(value);
	}
	return Buffer.concat(chunks);
}

export function parseJson(bytes: Uint8Array): unknown {
	try {
		return JSON.parse(new TextDecoder('utf-8', { fatal: true }).decode(bytes));
	} catch {
		throw new RequestError(400, 'The body is not valid JSON.');
	}
}

/** Runs a write and turns its known errors into an answer. */
export async function answer(work: () => Promise<unknown>): Promise<Response> {
	try {
		return Response.json(await work());
	} catch (error) {
		if (error instanceof RequestError)
			return Response.json({ error: error.message }, { status: error.status });
		throw error;
	}
}
