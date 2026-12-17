import Foundation
import Testing
@testable import TranscriptsKit

struct FinishingTests {
    private func finishing(_ status: Meeting.Status, _ progress: Double = 0, isCall: Bool = true, isRunning: Bool = true, endsWithSummary: Bool = true) -> Finishing? {
        var meeting = Meeting(title: "Weekly")
        meeting.status = status
        meeting.progress = progress
        return Finishing(meeting: meeting, isCall: isCall, isRunning: isRunning, endsWithSummary: endsWithSummary)
    }

    @Test func aCallGoesThroughEveryStageInOrder() throws {
        let seen: [Finishing.Stage?] = [0, 0.09, 0.12, 0.5, 0.79, 0.8, 0.95].map { finishing(.processing, $0)?.current }
        #expect(seen == [.echo, .echo, .words, .words, .words, .voices, .voices])
        let last = try #require(finishing(.ready, 1))
        #expect(last.current == .summary && last.progress == nil)
        #expect(last.isDone(.echo) && last.isDone(.voices) && !last.isDone(.summary))
    }

    @Test func aMeetingInTheRoomHasNoEchoToTakeOut() throws {
        let room = try #require(finishing(.processing, 0.05, isCall: false))
        #expect(room.stages == [.words, .voices, .summary])
        #expect(room.current == .words)
    }

    @Test func withoutASummaryTheVoicesComeLast() throws {
        let quiet = try #require(finishing(.processing, 0.9, endsWithSummary: false))
        #expect(quiet.stages == [.echo, .words, .voices])
        // Its pass ended: done, with every step ticked.
        let done = try #require(finishing(.ready, 1, endsWithSummary: false))
        #expect(done.isFinished && done.progress == 1 && !done.isWaiting)
        #expect(done.stages.allSatisfy(done.isDone))
    }

    @Test func aMeetingJustFinishedStaysDoneForAMoment() throws {
        var meeting = Meeting(title: "Weekly")
        meeting.status = .ready
        meeting.progress = 1
        let done = try #require(Finishing(meeting: meeting, isCall: true, isRunning: false, endsWithSummary: true, justFinished: true))
        #expect(done.isFinished && done.progress == 1)
        #expect(done.stages == [.echo, .words, .voices, .summary] && done.stages.allSatisfy(done.isDone))
        #expect(Finishing(meeting: meeting, isCall: true, isRunning: false, endsWithSummary: true) == nil)
    }

    @Test func aWaitingMeetingIsInNoStage() throws {
        let waiting = try #require(finishing(.processing, isRunning: false))
        #expect(waiting.current == nil && waiting.progress == nil && waiting.isWaiting)
        #expect(!waiting.isDone(.echo))
    }

    @Test func aFinishedOrFailedMeetingHasNothingLeft() {
        #expect(finishing(.ready, 1, isRunning: false) == nil)
        #expect(finishing(.failed, 0.4) == nil)
        #expect(finishing(.recording) == nil)
    }
}
