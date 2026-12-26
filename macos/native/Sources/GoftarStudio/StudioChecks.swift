#if GOFTAR_REVIEW
// These edits, local recordings and playback never touch the user's library.
import AppKit
import GoftarKit

extension PhaseFourChecks {
    private func editors(_ view: NSView) -> [NSTextView] {
        if let text = view as? NSTextView, text.identifier?.rawValue == "GoftarText" { return [text] }
        return view.subviews.flatMap { editors($0) }
    }

    private func checkTextLayout(_ name: String) throws {
        let visible = editors(window.contentView!).filter { !$0.visibleRect.isEmpty }
        try check(!visible.isEmpty && visible.allSatisfy {
            guard let container = $0.textContainer, let layout = $0.layoutManager else { return false }
            layout.ensureLayout(for: container)
            let bottom = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            return bottom <= $0.frame.height + 1 && abs(container.containerSize.width - $0.frame.width) < 2
        }, name)
    }

    func studio() async throws {
        app.newEmptyTranscript()
        try await snap("studio-new-light-en")
        guard let draft = app.selectedProject, let textView = editors(window.contentView!).first else {
            throw EngineError("Missing new transcript editor")
        }
        try check(draft.segments.count == 1 && draft.duration == 0 && app.playback.status == .none,
                  "A blank transcript is editable with no implied audio")
        window.makeKeyAndOrderFront(nil)
        try check(window.makeFirstResponder(textView), "Keyboard focus enters the actual paragraph editor")
        for value in ["سلام ", "Goftar ", "Studio\n", "A new line."] {
            textView.insertText(value, replacementRange: textView.selectedRange())
            await SnapshotRunner.sleep(65)
        }
        let typed = "سلام Goftar Studio\nA new line."
        try check(textView.string == typed && app.selectedProject?.segments.first?.text == typed &&
                  app.selectedProject?.wordCount == 6, "Typing retains whitespace and mixed scripts")
        textView.breakUndoCoalescing()
        textView.insertText(" More", replacementRange: textView.selectedRange())
        await SnapshotRunner.sleep(120)
        try check(app.canUndoTranscript && textView.undoManager === window.undoManager, "Undo targets the document window")
        app.undoTranscript()
        await SnapshotRunner.sleep(120)
        try check(app.selectedProject?.segments.first?.text == typed && textView.string == typed, "Native text undo")
        app.redoTranscript()
        await SnapshotRunner.sleep(120)
        try check(textView.string == typed + " More" && app.selectedProject?.segments.first?.text == textView.string, "Native text redo")
        window.makeFirstResponder(nil)
        try check(try app.flushSave() && app.projectStore.load(draft.id)?.wordCount == 7, "Typed text persisted in SQLite")
        try await snap("studio-typed-light-en")
        try checkTextLayout("All mixed lines fit the edited paragraph")

        // Import a real bilingual MKV. Use precisely its selected track as the reference.
        app.go(.media)
        let url = media.appendingPathComponent("bilingual.mkv")
        app.mediaLanguageOverride = "en"
        app.addMediaURLs([url])
        try await wait("Studio test reaches track choice") { self.app.jobs.first?.status == .choosing }
        guard let job = app.jobs.first, let second = job.streams.first(where: { $0.audioIndex == 2 }) else {
            throw EngineError("Missing English track")
        }
        app.setJobStream(job.id, stream: second)
        app.confirmTrack(job.id)
        try await wait("Local English transcription finished") { self.app.jobs.first?.status == .done }
        guard let projectID = app.jobs.first?.projectID else { throw EngineError("No completed project") }
        app.openProject(projectID)
        let player = app.playback
        try await wait("Transcript audio prepared") { player.status == .ready }
        let audio = try await AudioDecoder.decode(url: url, streamIndex: second.id)
        let expected = try WaveformSnapshot.overview(audio.pcm)
        try check(player.projectID == projectID && player.overview == expected && player.duration == audio.duration,
                  "Overview matches the exact second audio track and full duration")
        try await snap("studio-track-light-en")
        try checkTextLayout("All English transcript lines are visible")
        player.seek(to: 0.62)
        try check(abs(player.seconds - 0.62) < 1 / 16_000.0, "Seek resolves to the nearest PCM sample")
        player.play()
        try await wait("Muted test player advances on AVAudioPlayerNode time", timeout: 4) { player.seconds > 1.15 }
        player.pause()
        let paused = player.seconds
        await SnapshotRunner.sleep(150)
        try check(player.status == .ready && player.seconds == paused, "Pause freezes playback")
        player.play()
        player.seek(to: player.duration - 0.45)
        try await wait("Seek during playback reaches the end exactly", timeout: 4) {
            player.status == .ready && player.seconds == player.duration
        }
        player.play()
        try await wait("Replay starts at the beginning", timeout: 4) { player.playing && player.seconds > 0 && player.seconds < 1 }
        app.go(.library)
        try check(player.status == .none && !player.hasAudio && player.overview == .empty, "Navigation stops playback and releases the PCM file")
        try await studioEditing(projectID)
        try await studioTypography()

        let missing = Project(name: "Audio unavailable", kind: .audio, sourceName: "Interview.m4a",
                              mediaPath: media.appendingPathComponent("malformed.mkv").path, duration: 7,
                              segments: [Segment(start: 0, end: 6, text: typed, words: [], paraBreakBefore: true)])
        try app.projectStore.save(missing)
        app.refreshProjects()
        app.openProject(missing.id)
        try await wait("Malformed media never produces a decorative waveform") { player.status == .unavailable && player.overview == .empty }
        try await snap("studio-unavailable-light-en")
        var wrongTrack = missing
        wrongTrack.mediaPath = url.path
        wrongTrack.mediaAudioIndex = 99
        player.prepare(wrongTrack)
        try await wait("A missing audio track never silently plays the first track") { player.status == .unavailable }
        wrongTrack.mediaPath = media.appendingPathComponent("hour.mkv").path
        wrongTrack.mediaAudioIndex = nil
        player.prepare(wrongTrack)
        await SnapshotRunner.sleep(65)
        app.openProject(draft.id)
        await SnapshotRunner.sleep(360)
        try check(player.status == .none && player.projectID == nil, "Changing projects cancels long audio preparation")
    }

    private func studioEditing(_ id: String) async throws {
        app.openProject(id)
        try await wait("Studio can reopen the same project immediately") { self.app.playback.hasAudio }
        guard let original = app.selectedProject, let segment = original.segments.first,
              segment.words.count > 6 else { throw EngineError("Missing real English recognition") }
        let sid = segment.id
        app.playback.seek(to: segment.words[3].start)
        app.selectSegment(sid, toggle: false)
        app.splitSegment(sid)
        try check(app.selectedProject?.segments.first?.words.count == 3, "Split follows the nearest word at the real playhead")
        await SnapshotRunner.sleep(120)
        app.undoTranscript()
        try check(app.selectedProject?.segments == original.segments, "Undo split restores the original words and times")
        await SnapshotRunner.sleep(120)
        app.redoTranscript()
        try check(app.selectedProject?.segments.count == original.segments.count + 1, "Redo split")
        await SnapshotRunner.sleep(120)
        app.selectAllSegments()
        try check(app.copySelectedSegments(kind: .cleanText), "Multiple paragraphs copy in document order")
        app.mergeWithNext(sid)
        await SnapshotRunner.sleep(120)
        app.undoTranscript()
        try check(app.selectedProject?.segments.count == original.segments.count + 1, "Undo merge")
        await SnapshotRunner.sleep(120)
        app.undoTranscript()
        try check(app.selectedProject?.segments == original.segments, "Return to unedited speech")
        await SnapshotRunner.sleep(120)
        app.updateSelectedProject { $0.name = "East African islands" }
        app.setSpeaker(sid, speaker: "Narrator")
        app.findText = "INDIAN"
        app.replaceText = "Indian"
        app.findOpen = true
        await size(1000, 660, sidebar: 320)
        try await snap("studio-find-min-light-en")
        app.replaceText = "western Indian"
        app.replaceAllInTranscript()
        try check(app.selectedProject?.segments.first?.text.contains("western Indian") == true, "Replace matches case-insensitive search")
        app.findOpen = false
        app.transcriptView = .original
        try await snap("studio-original-min-light-en")
        app.transcriptView = .edited
        app.applySettings { $0.autosave = false }
        app.updateSelectedProject { $0.cueSettings.maxChars = 24 }
        try await snap("studio-edited-min-light-en")
        await size()
        app.studioTab = .subtitles
        try await snap("studio-cues-light-en")
        let generated = app.currentCues
        guard let cue = generated.first else { throw EngineError("No automatic cues") }
        try check(app.selectedProject?.cues == nil && generated == app.currentCues, "Automatic cue IDs remain stable before editing")
        guard let editor = editors(window.contentView!).first(where: { $0.string == cue.text }) else {
            throw EngineError("No native subtitle editor")
        }
        let caption = "The East African islands"
        window.makeFirstResponder(editor)
        editor.insertText(caption, replacementRange: NSRange(location: 0, length: (cue.text as NSString).length))
        await SnapshotRunner.sleep(130)
        window.makeFirstResponder(nil)
        try check(app.selectedProject?.cues?.first?.text == caption, "Editing a generated cue changes the actual row")
        app.updateCueStart(cue.id, value: 0.18)
        app.updateCueEnd(cue.id, value: 1.42)
        try check(app.currentCues[0].start == 0.18 && app.currentCues[0].end == 1.42,
                  "Manual cue times and text materialize as one custom list")
        try check(app.saveState == .dirty, "Cue changes await manual save")
        await appearance(.dark, .fa)
        await size(1000, 660, sidebar: 320)
        try await snap("studio-cues-min-dark-fa")
        try checkTextLayout("Subtitle rows fit the narrow RTL layout")
        try check(parseCueTime("۰۱:۰۲٫۵۰") == 62.5 && parseCueTime("01:02:03.5") == 3723.5 &&
                  parseCueTime("1:99") == nil && parseCueTime("::") == nil &&
                  parseCueTime("1e100") == nil && parseCueTime("∞") == nil, "Bilingual cue-time parsing and invalid input")
        app.exportFormat = .srt
        app.exportSheet = true
        try await auxiliary("studio-export-min-dark-fa", kind: "sheet")
        app.exportSheet = false
        await SnapshotRunner.sleep(250)
        let subtitle = app.renderSelectedExport(format: .srt)?.text ?? ""
        try check(subtitle.contains("00:00:00,180 --> 00:00:01,420"), "Edited times survive actual Studio export")
        app.addCue()
        await SnapshotRunner.sleep(120)
        app.deleteCue(app.currentCues.last!.id)
        try check(app.currentCues.count == generated.count, "Add and delete a cue")
        try check(app.flushSave(), "Save subtitles")
        guard let edited = try app.projectStore.load(id) else { throw EngineError("Lost project") }
        try check(edited.cues?.first?.text == caption && edited.cues?.first?.end == 1.42 &&
                  edited.segments.first?.originalText == segment.text && edited.mediaAudioIndex == 2,
                  "Timed edits, original speech and audio selection persist together")
        for kind in TranscriptCopyKind.allCases {
            let expected = TranscriptClipboard.render(project: edited, kind: kind)
            try check(app.copyTranscript(kind: kind, confirm: false) && app.transcriptPasteboard.string(forType: .string) == expected,
                      "Studio clipboard \(kind.rawValue)")
        }
        for format in ExportFormat.allCases {
            let rendered = app.renderSelectedExport(format: format)
            try check(rendered?.text == Exporters.render(edited, app.exportOptions(format: format)), "Studio export \(format.rawValue)")
        }
        guard let backup = app.encodeSelectedBackup() else { throw EngineError("Could not encode project backup") }
        let file = AppPaths.supportDir.appendingPathComponent("پشتیبان 01.goftar.json")
        try backup.text.write(to: file, atomically: true, encoding: .utf8)
        app.go(.library)
        let copyID = try app.importBackup(from: file)
        let copy = try app.projectStore.load(copyID)
        try check(try copyID != id && copy?.cues == edited.cues && copy?.segments == edited.segments &&
                  copy?.mediaAudioIndex == 2 && app.projectStore.load(id)?.segments == edited.segments,
                  "Backup restores a distinct project and preserves the original")
        app.openProject(copyID)
        app.restoreProjectSnapshot(original, actionName: "Stale action")
        try check(app.selectedProjectID == copyID && app.selectedProject?.cues == edited.cues, "Undo never crosses project boundaries")
        app.go(.library)
        app.applySettings { $0.autosave = true }
        await size()
        await appearance(.light, .en)
    }

    private func studioTypography() async throws {
        app.go(.media)
        app.mediaLanguageOverride = "fa"
        app.mediaQualityOverride = .balanced
        app.addMediaURLs([fixtures.appendingPathComponent("generated/long-fa.wav")])
        try await wait("Real long-form Persian transcription complete", timeout: 90) {
            self.app.jobs.last?.status == .done
        }
        guard let id = app.jobs.last?.projectID else { throw EngineError("Missing long recording") }
        app.openProject(id)
        try await wait("Full Persian recording decoded for playback") { self.app.playback.hasAudio }
        app.playback.seek(to: 56.75)
        await appearance(.dark, .fa)
        try await snap("studio-persian-dark-fa")
        try checkTextLayout("Large Persian paragraphs fit their TextKit containers")
        await size(1000, 660, sidebar: 320)
        try await snap("studio-persian-min-dark-fa")
        try checkTextLayout("Resizing reflows Persian without hiding final lines")
        await size(1000, 660, collapsed: true)
        app.studioTab = .subtitles
        try await snap("studio-subtitles-min-dark-fa-collapsed")
        app.studioTab = .transcript
        app.focusMode = true
        await size()
        try await snap("studio-persian-focus-dark-fa")
        app.focusMode = false
        app.go(.library)

        // Authored, untimed material specifically for typography and bidirectional layout.
        // Leave the media path empty so the UI cannot imply an alignment with test speech.
        let lines = [
            "وقتی می‌خواهیم صدای یک محله را ثبت کنیم، از کجا شروع می‌کنیم؟ از خیابان‌های شلوغ یا از صداهای آرامی که هر روز بی‌توجه از کنارشان می‌گذریم؟",
            "همیشه چند دقیقه فقط گوش می‌دهم. صدای باز شدن کرکرهٔ نانوایی، قدم‌های رهگذرها و زنگ دوچرخه شاید عادی به نظر برسند، اما هر کدام ساعت و حال‌وهوای محله را نشان می‌دهند.",
            "How much of the original recording do you keep in the final cut?",
            "گاهی از یک ساعت ضبط، فقط ۳۰ ثانیه را نگه می‌دارم. متن گفت‌وگو را کنار فایل WAV باز می‌کنم و در مرحلهٔ آخر با هدفون به فاصلهٔ میان جمله‌ها گوش می‌دهم.",
            "برای قسمت بعدی به ایستگاه راه‌آهن می‌رویم. این بار می‌خواهیم صدای اولین قطار صبح را از دو سمت سکو بشنویم."
        ]
        let paragraphs = lines.enumerated().map { index, text in
            var seg = Segment(start: 0, end: 0, text: text,
                              words: redistributeWords(text, start: 0, end: 0), paraBreakBefore: true)
            seg.speaker = [0, 2].contains(index) ? "مینا" : "سارا"
            return seg
        }
        let mix = Project(name: "صدای محله", kind: .audio, sourceName: "", duration: 0,
                          segments: paragraphs, snippet: makeSnippet(paragraphs))
        try app.projectStore.save(mix)
        app.refreshProjects()
        app.openProject(mix.id)
        app.inspectorVisible = false
        try await snap("studio-mixed-dark-fa")
        try checkTextLayout("English and Persian paragraphs fit side by side in RTL")
        await size(1000, 660, sidebar: 320)
        await appearance(.light, .fa)
        try await snap("studio-mixed-min-light-fa")
        app.inspectorPopoverVisible = true
        try await auxiliary("studio-inspector-light-fa", kind: "popover")
        app.inspectorPopoverVisible = false
        app.applySettings { $0.editorFontSize = 21 }
        await size(1000, 660, collapsed: true)
        try await snap("studio-mixed-min-light-fa-collapsed")
        try checkTextLayout("Large text survives a compact RTL resize")
        await appearance(.light, .en)
        app.applySettings { $0.editorFontSize = 16 }
        await size()
        try await snap("studio-mixed-light-en")
        app.exportSheet = true
        try await auxiliary("studio-export-light-en", kind: "sheet")
        app.exportFormat = .json
        app.exportWords = true
        try await auxiliary("studio-export-json-light-en", kind: "sheet")
        app.exportFormat = .txt
        try await auxiliary("studio-export-text-light-en", kind: "sheet")
        app.exportSheet = false
        await SnapshotRunner.sleep(250)
        app.exportFormat = .srt
    }

    private func auxiliary(_ name: String, kind: String) async throws {
        await SnapshotRunner.captureAux(to: out, name: name, classNameContains: kind)
        let file = out.appendingPathComponent(name + ".png")
        try check(FileManager.default.fileExists(atPath: file.path), "Native \(kind) opens for \(name)")
        screens.append(name)
    }
}
#endif
