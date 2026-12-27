#if GOFTAR_REVIEW
import AppKit
import GoftarKit

extension PhaseFourChecks {
    func emptyWorkspaces() async throws {
        for (scheme, language) in [(ThemeMode.light, UILanguage.en), (.dark, .fa)] {
            await appearance(scheme, language)
            await size()
            for screen in [Screen.media, .studio, .library] {
                app.go(screen)
                try await snap("\(screen.rawValue)-empty-\(scheme.rawValue)-\(language.rawValue)")
            }
            await size(1000, 660, sidebar: 320)
            for screen in [Screen.library, .studio, .media] {
                app.go(screen)
                try await snap("\(screen.rawValue)-empty-min-\(scheme.rawValue)-\(language.rawValue)")
            }
        }
        try check(app.projects.isEmpty && app.jobs.isEmpty && app.liveStatus == .ready, "All empty surfaces leave data and capture state untouched")
        await appearance(.light, .en)
        await size()
    }

    func mediaAndLibrary() async throws {
        app.go(.media)
        let fm = FileManager.default
        let retry = AppPaths.supportDir.appendingPathComponent("Interview 03.mkv")
        try fm.copyItem(at: media.appendingPathComponent("malformed.mkv"), to: retry)
        app.applySettings { $0.keepSourceMedia = true }
        app.mediaQualityOverride = .balanced
        app.mediaLanguageOverride = "en"
        app.addMediaURLs([media.appendingPathComponent("bilingual.mkv"), fixtures.appendingPathComponent("audio/en-islands.wav")])
        app.mediaLanguageOverride = "fa"
        app.mediaQualityOverride = .accurate
        app.addMediaURLs([retry, media.appendingPathComponent("opus.webm"), media.appendingPathComponent("hour.mkv")])
        try check(app.jobs.count == 5 && app.jobs[0].language == "en" && app.jobs[0].quality == .balanced &&
                  app.jobs[4].language == "fa" && app.jobs[4].quality == .accurate, "Language and quality are captured on enqueue")
        try await wait("Track selection allows other jobs to proceed", timeout: 45) {
            self.app.jobs[0].status == .choosing && self.app.jobs[4].status.isActive
        }
        try check(app.jobs[1].status == .done && app.jobs[1].words > 0 && !app.jobs[1].usedFFmpeg, "English native WAV transcription")
        try check(app.jobs[2].status == .failed && app.jobs[2].projectID == nil, "Malformed input never enters the library")
        try check(app.jobs[3].status == .done && app.jobs[3].words > 0 && app.jobs[3].usedFFmpeg && app.jobs[3].kind == .video,
                  "Persian WebM speech transcribed by the bundled reader and TinyASR")
        try check(!app.canChangeModels, "Cannot unload packs during transcription")
        try await snap("media-queue-light-en", after: 70)
        app.cancelJob(app.jobs[4].id)
        try await wait("Hour-long source cancels without a project") {
            !self.app.queueProcessing && self.app.jobs[4].status == .cancelled && self.app.jobs[4].projectID == nil
        }
        try check(try app.projectStore.all().count == 2, "Only successful jobs reached SQLite")
        await appearance(.dark, .fa)
        await size(1000, 660, sidebar: 320)
        try check(app.jobs[2].displayError == app.t("media.invalid"), "File errors follow interface language changes")
        try await snap("media-tracks-min-dark-fa")
        await size()
        try await snap("media-tracks-dark-fa")

        let mixed = app.jobs[0]
        guard let en = mixed.streams.first(where: { $0.audioIndex == 2 && $0.decodable }),
              let fa = mixed.streams.first(where: { $0.audioIndex == 1 && $0.decodable }) else {
            throw EngineError("Missing embedded audio")
        }
        app.setJobStream(mixed.id, stream: fa)
        try check(app.jobs[0].selectedStreamID == fa.id, "First audio track selectable")
        app.setJobStream(mixed.id, stream: en)
        app.confirmTrack(mixed.id)
        try fm.removeItem(at: retry)
        try fm.copyItem(at: media.appendingPathComponent("flac.mkv"), to: retry)
        app.retryJob(app.jobs[2].id)
        try await wait("Second track and a repaired file finish after retry", timeout: 40) {
            !self.app.queueProcessing && self.app.jobs[0].status == .done && self.app.jobs[2].status == .done
        }
        guard let secondID = app.jobs[0].projectID, let p = try app.projectStore.load(secondID),
              let path = p.mediaPath else { throw EngineError("Missing saved bilingual project") }
        try check(p.mediaAudioIndex == 2 && p.language.asr == "en" && p.wordCount > 0 && p.quality == .balanced,
                  "Chosen track and English transcript survive database reload")
        try check(path != mixed.url.path && fm.fileExists(atPath: path) && (try Hashing.sha256(fileAt: URL(fileURLWithPath: path))) == (try Hashing.sha256(fileAt: mixed.url)),
                  "Retained media is a byte-identical local copy")
        try check(app.jobs[2].displayError == nil && app.jobs[2].words > 0 && app.jobs[2].size > 100_000, "Retry clears the previous failure and refreshes file details")
        let ownedFiles = try fm.contentsOfDirectory(at: AppPaths.mediaDir, includingPropertiesForKeys: nil)
        try check(ownedFiles.count == 4 && app.projects.count == 4, "No temporary media left behind")
        await size(1000, 660, collapsed: true)
        try await snap("media-results-min-dark-fa-collapsed")
        await appearance(.light, .en)
        await size()
        try await snap("media-results-light-en")

        app.jobs.removeAll { $0.id != mixed.id }
        app.addMediaURLs([fixtures.appendingPathComponent("generated/long-fa.wav")])
        try await wait("Long source reaches native speech recognition") { self.app.jobs.last?.status == .transcribing && (self.app.jobs.last?.progress ?? 0) > 0.1 }
        try await snap("media-transcribing-light-en", after: 60)
        // A file job and dictation can share one pack. Cancelling the job
        // must never terminate the independent live session or lose its PCM.
        let speech = try await AudioDecoder.decode(url: fixtures.appendingPathComponent("audio/fa-scientists.wav"))
        let pcm = try speech.pcm.read(0..<speech.pcm.count)
        try await app.startFixture(language: "fa")
        try await app.feedMeasuredFixture(Array(pcm.prefix(32_000)))
        try check(app.liveStatus == .listening && app.queueProcessing && app.jobs[1].status == .transcribing,
                  "File recognition leaves the live recognizer responsive")
        app.cancelJob(app.jobs[1].id)
        try await wait("Active recognition is cancellable") { !self.app.queueProcessing && self.app.jobs.last?.status == .cancelled }
        try await app.feedMeasuredFixture(Array(pcm.dropFirst(32_000)))
        app.stopLive()
        try await wait("Live dictation completes after cancelling only the file job") { self.app.liveStatus == .completed }
        try check(app.fixturePCMMatches(pcm) && app.liveWordCounts.committed > 0 && app.liveError == nil,
                  "Cancelling a file preserves live audio and committed speech")
        try check(app.discardLiveTake(), "Concurrent test take discarded")
        try check(try app.projectStore.all().count == 4, "Recognition cancellation cannot save a partial project")
        app.go(.library)
        app.selectedProjectID = secondID
        app.libraryLayout = .list
        try await snap("library-list-light-en")
        app.libraryQuery = "Morning show"
        try check(app.filteredProjects.isEmpty && app.projects.count == 4, "No-match search keeps all projects")
        try await snap("library-search-light-en")
        await appearance(.dark, .fa)
        app.libraryQuery = "گفت‌وگو"
        try await snap("library-search-dark-fa")
        await size(1000, 660, sidebar: 320)
        try await snap("library-search-min-dark-fa")
        app.libraryQuery = ""
        try await snap("library-list-min-dark-fa")
        app.libraryLayout = .grid
        try await snap("library-grid-min-dark-fa")
        await size()
        try await snap("library-grid-dark-fa")
        await appearance(.light, .en)
        await size(1000, 660, collapsed: true)
        try await snap("library-grid-min-light-en-collapsed")
        app.libraryLayout = .list
        await size()
        app.duplicateProject(secondID)
        guard let copy = app.projects.first(where: { $0.mediaPath == path && $0.id != secondID }) else {
            throw EngineError("Missing duplicate")
        }
        app.deleteProject(copy.id)
        try check(fm.fileExists(atPath: path), "Deleting a duplicate retains the original media")
        app.openJobTranscript(mixed.id)
        try check(app.selectedProjectID == secondID && app.screen == .studio, "Media opens the correct Studio project")
    }
}
#endif
