import HealthKit

// MARK: - Import errors

enum ImportError: LocalizedError {
    case healthKitUnavailable
    case accessDenied
    case zipReadFailed
    case noDataFound

    var errorDescription: String? {
        switch self {
        case .healthKitUnavailable: return "Apple Health is not available on this device."
        case .accessDenied:         return "Could not access the selected file."
        case .zipReadFailed:        return "Could not open the Fitbit ZIP file."
        case .noDataFound:          return "No Fitbit data was found in the selected file."
        }
    }
}

// MARK: - HealthKitService

final class HealthKitService: Sendable {

    private let store = HKHealthStore()

    static let shareTypes: Set<HKSampleType> = [
        HKQuantityType(.stepCount),
        HKQuantityType(.activeEnergyBurned),
        HKQuantityType(.distanceWalkingRunning),
        HKQuantityType(.heartRate),
        HKQuantityType(.restingHeartRate),
        HKCategoryType(.sleepAnalysis),
        HKQuantityType(.bodyMass),
        HKQuantityType(.bodyMassIndex),
        HKQuantityType(.bodyFatPercentage),
        HKQuantityType(.oxygenSaturation),
        HKQuantityType(.heartRateVariabilitySDNN),
        HKObjectType.workoutType(),
    ]

    nonisolated func requestAuthorization() async throws {
        guard HKHealthStore.isHealthDataAvailable() else {
            throw ImportError.healthKitUnavailable
        }
        try await store.requestAuthorization(toShare: Self.shareTypes, read: [])
    }

    /// Save samples in batches of `batchSize`, calling `onBatch` after each batch.
    nonisolated func save(
        _ samples: [HKSample],
        batchSize: Int = 500,
        onBatch: ((Int) -> Void)? = nil
    ) async throws {
        var offset = 0
        while offset < samples.count {
            let end   = min(offset + batchSize, samples.count)
            let batch = Array(samples[offset ..< end])
            try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
                store.save(batch) { _, error in
                    if let error { cont.resume(throwing: error) }
                    else          { cont.resume() }
                }
            }
            offset += batchSize
            onBatch?(offset)
        }
    }
}
