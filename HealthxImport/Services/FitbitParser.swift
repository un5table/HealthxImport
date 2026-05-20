import Foundation
import HealthKit
import ZIPFoundation

// MARK: - Fitbit JSON model types (file-private)

private struct SimpleEntry: Decodable {
    let dateTime: String
    let value: String
}

private struct HeartRateEntry: Decodable {
    struct HRValue: Decodable { let bpm: Int; let confidence: Int }
    let dateTime: String
    let value: HRValue
}

private struct RestingHREntry: Decodable {
    struct RHRValue: Decodable { let value: Double }
    let dateTime: String
    let value: RHRValue
}

private struct SleepSession: Decodable {
    struct Levels: Decodable {
        struct Segment: Decodable {
            let dateTime: String
            let level: String
            let seconds: Int
        }
        let data: [Segment]?
    }
    let startTime: String
    let endTime: String
    let levels: Levels?
}

private struct WeightEntry: Decodable {
    let date: String
    let time: String
    let weight: Double
    let bmi: Double?
    let fat: Double?
}

private struct ExerciseEntry: Decodable {
    let activityName: String
    let startTime: String
    let duration: Int
    let calories: Int?
    let distance: Double?
    let distanceUnit: String?
}

// MARK: - FitbitParser

/// Parses a Fitbit Google Takeout ZIP and writes data directly to HealthKit.
/// Declared as `actor` so heavy JSON work runs off the main thread automatically.
///
/// Memory strategy: each ZIP entry is extracted and decoded immediately, then
/// discarded. Only lightweight aggregation structures (dictionaries of Date→Double,
/// small HKSample arrays) are kept in memory — never the raw JSON buffers.
actor FitbitParser {

    var timezone: TimeZone
    var hrIntervalMinutes: Int
    private let healthKit: HealthKitService

    private let fitbitFmt: DateFormatter
    private let isoFmt: DateFormatter
    private let isoFmtShort: DateFormatter

    init(timezone: TimeZone = .current,
         hrIntervalMinutes: Int = 5,
         healthKit: HealthKitService) {
        self.timezone = timezone
        self.hrIntervalMinutes = hrIntervalMinutes
        self.healthKit = healthKit

        fitbitFmt = DateFormatter()
        fitbitFmt.dateFormat = "MM/dd/yy HH:mm:ss"
        fitbitFmt.timeZone = timezone

        isoFmt = DateFormatter()
        isoFmt.dateFormat = "yyyy-MM-dd'T'HH:mm:ss.SSS"
        isoFmt.timeZone = timezone

        isoFmtShort = DateFormatter()
        isoFmtShort.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        isoFmtShort.timeZone = timezone
    }

    // MARK: - Helpers

    private func parseFitbit(_ s: String) -> Date? { fitbitFmt.date(from: s) }
    private func parseISO(_ s: String) -> Date?    { isoFmt.date(from: s) ?? isoFmtShort.date(from: s) }

    // MARK: - Main entry point

    func importFromZip(
        at zipURL: URL,
        onProgress: @escaping @MainActor (String, Double) -> Void
    ) async throws -> ImportSummary {

        await MainActor.run { onProgress("Authorizing Health access…", 0.0) }
        try await healthKit.requestAuthorization()

        guard zipURL.startAccessingSecurityScopedResource() else {
            throw ImportError.accessDenied
        }
        defer { zipURL.stopAccessingSecurityScopedResource() }

        let archive: Archive
        do {
            archive = try Archive(url: zipURL, accessMode: .read)
        } catch {
            throw ImportError.zipReadFailed
        }

        // Count total files first (fast — just reads central directory, no extraction)
        await MainActor.run { onProgress("Opening archive…", 0.03) }
        let totalFiles = archive.reduce(0) { $0 + ($1.type == .file ? 1 : 0) }
        await MainActor.run { onProgress("Scanning \(totalFiles) files…", 0.05) }

        // ── Lightweight aggregators (never hold raw file Data) ──────────────
        var hourlySteps:  [Date: Double]   = [:]
        var dailyCals:    [Date: Double]   = [:]
        var dailyDist:    [Date: Double]   = [:]
        var hrBuckets:    [Int: (Date, Int)] = [:]
        var restHRSamples:  [HKSample] = []
        var sleepSamples:   [HKSample] = []
        var weightSamples:  [HKSample] = []
        var exerciseEntries: [ExerciseEntry] = []
        var spo2Samples:    [HKSample] = []
        var hrvSamples:     [HKSample] = []

        var cal = Calendar.current
        cal.timeZone = timezone
        let decoder  = JSONDecoder()
        let interval = hrIntervalMinutes

        // ── Single-pass ZIP scan ─────────────────────────────────────────────
        // Each entry is extracted into a temporary Data buffer, decoded
        // immediately into lightweight structures, then the buffer is released.
        var filesDone = 0
        var lastProgressUpdate = Date()

        for entry in archive where entry.type == .file {
            let p = entry.path
            filesDone += 1

            // Update UI roughly every second so the user sees forward motion
            let now = Date()
            if now.timeIntervalSince(lastProgressUpdate) >= 1.0 {
                let pct = Int(Double(filesDone) / Double(max(totalFiles, 1)) * 100)
                await MainActor.run { onProgress("Scanning files… \(pct)% (\(filesDone)/\(totalFiles))", 0.05 + Double(filesDone) / Double(max(totalFiles, 1)) * 0.30) }
                lastProgressUpdate = now
            }

            // Extract this single file into a temporary buffer
            var data = Data()
            _ = try? archive.extract(entry) { data.append($0) }
            defer { data = Data() } // release memory as soon as scope exits

            if p.contains("/steps-") && p.hasSuffix(".json") {
                guard let entries = try? decoder.decode([SimpleEntry].self, from: data) else { continue }
                for e in entries {
                    guard let dt = parseFitbit(e.dateTime), let v = Double(e.value), v > 0 else { continue }
                    if let h = cal.date(bySettingHour: cal.component(.hour, from: dt),
                                        minute: 0, second: 0, of: dt) {
                        hourlySteps[h, default: 0] += v
                    }
                }

            } else if p.contains("/calories-") && p.hasSuffix(".json") {
                guard let entries = try? decoder.decode([SimpleEntry].self, from: data) else { continue }
                for e in entries {
                    guard let dt = parseFitbit(e.dateTime), let v = Double(e.value), v > 0 else { continue }
                    dailyCals[cal.startOfDay(for: dt), default: 0] += v
                }

            } else if p.contains("/distance-") && p.hasSuffix(".json") {
                guard let entries = try? decoder.decode([SimpleEntry].self, from: data) else { continue }
                for e in entries {
                    guard let dt = parseFitbit(e.dateTime), let cm = Double(e.value), cm > 0 else { continue }
                    dailyDist[cal.startOfDay(for: dt), default: 0] += cm / 100_000.0
                }

            } else if p.contains("/heart_rate-") && p.hasSuffix(".json") {
                guard let entries = try? decoder.decode([HeartRateEntry].self, from: data) else { continue }
                for e in entries {
                    guard let dt = parseFitbit(e.dateTime), e.value.bpm > 0 else { continue }
                    let mins      = cal.component(.hour, from: dt) * 60 + cal.component(.minute, from: dt)
                    let dayOffset = Int(dt.timeIntervalSinceReferenceDate / 86400)
                    let key       = dayOffset * 1440 + mins / interval
                    if hrBuckets[key] == nil { hrBuckets[key] = (dt, e.value.bpm) }
                }

            } else if p.contains("/resting_heart_rate-") && p.hasSuffix(".json") {
                guard let entries = try? decoder.decode([RestingHREntry].self, from: data) else { continue }
                let type = HKQuantityType(.restingHeartRate)
                let unit = HKUnit.count().unitDivided(by: .minute())
                for e in entries {
                    guard let dt = parseFitbit(e.dateTime), e.value.value > 0 else { continue }
                    restHRSamples.append(HKQuantitySample(type: type,
                                                          quantity: HKQuantity(unit: unit, doubleValue: e.value.value),
                                                          start: dt, end: dt.addingTimeInterval(86400)))
                }

            } else if p.contains("/sleep-") && p.hasSuffix(".json") {
                sleepSamples.append(contentsOf: parseSleepData(data, decoder: decoder))

            } else if p.contains("/weight-") && p.hasSuffix(".json") {
                weightSamples.append(contentsOf: parseWeightData(data, decoder: decoder))

            } else if p.contains("/exercise") && p.hasSuffix(".json") {
                if let entries = try? decoder.decode([ExerciseEntry].self, from: data) {
                    exerciseEntries.append(contentsOf: entries)
                }

            } else if p.contains("SpO2") && p.hasSuffix(".csv") {
                spo2Samples.append(contentsOf: parseSpO2CSV(data))

            } else if p.contains("Heart Rate Variability") && p.hasSuffix(".csv") {
                hrvSamples.append(contentsOf: parseHRVCSV(data))
            }
        }

        // ── Phase 2: convert accumulators → HKSamples, save each type ───────
        var summary = ImportSummary()
        let phaseCount = 10.0
        var done = 0.0

        func progress(_ label: String) async {
            let frac = 0.35 + (done / phaseCount) * 0.62
            await MainActor.run { onProgress(label, frac) }
        }

        func record(name: String, count: Int, symbol: String) {
            summary.results.append(.init(name: name, count: count, symbol: symbol))
            done += 1
        }

        // Steps
        await progress("Saving Steps…")
        let stepType = HKQuantityType(.stepCount)
        let steps: [HKSample] = hourlySteps.map { start, count in
            HKQuantitySample(type: stepType,
                             quantity: HKQuantity(unit: .count(), doubleValue: count),
                             start: start, end: start.addingTimeInterval(3600))
        }
        try await healthKit.save(steps)
        record(name: "Steps", count: steps.count, symbol: "figure.walk")

        // Calories
        await progress("Saving Calories…")
        let calType = HKQuantityType(.activeEnergyBurned)
        let cals: [HKSample] = dailyCals.map { start, kcal in
            HKQuantitySample(type: calType,
                             quantity: HKQuantity(unit: .kilocalorie(), doubleValue: kcal),
                             start: start, end: start.addingTimeInterval(86400))
        }
        try await healthKit.save(cals)
        record(name: "Calories", count: cals.count, symbol: "flame.fill")

        // Distance
        await progress("Saving Distance…")
        let distType = HKQuantityType(.distanceWalkingRunning)
        let km = HKUnit.meterUnit(with: .kilo)
        let dist: [HKSample] = dailyDist.map { start, d in
            HKQuantitySample(type: distType,
                             quantity: HKQuantity(unit: km, doubleValue: d),
                             start: start, end: start.addingTimeInterval(86400))
        }
        try await healthKit.save(dist)
        record(name: "Distance", count: dist.count, symbol: "map.fill")

        // Heart Rate
        await progress("Saving Heart Rate…")
        let hrType = HKQuantityType(.heartRate)
        let hrUnit = HKUnit.count().unitDivided(by: .minute())
        let hr: [HKSample] = hrBuckets.values.map { (dt, bpm) in
            HKQuantitySample(type: hrType,
                             quantity: HKQuantity(unit: hrUnit, doubleValue: Double(bpm)),
                             start: dt, end: dt.addingTimeInterval(60))
        }
        try await healthKit.save(hr)
        record(name: "Heart Rate", count: hr.count, symbol: "heart.fill")

        // Resting Heart Rate
        await progress("Saving Resting Heart Rate…")
        try await healthKit.save(restHRSamples)
        record(name: "Resting Heart Rate", count: restHRSamples.count, symbol: "heart.text.square.fill")

        // Sleep
        await progress("Saving Sleep…")
        try await healthKit.save(sleepSamples)
        record(name: "Sleep", count: sleepSamples.count, symbol: "bed.double.fill")

        // Weight
        await progress("Saving Weight…")
        try await healthKit.save(weightSamples)
        record(name: "Weight", count: weightSamples.count, symbol: "scalemass.fill")

        // Workouts (HKWorkoutBuilder — saves directly to store)
        await progress("Saving Workouts…")
        let workoutCount = try await saveWorkouts(exerciseEntries)
        record(name: "Workouts", count: workoutCount, symbol: "figure.run")

        // SpO2
        await progress("Saving SpO2…")
        try await healthKit.save(spo2Samples)
        record(name: "SpO2", count: spo2Samples.count, symbol: "lungs.fill")

        // HRV
        await progress("Saving HRV…")
        try await healthKit.save(hrvSamples)
        record(name: "HRV", count: hrvSamples.count, symbol: "waveform.path.ecg")

        return summary
    }

    // MARK: - File parsers (called inline during ZIP scan)

    private func parseSleepData(_ data: Data, decoder: JSONDecoder) -> [HKSample] {
        guard let sessions = try? decoder.decode([SleepSession].self, from: data) else { return [] }
        let sleepType = HKCategoryType(.sleepAnalysis)
        var samples: [HKSample] = []

        let stageMap: [String: Int] = [
            "wake":     HKCategoryValueSleepAnalysis.awake.rawValue,
            "awake":    HKCategoryValueSleepAnalysis.awake.rawValue,
            "restless": HKCategoryValueSleepAnalysis.awake.rawValue,
            "light":    HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            "asleep":   HKCategoryValueSleepAnalysis.asleepCore.rawValue,
            "deep":     HKCategoryValueSleepAnalysis.asleepDeep.rawValue,
            "rem":      HKCategoryValueSleepAnalysis.asleepREM.rawValue,
        ]

        for session in sessions {
            guard let start = parseISO(session.startTime),
                  let end   = parseISO(session.endTime) else { continue }
            samples.append(HKCategorySample(type: sleepType,
                                            value: HKCategoryValueSleepAnalysis.inBed.rawValue,
                                            start: start, end: end))
            for seg in session.levels?.data ?? [] {
                guard let segStart = parseISO(seg.dateTime),
                      let hkVal   = stageMap[seg.level.lowercased()] else { continue }
                let segEnd = segStart.addingTimeInterval(Double(seg.seconds))
                samples.append(HKCategorySample(type: sleepType,
                                                value: hkVal,
                                                start: segStart, end: segEnd))
            }
        }
        return samples
    }

    private func parseWeightData(_ data: Data, decoder: JSONDecoder) -> [HKSample] {
        guard let entries = try? decoder.decode([WeightEntry].self, from: data) else { return [] }
        let massType = HKQuantityType(.bodyMass)
        let bmiType  = HKQuantityType(.bodyMassIndex)
        let fatType  = HKQuantityType(.bodyFatPercentage)
        var samples: [HKSample] = []

        for e in entries {
            guard let dt = parseFitbit("\(e.date) \(e.time)") else { continue }
            let end = dt.addingTimeInterval(60)
            samples.append(HKQuantitySample(type: massType,
                                            quantity: HKQuantity(unit: .pound(), doubleValue: e.weight),
                                            start: dt, end: end))
            if let bmi = e.bmi {
                samples.append(HKQuantitySample(type: bmiType,
                                                quantity: HKQuantity(unit: .count(), doubleValue: bmi),
                                                start: dt, end: end))
            }
            if let fat = e.fat {
                samples.append(HKQuantitySample(type: fatType,
                                                quantity: HKQuantity(unit: .percent(), doubleValue: fat / 100),
                                                start: dt, end: end))
            }
        }
        return samples
    }

    private func parseSpO2CSV(_ data: Data) -> [HKSample] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        let type = HKQuantityType(.oxygenSaturation)
        var samples: [HKSample] = []

        for line in text.components(separatedBy: "\n").dropFirst() {
            let cols = line.components(separatedBy: ",")
            guard cols.count >= 2,
                  let val = Double(cols[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let raw = cols[0].trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "Z", with: "")
            guard let dt = isoFmtShort.date(from: raw) ?? isoFmt.date(from: raw) else { continue }
            samples.append(HKQuantitySample(type: type,
                                            quantity: HKQuantity(unit: .percent(), doubleValue: val / 100),
                                            start: dt, end: dt.addingTimeInterval(86400)))
        }
        return samples
    }

    private func parseHRVCSV(_ data: Data) -> [HKSample] {
        guard let text = String(data: data, encoding: .utf8) else { return [] }
        let type = HKQuantityType(.heartRateVariabilitySDNN)
        let ms   = HKUnit.secondUnit(with: .milli)
        var samples: [HKSample] = []

        for line in text.components(separatedBy: "\n").dropFirst() {
            let cols = line.components(separatedBy: ",")
            guard cols.count >= 2,
                  let rmssd = Double(cols[1].trimmingCharacters(in: .whitespaces)) else { continue }
            let raw = cols[0].trimmingCharacters(in: .whitespaces)
            guard let dt = isoFmtShort.date(from: raw) ?? isoFmt.date(from: raw) else { continue }
            samples.append(HKQuantitySample(type: type,
                                            quantity: HKQuantity(unit: ms, doubleValue: rmssd),
                                            start: dt, end: dt.addingTimeInterval(86400)))
        }
        return samples
    }

    // MARK: - Workout builder

    private static let workoutTypeMap: [String: HKWorkoutActivityType] = [
        "walk":                           .walking,
        "run":                            .running,
        "treadmill":                      .running,
        "bike":                           .cycling,
        "outdoor bike":                   .cycling,
        "spinning":                       .cycling,
        "swim":                           .swimming,
        "yoga":                           .yoga,
        "hike":                           .hiking,
        "elliptical":                     .elliptical,
        "stairclimber":                   .stairClimbing,
        "weights":                        .traditionalStrengthTraining,
        "strength training":              .traditionalStrengthTraining,
        "hiit":                           .highIntensityIntervalTraining,
        "interval workout":               .highIntensityIntervalTraining,
        "7 minute workout":               .highIntensityIntervalTraining,
        "martial arts":                   .martialArts,
        "circuit training":               .mixedCardio,
        "aerobic workout":                .mixedCardio,
        "sport":                          .mixedCardio,
        "workout":                        .mixedCardio,
        "fitbit coach: audio coaching":   .mixedCardio,
        "fitbit coach: personal trainer": .mixedCardio,
    ]

    /// Saves workouts via HKWorkoutBuilder (writes directly to the HK store).
    /// Returns the number of workouts successfully saved.
    private func saveWorkouts(_ entries: [ExerciseEntry]) async throws -> Int {
        let store = HKHealthStore()
        var count = 0

        for e in entries {
            guard let start = parseFitbit(e.startTime) else { continue }
            let end          = start.addingTimeInterval(Double(e.duration) / 1000)
            let activityType = Self.workoutTypeMap[e.activityName.lowercased()] ?? .mixedCardio

            let config = HKWorkoutConfiguration()
            config.activityType = activityType
            let builder = HKWorkoutBuilder(healthStore: store, configuration: config, device: .local())

            try await builder.beginCollection(at: start)

            if let cal = e.calories, cal > 0 {
                let s = HKQuantitySample(type: HKQuantityType(.activeEnergyBurned),
                                         quantity: HKQuantity(unit: .kilocalorie(), doubleValue: Double(cal)),
                                         start: start, end: end)
                try await builder.addSamples([s])
            }
            if let d = e.distance, d > 0 {
                let s = HKQuantitySample(type: HKQuantityType(.distanceWalkingRunning),
                                         quantity: HKQuantity(unit: .mile(), doubleValue: d),
                                         start: start, end: end)
                try await builder.addSamples([s])
            }

            try await builder.endCollection(at: end)
            if (try? await builder.finishWorkout()) != nil { count += 1 }
        }
        return count
    }
}
