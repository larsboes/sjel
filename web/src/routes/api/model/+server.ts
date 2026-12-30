import { model } from '#lib/server/records/model.js';

/** The kinds, links and actions. It holds no value of a record. */
export const GET = () => Response.json(model());
