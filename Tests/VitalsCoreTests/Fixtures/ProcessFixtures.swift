import Foundation

@testable import VitalsCore

/// Builders for synthetic process readings.
///
/// Process sampling is the one place where a real machine cannot give a repeatable
/// answer, so the grouping, identity, and delta rules are tested against readings
/// constructed here. No captured process data from any real machine is committed.
enum ProcessFixtures {
    static func sample(
        pid: Int32,
        startedAt: Double = 100,
        name: String,
        cpuSeconds: Double = 0,
        footprint: ByteCount = .megabytes(100)
    ) -> ProcessSample {
        ProcessSample(
            key: ProcessKey(pid: pid, startedAtUptime: startedAt),
            executableName: name,
            cpuSeconds: cpuSeconds,
            footprint: footprint
        )
    }

    static func reading(
        _ samples: [ProcessSample],
        uptime: Double,
        totalProcessCount: Int? = nil,
        unreadableProcessCount: Int = 0
    ) -> ProcessSampler.Reading {
        ProcessSampler.Reading(
            samples: samples,
            totalProcessCount: totalProcessCount ?? (samples.count + unreadableProcessCount),
            unreadableProcessCount: unreadableProcessCount,
            uptime: uptime
        )
    }

    /// A group of identical helper processes, as a browser or a Node cluster produces.
    static func helperGroup(
        name: String,
        count: Int,
        firstPID: Int32 = 1_000,
        startedAt: Double = 100,
        cpuSecondsEach: Double = 0,
        footprintEach: ByteCount = .megabytes(200)
    ) -> [ProcessSample] {
        (0..<count).map { index in
            sample(
                pid: firstPID + Int32(index),
                startedAt: startedAt,
                name: name,
                cpuSeconds: cpuSecondsEach,
                footprint: footprintEach
            )
        }
    }
}
