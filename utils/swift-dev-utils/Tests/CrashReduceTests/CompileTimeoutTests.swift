//===--- CompileTimeoutTests.swift ----------------------------------------===//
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

@testable import CrashReduce
import Darwin
import Foundation
import Testing

@Suite
struct CompileTimeoutTests {
  @Test
  func formattedTimeout() {
    #expect(CompileTimeoutError(timeout: .seconds(60)).formattedTimeout == "60s")
    #expect(CompileTimeoutError(timeout: .milliseconds(1500)).formattedTimeout == "1.5s")
  }

  @Test
  func hangingCompileThrowsTimeoutRatherThanReturningACrash() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: "exec sleep 60", in: dir)
      let input = try dir.writingInput()
      // A SIGKILLed compile leaves no stack dump, so if it were parsed as a
      // crash it would get the `unknown` signature.
      await #expect(throws: CompileTimeoutError.self) {
        try await toolchain.checkSingleCrash(of: [input], options: .typecheck)
      }
    }
  }

  @Test
  func timeoutKillsTheCompilersChildren() async throws {
    try await withTemporaryDirectory { dir in
      let pidFile = dir.appending("child.pid")
      // The child doesn't hold stderr, so the compile finishes as soon as the
      // shell dies whether or not the child was killed.
      let toolchain = try Toolchain.standIn(running: """
        sleep 60 >/dev/null 2>&1 &
        echo $! > \(pidFile.rawPath.escaped)
        wait
        """, in: dir)
      let input = try dir.writingInput()
      await #expect(throws: CompileTimeoutError.self) {
        try await toolchain.checkSingleCrash(of: [input], options: .typecheck)
      }
      let pidText = String(decoding: try pidFile.read(), as: UTF8.self)
      let pid = try #require(pid_t(pidText.trimmingCharacters(in: .whitespacesAndNewlines)))

      // The killed child lingers as a zombie until launchd reaps it.
      var isAlive = true
      for _ in 0 ..< 100 where isAlive {
        isAlive = kill(pid, 0) == 0
        if isAlive {
          try await Task.sleep(for: .milliseconds(100))
        }
      }
      #expect(!isAlive)
    }
  }

  @Test
  func nonDeterministicCheckStopsAtFirstTimeout() async throws {
    try await withTemporaryDirectory { dir in
      let runsFile = dir.appending("runs")
      let ranOnce = dir.appending("ran-once")
      // The first run exits cleanly, which sends a non-deterministic check
      // into its repeated runs; every later run hangs.
      let toolchain = try Toolchain.standIn(running: """
        echo run >> \(runsFile.rawPath.escaped)
        if [ -e \(ranOnce.rawPath.escaped) ]; then exec sleep 60; fi
        touch \(ranOnce.rawPath.escaped)
        """, in: dir)
      let input = try dir.writingInput()
      var options = Reproducer.Options.typecheck
      options.isDeterministic = false
      await #expect(throws: CompileTimeoutError.self) {
        try await toolchain.checkCrash(of: [input], options: options)
      }
      // One clean run, then at most two rounds of 6 parallel runs (one that
      // timed out, and one started as it did) out of the 99 repeats.
      let runs = String(decoding: try runsFile.read(), as: UTF8.self)
        .split(separator: "\n").count
      #expect(runs <= 13)
    }
  }

  @Test(arguments: [false, true])
  func timedOutInputIsRecordedAndKept(quickMode: Bool) async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: "exec sleep 60", in: dir)
      let inputDir = dir.appending("inputs")
      try inputDir.makeDir()
      let input = try inputDir.writingInput(named: "hang.swift")
      let outputDir = dir.appending("out")
      try outputDir.makeDir()
      let reproducers = try ProcessReproducers(
        from: inputDir,
        to: OutputDir(outputDir, categorized: false),
        otherInputs: [], toolchain: toolchain, quickMode: quickMode,
        deleteInputs: true, reprocess: false, reduceReprocessedArgs: false,
        ignoreExisting: true, fileIssues: false, frontendArgs: [], checkOnly: true
      )
      let (crashers, signatures, timeouts) = try await reproducers.getAllNewCrashers(for: [input])
      #expect(crashers.isEmpty)
      #expect(signatures.isEmpty)
      try #require(timeouts.count == 1)
      // Later configurations are skipped once one has hung, so the first one
      // tried is the one reported.
      #expect(timeouts[0].description == "1s | (typecheck, solver-limits) hang.swift")
      #expect(input.exists)
      #expect(!inputDir.appending("norepro").exists)
    }
  }

  @Test
  func timedOutReductionCandidateIsNotInteresting() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: "exec sleep 60", in: dir)
      let input = try dir.writingInput()

      // The creduce interestingness test.
      let args = CReduceStep.Args(options: .typecheck, toolchain: toolchain, signatures: nil)
      let isInteresting = try await CReduceStep.check(
        argsJSON: JSONEncoder().encode(args), files: [input]
      )
      #expect(!isInteresting)

      // The check used by the reduction steps run in-process, such as
      // extraArgs removal.
      let outputDir = dir.appending("out")
      let reproducers = try ProcessReproducers(
        from: nil,
        to: OutputDir(outputDir, categorized: false),
        otherInputs: [], toolchain: toolchain, quickMode: false,
        deleteInputs: false, reprocess: false, reduceReprocessedArgs: false,
        ignoreExisting: true, fileIssues: false, frontendArgs: [], checkOnly: false
      )
      let candidate = PotentialCrasher.typecheck(try FuzzerInput(from: input))
      #expect(try await reproducers.checkCrash(of: candidate) == nil)
      #expect(try await reproducers.checkDeterministicCrash(of: candidate) == nil)
    }
  }
}
