import XCTest

@testable import VitalsCore

/// Rollup arithmetic, process identity, and the delta rules.
final class ProcessGroupingTests: XCTestCase {

    // MARK: - Identity

    /// PID reuse. A new process inheriting a dead PID must be a different identity, or
    /// it would inherit the dead process's measurement history.
    func testIdentityIsPIDAndStartTimeNotPIDAlone() {
        let original = ProcessKey(pid: 4_242, startedAtUptime: 100)
        let recycled = ProcessKey(pid: 4_242, startedAtUptime: 8_000)
        XCTAssertNotEqual(original, recycled)
        XCTAssertNotEqual(original.hashValue, recycled.hashValue)

        let same = ProcessKey(pid: 4_242, startedAtUptime: 100)
        XCTAssertEqual(original, same)
    }

    /// The same process re-read must produce a byte-identical key, otherwise every
    /// sample would look like a brand-new process and no history could accumulate.
    func testStartTimeIsQuantisedSoRereadsProduceTheSameKey() {
        let first = ProcessKey(pid: 7, startedAtUptime: 123.4567891)
        let second = ProcessKey(pid: 7, startedAtUptime: 123.4567894)
        XCTAssertEqual(first, second)

        // Still fine-grained enough that two processes started moments apart differ.
        XCTAssertNotEqual(first, ProcessKey(pid: 7, startedAtUptime: 123.460))
    }

    /// A recycled PID must start an empty CPU series rather than showing a wild
    /// percentage from the previous process's accumulated CPU time.
    func testRecycledPIDDoesNotInheritCPUHistory() {
        let grouper = ProcessGrouper()
        let first = ProcessFixtures.reading(
            [ProcessFixtures.sample(pid: 500, startedAt: 10, name: "worker", cpuSeconds: 900)],
            uptime: 1_000
        )
        let baseline = ProcessGrouper.Baseline(reading: first, grouper: grouper)

        // Same PID, different start time: a genuinely different process, two seconds old
        // with a tenth of a second of CPU.
        let second = ProcessFixtures.reading(
            [ProcessFixtures.sample(pid: 500, startedAt: 1_000, name: "worker", cpuSeconds: 0.1)],
            uptime: 1_002
        )
        let survey = grouper.survey(current: second, baseline: baseline)
        let group = try! XCTUnwrap(survey.groups.first)

        // Its lifetime average, not a negative number and not the old process's 900 s.
        XCTAssertEqual(group.cpuPercent, 5, accuracy: 0.5)
    }

    /// A process cannot use more CPU than the machine has. Without the machine's own
    /// ceiling, a process a few tens of milliseconds old with a multithreaded start-up
    /// reports thousands of percent from its lifetime average, leads the CPU-sorted list,
    /// and becomes its own first suspicion sample.
    func testANewProcessCannotReportMoreCPUThanTheMachineHas() throws {
        let topology = CPUTopology(brand: "test", performanceCores: 8, efficiencyCores: 4, logicalCores: 12)
        let grouper = ProcessGrouper(perProcessCPUCeiling: topology.perProcessCeiling)
        // 60 ms old, having already burned 4 s of CPU across its start-up threads.
        let survey = grouper.survey(
            current: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 9, startedAt: 99.94, name: "just-launched", cpuSeconds: 4)],
                uptime: 100
            ),
            baseline: nil
        )

        let group = try XCTUnwrap(survey.groups.first)
        XCTAssertEqual(group.cpuPercent, topology.perProcessCeiling, accuracy: 0.001)
        XCTAssertEqual(topology.perProcessCeiling, 1_200)
    }

    /// The ceiling is a ceiling, not a floor: a genuinely multi-core process still reads
    /// above 100%, because these figures are a share of one core.
    func testAMultiCoreProcessStillReadsAboveOneCore() throws {
        let grouper = ProcessGrouper(perProcessCPUCeiling: 1_200)
        let survey = grouper.survey(
            current: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 9, startedAt: 90, name: "builder", cpuSeconds: 30)],
                uptime: 100
            ),
            baseline: nil
        )
        XCTAssertEqual(try XCTUnwrap(survey.groups.first).cpuPercent, 300, accuracy: 0.001)
    }

    // MARK: - Rollup

    /// The finding this whole surface exists for: a helper suite's real total is
    /// invisible in any per-PID list.
    func testHelpersRollUpIntoOneGroupWithSummedValues() throws {
        let grouper = ProcessGrouper()
        let helpers = ProcessFixtures.helperGroup(
            name: "com.apple.WebKit.WebContent", count: 20, footprintEach: .megabytes(225)
        )
        let survey = grouper.survey(current: ProcessFixtures.reading(helpers, uptime: 500), baseline: nil)

        XCTAssertEqual(survey.groups.count, 1, "twenty helpers must occupy one row, not twenty")
        let group = try XCTUnwrap(survey.groups.first)
        XCTAssertEqual(group.memberCount, 20)
        XCTAssertEqual(group.footprint, .megabytes(20 * 225))
        XCTAssertEqual(group.displayName, "Safari web content")
        XCTAssertEqual(group.titleWithCount, "Safari web content ×20")
    }

    func testCPUIsSummedAcrossGroupMembersAsShareOfOneCore() throws {
        let grouper = ProcessGrouper()
        let before = ProcessFixtures.helperGroup(name: "node", count: 4, cpuSecondsEach: 10)
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(before, uptime: 100), grouper: grouper
        )
        // Each member burns a full core-second per elapsed second, so the group reads 400%.
        let after = ProcessFixtures.helperGroup(name: "node", count: 4, cpuSecondsEach: 12)
        let survey = grouper.survey(
            current: ProcessFixtures.reading(after, uptime: 102), baseline: baseline
        )
        let group = try XCTUnwrap(survey.groups.first)
        XCTAssertEqual(group.cpuPercent, 400, accuracy: 0.001)
    }

    func testGroupingOffKeepsProcessesSeparate() {
        let grouper = ProcessGrouper(rollUpHelpers: false)
        let helpers = ProcessFixtures.helperGroup(name: "com.apple.WebKit.WebContent", count: 5)
        let survey = grouper.survey(current: ProcessFixtures.reading(helpers, uptime: 100), baseline: nil)
        // Without rollup, identical executables still share a name, so what changes is
        // that no helper *family* is collapsed - a networking helper and a content
        // helper stay apart.
        let mixed = ProcessFixtures.helperGroup(name: "com.apple.WebKit.WebContent", count: 2)
            + ProcessFixtures.helperGroup(name: "com.apple.WebKit.Networking", count: 2, firstPID: 2_000)
        let mixedSurvey = grouper.survey(current: ProcessFixtures.reading(mixed, uptime: 100), baseline: nil)
        XCTAssertEqual(survey.groups.count, 1)
        XCTAssertEqual(mixedSurvey.groups.count, 2)
    }

    func testReverseDNSExecutableNamesAreMadeReadable() {
        XCTAssertEqual(ProcessGrouper.displayName(for: "com.apple.WebKit.GPU"), "Safari GPU")
        XCTAssertEqual(ProcessGrouper.displayName(for: "com.example.Some.Helper"), "Some Helper")
        XCTAssertEqual(ProcessGrouper.displayName(for: "wezterm-gui"), "wezterm-gui")
        XCTAssertEqual(ProcessGrouper.displayName(for: "python3.12"), "python3.12")
    }

    // MARK: - Growth

    /// Group-level deltas, so a group that grows by *adding members* registers growth
    /// even when every member's own footprint is flat.
    func testGroupGrowsWhenItGainsMembersEvenThoughEachMemberIsFlat() throws {
        let grouper = ProcessGrouper()
        let six = ProcessFixtures.helperGroup(name: "node", count: 6, footprintEach: .megabytes(105))
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(six, uptime: 100), grouper: grouper
        )
        let forty = ProcessFixtures.helperGroup(name: "node", count: 40, footprintEach: .megabytes(105))
        let survey = grouper.survey(
            current: ProcessFixtures.reading(forty, uptime: 102), baseline: baseline
        )
        let group = try XCTUnwrap(survey.groups.first)

        XCTAssertEqual(group.memberCount, 40)
        XCTAssertEqual(group.footprintDelta, .megabytes(34 * 105))
        XCTAssertEqual(group.growth, .growing)
    }

    /// A new process must not look like enormous growth just because there is nothing
    /// to compare it against.
    func testFirstSightingOfAGroupClaimsNoGrowth() throws {
        let grouper = ProcessGrouper()
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 1, name: "existing")], uptime: 100
            ),
            grouper: grouper
        )
        let survey = grouper.survey(
            current: ProcessFixtures.reading(
                [
                    ProcessFixtures.sample(pid: 1, name: "existing"),
                    ProcessFixtures.sample(pid: 2, startedAt: 101, name: "brand-new", footprint: .gigabytes(3)),
                ],
                uptime: 102
            ),
            baseline: baseline
        )
        let newcomer = try XCTUnwrap(survey.groups.first { $0.displayName == "brand-new" })
        XCTAssertEqual(newcomer.footprintDelta, .zero)
        XCTAssertEqual(newcomer.growth, .steady)
    }

    func testShrinkingIsReportedAsShrinkingNotGrowth() throws {
        let grouper = ProcessGrouper()
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 1, name: "app", footprint: .gigabytes(2))], uptime: 100
            ),
            grouper: grouper
        )
        let survey = grouper.survey(
            current: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 1, name: "app", footprint: .megabytes(400))], uptime: 102
            ),
            baseline: baseline
        )
        XCTAssertEqual(try XCTUnwrap(survey.groups.first).growth, .shrinking)
    }

    // MARK: - Sorting

    /// CPU and memory are genuinely different questions: the biggest memory consumer
    /// here uses no CPU and would never appear in a CPU-sorted list.
    func testBothSortOrdersGiveDifferentAnswers() throws {
        let grouper = ProcessGrouper()
        let before = [
            ProcessFixtures.sample(pid: 1, name: "hog-cpu", cpuSeconds: 0),
            ProcessFixtures.sample(pid: 2, name: "hog-memory", cpuSeconds: 0, footprint: .gigabytes(6)),
        ]
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(before, uptime: 100), grouper: grouper
        )
        let after = [
            ProcessFixtures.sample(pid: 1, name: "hog-cpu", cpuSeconds: 4),
            ProcessFixtures.sample(pid: 2, name: "hog-memory", cpuSeconds: 0, footprint: .gigabytes(6)),
        ]
        let survey = grouper.survey(
            current: ProcessFixtures.reading(after, uptime: 102), baseline: baseline
        )

        XCTAssertEqual(survey.sorted(by: .cpu).first?.displayName, "hog-cpu")
        XCTAssertEqual(survey.sorted(by: .memory).first?.displayName, "hog-memory")
    }

    func testCPUSortIsStrictlyDescending() {
        let grouper = ProcessGrouper()
        let before = (1...6).map { ProcessFixtures.sample(pid: Int32($0), name: "p\($0)", cpuSeconds: 0) }
        let baseline = ProcessGrouper.Baseline(
            reading: ProcessFixtures.reading(before, uptime: 100), grouper: grouper
        )
        let after = (1...6).map {
            ProcessFixtures.sample(pid: Int32($0), name: "p\($0)", cpuSeconds: Double($0) * 0.2)
        }
        let sorted = grouper.survey(
            current: ProcessFixtures.reading(after, uptime: 102), baseline: baseline
        ).sorted(by: .cpu)

        for index in 1..<sorted.count {
            XCTAssertGreaterThanOrEqual(sorted[index - 1].cpuPercent, sorted[index].cpuPercent)
        }
    }

    // MARK: - Permission honesty

    /// Processes owned by other users cannot be read without elevation this app
    /// refuses to take, so the count is reported rather than hidden.
    func testUnreadableProcessCountIsCarriedThrough() {
        let grouper = ProcessGrouper()
        let survey = grouper.survey(
            current: ProcessFixtures.reading(
                [ProcessFixtures.sample(pid: 1, name: "mine")],
                uptime: 100,
                totalProcessCount: 640,
                unreadableProcessCount: 232
            ),
            baseline: nil
        )
        XCTAssertEqual(survey.totalProcessCount, 640)
        XCTAssertEqual(survey.unreadableProcessCount, 232)
        XCTAssertEqual(survey.readableProcessCount, 408)
    }

    // MARK: - Live sampler smoke

    /// The live sampler must actually read this machine, and must read a plausible
    /// footprint for a process we know is running: our own.
    func testLiveSamplerReadsThisProcess() throws {
        let sampler = ProcessSampler()
        let reading = sampler.read()
        XCTAssertGreaterThan(reading.totalProcessCount, 10)

        let ownPID = ProcessInfo.processInfo.processIdentifier
        let own = try XCTUnwrap(reading.samples.first { $0.key.pid == ownPID })
        XCTAssertGreaterThan(own.footprint.bytes, 0)
        XCTAssertGreaterThan(own.cpuSeconds, 0)
        // A test process is seconds old, so a start time near the current uptime.
        XCTAssertLessThan(reading.uptime - own.key.startedAtUptime, 600)
    }

    /// Process names must be executable names only - never a command line, document
    /// name, window title, or URL.
    func testProcessNamesCarryNoArgumentsOrPaths() {
        let reading = ProcessSampler().read()
        for sample in reading.samples.prefix(60) {
            XCTAssertFalse(sample.executableName.contains("/"), "\(sample.executableName) looks like a path")
            XCTAssertFalse(sample.executableName.contains(" -"), "\(sample.executableName) looks like a command line")
        }
    }
}
