// Generated from web/src/lib/server/records/fields.ts by swift.ts beside it. Do not edit.

/// The kinds that have one format in the web app. `web/README.md#records` owns the format and the API.
public enum RecordKind: String, Codable, Sendable, CaseIterable { case items, places, people, tasks, goals, pins, events, outfits, projects, hours, reading, applications, books, recipes }

/// One field that the owner can change.
public struct RecordField: Sendable, Hashable, Identifiable {
    /// What the web app accepts. `check` in `edit.ts` has the rules.
    public enum Kind: String, Sendable { case address, choice, date, days, links, list, long, moment, number, offset, picture, point, ranges, record, records, shelf, text, time, whole, word, words, year }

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
        .items: [
            RecordField("status", "State", .choice, choices: ["owned", "wishlist", "retired"], unset: "owned"),
            RecordField("category", "Kind", .word, unset: "other"),
            RecordField("summary", "Summary", .long),
            RecordField("brand", "Brand", .text),
            RecordField("model", "Model", .text),
            RecordField("size", "Size", .text),
            RecordField("color", "Colour", .text),
            RecordField("material", "Material", .text),
            RecordField("quantity", "Number owned", .whole),
            RecordField("barcode", "Barcode", .text),
            RecordField("width_cm", "Width", .whole),
            RecordField("depth_cm", "Depth", .whole),
            RecordField("height_cm", "Height", .whole),
            RecordField("location", "Room", .text, isLink: true),
            RecordField("container", "Shelf", .shelf, isLink: true),
            RecordField("scan_object", "Object in a room scan", .text),
            RecordField("packable", "Packs", .choice, choices: ["", "ultralight", "compact", "medium", "bulky", "yes", "no"]),
            RecordField("pack_location", "Bag", .choice, choices: ["", "wearing", "carry-on", "main", "checked"]),
            RecordField("weight_g", "Weight", .whole),
            RecordField("trip_types", "Kinds of trip", .words),
            RecordField("added", "Added on", .date),
            RecordField("purchased_at", "Bought on", .date),
            RecordField("price_eur", "Price in euros", .number),
            RecordField("purchase_decision", "Decision", .text),
            RecordField("next", "Next step", .text),
            RecordField("priority", "Buy next", .whole),
            RecordField("shop_url", "Shop", .address),
            RecordField("compare_url", "Compare", .address),
            RecordField("picture", "Picture", .picture),
            RecordField("picture_source", "Picture from", .address),
        ],
        .places: [
            RecordField("summary", "Summary", .long),
            RecordField("kind", "Kind", .word),
            RecordField("status", "State", .word),
            RecordField("coordinates", "Position (latitude, longitude)", .point),
            RecordField("neighborhood", "Neighbourhood", .text),
            RecordField("city", "City", .text),
            RecordField("country", "Country", .text),
            RecordField("url", "Website", .address),
            RecordField("google_cid", "Google Maps CID", .text),
            RecordField("google_url", "Google Maps", .address),
            RecordField("osm_url", "OpenStreetMap source", .address),
            RecordField("duration", "Time to plan", .text),
            RecordField("cost", "Cost", .text),
            RecordField("rating", "Rating", .number),
        ],
        .people: [
            RecordField("summary", "Summary", .long),
            RecordField("relation", "Relation", .text),
            RecordField("company", "Company", .text),
            RecordField("role", "Role", .text),
            RecordField("home_base", "Lives in", .text, isLink: true),
            RecordField("can_host", "I can stay there", .choice, choices: ["", "yes", "ask", "no"]),
            RecordField("coordinates", "Position (latitude, longitude)", .point),
            RecordField("last_contact", "Last contact", .date),
            RecordField("interests", "Interests", .list),
            RecordField("skills", "Skills", .list),
            RecordField("linkedin", "LinkedIn", .address),
        ],
        .tasks: [
            RecordField("status", "State", .choice, choices: ["idea", "open", "doing", "done", "cancelled"], unset: "open"),
            RecordField("project", "Project", .text),
            RecordField("priority", "Priority", .choice, choices: ["now", "soon", "later"], unset: "later"),
            RecordField("due", "Due", .date),
            RecordField("repeat", "Repeats", .choice, choices: ["", "daily", "weekly", "monthly", "yearly"]),
            RecordField("remind_at", "Remind me", .moment),
            RecordField("remind_place", "Remind me at", .record, of: .places),
            RecordField("minutes", "Minutes to plan", .whole),
            RecordField("closed_on", "Closed on", .date),
            RecordField("goal", "Goal", .record, of: .goals),
            RecordField("url", "Link", .address),
            RecordField("summary", "Summary", .long),
        ],
        .goals: [
            RecordField("status", "State", .choice, choices: ["open", "done", "dropped"], unset: "open"),
            RecordField("focus", "In focus", .choice, choices: ["no", "yes"], unset: "no"),
            RecordField("area", "Area", .word),
            RecordField("by", "Until the end of", .year),
            RecordField("target_eur", "Funding target in euros (optional)", .number),
            RecordField("why", "Why", .long),
            RecordField("done_when", "Done when", .long),
            RecordField("cover", "Picture", .record, of: .pins),
            RecordField("pins", "From the board", .records, of: .pins),
            RecordField("links", "Belongs to", .links),
        ],
        .pins: [
            RecordField("area", "Area", .word),
            RecordField("why", "Why", .long),
            RecordField("picture", "Picture", .picture),
            RecordField("line", "Line", .long),
            RecordField("url", "Link", .address),
            RecordField("x", "From the left", .offset),
            RecordField("y", "From the top", .offset),
            RecordField("width", "Width", .whole),
            RecordField("height", "Height", .whole),
            RecordField("order", "Order", .whole),
        ],
        .events: [
            RecordField("verdict", "Verdict", .choice, choices: ["", "go", "maybe", "not"]),
            RecordField("kind", "Kind", .word),
            RecordField("day", "Day", .date),
            RecordField("time", "Starts at", .time),
            RecordField("end_day", "Last day", .date),
            RecordField("end_time", "Ends at", .time),
            RecordField("venue", "Venue", .text),
            RecordField("city", "City", .text),
            RecordField("country", "Country", .text),
            RecordField("coordinates", "Position (latitude, longitude)", .point),
            RecordField("price", "Price", .text),
            RecordField("url", "Link", .address),
            RecordField("reason", "Reason", .long),
            RecordField("summary", "Summary", .long),
        ],
        .outfits: [
            RecordField("pieces", "Pieces", .records, of: .items),
            RecordField("occasion", "Occasion", .word),
            RecordField("planned", "Planned for", .date),
            RecordField("worn", "Worn on", .days),
            RecordField("summary", "Summary", .long),
        ],
        .projects: [
            RecordField("status", "State", .choice, choices: ["open", "waiting", "later", "done", "dropped"], unset: "open"),
            RecordField("priority", "Priority", .choice, choices: ["1", "2", "3"]),
            RecordField("next", "Next step", .text),
            RecordField("due", "Due", .date),
            RecordField("goal", "Goal", .record, of: .goals),
            RecordField("repository", "Repository", .text),
            RecordField("links", "Belongs to", .links),
            RecordField("summary", "Summary", .long),
        ],
        .hours: [
            RecordField("weekday", "Every", .choice, choices: ["", "mon", "tue", "wed", "thu", "fri", "sat", "sun"]),
            RecordField("date", "Only on", .date),
            RecordField("work", "Work", .ranges),
            RecordField("free", "Free", .ranges),
        ],
        .reading: [
            RecordField("url", "Link", .address),
            RecordField("reason", "Why save this?", .long),
            RecordField("status", "State", .choice, choices: ["unread", "kept", "dismissed"], unset: "unread"),
        ],
        .applications: [
            RecordField("status", "State", .choice, choices: ["idea", "drafting", "submitted", "accepted", "rejected", "ineligible", "withdrawn", "expired"], unset: "idea"),
            RecordField("kind", "Kind", .choice, choices: ["", "programme", "scholarship", "fellowship", "grant", "job", "talk"]),
            RecordField("provider", "Provider", .text),
            RecordField("deadline", "Deadline", .date),
            RecordField("next", "Next step", .text),
            RecordField("submitted_on", "Submitted on", .date),
            RecordField("starts", "Starts on", .date),
            RecordField("value_eur", "Value in euros", .number),
            RecordField("fit", "Fit, from 1 to 10", .whole),
            RecordField("goal", "Goal", .record, of: .goals),
            RecordField("url", "Link", .address),
            RecordField("summary", "Summary", .long),
        ],
        .books: [
            RecordField("status", "State", .choice, choices: ["want", "reading", "read", "stopped"], unset: "want"),
            RecordField("author", "Author", .text),
            RecordField("started", "Started on", .date),
            RecordField("finished", "Finished on", .date),
            RecordField("rating", "Rating, from 1 to 5", .whole),
            RecordField("idea", "The idea that I carry", .long),
            RecordField("goal", "Goal", .record, of: .goals),
            RecordField("url", "Link", .address),
            RecordField("summary", "Summary", .long),
        ],
        .recipes: [
            RecordField("category", "Category", .text),
            RecordField("servings", "Servings", .text),
            RecordField("ingredients", "Ingredients", .long),
            RecordField("source", "Source", .text),
            RecordField("url", "Source link", .address),
            RecordField("picture", "Picture", .picture),
            RecordField("summary", "Summary", .long),
        ]
    ]
}
