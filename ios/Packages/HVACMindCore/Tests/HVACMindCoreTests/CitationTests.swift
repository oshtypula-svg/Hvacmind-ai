import XCTest
@testable import HVACMindCore

// Phase 3 citation contract tests. All values are synthetic TEST data.
final class CitationTests: XCTestCase {
    private let sample = Citation(ordinal: 1, manufacturer: "TEST Manufacturer", documentTitle: "TEST Service Manual",
                                  documentRevision: "TEST Rev 1", pageNumber: 14, sectionTitle: "DEFROST BOARD", sourceURL: nil)

    func testCitationEventDecodesFromServerFrame() throws {
        let frame = SSEParser.Frame(event: "citation", data: """
        {"citation":{"ordinal":1,"manufacturer":"TEST Manufacturer","document_title":"TEST Service Manual","document_revision":"TEST Rev 1","page_number":14,"section_title":"DEFROST BOARD","source_url":null,"document_chunk_id":"d0000000-0000-4000-8000-000000000001"}}
        """)
        XCTAssertEqual(try SSEParser.decode(frame), .citation(sample))
    }

    func testReferenceLine() {
        XCTAssertEqual(sample.referenceLine, "TEST Manufacturer · \u{201C}TEST Service Manual\u{201D} · TEST Rev 1 · p. 14 · DEFROST BOARD")
        let bare = Citation(ordinal: 2, manufacturer: nil, documentTitle: "TEST Doc", documentRevision: nil, pageNumber: nil, sectionTitle: nil, sourceURL: nil)
        XCTAssertEqual(bare.referenceLine, "\u{201C}TEST Doc\u{201D}")
    }

    func testMergingDeduplicatesAndOrders() {
        var second = sample
        second.ordinal = 2
        var list = Citation.merging(second, into: [])
        list = Citation.merging(sample, into: list)
        list = Citation.merging(sample, into: list)
        XCTAssertEqual(list.map(\.ordinal), [1, 2])
    }

    func testConversationDetailDecodesCitations() throws {
        let json = """
        {"id":"c0000000-0000-4000-8000-000000000001","title":"TEST","mode":"research","is_saved":false,
         "last_message_at":"2026-12-24T10:00:00.123456+00:00","created_at":"2026-12-24T10:00:00Z",
         "messages":[
          {"id":"a0000000-0000-4000-8000-000000000001","role":"user","content":"Q","status":"complete","mode":null,"created_at":"2026-12-24T10:00:00Z","citations":[]},
          {"id":"a0000000-0000-4000-8000-000000000002","role":"assistant","content":"A [1]","status":"complete","mode":"research","created_at":"2026-12-24T10:00:01Z",
           "citations":[{"ordinal":1,"manufacturer":"TEST Manufacturer","document_title":"TEST Service Manual","document_revision":"TEST Rev 1","page_number":14,"section_title":"DEFROST BOARD","source_url":"https://example.invalid/test.pdf","document_chunk_id":null}]}
         ]}
        """
        let detail = try JSONDecoder.hvacMindAPI.decode(RemoteConversationDetail.self, from: Data(json.utf8))
        let cites = detail.messages[1].citations?.map(\.citation) ?? []
        XCTAssertEqual(cites.count, 1)
        XCTAssertEqual(cites.first?.documentTitle, "TEST Service Manual")
        XCTAssertEqual(cites.first?.pageNumber, 14)
        XCTAssertEqual(cites.first?.sourceURL?.absoluteString, "https://example.invalid/test.pdf")
        XCTAssertEqual(detail.messages[0].citations ?? [], [])
    }
}
