//===--- PrimaryFileJobsTests.swift ---------------------------------------===//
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
import Foundation
import Testing

@Suite
struct PrimaryFileJobsTests {
  /// A stand-in compiler that crashes only when `x1.swift` is the primary
  /// file.
  private static let crashesWithPrimaryX1 = """
    \(ReduceArgsTests.crashFunction)
    prev=
    for arg in "$@"; do
      if [ "$prev" = -primary-file ]; then
        case "$arg" in */x1.swift) crash 'swift::foo()' ;; esac
      fi
      prev=$arg
    done
    """

  /// Writes a fuzzer input with the buffers `main.swift` and `x1.swift`.
  private static func writeInput(
    in dir: AbsolutePath, primaryFileJobs: Bool
  ) throws -> AbsolutePath {
    let main = "let x = y\n"
    let input = dir.appending("input.swift")
    try input.write("""
      // {"primaryFileJobs":\(primaryFileJobs),"splits":[\(main.utf8.count)]}
      \(main)let y = 0

      """)
    return input
  }

  private static func reproducers(
    using toolchain: Toolchain, in dir: AbsolutePath,
    frontendArgs: [String] = []
  ) throws -> ProcessReproducers {
    let outputDir = dir.appending("out")
    // Quick mode skips the retries for inputs that don't reproduce.
    return try ProcessReproducers(
      from: nil,
      to: OutputDir(outputDir, categorized: false),
      otherInputs: [], toolchain: toolchain, quickMode: true,
      deleteInputs: false, reprocess: false, reduceReprocessedArgs: false,
      ignoreExisting: true, fileIssues: false, frontendArgs: frontendArgs, checkOnly: true
    )
  }

  @Test(arguments: [false, true])
  func eachBufferIsTriedAsThePrimaryFileOnlyForPrimaryFileJobs(
    primaryFileJobs: Bool
  ) async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: Self.crashesWithPrimaryX1, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.writeInput(in: dir, primaryFileJobs: primaryFileJobs)

      let (crashers, _, _) = try await reproducers.getAllNewCrashers(for: [input])
      guard primaryFileJobs else {
        #expect(crashers.isEmpty)
        return
      }
      let crasher = try #require(crashers.first)
      #expect(crasher.input.options.kind == .typecheck)
      #expect(crasher.input.options.primaryIdx == 1)
    }
  }

  @Test
  func customFrontendArgsAreTriedWithEachPrimaryFile() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: Self.crashesWithPrimaryX1, in: dir)
      let reproducers = try Self.reproducers(
        using: toolchain, in: dir, frontendArgs: ["-emit-ir"]
      )
      let input = try Self.writeInput(in: dir, primaryFileJobs: true)

      let (crashers, _, _) = try await reproducers.getAllNewCrashers(for: [input])
      let crasher = try #require(crashers.first)
      #expect(crasher.input.options.kind == .custom)
      #expect(crasher.input.options.primaryIdx == 1)
    }
  }

  @Test
  func primaryFileArgFollowsInputOrderExceptForCompletion() {
    var emitIR = Reproducer.Options.emitIR
    emitIR.primaryIdx = 1
    #expect(emitIR.inputArgs(for: ["a", "b", "c"]) == ["a", "-primary-file", "b", "c"])

    var complete = Reproducer.Options.complete
    complete.primaryIdx = 1
    #expect(complete.inputArgs(for: ["a", "b", "c"]) == ["b", "a", "c"])
  }

  @Test
  func joiningBuffersDropsThePrimaryFile() throws {
    try withTemporaryDirectory { dir in
      let input = try FuzzerInput(
        from: Self.writeInput(in: dir, primaryFileJobs: true)
      )
      var crasher = PotentialCrasher.emitIR(input).withPrimaryIdx(1)
      crasher.joinBuffers()
      #expect(crasher.buffers.count == 1)
      #expect(crasher.options.primaryIdx == nil)
    }
  }

  @Test
  func reproducerKeepsThePrimaryFile() throws {
    var options = Reproducer.Options.emitIR
    options.primaryIdx = 1
    let repro = Reproducer(
      signatures: KnownSignatures(Signature(symbols: ["swift::foo()"], assertion: nil)),
      options: options,
      buffers: Buffer.makeDefault([Code("let x = y"), Code("let y = 0")]),
      originalID: nil, originalPath: nil, crashInfo: nil,
      isStackOverflow: false, issueID: nil
    )
    let data = try repro.serialize()
    #expect(String(decoding: data, as: UTF8.self).contains("""
      -emit-ir -o /dev/null %t/main.swift -primary-file %t/x1.swift
      """))

    let decoded = try #require(try Reproducer.decoding(data))
    #expect(decoded.options.primaryIdx == 1)
    #expect(try decoded.serialize() == data)
  }
}
