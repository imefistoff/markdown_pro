import XCTest
@testable import MarkdownProCore

/// Review-loop data layer: proposals, rounds, attention, annotations, verdicts.
/// Verdict/annotation tests arrive in later tasks; this file starts with
/// submit/attention/decode coverage and grows.
final class ReviewTests: XCTestCase {
    private var tempPath = ""
    private var repo: Repository!
    private var projectId: Int64 = 0
    private var taskId: Int64 = 0

    override func setUpWithError() throws {
        tempPath = (NSTemporaryDirectory() as NSString)
            .appendingPathComponent("mdpro-review-\(UUID().uuidString).sqlite")
        repo = Repository(db: try Database.open(path: tempPath))
        projectId = try repo.createProject(name: "P")
        taskId = try repo.createTask(projectId: projectId, title: "T", status: .inProgress)
    }

    override func tearDownWithError() throws {
        repo = nil
        for suffix in ["", "-wal", "-shm"] {
            try? FileManager.default.removeItem(atPath: tempPath + suffix)
        }
    }

    // submit_for_review: creates a needs_review proposal and flags the task
    func testSubmitForReviewCreatesProposalAndFlagsTask() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/proposal.md", title: "Fix crash")
        let doc = try repo.document(id: docId)!
        XCTAssertEqual(doc.kind, .proposal)
        XCTAssertEqual(doc.state, .needsReview)
        XCTAssertEqual(doc.round, 1)
        XCTAssertEqual(doc.taskId, taskId)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .needsReview)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.actor == "claude" && $0.message.contains("submitted") })
    }

    // Resubmitting the same task+path bumps the round instead of duplicating
    func testResubmitBumpsRound() throws {
        let first = try repo.submitForReview(taskId: taskId, path: "/tmp/proposal.md", title: nil)
        let second = try repo.submitForReview(taskId: taskId, path: "/tmp/proposal.md", title: nil)
        XCTAssertEqual(first, second, "resubmission must reuse the document row")
        XCTAssertEqual(try repo.document(id: first)!.round, 2)
        XCTAssertEqual(try repo.document(id: first)!.state, .needsReview)
    }

    // setAttention flips and clears the flag with attribution
    func testSetAttention() throws {
        try repo.setAttention(taskId: taskId, attention: .executing)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .executing)
        try repo.setAttention(taskId: taskId, attention: nil)
        XCTAssertNil(try repo.getTask(id: taskId)!.task.attention)
    }

    // listTasks(attention:) filters
    func testListTasksAttentionFilter() throws {
        let other = try repo.createTask(projectId: projectId, title: "Other")
        try repo.setAttention(taskId: taskId, attention: .readyToExecute)
        let hits = try repo.listTasks(attention: .readyToExecute).map(\.id)
        XCTAssertEqual(hits, [taskId])
        XCTAssertFalse(hits.contains(other))
    }

    // attach_document kind lands in the row; default stays note
    func testAttachDocumentKind() throws {
        let wiki = try repo.attachDocument(taskId: nil, projectId: projectId,
                                           path: "/tmp/wiki.md", title: "Wiki", kind: .wiki)
        XCTAssertEqual(try repo.document(id: wiki)!.kind, .wiki)
        let plain = try repo.attachDocument(taskId: taskId, projectId: nil,
                                            path: "/tmp/n.md", title: nil)
        XCTAssertEqual(try repo.document(id: plain)!.kind, .note)
        XCTAssertNil(try repo.document(id: plain)!.state)
    }

    // Annotation lifecycle: open on the current round, addressed with reply
    func testAnnotationLifecycle() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        let annId = try repo.addAnnotation(documentId: docId, quote: "use SQLite",
                                           prefix: "we should ", suffix: " for this",
                                           comment: "agreed, but WAL mode please")
        var anns = try repo.annotations(documentId: docId)
        XCTAssertEqual(anns.count, 1)
        XCTAssertEqual(anns[0].state, .open)
        XCTAssertEqual(anns[0].round, 1)
        XCTAssertEqual(anns[0].author, "user")

        try repo.updateAnnotation(id: annId, comment: "WAL + busy timeout")
        try repo.resolveAnnotation(id: annId, reply: "done — WAL enabled in SQLite.swift")
        anns = try repo.annotations(documentId: docId)
        XCTAssertEqual(anns[0].state, .addressed)
        XCTAssertEqual(anns[0].comment, "WAL + busy timeout")
        XCTAssertEqual(anns[0].reply, "done — WAL enabled in SQLite.swift")
        XCTAssertNotNil(anns[0].resolvedAt)

        try repo.deleteAnnotation(id: annId)
        XCTAssertTrue(try repo.annotations(documentId: docId).isEmpty)
    }

    // Annotations made after a resubmission carry the new round
    func testAnnotationTracksDocumentRound() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        _ = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md") // round 2
        let annId = try repo.addAnnotation(documentId: docId, quote: "q", comment: "c")
        XCTAssertEqual(try repo.annotations(documentId: docId).first { $0.id == annId }?.round, 2)
    }

    // open_annotations is round-scoped: only OPEN comments stamped with the
    // document's CURRENT round count. Prior-round opens left behind on
    // resubmit are history, not actionable work.
    func testOpenAnnotationCountIsRoundScoped() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")

        // Round 1: two comments; resolve one, leave the other open.
        let a = try repo.addAnnotation(documentId: docId, quote: "A",
                                       comment: "fix A")
        _ = try repo.addAnnotation(documentId: docId, quote: "B", comment: "fix B")
        try repo.resolveAnnotation(id: a, reply: "done")

        // Resubmit WITHOUT resolving B -> document bumps to round 2, B stays
        // an open round-1 annotation.
        _ = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        XCTAssertEqual(try repo.document(id: docId)!.round, 2)

        // A fresh open comment on round 2.
        _ = try repo.addAnnotation(documentId: docId, quote: "C", comment: "fix C")

        // Round-scoped: only C is actionable now.
        XCTAssertEqual(try repo.openAnnotationCount(documentId: docId), 1)
        // Sanity: the naive all-rounds filter would over-count (B + C).
        XCTAssertEqual(
            try repo.annotations(documentId: docId).filter { $0.state == .open }.count,
            2)

        // Resolving the current-round comment drains the count to zero;
        // the stale round-1 open still does not resurface it.
        try repo.resolveAnnotation(
            id: try repo.annotations(documentId: docId).first { $0.quote == "C" }!.id,
            reply: "done")
        XCTAssertEqual(try repo.openAnnotationCount(documentId: docId), 0)
    }

    // Missing document id throws, like its sibling lookups.
    func testOpenAnnotationCountThrowsForUnknownDocument() throws {
        XCTAssertThrowsError(try repo.openAnnotationCount(documentId: 999_999)) { error in
            guard case Repository.RepositoryError.notFound = error else {
                return XCTFail("expected RepositoryError.notFound, got \(error)")
            }
        }
    }

    // Approve: doc approved, task ready_to_execute
    func testApproveVerdict() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        try repo.applyVerdict(.approve, documentId: docId)
        XCTAssertEqual(try repo.document(id: docId)!.state, .approved)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .readyToExecute)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.actor == "user" && $0.kind == "review" && $0.message.contains("approved") })
    }

    // Request changes: doc + attention both changes_requested
    func testRequestChangesVerdict() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        try repo.applyVerdict(.requestChanges, documentId: docId)
        XCTAssertEqual(try repo.document(id: docId)!.state, .changesRequested)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .changesRequested)
    }

    // Reject: doc rejected, attention cleared, task back to todo
    func testRejectVerdictMovesTaskToTodo() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        try repo.applyVerdict(.reject, documentId: docId)
        XCTAssertEqual(try repo.document(id: docId)!.state, .rejected)
        let task = try repo.getTask(id: taskId)!.task
        XCTAssertNil(task.attention)
        XCTAssertEqual(task.status, .todo)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.message == "moved from In Progress to Todo" })
    }

    // Rejecting a proposal whose task is ALREADY todo settles the doc but must
    // not emit a redundant status-move activity (the no-op branch).
    func testRejectVerdictLeavesAlreadyTodoTaskUnchanged() throws {
        let todoTask = try repo.createTask(projectId: projectId, title: "Todo", status: .todo)
        let docId = try repo.submitForReview(taskId: todoTask, path: "/tmp/t.md")
        try repo.applyVerdict(.reject, documentId: docId)
        XCTAssertEqual(try repo.document(id: docId)!.state, .rejected)
        let task = try repo.getTask(id: todoTask)!.task
        XCTAssertNil(task.attention)
        XCTAssertEqual(task.status, .todo)
        XCTAssertFalse(try repo.getTask(id: todoTask)!.activity.contains { $0.message.contains("moved") },
                       "no status-move activity when the task was already Todo")
    }

    // reviewQueue orders newest-first (COALESCE(updated_at, created_at) DESC, id DESC).
    func testReviewQueueOrdersNewestFirst() throws {
        let taskB = try repo.createTask(projectId: projectId, title: "B")
        let a = try repo.submitForReview(taskId: taskId, path: "/tmp/a.md")
        let b = try repo.submitForReview(taskId: taskB, path: "/tmp/b.md")
        XCTAssertEqual(try repo.reviewQueue().map(\.document.id), [b, a],
                       "the most recently submitted proposal sorts first")
    }

    // updateAnnotation/deleteAnnotation throw on an unknown id, like resolveAnnotation.
    func testUpdateAnnotationThrowsForUnknownId() throws {
        XCTAssertThrowsError(try repo.updateAnnotation(id: 999_999, comment: "x")) { error in
            guard case Repository.RepositoryError.notFound = error else { return XCTFail("expected notFound, got \(error)") }
        }
    }

    func testDeleteAnnotationThrowsForUnknownId() throws {
        XCTAssertThrowsError(try repo.deleteAnnotation(id: 999_999)) { error in
            guard case Repository.RepositoryError.notFound = error else { return XCTFail("expected notFound, got \(error)") }
        }
    }

    // Rejection is feedback, not a tombstone: resubmitting the same path
    // revives the document as the next round, keeping the rejection history.
    func testResubmitAfterRejectRevives() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        try repo.applyVerdict(.reject, documentId: docId)
        let revived = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        XCTAssertEqual(revived, docId, "revival must reuse the rejected document row")
        let doc = try repo.document(id: docId)!
        XCTAssertEqual(doc.state, .needsReview)
        XCTAssertEqual(doc.round, 2)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .needsReview)
    }

    // A new proposal path for the same task supersedes the settled old one
    func testNewPathSupersedesSettledProposals() throws {
        let approved = try repo.submitForReview(taskId: taskId, path: "/tmp/old-approved.md")
        try repo.applyVerdict(.approve, documentId: approved)
        let rejected = try repo.submitForReview(taskId: taskId, path: "/tmp/old-rejected.md")
        try repo.applyVerdict(.reject, documentId: rejected)

        let fresh = try repo.submitForReview(taskId: taskId, path: "/tmp/new.md")

        XCTAssertEqual(try repo.document(id: approved)!.state, .superseded)
        XCTAssertEqual(try repo.document(id: rejected)!.state, .superseded)
        XCTAssertEqual(try repo.document(id: fresh)!.state, .needsReview)
        XCTAssertEqual(try repo.reviewQueue().map(\.id), [fresh])
    }

    // Superseding only touches settled proposals — a live one is left alone
    func testNewPathLeavesUnsettledProposalsAlone() throws {
        let pending = try repo.submitForReview(taskId: taskId, path: "/tmp/pending.md")
        let changes = try repo.submitForReview(taskId: taskId, path: "/tmp/changes.md")
        try repo.applyVerdict(.requestChanges, documentId: changes)

        _ = try repo.submitForReview(taskId: taskId, path: "/tmp/new.md")

        XCTAssertEqual(try repo.document(id: pending)!.state, .needsReview)
        XCTAssertEqual(try repo.document(id: changes)!.state, .changesRequested)
    }

    // Queue: needs_review proposals only, with task/project context
    func testReviewQueueContents() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md", title: "Proposal P")
        _ = try repo.attachDocument(taskId: taskId, projectId: nil, path: "/tmp/n.md", title: "Note")
        var queue = try repo.reviewQueue()
        XCTAssertEqual(queue.map(\.id), [docId])
        XCTAssertEqual(queue[0].taskTitle, "T")
        XCTAssertEqual(queue[0].projectName, "P")
        try repo.applyVerdict(.approve, documentId: docId)
        queue = try repo.reviewQueue()
        XCTAssertTrue(queue.isEmpty, "verdicted docs leave the queue")
    }

    // Verdict on an unknown document fails loudly
    func testVerdictOnMissingDocumentThrows() throws {
        XCTAssertThrowsError(try repo.applyVerdict(.approve, documentId: 999))
    }

    // applyVerdict refuses a non-reviewable kind (a plain note is not a proposal).
    func testApplyVerdictRejectsNonReviewableKind() throws {
        let noteId = try repo.attachDocument(taskId: taskId, projectId: nil,
                                             path: "/tmp/n.md", title: "note", kind: .note)
        XCTAssertThrowsError(try repo.applyVerdict(.approve, documentId: noteId)) { error in
            guard case Repository.RepositoryError.invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
    }

    // applyVerdict refuses a second verdict; the first outcome stands.
    func testApplyVerdictRejectsSecondVerdict() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/p.md")
        try repo.applyVerdict(.approve, documentId: docId)
        XCTAssertThrowsError(try repo.applyVerdict(.reject, documentId: docId)) { error in
            guard case Repository.RepositoryError.invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
        XCTAssertEqual(try repo.document(id: docId)!.state, .approved)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .readyToExecute)
    }

    // Regression: spec/plan are reviewable and must stay approvable (launch flow).
    func testApplyVerdictApprovesSpecKind() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/s.md", kind: .spec)
        try repo.applyVerdict(.approve, documentId: docId)
        XCTAssertEqual(try repo.document(id: docId)!.state, .approved)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .readyToExecute)
    }

    // attachDocument refuses reviewable kinds — they must go through submitForReview.
    func testAttachDocumentRejectsReviewableKind() throws {
        XCTAssertThrowsError(
            try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/p.md", title: "p", kind: .proposal)
        ) { error in
            guard case Repository.RepositoryError.invalidArgument = error else {
                return XCTFail("expected invalidArgument, got \(error)")
            }
        }
    }

    // Opening a non-queued document for review needs the same row shape the
    // queue provides (task title, project name), for any document.
    func testReviewItemForAnyDocument() throws {
        let docId = try repo.attachDocument(taskId: taskId, projectId: nil,
                                            path: "/tmp/p.md", title: "Plan", kind: .plan)
        let item = try repo.reviewItem(documentId: docId)
        XCTAssertEqual(item?.document.id, docId)
        XCTAssertEqual(item?.taskId, taskId)
        XCTAssertEqual(item?.projectName, "P")
        XCTAssertTrue(try repo.reviewQueue().isEmpty, "still not in the queue")
    }
}

extension ReviewTests {
    func testSubmitSpecKindEntersQueue() throws {
        let id = try repo.submitForReview(taskId: taskId, path: "/tmp/spec.md", title: "Spec", kind: .spec)
        XCTAssertEqual(try repo.document(id: id)?.kind, .spec)
        XCTAssertEqual(try repo.document(id: id)?.state, .needsReview)
        XCTAssertTrue(try repo.reviewQueue().contains { $0.document.id == id })
    }

    // A task carries an approved spec AND an attached plan at once. Attach
    // supersedes nothing, so the spec must be untouched (#53).
    func testAttachingAPlanLeavesTheApprovedSpecAlone() throws {
        let specId = try repo.submitForReview(taskId: taskId, path: "/tmp/spec.md", kind: .spec)
        try repo.applyVerdict(.approve, documentId: specId)
        _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/plan.md", title: nil, kind: .plan)
        XCTAssertEqual(try repo.document(id: specId)?.state, .approved)
    }

    // brief/spec are reviewable; plans are attached, never approved (#53)
    func testSubmitRejectsNonReviewableKind() {
        XCTAssertThrowsError(try repo.submitForReview(taskId: taskId, path: "/tmp/n.md", kind: .note))
    }
}

extension ReviewTests {
    // Each submit snapshots the round's file content for cross-round diff.
    func testSubmitSnapshotsRoundContent() throws {
        let path = NSTemporaryDirectory() + "cr-\(UUID().uuidString).md"
        try "round one".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let docId = try repo.submitForReview(taskId: taskId, path: path)
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 1), "round one")

        try "round two changed".write(toFile: path, atomically: true, encoding: .utf8)
        _ = try repo.submitForReview(taskId: taskId, path: path)   // round 2
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 2), "round two changed")
        XCTAssertEqual(try repo.roundContent(documentId: docId, round: 1), "round one",
                       "earlier snapshot is preserved")
        XCTAssertNil(try repo.roundContent(documentId: docId, round: 3))
    }

    // removeDocument must also clean up document_rounds snapshots, or a
    // deleted document's rowid can be reused and diff against stale content.
    func testRemoveDocumentCleansRoundContent() throws {
        let path = NSTemporaryDirectory() + "cr-\(UUID().uuidString).md"
        try "round one".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let docId = try repo.submitForReview(taskId: taskId, path: path)
        XCTAssertNotNil(try repo.roundContent(documentId: docId, round: 1))

        try repo.removeDocument(id: docId)
        XCTAssertNil(try repo.roundContent(documentId: docId, round: 1))
    }

    // Unreadable file → no snapshot, no error (ReviewTests submits fake paths).
    func testSnapshotSkippedWhenFileUnreadable() throws {
        let docId = try repo.submitForReview(
            taskId: taskId, path: "/tmp/mdpro-missing-\(UUID().uuidString).md")
        XCTAssertNil(try repo.roundContent(documentId: docId, round: 1))
    }

    // roundChanges diffs the current round against the previous round
    func testRoundChangesAcrossResubmit() throws {
        let path = NSTemporaryDirectory() + "cr-\(UUID().uuidString).md"
        try "a\nb\nc".write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        let docId = try repo.submitForReview(taskId: taskId, path: path)
        XCTAssertEqual(try repo.roundChanges(documentId: docId), .none, "round 1 has no base")

        try "a\nB\nc\nd".write(toFile: path, atomically: true, encoding: .utf8)
        _ = try repo.submitForReview(taskId: taskId, path: path)   // round 2
        let changes = try repo.roundChanges(documentId: docId)
        XCTAssertEqual(changes.ranges, [ChangedRange(startLine: 2, endLine: 2, kind: .modified),
                                        ChangedRange(startLine: 4, endLine: 4, kind: .added)])
    }

    // MARK: Discarding a proposal (#51)

    // A proposal whose file vanished (deleted worktree) has no valid verdict:
    // discarding it must drop it from the queue AND unflag its task, or the
    // task is left wearing a "Needs review" chip that points at nothing.
    func testRemoveDocumentClearsReviewAttention() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/gone-\(UUID().uuidString).md",
                                             title: "Vanished spec")
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .needsReview)

        try repo.removeDocument(id: docId, actor: "user")

        XCTAssertNil(try repo.getTask(id: taskId)!.task.attention)
        XCTAssertTrue(try repo.reviewQueue().isEmpty)
        XCTAssertTrue(try repo.getTask(id: taskId)!.activity
            .contains { $0.actor == "user" && $0.message.contains("discarded") })
    }

    // Discarding one of two pending proposals must not unflag the task —
    // the other one still needs a verdict.
    func testRemoveDocumentKeepsAttentionWhileAnotherProposalPends() throws {
        let staleId = try repo.submitForReview(taskId: taskId, path: "/tmp/stale-\(UUID().uuidString).md")
        _ = try repo.submitForReview(taskId: taskId, path: "/tmp/live-\(UUID().uuidString).md")

        try repo.removeDocument(id: staleId, actor: "user")

        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .needsReview)
        XCTAssertEqual(try repo.reviewQueue().count, 1)
    }

    // A settled document carries no attention of its own: removing it must
    // leave whatever flag the task is wearing (e.g. ready-to-execute) alone.
    func testRemoveDocumentLeavesUnrelatedAttentionAlone() throws {
        let docId = try repo.submitForReview(taskId: taskId, path: "/tmp/approved-\(UUID().uuidString).md")
        try repo.applyVerdict(.approve, documentId: docId)
        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .readyToExecute)

        try repo.removeDocument(id: docId, actor: "user")

        XCTAssertEqual(try repo.getTask(id: taskId)!.task.attention, .readyToExecute)
    }

    // #53 — briefs queue for review; plans never do.
    func testBriefQueuesForReviewAndPlanDoesNot() throws {
        _ = try repo.submitForReview(taskId: taskId, path: "/tmp/b.md", kind: .brief)
        XCTAssertEqual(try repo.reviewQueue().map(\.document.kind), [.brief])

        _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/p.md", title: nil, kind: .plan)
        XCTAssertEqual(try repo.reviewQueue().map(\.document.kind), [.brief],
                       "an attached plan must not appear in the queue")
    }

    func testApprovedBriefIsReadyToExecute() throws {
        let id = try repo.submitForReview(taskId: taskId, path: "/tmp/b.md", kind: .brief)
        try repo.applyVerdict(.approve, documentId: id)
        XCTAssertEqual(try repo.getTask(id: taskId)?.task.attention, .readyToExecute)
    }

    // MARK: Plans are attached, never reviewed (#53)

    func testPlanIsNotReviewable() throws {
        XCTAssertFalse(DocumentKind.plan.isReviewable)
        XCTAssertThrowsError(try repo.submitForReview(taskId: taskId, path: "/tmp/p.md", kind: .plan))
        let docId = try repo.attachDocument(taskId: taskId, projectId: nil,
                                            path: "/tmp/p.md", title: nil, kind: .plan)
        XCTAssertThrowsError(try repo.applyVerdict(.approve, documentId: docId))
    }

    func testAttachingAPlanFlagsReadyToExecute() throws {
        _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/plan.md", title: nil, kind: .plan)
        XCTAssertEqual(try repo.getTask(id: taskId)?.task.attention, .readyToExecute)
    }

    func testAttachingANoteSetsNoAttention() throws {
        _ = try repo.attachDocument(taskId: taskId, projectId: nil,
                                    path: "/tmp/n.md", title: nil, kind: .note)
        XCTAssertNil(try repo.getTask(id: taskId)!.task.attention)
    }

    // reviewQueue() lists kinds in SQL and isReviewable decides in Swift; a
    // future DocumentKind missed in either fails here.
    func testReviewQueueAgreesWithIsReviewable() throws {
        for kind in DocumentKind.allCases {
            let id = try repo.createTask(projectId: projectId, title: "queue-\(kind.rawValue)")
            let path = "/tmp/\(kind.rawValue).md"
            if kind.isReviewable {
                _ = try repo.submitForReview(taskId: id, path: path, kind: kind)
            } else {
                _ = try repo.attachDocument(taskId: id, projectId: nil, path: path, title: nil, kind: kind)
            }
            XCTAssertEqual(try repo.reviewQueue().contains { $0.taskId == id }, kind.isReviewable,
                           "reviewQueue() disagrees with isReviewable for \(kind.rawValue)")
        }
    }

    // MARK: Repo path

    func testRepoPathRoundTripsAndClears() throws {
        XCTAssertNil(try repo.repoPath(projectId: projectId))
        try repo.setRepoPath("/Users/me/repo", projectId: projectId)
        XCTAssertEqual(try repo.repoPath(projectId: projectId), "/Users/me/repo")
        try repo.setRepoPath(nil, projectId: projectId)
        XCTAssertNil(try repo.repoPath(projectId: projectId))
        XCTAssertThrowsError(try repo.repoPath(projectId: 9999))
    }
}
