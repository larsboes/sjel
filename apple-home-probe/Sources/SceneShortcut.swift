import Foundation

enum SceneShortcut {
    // The Shortcuts file format is undocumented. See cider-cli's encode_scene_ref
    // and build_action for the observed scene reference and parameter keys:
    // https://docs.rs/cider-cli/latest/src/cider/sources/shortcuts.rs.html
    static func encode(home: UUID, scene: UUID) throws -> Data {
        // Protobuf length-delimited fields: field 4 is the scene UUID, 5 the home UUID.
        var reference = Data()
        for (field, id) in [(4, scene), (5, home)] {
            let bytes = withUnsafeBytes(of: id.uuid) { Data($0) }
            reference.append(UInt8((field << 3) | 2))
            reference.append(UInt8(bytes.count))
            reference.append(bytes)
        }
        let actionSet: [String: Any] = [
            "HMActionSetSerializedData": reference,
            "HMActionSetSerializedDictionaryProtocol": "ProtoBuf",
            "HMActionSetSerializedDictionaryVersion": "1.0",
        ]
        let trigger: [String: Any] = [
            "WFHFTriggerActionSetsBuilderParameterStateActionSets": [actionSet],
            "WFHFTriggerActionSetsBuilderParameterStateHome": home.uuidString,
        ]
        return try ShortcutFile.encode([
            ShortcutFile.action("is.workflow.actions.homeaccessory", [
                "UUID": UUID().uuidString,
                "WFHomeTriggerActionSets": trigger,
            ]),
        ])
    }
}

enum ShortcutFile {
    enum BuildError: LocalizedError {
        case invalidURL, invalidSensor, invalidAppIdentity

        var errorDescription: String? {
            switch self {
            case .invalidURL: "Provide an HTTP(S) page URL without credentials, query, or fragment."
            case .invalidSensor: "Provide a Home Assistant sensor entity ID."
            case .invalidAppIdentity: "Provide Sjel’s bundle identifier and Apple signing team."
            }
        }
    }

    static func openPage(_ url: String) throws -> Data {
        guard let parsed = URLComponents(string: url), let scheme = parsed.scheme?.lowercased(),
              ["http", "https"].contains(scheme), let host = parsed.host, !host.isEmpty,
              parsed.user == nil, parsed.password == nil, parsed.query == nil, parsed.fragment == nil else {
            throw BuildError.invalidURL
        }
        return try encode([action("is.workflow.actions.openurl", ["WFInput": url])])
    }

    static func homeAssistantSummary(_ sensor: String) throws -> Data {
        guard sensor.wholeMatch(of: #/sensor\.[a-z0-9_]+/#) != nil else { throw BuildError.invalidSensor }
        // Home Assistant Companion's App Store bundle and intent:
        // https://github.com/home-assistant/iOS/blob/main/Sources/Extensions/AppIntents/RenderTemplateAppIntent.swift
        // Leave the server to the companion's picker; server IDs are installation-local.
        let bundle = "io.robbie.HomeAssistant"
        let intent = "RenderTemplateAppIntent"
        let outputID = UUID().uuidString
        let render = action("\(bundle).\(intent)", [
            "UUID": outputID,
            "template": "{{ states('\(sensor)') }}",
            "AppIntentDescriptor": [
                "TeamIdentifier": "QMQYCKL255",
                "BundleIdentifier": bundle,
                "Name": "Home Assistant",
                "AppIntentIdentifier": intent,
                "ActionRequiresAppInstallation": true,
            ] as [String: Any],
        ])
        let display = action("is.workflow.actions.showresult", [
            "Text": textToken(["Type": "ActionOutput", "OutputUUID": outputID]),
        ])
        return try encode([render, display])
    }

    static func saveReel(bundle: String, team: String) throws -> Data {
        try sjelShareShortcut(
            bundle: bundle, team: team, intent: "SaveReelIntent", inputType: "WFURLContentItem",
            input: "link", prompt: "note"
        )
    }

    static func saveQuote(bundle: String, team: String) throws -> Data {
        try sjelShareShortcut(
            bundle: bundle, team: team, intent: "AddQuoteIntent", inputType: "WFStringContentItem",
            input: "quote", prompt: "attribution"
        )
    }

    private static func sjelShareShortcut(
        bundle: String, team: String, intent: String, inputType: String, input: String, prompt: String
    ) throws -> Data {
        guard bundle.wholeMatch(of: #/[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+/#) != nil,
              team.wholeMatch(of: #/[A-Z0-9]{10}/#) != nil else { throw BuildError.invalidAppIdentity }
        let save = action("\(bundle).\(intent)", [
            "UUID": UUID().uuidString,
            input: textToken(["Type": "ExtensionInput"]),
            prompt: textToken(["Type": "Ask"]),
            "ShowWhenRun": false,
            "AppIntentDescriptor": [
                "TeamIdentifier": team,
                "BundleIdentifier": bundle,
                "Name": "Sjel",
                "AppIntentIdentifier": intent,
            ],
        ])
        return try encode([save], types: ["ActionExtension"], inputs: [inputType])
    }

    private static func textToken(_ attachment: [String: String]) -> [String: Any] {
        [
            "WFSerializationType": "WFTextTokenString",
            "Value": ["string": "\u{FFFC}", "attachmentsByRange": ["{0, 1}": attachment]] as [String: Any],
        ]
    }

    fileprivate static func action(_ id: String, _ parameters: [String: Any]) -> [String: Any] {
        ["WFWorkflowActionIdentifier": id, "WFWorkflowActionParameters": parameters]
    }

    fileprivate static func encode(
        _ actions: [[String: Any]], types: [String] = ["NCWidget"], inputs: [String] = []
    ) throws -> Data {
        let minimumClientVersion = 900
        let workflow: [String: Any] = [
            "WFWorkflowActions": actions,
            "WFWorkflowClientVersion": "2607.0.3",
            "WFWorkflowMinimumClientVersion": minimumClientVersion,
            "WFWorkflowMinimumClientVersionString": String(minimumClientVersion),
            "WFWorkflowIcon": ["WFWorkflowIconStartColor": 4282601983, "WFWorkflowIconGlyphNumber": 61440],
            "WFWorkflowTypes": types,
            "WFQuickActionSurfaces": [],
            "WFWorkflowInputContentItemClasses": inputs,
            "WFWorkflowOutputContentItemClasses": [],
            "WFWorkflowImportQuestions": [],
            "WFWorkflowHasShortcutInputVariables": !inputs.isEmpty,
            "WFWorkflowHasOutputFallback": false,
        ]
        return try PropertyListSerialization.data(fromPropertyList: workflow, format: .binary, options: 0)
    }
}
