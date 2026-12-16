import Foundation
import NoHandsCore

// `list-cost [--replay <file>]` (plan V5): the element text each turn of a task appends, the classic full list against
// the agent harness's diff, over the recorded task-bench replays and synthetic sequences. Pure arithmetic: no model,
// no screen, nothing sent.

func listCost(_ args: [String]) -> Int32 {
    var replay = "scripts/task-bench-replay.json"
    var rest = args
    while let flag = rest.first {
        rest.removeFirst()
        guard flag == "--replay", let value = rest.first else { usage() }
        rest.removeFirst()
        replay = value
    }
    var rows: [ListCost] = []
    do {
        rows += ElementListCost.replays(try BenchRecording.load(Data(contentsOf: URL(fileURLWithPath: replay))))
    } catch {
        fail("list-cost: can't read \(replay): \(error.localizedDescription)")
    }
    rows += ElementListCost.synthetic()
    print("characters (tokens at 4 characters a token) appended by turns 2 and later; turn 1 is the same either way")
    print("scenario | turns | turn 1 | full list, later turns | diff, later turns | diff/full")
    var full = 0, diff = 0
    for r in rows {
        full += r.fullLater; diff += r.diffLater
        print("\(r.scenario) | \(r.turns) | \(r.firstTurn) (\(ListCost.tokens(r.firstTurn))) | \(r.fullLater) (\(ListCost.tokens(r.fullLater))) | "
              + "\(r.diffLater) (\(ListCost.tokens(r.diffLater))) | \(r.percent)%")
    }
    let all = ListCost(scenario: "all", turns: 0, fullLater: full, diffLater: diff, firstTurn: 0)
    print("all | | | \(full) (\(ListCost.tokens(full))) | \(diff) (\(ListCost.tokens(diff))) | \(all.percent)%")
    return 0
}
