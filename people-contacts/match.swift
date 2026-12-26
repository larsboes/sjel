// Match the exported vault contact details against the contacts on this Mac and, with --apply,
// write them. Apple Contacts shows the Google account's contacts and writes edits back to
// Google, so Google stays the place where contacts are managed (vault decision 2026-11-23).
//
// Input:  ~/.local/state/sjel/people-contacts/exported.json (from people_contacts.py export)
// Output: plan.json next to it. Without --apply nothing is written.
//
// Matching, first hit wins: a shared phone number, a shared email address, then the same
// full name. A name match that also has a conflicting birthday is reported, not changed.
// A matched contact only gains phones, emails and a birthday it does not have yet.
// Only the default container (set it to Google) is read and written.
//
// Run: swift match.swift [--skip "Note name"]... [--apply]

import Contacts
import Foundation

let state = FileManager.default.homeDirectoryForCurrentUser
    .appendingPathComponent(".local/state/sjel/people-contacts")
let apply = CommandLine.arguments.contains("--apply")
// --skip "Note name" (repeatable): records that exist in Google under another name.
let args = CommandLine.arguments
let skip = Set(args.indices.filter { args[$0] == "--skip" && $0 + 1 < args.count }.map { args[$0 + 1] })

struct Record { let note: String; let phones: [String]; let emails: [String]; let birthday: DateComponents? }

func normPhone(_ s: String) -> String {
    var d = s.filter { $0.isNumber || $0 == "+" }
    if d.hasPrefix("00") { d = "+" + d.dropFirst(2) }
    else if d.hasPrefix("0") { d = "+49" + d.dropFirst(1) }
    return d.filter { $0.isNumber }
}
func normName(_ s: String) -> String {
    s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
        .unicodeScalars.filter { CharacterSet.letters.contains($0) || $0 == " " }
        .map(String.init).joined().split(separator: " ").joined(separator: " ")
}
func parseDate(_ s: String) -> DateComponents? {
    let p = s.split(separator: "-").compactMap { Int($0) }
    guard p.count == 3 else { return nil }
    return DateComponents(year: p[0], month: p[1], day: p[2])
}

// Load the export.
let data = try Data(contentsOf: state.appendingPathComponent("exported.json"))
let raw = try JSONSerialization.jsonObject(with: data) as! [String: [String: Any]]
let records = raw.map { (file, v) in
    Record(note: String(file.dropLast(3)),
           phones: v["phones"] as? [String] ?? [],
           emails: v["emails"] as? [String] ?? [],
           birthday: (v["birthday"] as? String).flatMap(parseDate))
}.sorted { $0.note < $1.note }

// Load the contacts.
let store = CNContactStore()
let sem = DispatchSemaphore(value: 0)
var granted = false
store.requestAccess(for: .contacts) { ok, _ in granted = ok; sem.signal() }
sem.wait()
guard granted else { FileHandle.standardError.write("no access to Contacts: allow it in System Settings > Privacy & Security > Contacts\n".data(using: .utf8)!); exit(1) }

let keys: [CNKeyDescriptor] = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
    CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey,
    CNContactBirthdayKey, CNContactIdentifierKey].map { $0 as CNKeyDescriptor }
var contacts: [CNContact] = []
// Only the default container (the Google account). Other accounts hold copies and must not
// be matched or written, or an update could land on an iCloud copy instead of Google.
let target = store.defaultContainerIdentifier()
// unifyResults = false: the Google card itself, not a card unified with its iCloud link.
// Saving a unified card fails (NSCocoaErrorDomain 134092, seen 2026-11-23).
let request = CNContactFetchRequest(keysToFetch: keys)
request.predicate = CNContact.predicateForContactsInContainer(withIdentifier: target)
request.unifyResults = false
try store.enumerateContacts(with: request) { c, _ in contacts.append(c) }
let targetName = try store.containers(matching: CNContainer.predicateForContainers(withIdentifiers: [target])).first?.name ?? target

var byPhone: [String: Int] = [:], byEmail: [String: Int] = [:], byName: [String: [Int]] = [:]
for (i, c) in contacts.enumerated() {
    for p in c.phoneNumbers { let n = normPhone(p.value.stringValue); if n.count >= 6 { byPhone[n] = byPhone[n] ?? i } }
    for e in c.emailAddresses { byEmail[(e.value as String).lowercased()] = byEmail[(e.value as String).lowercased()] ?? i }
    let full = normName("\(c.givenName) \(c.familyName)")
    if !full.isEmpty { byName[full, default: []].append(i) }
}

// Plan.
var plan: [[String: Any]] = []
var counts = ["update": 0, "unchanged": 0, "create": 0, "review": 0]
let save = CNSaveRequest()
for r in records {
    if skip.contains(r.note) { continue }
    var hit: Int? = nil, how = ""
    for p in r.phones where hit == nil { if let i = byPhone[normPhone(p)] { hit = i; how = "phone" } }
    for e in r.emails where hit == nil { if let i = byEmail[e.lowercased()] { hit = i; how = "email" } }
    if hit == nil, let ids = byName[normName(r.note)] {
        if ids.count == 1 { hit = ids[0]; how = "name" }
        else { counts["review"]! += 1; plan.append(["note": r.note, "action": "review", "reason": "\(ids.count) contacts share this name"]); continue }
    }
    if let i = hit {
        let c = contacts[i]
        let havePhones = Set(c.phoneNumbers.map { normPhone($0.value.stringValue) })
        let haveEmails = Set(c.emailAddresses.map { ($0.value as String).lowercased() })
        let addPhones = r.phones.filter { !havePhones.contains(normPhone($0)) }
        let addEmails = r.emails.filter { !haveEmails.contains($0.lowercased()) }
        var addBirthday = false
        if let b = r.birthday {
            if let have = c.birthday {
                if have.month != b.month || have.day != b.day || (have.year != nil && have.year != b.year) {
                    counts["review"]! += 1
                    plan.append(["note": r.note, "action": "review", "reason": "birthday differs", "match": how, "contact": "\(c.givenName) \(c.familyName)"])
                    continue
                }
            } else { addBirthday = true }
        }
        if addPhones.isEmpty && addEmails.isEmpty && !addBirthday { counts["unchanged"]! += 1; continue }
        counts["update"]! += 1
        plan.append(["note": r.note, "action": "update", "match": how, "contact": "\(c.givenName) \(c.familyName)",
                     "add_phones": addPhones.count, "add_emails": addEmails.count, "add_birthday": addBirthday])
        if apply {
            let m = c.mutableCopy() as! CNMutableContact
            m.phoneNumbers += addPhones.map { CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0)) }
            m.emailAddresses += addEmails.map { CNLabeledValue(label: CNLabelHome, value: $0 as NSString) }
            if addBirthday { m.birthday = r.birthday }
            save.update(m)
        }
    } else {
        counts["create"]! += 1
        plan.append(["note": r.note, "action": "create", "phones": r.phones.count, "emails": r.emails.count, "birthday": r.birthday != nil])
        if apply {
            let m = CNMutableContact()
            let parts = r.note.split(separator: " ").map(String.init)
            m.givenName = parts.count > 1 ? parts.dropLast().joined(separator: " ") : r.note
            m.familyName = parts.count > 1 ? parts.last! : ""
            m.phoneNumbers = r.phones.map { CNLabeledValue(label: CNLabelPhoneNumberMobile, value: CNPhoneNumber(stringValue: $0)) }
            m.emailAddresses = r.emails.map { CNLabeledValue(label: CNLabelHome, value: $0 as NSString) }
            m.birthday = r.birthday
            save.add(m, toContainerWithIdentifier: target)
        }
    }
}

let out = try JSONSerialization.data(withJSONObject: plan, options: [.prettyPrinted, .sortedKeys])
try out.write(to: state.appendingPathComponent("plan.json"))
if apply { try store.execute(save) }
let containers = try store.containers(matching: nil).map { $0.name }
print("contacts in \(targetName): \(contacts.count) (all accounts: \(containers))")
print("vault records: \(records.count); \(counts)")
print(apply ? "applied" : "dry run, nothing written; plan: \(state.appendingPathComponent("plan.json").path)")
