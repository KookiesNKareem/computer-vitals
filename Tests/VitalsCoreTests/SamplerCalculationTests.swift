import XCTest

@testable import VitalsCore

/// The sampler arithmetic, tested against recorded structures rather than a live
/// machine.
///
/// Two of these are regressions for bugs that were real during development, and both
/// classes of bug are silent - they produce a plausible wrong number rather than an
/// error.
final class SamplerCalculationTests: XCTestCase {

    // MARK: - Page size

    /// The page size trap. It is 16384 on Apple Silicon and 4096 on Intel, so a
    /// hard-coded 4096 understates every memory figure in the product by 4x on the
    /// machine this was built on.
    func testMemoryArithmeticUsesTheSuppliedPageSizeRatherThanAssuming4096() {
        let sampler = MemorySampler()
        let counts = VMPageCounts(
            free: 1_000,
            active: 10_000,
            inactive: 5_000,
            speculative: 500,
            wired: 20_000,
            compressor: 30_000,
            purgeable: 2_000,
            internalPages: 100_000,
            externalPages: 8_000
        )
        let total = ByteCount(Int64(64) * 1_073_741_824)

        let appleSilicon = sampler.usage(
            pageCounts: counts, pageSize: 16_384, total: total, swap: nil, pressure: .nominal
        )
        let intel = sampler.usage(
            pageCounts: counts, pageSize: 4_096, total: total, swap: nil, pressure: .nominal
        )

        XCTAssertEqual(appleSilicon.pageSize, 16_384)
        XCTAssertEqual(intel.pageSize, 4_096)
        XCTAssertEqual(
            appleSilicon.used.bytes, intel.used.bytes * 4,
            "the same page counts on a 16K host must report exactly four times the bytes of a 4K host"
        )

        // App memory = internal - purgeable; used = app + wired + compressed.
        XCTAssertEqual(appleSilicon.appMemory.bytes, (100_000 - 2_000) * 16_384)
        XCTAssertEqual(appleSilicon.used.bytes, (98_000 + 20_000 + 30_000) * 16_384)
        // Available is what the system can hand out without swapping.
        XCTAssertEqual(appleSilicon.available.bytes, (1_000 + 5_000 + 500 + 2_000) * 16_384)
    }

    func testTheHostReportsARealPageSize() {
        // Not a fixed expectation, because this must hold on Intel too. What matters is
        // that it is a plausible power of two rather than a placeholder.
        let pageSize = MemorySampler().readPageSize()
        XCTAssertTrue([4_096, 16_384].contains(pageSize), "unexpected host page size \(pageSize)")
    }

    func testPurgeableLargerThanInternalDoesNotUnderflow() {
        // Unsigned page counts sampled a moment apart can be internally inconsistent.
        // Subtracting them naively would wrap to an enormous number.
        let usage = MemorySampler().usage(
            pageCounts: VMPageCounts(
                free: 0, active: 0, inactive: 0, speculative: 0,
                wired: 0, compressor: 0, purgeable: 5_000, internalPages: 1_000, externalPages: 0
            ),
            pageSize: 16_384,
            total: ByteCount(Int64(1_073_741_824)),
            swap: nil,
            pressure: .nominal
        )
        XCTAssertEqual(usage.appMemory, .zero)
    }

    /// The absence rule, applied to memory.
    ///
    /// `host_statistics64` can refuse, and an all-zero page count standing in for a failed
    /// read is not a neutral placeholder: it renders as "0%" and "0 B" under a fresh
    /// status, which is a claim about the machine. The reading is optional so the
    /// substitution cannot be made, and a real one is never zero.
    func testAFabricatedZeroPageCountWouldReadAsAMeasurementSoAbsenceIsCarriedInstead() async {
        let fabricated = MemorySampler().usage(
            pageCounts: VMPageCounts(
                free: 0, active: 0, inactive: 0, speculative: 0,
                wired: 0, compressor: 0, purgeable: 0, internalPages: 0, externalPages: 0
            ),
            pageSize: 16_384,
            total: ByteCount(Int64(24) * 1_073_741_824),
            swap: nil,
            pressure: .nominal
        )
        XCTAssertEqual(fabricated.used, .zero)
        XCTAssertEqual(fabricated.available, .zero)
        XCTAssertEqual(fabricated.usedFraction, 0, "this is what a failed read used to publish as fresh")

        let metrics = await SystemSampler().sample(now: Date()).metrics
        if let memory = metrics.memory {
            XCTAssertGreaterThan(memory.used.bytes, 0, "a present reading is a measurement, never a stand-in")
            XCTAssertGreaterThan(memory.available.bytes, 0)
        }
    }

    // MARK: - Mach timebase

    /// The mach timebase trap, and the reason `MachTimebase` exists.
    ///
    /// `rusage_info_v4.ri_user_time` is in mach absolute time units, not nanoseconds,
    /// even though it reads like a nanosecond counter. On this Mac the timebase is
    /// 125/3, so interpreting the field as nanoseconds reported 2.4% for a process
    /// pegging one core.
    func testMachTimebaseConvertsTicksNotNanoseconds() {
        let appleSilicon = MachTimebase.appleSilicon
        XCTAssertEqual(appleSilicon.numer, 125)
        XCTAssertEqual(appleSilicon.denom, 3)

        // A 24 MHz counter: one second of CPU time is 24,000,000 ticks.
        let oneSecondOfTicks: UInt64 = 24_000_000
        XCTAssertEqual(appleSilicon.seconds(fromMachAbsolute: oneSecondOfTicks), 1.0, accuracy: 1e-9)

        // The mistake, quantified: treating those ticks as nanoseconds.
        let ifTreatedAsNanoseconds = Double(oneSecondOfTicks) / 1_000_000_000
        XCTAssertEqual(ifTreatedAsNanoseconds, 0.024, accuracy: 1e-9)

        // Intel's 1:1 timebase is why the bug is invisible on some machines.
        XCTAssertEqual(MachTimebase.identity.seconds(fromMachAbsolute: 1_000_000_000), 1.0, accuracy: 1e-9)
    }

    func testDegenerateTimebaseCannotDivideByZero() {
        let timebase = MachTimebase(numer: 0, denom: 0)
        XCTAssertEqual(timebase.numer, 1)
        XCTAssertEqual(timebase.denom, 1)
        XCTAssertEqual(timebase.seconds(fromMachAbsolute: 1_000_000_000), 1.0, accuracy: 1e-9)
    }

    // MARK: - CPU

    func testCPUPercentagesAreDeltasBetweenCumulativeCounters() throws {
        let previous = CPUTicks(user: 1_000, system: 500, idle: 8_000, nice: 0)
        // 400 more busy ticks against 1,600 total: 25% busy.
        let current = CPUTicks(user: 1_300, system: 600, idle: 9_200, nice: 0)
        let result = try XCTUnwrap(CPUSampler.percentages(previous: previous, current: current))

        XCTAssertEqual(result.busy, 25, accuracy: 0.001)
        XCTAssertEqual(result.user, 18.75, accuracy: 0.001)
        XCTAssertEqual(result.system, 6.25, accuracy: 0.001)
    }

    func testIdenticalCountersProduceNoPercentageRatherThanZeroPercent() {
        // Two reads with no ticks between them carry no information. Reporting 0% busy
        // would be a claim the data does not support - this is the `top -l 1` trap, and
        // it cannot happen here because the app always holds two samples.
        let ticks = CPUTicks(user: 1_000, system: 500, idle: 8_000, nice: 0)
        XCTAssertNil(CPUSampler.percentages(previous: ticks, current: ticks))
    }

    func testCountersGoingBackwardsProduceNoPercentage() {
        let previous = CPUTicks(user: 5_000, system: 5_000, idle: 5_000, nice: 0)
        let current = CPUTicks(user: 10, system: 10, idle: 10, nice: 0)
        XCTAssertNil(CPUSampler.percentages(previous: previous, current: current))
    }

    func testNiceTimeCountsAsBusyAndAsUser() throws {
        let previous = CPUTicks(user: 0, system: 0, idle: 0, nice: 0)
        let current = CPUTicks(user: 0, system: 0, idle: 500, nice: 500)
        let result = try XCTUnwrap(CPUSampler.percentages(previous: previous, current: current))
        XCTAssertEqual(result.busy, 50, accuracy: 0.001)
        XCTAssertEqual(result.user, 50, accuracy: 0.001)
    }

    func testLoadAverageIsReadableAndPlausible() throws {
        let load = try XCTUnwrap(CPUSampler().readLoadAverage())
        // Read through the kernel's own fixed-point scale rather than an assumed 2048.
        for value in [load.one, load.five, load.fifteen] {
            XCTAssertGreaterThanOrEqual(value, 0)
            XCTAssertLessThan(value, 1_000, "a load average this large means the scale factor was misread")
        }
    }

    func testTopologyDescribesThisMachine() {
        let topology = CPUSampler().readTopology()
        XCTAssertGreaterThan(topology.logicalCores, 0)
        XCTAssertFalse(topology.brand.isEmpty)
        // A per-process CPU figure is share of one core, so the machine's ceiling is
        // 100% times the core count. Users need this to read 310% correctly.
        XCTAssertEqual(topology.perProcessCeiling, Double(topology.logicalCores) * 100)
    }

    // MARK: - Network

    func testThroughputNeedsTwoSamplesAndReportsAbsenceOtherwise() {
        let sampler = NetworkSampler()
        let current = InterfaceCounters(bytesIn: 2_000, bytesOut: 1_000, uptime: 12)
        XCTAssertNil(
            sampler.throughput(interface: "en0", gateway: nil, previous: nil, current: current),
            "the first tick after launch must report absence, never 0 MB/s"
        )
    }

    func testThroughputIsARatePerSecond() throws {
        let sampler = NetworkSampler()
        let previous = InterfaceCounters(bytesIn: 1_000, bytesOut: 500, uptime: 10)
        let current = InterfaceCounters(bytesIn: 5_000, bytesOut: 1_500, uptime: 12)
        let rate = try XCTUnwrap(
            sampler.throughput(interface: "en0", gateway: "192.168.0.1", previous: previous, current: current)
        )
        XCTAssertEqual(rate.bytesInPerSecond, 2_000, accuracy: 0.001)
        XCTAssertEqual(rate.bytesOutPerSecond, 500, accuracy: 0.001)
        XCTAssertEqual(rate.gateway, "192.168.0.1")
    }

    func testResetCountersProduceNoRateRatherThanANegativeOne() {
        // Interface counters restart when the link goes down and comes back.
        let sampler = NetworkSampler()
        let previous = InterfaceCounters(bytesIn: 900_000, bytesOut: 800_000, uptime: 10)
        let current = InterfaceCounters(bytesIn: 100, bytesOut: 50, uptime: 12)
        XCTAssertNil(sampler.throughput(interface: "en0", gateway: nil, previous: previous, current: current))
    }

    // MARK: - Disk

    /// The `df` trap: on a sealed system volume `/` reads as nearly empty while the
    /// Data volume holds everything the user owns. The Data volume is queried first.
    func testDiskSamplerPrefersTheDataVolume() {
        XCTAssertEqual(DiskSampler.candidatePaths.first, "/System/Volumes/Data")
    }

    func testDiskCapacityReadsThisMachinePlausibly() throws {
        let capacity = try XCTUnwrap(DiskSampler().read())
        XCTAssertGreaterThan(capacity.total.bytes, 0)
        XCTAssertLessThanOrEqual(capacity.available.bytes, capacity.total.bytes)
        XCTAssertGreaterThan(capacity.usedFraction, 0)
        XCTAssertLessThanOrEqual(capacity.usedFraction, 1)
    }

    func testCriticalDiskThresholdIsTenPercentFree() {
        let total = ByteCount.gigabytes(1_000)
        let justAbove = DiskCapacity(volumeName: "T", total: total, available: .gigabytes(101))
        let justBelow = DiskCapacity(volumeName: "T", total: total, available: .gigabytes(99))
        XCTAssertFalse(justAbove.isCritical)
        XCTAssertTrue(justBelow.isCritical)
    }

    // MARK: - Formatting

    func testFootprintFormattingMatchesHowMacToolsReportMemory() {
        XCTAssertEqual(ByteCount.megabytes(512).formatted(), "512 MB")
        XCTAssertEqual(ByteCount.gigabytes(6.13).formatted(), "6.13 GB")
        XCTAssertEqual(ByteCount(Int64(0)).formatted(), "0 B")
        XCTAssertEqual(ByteCount.megabytes(780).formattedSigned(), "+780 MB")
        XCTAssertEqual((ByteCount.zero - ByteCount.megabytes(40)).formattedSigned(), "-40 MB")
    }

    func testGrowthMarkerIgnoresAllocatorNoise() {
        XCTAssertEqual(GrowthMarker.from(delta: .megabytes(1)), .steady)
        XCTAssertEqual(GrowthMarker.from(delta: .megabytes(200)), .growing)
        XCTAssertEqual(GrowthMarker.from(delta: .zero - .megabytes(200)), .shrinking)
    }

    func testGrowthIsAlsoDescribedInWordsNotJustAnArrow() {
        // Nothing exceptional may be conveyed by colour or glyph alone.
        XCTAssertEqual(GrowthMarker.growing.accessibilityDescription, "growing")
        XCTAssertEqual(GrowthMarker.steady.accessibilityDescription, "steady")
        XCTAssertEqual(GrowthMarker.shrinking.accessibilityDescription, "shrinking")
    }
}
