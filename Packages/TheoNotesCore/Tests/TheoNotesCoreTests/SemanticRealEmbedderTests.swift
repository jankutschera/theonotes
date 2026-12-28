// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing
@testable import TheoNotesCore

/// The real on-device model scores related notes far lower than a made-up embedder does, so the
/// default floor has to be checked against it.
@Suite struct SemanticRealEmbedderTests {
    @Test func aLongPlainQueryFindsNotesOfItsTopicAndNoOthers() async throws {
        guard NLSentenceEmbedder().embed("planets", language: "en") != nil else { return }  // no English model here
        let tmp = try TempPaths()
        let db = try AppDatabase.inMemory()
        let store = NoteStore(db: db, notifier: nil, paths: tmp.paths)
        let saturn = try store.create(text: "# Saturn rings\nSaturn has bright rings made of ice. I watched it through my telescope last night.")
        let mars = try store.create(text: "# Mars rover\nThe rover drilled into a rock on Mars looking for signs of ancient microbes.")
        _ = try store.create(text: "# Pasta sauce\nSimmer garlic, olive oil and ripe plum tomatoes for twenty minutes, then season.")
        _ = try store.create(text: "# Pruning roses\nCut back the rose bushes in early spring so the new shoots get plenty of light.")
        let service = SemanticService(library: db, paths: tmp.paths, quietPeriod: .milliseconds(50))
        await service.setEnabled(true)
        await service.waitForSync()
        let related = await service.relatedItems(
            to: "something about planets and outer space", in: .notes, sort: .modifiedDescending, excluding: ["exact"],
            now: .now, calendar: .current)
        #expect(Set(related.map(\.id)) == [saturn.id, mars.id])
    }
}
