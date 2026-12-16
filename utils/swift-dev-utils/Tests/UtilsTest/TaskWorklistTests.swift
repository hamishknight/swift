//===--- TaskWorklistTests.swift ------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2026 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

import Testing

@testable import Utils

@Suite
struct TaskWorklistTests {
  /// Submits work from inside an actor, and traps unless that work runs on the
  /// actor.
  actor IsolationProbe {
    func requireIsolated() {
      preconditionIsolated()
    }

    func addTasks() async {
      let worklist = TaskWorklist<Void>()
      for _ in 0 ..< 4 {
        worklist.addTask { self.requireIsolated() }
      }
      for await _ in worklist.results {}
    }

    func parallelMap() async {
      _ = await (0 ..< 4).parallelUnorderedMap { _ in self.requireIsolated() }
    }
  }

  // A closure that runs off its actor traps, so each check runs in its own
  // process.
  @Test
  func addTaskRunsOnTheSubmittingActor() async {
    await #expect(processExitsWith: .success) {
      await IsolationProbe().addTasks()
    }
  }

  @Test
  func parallelUnorderedMapRunsOnTheSubmittingActor() async {
    await #expect(processExitsWith: .success) {
      await IsolationProbe().parallelMap()
    }
  }
}
