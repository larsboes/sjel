/**
 * The field table for the Swift apps. `bun src/lib/server/records/swift.ts` writes it into SjelKit, and a test fails
 * when the file is older than FIELDS.
 */
import { join } from 'node:path';
import { FIELDS, KINDS, type Field } from './fields.js';

export const SWIFT_FILE = join(import.meta.dir, '../../../../../sjel-kit/Sources/SjelKit/RecordFields.swift');

const text = (value: string) => JSON.stringify(value);
function line(name: string, { label, type, choices, of, unset, linked }: Field): string {
	const more = [
		choices && `choices: [${choices.map(text).join(', ')}]`,
		of && `of: .${of}`,
		unset !== undefined && `unset: ${text(unset)}`,
		linked && 'isLink: true'
	].filter(Boolean);
	return `            RecordField(${[text(name), text(label), `.${type}`, ...more].join(', ')}),`;
}

export function swiftFields(): string {
	const types = [...new Set(Object.values(FIELDS).flatMap((fields) => Object.values(fields).map(({ type }) => type)))].sort();
	return `// Generated from web/src/lib/server/records/fields.ts by swift.ts beside it. Do not edit.

/// The kinds that have one format in the web app. \`web/README.md#records\` owns the format and the API.
public enum RecordKind: String, Codable, Sendable, CaseIterable { case ${KINDS.join(', ')} }

/// One field that the owner can change.
public struct RecordField: Sendable, Equatable, Identifiable {
    /// What the web app accepts. \`check\` in \`edit.ts\` has the rules.
    public enum Kind: String, Sendable { case ${types.join(', ')} }

    public let name, label: String
    public let kind: Kind
    public let choices: [String]
    /// The kind of record that the value names by its ID.
    public let of: RecordKind?
    /// What the screens show for a record without the field.
    public let unset: String
    /// The value can be a link to a note. The screens show its name.
    public let isLink: Bool
    public var id: String { name }

    init(_ name: String, _ label: String, _ kind: Kind, choices: [String] = [], of: RecordKind? = nil, unset: String = "", isLink: Bool = false) {
        (self.name, self.label, self.kind, self.choices, self.of, self.unset, self.isLink) = (name, label, kind, choices, of, unset, isLink)
    }
}

extension RecordKind {
    /// In the order of the form.
    public var fields: [RecordField] { Self.table[self] ?? [] }

    private static let table: [RecordKind: [RecordField]] = [
${KINDS.map((kind) => `        .${kind}: [\n${Object.entries(FIELDS[kind]).map(([name, field]) => line(name, field)).join('\n')}\n        ]`).join(',\n')}
    ]
}
`;
}

if (import.meta.main) await Bun.write(SWIFT_FILE, swiftFields());
