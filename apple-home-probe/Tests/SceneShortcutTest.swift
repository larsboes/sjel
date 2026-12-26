import Foundation

@main
struct SceneShortcutTest {
    static func main() throws {
        let scene = UUID(uuidString: "00112233-4455-6677-8899-AABBCCDDEEFF")!
        let home = UUID(uuidString: "FEDCBA98-7654-3210-FEDC-BA9876543210")!
        let data = try SceneShortcut.encode(home: home, scene: scene)
        var format = PropertyListSerialization.PropertyListFormat.xml
        let workflow = try PropertyListSerialization.propertyList(from: data, options: [], format: &format) as! [String: Any]
        precondition(format == .binary)
        let actions = workflow["WFWorkflowActions"] as! [[String: Any]]
        precondition(actions.count == 1)
        precondition(actions[0]["WFWorkflowActionIdentifier"] as? String == "is.workflow.actions.homeaccessory")
        let params = actions[0]["WFWorkflowActionParameters"] as! [String: Any]
        let triggers = params["WFHomeTriggerActionSets"] as! [String: Any]
        precondition(triggers["WFHFTriggerActionSetsBuilderParameterStateHome"] as? String == home.uuidString)
        let sets = triggers["WFHFTriggerActionSetsBuilderParameterStateActionSets"] as! [[String: Any]]
        precondition(sets.count == 1)
        let expected = "221000112233445566778899aabbccddeeff2a10fedcba9876543210fedcba9876543210"
        let reference = sets[0]["HMActionSetSerializedData"] as! Data
        precondition(reference.map { String(format: "%02x", $0) }.joined() == expected)
        print("Scene shortcut fixture: one Control Home action with the expected scene and home UUIDs")

        let url = "https://example.test/dashboard/garden"
        let link = try actionsIn(ShortcutFile.openPage(url))
        precondition(link.count == 1)
        precondition(link[0]["WFWorkflowActionIdentifier"] as? String == "is.workflow.actions.openurl")
        precondition(parameters(in: link[0])["WFInput"] as? String == url)
        precondition((try? ShortcutFile.openPage("https://example.test/dashboard?unsafe=sample")) == nil)
        print("Link fixture: opens exactly the requested URL, rejects query fields")

        let summary = try actionsIn(ShortcutFile.homeAssistantSummary("sensor.example"))
        precondition(summary.count == 2)
        let render = parameters(in: summary[0])
        precondition(render["template"] as? String == "{{ states('sensor.example') }}")
        precondition(render["server"] == nil)
        let descriptor = render["AppIntentDescriptor"] as! [String: Any]
        precondition(descriptor["AppIntentIdentifier"] as? String == "RenderTemplateAppIntent")
        precondition(summary[1]["WFWorkflowActionIdentifier"] as? String == "is.workflow.actions.showresult")
        let text = parameters(in: summary[1])["Text"] as! [String: Any]
        let value = text["Value"] as! [String: Any]
        let attachments = value["attachmentsByRange"] as! [String: [String: String]]
        precondition(attachments["{0, 1}"]?["OutputUUID"] == render["UUID"] as? String)
        precondition((try? ShortcutFile.homeAssistantSummary("script.example")) == nil)
        print("HA summary fixture: read-only sensor template flows into Show Result, no stored server")

        let bundle = "test.example.sjel"
        let team = "TEAM123456"
        let reel = try ShortcutFile.saveReel(bundle: bundle, team: team)
        let reelFile = try PropertyListSerialization.propertyList(from: reel, options: [], format: nil) as! [String: Any]
        precondition(reelFile["WFWorkflowTypes"] as? [String] == ["ActionExtension"])
        precondition(reelFile["WFWorkflowInputContentItemClasses"] as? [String] == ["WFURLContentItem"])
        precondition(reelFile["WFWorkflowHasShortcutInputVariables"] as? Bool == true)
        let reelActions = try actionsIn(reel)
        precondition(reelActions.count == 1)
        precondition(reelActions[0]["WFWorkflowActionIdentifier"] as? String == "\(bundle).SaveReelIntent")
        let reelParams = parameters(in: reelActions[0])
        let reelDescriptor = reelParams["AppIntentDescriptor"] as! [String: String]
        precondition(reelDescriptor["BundleIdentifier"] == bundle && reelDescriptor["TeamIdentifier"] == team)
        precondition(reelParams["ShowWhenRun"] as? Bool == false)
        precondition(attachmentType(in: reelParams["link"]) == "ExtensionInput")
        precondition(attachmentType(in: reelParams["note"]) == "Ask")
        precondition((try? ShortcutFile.saveReel(bundle: bundle, team: "")) == nil)
        print("Reel fixture: URL share sheet, Shortcut Input and Ask Each Time target the selected app")

        let quote = try ShortcutFile.saveQuote(bundle: bundle, team: team)
        let quoteFile = try PropertyListSerialization.propertyList(from: quote, options: [], format: nil) as! [String: Any]
        precondition(quoteFile["WFWorkflowTypes"] as? [String] == ["ActionExtension"])
        precondition(quoteFile["WFWorkflowInputContentItemClasses"] as? [String] == ["WFStringContentItem"])
        let quoteActions = try actionsIn(quote)
        precondition(quoteActions.count == 1)
        precondition(quoteActions[0]["WFWorkflowActionIdentifier"] as? String == "\(bundle).AddQuoteIntent")
        let quoteParams = parameters(in: quoteActions[0])
        precondition(attachmentType(in: quoteParams["quote"]) == "ExtensionInput")
        precondition(attachmentType(in: quoteParams["attribution"]) == "Ask")
        precondition(quoteParams["link"] == nil)
        print("Quote fixture: text share sheet passes the selection and asks for attribution")
    }

    private static func attachmentType(in parameter: Any?) -> String? {
        let token = parameter as? [String: Any]
        let value = token?["Value"] as? [String: Any]
        let attachments = value?["attachmentsByRange"] as? [String: [String: String]]
        return attachments?["{0, 1}"]?["Type"]
    }

    private static func actionsIn(_ data: Data) throws -> [[String: Any]] {
        let workflow = try PropertyListSerialization.propertyList(from: data, options: [], format: nil) as! [String: Any]
        return workflow["WFWorkflowActions"] as! [[String: Any]]
    }

    private static func parameters(in action: [String: Any]) -> [String: Any] {
        action["WFWorkflowActionParameters"] as! [String: Any]
    }
}
