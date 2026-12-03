import XCTest
@testable import Kernfield___Open_Engineering_Workbench
final class CADToolDraftTests: XCTestCase {
    func testDraftsRoundTripWithoutCreatingFeatures() throws {
        var doc = CADPartDocument.standard
        doc.toolDrafts = CADPlannedTool.allCases.map(CADToolDraft.init)
        doc.toolDrafts[0].references = [CADToolReference(role:.body,featureID:UUID())]
        let decoded = try JSONDecoder().decode(CADPartDocument.self,from:JSONEncoder().encode(doc))
        XCTAssertEqual(decoded.toolDrafts,doc.toolDrafts)
        XCTAssertTrue(decoded.features.isEmpty)
    }
    func testLegacyDocumentAndParameters() throws {
        let data = try JSONEncoder().encode(CADPartDocument.standard)
        var json = try JSONSerialization.jsonObject(with:data) as! [String:Any]
        json.removeValue(forKey:"toolDrafts")
        let doc = try JSONDecoder().decode(CADPartDocument.self,from:JSONSerialization.data(withJSONObject:json))
        XCTAssertTrue(doc.toolDrafts.isEmpty)
        var draft = CADToolDraft(tool:.circularPattern)
        XCTAssertTrue(draft.validParameters)
        draft.parameters["count"] = 2.5
        XCTAssertFalse(draft.validParameters)
    }
    func testFeatureCreationPreservesExplicitReferences() {
        let body = UUID(), toolBody = UUID()
        var draft = CADToolDraft(tool: .boolean)
        draft.references = [
            CADToolReference(role: .body, featureID: body),
            CADToolReference(role: .toolBody, featureID: toolBody)
        ]
        draft.booleanOperation = .subtract

        let feature = draft.makeFeature()

        XCTAssertEqual(feature?.kind, .boolean)
        XCTAssertEqual(feature?.sourceFeatureID, body)
        XCTAssertEqual(feature?.secondaryFeatureID, toolBody)
        XCTAssertEqual(feature?.parameters["operation"], 1)
    }
    func testSocketDiagnosisKeepsOriginalError() {
        let raw = "start failed: cannot connect to the multipass socket"
        let message = MultipassComputeBackend.failureMessage(raw,fallback:"failed")
        XCTAssertTrue(message.contains(raw))
        XCTAssertGreaterThan(message.count,raw.count)
        XCTAssertEqual(MultipassComputeBackend.failureMessage("mount denied",fallback:"failed"),"mount denied")
    }
}
