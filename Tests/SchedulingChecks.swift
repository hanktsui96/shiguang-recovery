// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation
private actor Counter {
    var active = 0, peak = 0, completed = 0
    func enter() { active += 1; peak = max(active, peak) }
    func leave() { active -= 1; completed += 1 }
    func totals() -> (Int, Int, Int) { (active, peak, completed) }
}
@main enum SchedulingChecks {
    static func main() async {
        let blocked = AsyncWorkLimiter(limit: 1)
        let first = await blocked.acquire(); precondition(first)
        let waiting = Task { await blocked.acquire() }
        await Task.yield(); waiting.cancel()
        let cancelled = await waiting.value; precondition(!cancelled)
        await blocked.release()
        let following = await blocked.acquire(); precondition(following)
        await blocked.release()
        let limiter = AsyncWorkLimiter(limit: 3), counter = Counter()
        await withTaskGroup(of: Void.self) { group in
            for _ in 0..<30 {
                group.addTask {
                    guard await limiter.acquire() else { return }
                    await counter.enter()
                    try? await Task.sleep(nanoseconds: 5_000_000)
                    await counter.leave(); await limiter.release()
                }
            }
        }
        let totals = await counter.totals()
        precondition(totals.0 == 0 && totals.1 <= 3 && totals.2 == 30)
        print("PASS: bounded concurrent work, queued cancellation, following requests still run, no lost permits")
    }
}
