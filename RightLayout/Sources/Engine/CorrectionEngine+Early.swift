import Foundation

// MARK: - Correcting a word while it is typed

extension CorrectionEngine {
    /// Whether the start of a word that `EarlyCorrectionRule` recognized may be corrected
    /// now, and the transaction to track it with. Nil leaves the word for its end.
    func planEarlyCorrection(
        _ early: EarlyCorrection,
        phraseBuffer: String = "",
        bundleId: String?
    ) async -> CorrectionTransaction? {
        guard let hypothesis = early.hypothesis, await shouldCorrect(for: bundleId) else { return nil }
        guard await settings.behaviorPreset != .conservative,
              await settings.autoCorrectionLimits.minimumWordLength <= early.typed.count else { return nil }
        if DecisionPipeline.isEnabled(.userDictionary),
           await UserDictionary.shared.keepsWord(startingWith: early.typed) {
            return nil
        }
        // Typed again right after its correction was taken back.
        if let reverted = lastRevertedState,
           Date().timeIntervalSince(reverted.timestamp) < 10.0,
           reverted.originalText.lowercased().hasPrefix(early.typed.lowercased()) {
            return nil
        }

        let features = await featureExtractor.extract(
            text: early.typed,
            phraseBuffer: phraseBuffer,
            appBundleId: bundleId ?? "unknown",
            intent: "prose"
        )
        if await settings.isLearningEnabled,
           await personalizationEngine.demote(policy: .autoApply, features: features) != .autoApply {
            return nil
        }

        let (_, transaction) = await applyCorrection(
            original: early.typed,
            corrected: early.converted,
            from: early.source,
            to: early.target,
            hypothesis: hypothesis,
            bundleId: bundleId,
            features: features,
            riskPolicy: .autoApply,
            correctionPolicy: .autoApplied
        )
        // For the hotkey pressed right away, before the word goes on.
        setEarlyCycling(from: early.typed, to: early.converted, hypothesis: hypothesis)
        return transaction
    }

    /// Follows an early correction until its word ends, so taking it back is learned from.
    /// It isn't in the history yet: the whole word will be.
    func trackEarlyCorrection(_ transaction: CorrectionTransaction) async {
        committedTransactions[transaction.id] = transaction
        lastCommittedTransactionId = transaction.id
        await feedbackCollector.begin(transaction: transaction)
    }

    /// The word ended: its own transaction takes over.
    func forgetEarlyCorrection(_ id: UUID) async {
        committedTransactions[id] = nil
        if lastCommittedTransactionId == id {
            lastCommittedTransactionId = nil
        }
        await feedbackCollector.discard(transactionId: id)
    }

    func isKnownWord(_ word: String, language: Language) async -> Bool {
        await router.isKnownWord(word, language: language)
    }

    /// The outcome for a word corrected while it was typed, once it is finished.
    ///
    /// `planned` is the usual check of `word.originalWord`. If it agrees, or the word is no
    /// word of the layout it was typed in, what is shown stays; otherwise the word goes
    /// back to how it was typed. A tail follows either as it is.
    func settleEarlyCorrection(
        _ early: EarlyCorrection,
        word: EventMonitor.FinishedEarlyWord,
        planned: PlannedCorrection,
        bundleId: String?
    ) async -> PlannedCorrection {
        var confirmed = false
        if case .autoReplace = planned.plan, planned.result.targetLanguage == early.target {
            confirmed = true
        }
        var stays = confirmed
        if !stays {
            stays = await router.keepsEarlyCorrection(early, original: word.originalWord, shown: word.shownWord)
        }
        // Made for the typed word, which isn't in the field any more.
        pendingSuggestion = nil

        let original = word.original + word.tail
        let shown = word.shown + word.tail
        let outcome = stays ? shown : original
        var transaction: CorrectionTransaction?
        if stays, let hypothesis = early.hypothesis {
            (_, transaction) = await applyCorrection(
                original: original,
                corrected: shown,
                from: early.source,
                to: early.target,
                hypothesis: hypothesis,
                bundleId: planned.result.transaction?.bundleId ?? bundleId,
                features: planned.result.transaction?.features,
                riskPolicy: .autoApply,
                correctionPolicy: .autoApplied
            )
            setEarlyCycling(from: original, to: shown, hypothesis: hypothesis)
        } else {
            setEarlyCycling(
                from: shown,
                to: original,
                hypothesis: hypothesisFor(source: early.target, target: early.source)
            )
        }
        DecisionProbe.record(.earlyCorrection, .contributed, stays ? .earlyStays : .earlyGoesBack, [outcome])

        let result = CorrectionResult(
            corrected: outcome,
            action: .applied,
            // The word before is corrected along with this one only if this one agrees.
            pendingCorrection: confirmed ? planned.result.pendingCorrection : nil,
            pendingOriginal: confirmed ? planned.result.pendingOriginal : nil,
            trackingId: transaction?.id,
            transaction: transaction,
            transliterationSuggestion: nil,
            confidence: planned.result.confidence,
            // With a tail, the layout is already the one the user chose.
            targetLanguage: word.tail.isEmpty ? (stays ? early.target : early.source) : nil,
            evidence: planned.result.evidence
        )
        let candidate = CorrectionCandidate(
            original: original,
            replacement: outcome,
            pendingOriginal: result.pendingOriginal,
            pendingReplacement: result.pendingCorrection,
            trackingId: result.trackingId,
            transaction: transaction,
            transliterationSuggestion: nil
        )
        let trail = [planned.trail, stays ? "early=stays" : "early=goes_back"].compactMap { $0 }
        return PlannedCorrection(result: result, plan: .autoReplace(candidate), trail: trail.joined(separator: ","))
    }

    /// Lets the hotkey toggle between what was typed and what replaced it.
    private func setEarlyCycling(from original: String, to replacement: String, hypothesis: LanguageHypothesis) {
        cyclingState = CyclingContext(
            originalText: original,
            alternatives: [
                CyclingContext.Alternative(text: original, hypothesis: nil),
                CyclingContext.Alternative(text: replacement, hypothesis: hypothesis)
            ],
            currentIndex: 1,
            wasAutomatic: true,
            autoHypothesis: hypothesis,
            timestamp: Date(),
            trailingSeparator: "",
            visibleAlternativesCount: 2,
            cycleCount: 0
        )
    }
}
