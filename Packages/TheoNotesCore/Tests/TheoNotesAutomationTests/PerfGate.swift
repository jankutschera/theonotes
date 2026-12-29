// SPDX-License-Identifier: GPL-3.0-only
// Copyright (c) 2026 True Brew Birdie Ltd. and Theo Notes contributors

import Foundation
import Testing

extension Tag {
    /// Timing gates (ruling R29): the 10k-note gates run only in the serial perf pass of
    /// `scripts/test-all.sh` (`BAERCHEN_PERF=1 swift test --no-parallel --filter '/testPerf'`).
    @Tag static var perf: Self
}

enum PerfGate {
    static let isEnabled = ProcessInfo.processInfo.environment["BAERCHEN_PERF"] == "1"

    static let onlyInPerfPass: ConditionTrait = .enabled(
        if: isEnabled, "timing gate: runs in the serial perf pass (BAERCHEN_PERF=1, scripts/test-all.sh)")

    /// The CLI timing gates (`list`, `outline`, `search-in`) measure a release build, as users get one:
    /// in a debug build they ran 2 to 3 times slower and failed already at v1.4.0. They are skipped in
    /// debug with this message and run in the release step of `scripts/test-all.sh`.
    static let onlyInReleasePerfPass: ConditionTrait = .enabled(
        if: isEnabled && isReleaseBuild,
        "CLI timing gate: measured in the release step of the perf pass (scripts/test-all.sh), not in a debug build")

    static let isReleaseBuild: Bool = {
        #if DEBUG
        false
        #else
        true
        #endif
    }()
}
