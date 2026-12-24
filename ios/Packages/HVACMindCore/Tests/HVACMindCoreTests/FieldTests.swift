import XCTest
@testable import HVACMindCore

// Phase 4 core tests: nameplate parsing, diagnostics rules, coding, offline stores, uploads.
// All plate text, model and serial numbers below are synthetic TEST values.
final class NameplateParserTests: XCTestCase {
    func testReadsLabelledValuesOnTheSameLine() {
        let fields = NameplateParser.parse([
            RecognizedLine("CARRIER CORPORATION", confidence: 0.98),
            RecognizedLine("MODEL NO: TST-24ABC036", confidence: 0.95),
            RecognizedLine("SERIAL NO. TEST0001X", confidence: 0.9),
            RecognizedLine("VOLTS 208/230 PH 1 HZ 60", confidence: 0.9),
            RecognizedLine("MIN CIRCUIT AMPS 21.4  MAX FUSE/BKR 35", confidence: 0.85),
            RecognizedLine("COMPRESSOR RLA 14.1 LRA 77", confidence: 0.8),
            RecognizedLine("FACTORY CHARGE 6 LBS 4 OZ R-410A", confidence: 0.8),
        ])
        XCTAssertEqual(fields[.manufacturer]?.value, "Carrier")
        XCTAssertEqual(fields[.modelNumber]?.value, "TST-24ABC036")
        XCTAssertEqual(fields[.serialNumber]?.value, "TEST0001X")
        XCTAssertEqual(fields[.voltage]?.value, "208/230")
        XCTAssertEqual(fields[.voltage]?.unit, "V")
        XCTAssertEqual(fields[.phase]?.value, "1")
        XCTAssertEqual(fields[.frequencyHz]?.value, "60")
        XCTAssertEqual(fields[.mca]?.value, "21.4")
        XCTAssertEqual(fields[.mocp]?.value, "35")
        XCTAssertEqual(fields[.rla]?.value, "14.1")
        XCTAssertEqual(fields[.lra]?.value, "77")
        XCTAssertEqual(fields[.refrigerantCharge]?.value, "6 LBS 4 OZ")
        XCTAssertEqual(fields[.refrigerantType]?.value, "R-410A")
        XCTAssertTrue(fields.values.allSatisfy { $0.source == .scan })
    }

    func testValueOnNextLineHasLowerConfidence() {
        let fields = NameplateParser.parse([RecognizedLine("MODEL NUMBER", confidence: 0.9), RecognizedLine("TSTX080UH", confidence: 0.9)])
        XCTAssertEqual(fields[.modelNumber]?.value, "TSTX080UH")
        XCTAssertLessThan(fields[.modelNumber]!.confidence, 0.9 * 0.95)
    }

    func testNeverInventsMissingFields() {
        let fields = NameplateParser.parse([RecognizedLine("WARNING: DISCONNECT POWER BEFORE SERVICING"), RecognizedLine("MADE IN TEST")])
        XCTAssertNil(fields[.modelNumber])
        XCTAssertNil(fields[.serialNumber])
        XCTAssertNil(fields[.manufacturer])
    }

    func testLowConfidenceScanNeedsCheck() {
        XCTAssertTrue(NameplateField(value: "x", confidence: 0.4, source: .scan).needsCheck)
        XCTAssertFalse(NameplateField(value: "x", confidence: 0.4, source: .manual).needsCheck)
    }
}

final class DiagnosticsCoreTests: XCTestCase {
    func testMeasurementValidationMatchesServerRules() {
        XCTAssertNil(MeasurementType.capacitance.validate(value: 45, unit: "uF"))
        XCTAssertNotNil(MeasurementType.capacitance.validate(value: 45, unit: "V"))
        XCTAssertNotNil(MeasurementType.current.validate(value: -1, unit: "A"))
        XCTAssertNil(MeasurementType.temperature.validate(value: -20, unit: "F"))
        XCTAssertNil(MeasurementType.other.validate(value: 1, unit: "TESTunit"))
        XCTAssertNotNil(MeasurementType.voltageAC.validate(value: .nan, unit: "V"))
        XCTAssertEqual(MeasurementType.refrigerantPressure.defaultUnit(.metric), "kPa")
        XCTAssertEqual(MeasurementType.refrigerantPressure.defaultUnit(.imperial), "psig")
    }

    func testDerivedStateGroupsStepsLikeTheServer() {
        let state = DiagnosticState.derive(from: [
            DiagnosticStep(stepIndex: 1, kind: .observation, description: "TEST bad sensor", result: "TEST corrosion", findingStatus: .possible),
            DiagnosticStep(stepIndex: 0, kind: .finding, description: "TEST fan runs", findingStatus: .confirmed),
            DiagnosticStep(stepIndex: 2, kind: .test, description: "TEST measure", purpose: "TEST why", findingStatus: .required),
            DiagnosticStep(stepIndex: 3, kind: .test, description: "TEST done test", result: "TEST 24 V", findingStatus: .required),
        ])
        XCTAssertEqual(state.confirmedFindings, ["TEST fan runs"])
        XCTAssertEqual(state.possibleCauses.first?.supportingEvidence, ["TEST corrosion"])
        XCTAssertEqual(state.requiredTests.map(\.test), ["TEST measure"])
    }

    func testSessionDecodesFromServerJSON() throws {
        let json = """
        {"id":"70000000-0000-4000-8000-000000000001","user_equipment_id":null,"equipment_type":"gas_furnace","manufacturer_name":"TEST Co",
         "model_number":"TST-GF080","serial_number":"S1","reported_symptoms":["TEST no heat"],"fault_codes":["3 flashes"],"operating_conditions":{},
         "state":{},"status":"open","final_repair":null,"repair_outcome":null,"resolved_at":null,
         "created_at":"2026-12-24T10:00:00.123456+00:00","updated_at":"2026-12-24T10:00:00Z",
         "steps":[{"id":"71000000-0000-4000-8000-000000000001","step_index":0,"kind":"finding","description":"TEST inducer runs","purpose":null,"result":null,"finding_status":"confirmed"}],
         "measurements":[{"id":"72000000-0000-4000-8000-000000000001","step_id":null,"measurement_type":"voltage_ac","value":121.4,"unit":"V","measurement_point":"TEST L1-N","notes":null,"measured_at":"2026-12-24T10:01:00Z"}]}
        """
        let s = try JSONDecoder.hvacMindExplicit.decode(DiagnosticSession.self, from: Data(json.utf8))
        XCTAssertEqual(s.state.confirmedFindings, ["TEST inducer runs"])
        XCTAssertEqual(s.measurements?.first?.display, "121.4 V")
        XCTAssertEqual(s.title, "TEST no heat · TEST Co TST-GF080")
    }

    func testEquipmentNameplateKeysSurviveCoding() throws {
        let item = EquipmentItem(nickname: "TEST unit", modelNumber: "TST-1", equipmentType: .heatPump,
                                 nameplate: [.mca: NameplateField(value: "20", unit: "A", confidence: 0.9, source: .scan)])
        let data = try JSONEncoder.hvacMindExplicit.encode(item)
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\\"mca\\""))
        XCTAssertTrue(String(decoding: data, as: UTF8.self).contains("\\"equipment_type\\":\\"heat_pump\\""))
        let back = try JSONDecoder.hvacMindExplicit.decode(EquipmentItem.self, from: data)
        XCTAssertEqual(back.nameplate.fields[.mca]?.value, "20")
        XCTAssertEqual(back.displayName, "TEST unit")
    }
}

final class LocalFieldStoreTests: XCTestCase {
    private func store() -> LocalFieldStore {
        LocalFieldStore(fileURL: FileManager.default.temporaryDirectory.appendingPathComponent("field-\(UUID().uuidString).json"))
    }

    func testEquipmentRoundTripAndOfflineReview() async throws {
        let repo = LocalEquipmentRepository(store: store())
        let saved = try await repo.save(EquipmentItem(modelNumber: "TST-1"), isNew: true, confirmed: true, source: .manual)
        XCTAssertNotNil(saved.confirmedAt)
        let all = try await repo.list()
        XCTAssertEqual(all.map(\.id), [saved.id])
        let review = try await repo.review(lines: [], fields: [.serialNumber: NameplateField(value: "TEST9", confidence: 0.3, source: .scan)])
        XCTAssertTrue(review.warnings.contains { $0.contains("No model number") })
        XCTAssertTrue(review.warnings.contains { $0.contains("date decoding is not available") })
        XCTAssertTrue(review.warnings.contains { $0.contains("serial number") && $0.contains("unsure") })
        try await repo.delete(id: saved.id)
        let afterDelete = try await repo.list()
        XCTAssertTrue(afterDelete.isEmpty)
    }

    func testDiagnosticsLifecycleOffline() async throws {
        let repo = LocalDiagnosticsRepository(store: store())
        let s = try await repo.create(DiagnosticSession(reportedSymptoms: ["TEST no cool"]))
        try await repo.addStep(sessionID: s.id, kind: .test, description: "TEST check capacitor", purpose: "TEST why", findingStatus: .required)
        do {
            try await repo.addMeasurement(sessionID: s.id, Measurement(measurementType: .capacitance, value: 40, unit: "V"))
            XCTFail("wrong unit accepted")
        } catch {}
        try await repo.addMeasurement(sessionID: s.id, Measurement(measurementType: .capacitance, value: 40, unit: "uF"))
        var got = try await repo.get(id: s.id)
        XCTAssertEqual(got.state.requiredTests.map(\.test), ["TEST check capacitor"])
        XCTAssertEqual(got.measurements?.count, 1)
        do { try await repo.resolve(sessionID: s.id, finalRepair: "TEST replaced", outcome: .fixed, share: true); XCTFail("offline share allowed") } catch {}
        try await repo.resolve(sessionID: s.id, finalRepair: "TEST replaced", outcome: .fixed, share: false)
        got = try await repo.get(id: s.id)
        XCTAssertEqual(got.status, .resolved)
        do { try await repo.addStep(sessionID: s.id, kind: .test, description: "late", purpose: nil, findingStatus: nil); XCTFail("resolved session changed") } catch {}
    }
}

final class AttachmentUploadTests: XCTestCase {
    func testUploadCreatesPutsThenCompletes() async throws {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("test-\(UUID().uuidString).jpg")
        let bytes = Data([0xFF, 0xD8, 0xFF, 0x00, 0x01])
        try bytes.write(to: file)
        let attachmentID = UUID()
        let http = FakeHTTP([
            .init(status: 201, body: #"{"attachment_id":"\#(attachmentID.uuidString.lowercased())","upload_url":"https://testref.supabase.co/storage/v1/object/upload/sign/attachments/u/a.jpg?token=TEST","expires_at":"2026-12-24T12:00:00Z"}"#),
            .init(status: 200, body: #"{"Key":"ok"}"#),
            .init(status: 200, body: #"{"id":"\#(attachmentID.uuidString.lowercased())","kind":"image"}"#),
        ])
        let api = HVACMindAPI(baseURL: URL(string: "https://api.test.invalid")!, http: http, accessToken: { "token-1" })
        let id = try await api.uploadAttachment(AttachmentDescriptor(id: UUID(), kind: .image, mimeType: "image/jpeg", byteSize: bytes.count, fileURL: file))
        XCTAssertEqual(id, attachmentID)
        XCTAssertEqual(http.requests.map { $0.httpMethod ?? "" }, ["POST", "PUT", "POST"])
        let create = try JSONSerialization.jsonObject(with: http.requests[0].httpBody ?? Data()) as? [String: Any]
        XCTAssertEqual(create?["sha256"] as? String, HVACMindAPI.sha256Hex(bytes))
        XCTAssertEqual(create?["byte_size"] as? Int, 5)
        XCTAssertNil(http.requests[1].value(forHTTPHeaderField: "Authorization"), "the signed URL carries its own token")
        XCTAssertEqual(http.requests[2].url?.path, "/v1/attachments/\(attachmentID.uuidString.lowercased())/complete")
    }

    func testSHA256OfKnownInput() {
        XCTAssertEqual(HVACMindAPI.sha256Hex(Data("abc".utf8)), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }
}
