//===--- FrontendActionTests.swift ----------------------------------------===//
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

/// Inputs whose extra arguments select the frontend action of the fuzzer's
/// compile job.
@Suite
struct FrontendActionTests {
  private static func header(
    extraArgs: [String]
  ) throws -> FuzzerInput.Header {
    let args = String(decoding: try JSONEncoder().encode(extraArgs), as: UTF8.self)
    return try #require(FuzzerInput.Header(from: """
      {"extraArgs":\(args)}
      """))
  }

  private static func writeInput(
    in dir: AbsolutePath, extraArgs: [String]
  ) throws -> AbsolutePath {
    let args = String(decoding: try JSONEncoder().encode(extraArgs), as: UTF8.self)
    let input = dir.appending("input.swift")
    try input.write("""
      // {"extraArgs":\(args)}
      struct S {}

      """)
    return input
  }

  private static func reproducers(
    using toolchain: Toolchain, in dir: AbsolutePath
  ) throws -> ProcessReproducers {
    let outputDir = dir.appending("out")
    // Quick mode skips the retries for inputs that don't reproduce.
    return try ProcessReproducers(
      from: nil,
      to: OutputDir(outputDir, categorized: false),
      otherInputs: [], toolchain: toolchain, quickMode: true,
      deleteInputs: false, reprocess: false, reduceReprocessedArgs: false,
      ignoreExisting: true, fileIssues: false, frontendArgs: [], checkOnly: true
    )
  }

  /// Shell code that sets `mode` to the last mode flag in the arguments, as
  /// the frontend picks its action.
  private static let findMode = """
    mode=
    for arg in "$@"; do
      case "$arg" in -typecheck|-emit-silgen|-emit-sil|-emit-irgen|-emit-ir|-emit-object) mode=$arg ;; esac
    done
    """

  // MARK: - Header

  @Test
  func actionIsTheLastModeFlag() throws {
    let header = try Self.header(extraArgs: [
      "-typecheck", "-language-mode", "6", "-emit-sil",
    ])
    #expect(header.action?.rawArgs == ["-emit-sil"])
    #expect(header.extraArgs.map(\.rawArgs) == [["-language-mode", "6"]])
  }

  @Test
  func emitModuleWithoutAModeIsAnEmitModuleJob() throws {
    let header = try Self.header(extraArgs: [
      "-emit-module", "-experimental-skip-all-function-bodies",
      "-emit-module-source-info-path", "/dev/null",
    ])
    #expect(header.action?.rawArgs == ["-emit-module"])
    #expect(header.extraArgs.map(\.rawArgs) == [
      ["-experimental-skip-all-function-bodies"],
      ["-emit-module-source-info-path", "/dev/null"],
    ])
  }

  @Test
  func emitModuleWithAModeIsAnOutput() throws {
    let header = try Self.header(extraArgs: ["-emit-module", "-emit-ir"])
    #expect(header.action?.rawArgs == ["-emit-ir"])
    #expect(header.extraArgs.map(\.rawArgs) == [["-emit-module"]])
  }

  @Test
  func emitModulePathAloneSelectsNoAction() throws {
    let header = try Self.header(extraArgs: ["-emit-module-path", "/dev/null"])
    #expect(header.action == nil)
    #expect(header.extraArgs.map(\.rawArgs) == [["-emit-module-path", "/dev/null"]])
  }

  @Test
  func recognizesAModeThatSwiftOptionsDoesNotKnow() throws {
    let header = try Self.header(extraArgs: ["-emit-silgen-ossa", "-g"])
    #expect(header.action?.rawArgs == ["-emit-silgen-ossa"])
    #expect(header.extraArgs.map(\.rawArgs) == [["-g"]])
  }

  // MARK: - Outputs

  @Test
  func eachKindDropsTheOutputsItsActionRejects() throws {
    try withTemporaryDirectory { dir in
      let input = try FuzzerInput(from: Self.writeInput(in: dir, extraArgs: [
        "-emit-ir",
        "-emit-module-path=/dev/null",
        "-emit-module-doc-path", "/dev/null",
        "-emit-abi-descriptor-path", "/dev/null",
        "-emit-module-interface-path", "/dev/null",
        "-emit-api-descriptor-path", "/dev/null",
        "-emit-reference-dependencies-path", "/dev/null",
        "-emit-tbd-path", "/dev/null",
      ]))
      func outputs(_ crasher: PotentialCrasher) -> [String] {
        crasher.options.extraArgs.map(\.spelling).filter {
          $0 != ReduceArgsTests.disableValidSalvageDiagnosis
        }
      }
      #expect(outputs(.typecheck(input)) == [
        "-emit-module-interface-path", "-emit-api-descriptor-path",
        "-emit-reference-dependencies-path", "-emit-tbd-path",
      ])
      #expect(outputs(.emitSILGen(input)) == [
        "-emit-reference-dependencies-path", "-emit-tbd-path",
      ])
      #expect(outputs(.emitSIL(input)) == outputs(.emitIR(input)))
      #expect(outputs(.emitIR(input)).count == 7)
    }
  }

  // MARK: - Compile stages

  struct StagesCase: Sendable {
    var extraArgs: [String]
    var kinds: [Reproducer.Options.Kind]
  }

  @Test(arguments: [
    StagesCase(extraArgs: [], kinds: [.emitObject, .emitIR, .emitIRGen, .emitSIL, .emitSILGen]),
    StagesCase(extraArgs: ["-emit-object"], kinds: [.emitObject, .emitIR, .emitIRGen, .emitSIL, .emitSILGen]),
    StagesCase(extraArgs: ["-emit-ir"], kinds: [.emitIR, .emitIRGen, .emitSIL, .emitSILGen]),
    StagesCase(extraArgs: ["-emit-irgen"], kinds: [.emitIRGen, .emitSIL, .emitSILGen]),
    StagesCase(extraArgs: ["-emit-sil"], kinds: [.emitSIL, .emitSILGen]),
    StagesCase(extraArgs: ["-emit-silgen"], kinds: [.emitSILGen]),
    StagesCase(extraArgs: ["-typecheck"], kinds: []),
    StagesCase(extraArgs: ["-emit-module"], kinds: [.emitModule]),
  ])
  func compileStagesStopAtTheStageOfTheFuzzersJob(_ test: StagesCase) throws {
    try withTemporaryDirectory { dir in
      let input = try FuzzerInput(
        from: Self.writeInput(in: dir, extraArgs: test.extraArgs)
      )
      let stages = PotentialCrasher.compileStages(input)
      #expect(stages.map(\.options.kind) == test.kinds)
      #expect(stages.allSatisfy {
        $0.options.extraArgs.flatMap(\.rawArgs) ==
          [ReduceArgsTests.disableValidSalvageDiagnosis]
      })
    }
  }

  @Test
  func actionWithoutAKindRunsAsACustomInvocation() throws {
    try withTemporaryDirectory { dir in
      let input = try FuzzerInput(from: Self.writeInput(in: dir, extraArgs: [
        "-c", "-experimental-skip-all-function-bodies",
      ]))
      let stages = PotentialCrasher.compileStages(input)
      try #require(stages.count == 1)
      #expect(stages[0].options.kind == .custom)
      #expect(stages[0].options.frontendArgs.flatMap(\.rawArgs) == [
        "-c", "-o", "/dev/null",
      ])
      #expect(stages[0].options.extraArgs.flatMap(\.rawArgs) == [
        ReduceArgsTests.disableValidSalvageDiagnosis,
        "-experimental-skip-all-function-bodies",
      ])
    }
  }

  // MARK: - Reproducing

  @Test
  func modeOfTheFuzzersJobDoesNotOverrideTheKind() async throws {
    try await withTemporaryDirectory { dir in
      // Like a crash in SILGen, which every stage from -emit-silgen on runs.
      let toolchain = try Toolchain.standIn(running: """
        \(ReduceArgsTests.crashFunction)
        \(Self.findMode)
        case "$mode" in -emit-silgen|-emit-sil|-emit-irgen|-emit-ir) crash 'swift::foo()' ;; esac
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.writeInput(in: dir, extraArgs: ["-emit-ir"])

      let (crashers, _, _) = try await reproducers.getAllNewCrashers(for: [input])
      let crasher = try #require(crashers.first)
      #expect(crasher.input.options.kind == .emitSILGen)
      #expect(
        crasher.input.options.extraArgs.flatMap(\.rawArgs) ==
          [ReduceArgsTests.disableValidSalvageDiagnosis]
      )
    }
  }

  @Test
  func emitModuleJobIsReproduced() async throws {
    try await withTemporaryDirectory { dir in
      // Crash only in an emit-module job that writes its module to /dev/null.
      let toolchain = try Toolchain.standIn(running: """
        \(ReduceArgsTests.crashFunction)
        \(Self.findMode)
        emitModule=
        output=
        prev=
        for arg in "$@"; do
          [ "$arg" = -emit-module ] && emitModule=1
          [ "$prev" = -o ] && output=$arg
          prev=$arg
        done
        if [ -z "$mode" ] && [ -n "$emitModule" ] && [ "$output" = /dev/null ]; then
          crash 'swift::foo()'
        fi
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.writeInput(in: dir, extraArgs: [
        "-emit-module", "-experimental-skip-all-function-bodies",
      ])

      let (crashers, _, _) = try await reproducers.getAllNewCrashers(for: [input])
      let crasher = try #require(crashers.first)
      #expect(crasher.input.options.kind == .emitModule)
      #expect(crasher.input.options.frontendArgs.isEmpty)
      #expect(crasher.input.options.extraArgs.flatMap(\.rawArgs) == [
        ReduceArgsTests.disableValidSalvageDiagnosis,
        "-experimental-skip-all-function-bodies",
      ])
    }
  }
}
