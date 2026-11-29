// SPDX-License-Identifier: GPL-2.0-or-later
import Foundation

actor AsyncWorkLimiter {
    private let limit: Int
    private var active = 0
    private var waiting: [(UUID, CheckedContinuation<Bool, Never>)] = []
    init(limit: Int) { self.limit = max(1, limit) }
    func acquire() async -> Bool {
        guard !Task.isCancelled else { return false }
        if active < limit { active += 1; return true }
        let id = UUID()
        return await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                if Task.isCancelled { continuation.resume(returning: false) }
                else { waiting.append((id, continuation)) }
            }
        } onCancel: {
            Task { await self.cancel(id) }
        }
    }
    private func cancel(_ id: UUID) {
        guard let index = waiting.firstIndex(where: { $0.0 == id }) else { return }
        waiting.remove(at: index).1.resume(returning: false)
    }
    func release() {
        if waiting.isEmpty { active = max(0, active - 1) }
        else { waiting.removeFirst().1.resume(returning: true) }
    }
}
