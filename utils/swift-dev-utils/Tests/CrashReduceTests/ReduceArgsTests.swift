//===--- ReduceArgsTests.swift --------------------------------------------===//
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
import Testing

@Suite
struct ReduceArgsTests {
  /// Defines a shell function `crash <symbol>` that makes the stand-in
  /// compiler crash with a stack dump whose signature is `<symbol>`.
  static let crashFunction = """
    crash() {
      echo 'Stack dump without symbol names:' >&2
      echo "0  swift-frontend 0x0000000100000000 $1 + 12" >&2
      kill -SEGV $$
    }
    """

  static let disableValidSalvageDiagnosis =
    "-solver-disable-diagnose-valid-salvage"

  /// A stand-in compiler script that crashes only when valid salvage
  /// diagnosis is off, like a crash after `salvage()` finds a valid solution,
  /// which lit's `-solver-enable-diagnose-valid-salvage` turns into an error.
  /// As in the frontend, the last of the two flags wins, and diagnosis is off
  /// by default.
  private static let crashesWithoutValidSalvageDiagnosis = """
    \(crashFunction)
    salvage=off
    for arg in "$@"; do
      case "$arg" in
        -solver-enable-diagnose-valid-salvage) salvage=on ;;
        -solver-disable-diagnose-valid-salvage) salvage=off ;;
      esac
    done
    if [ "$salvage" = off ]; then crash 'swift::foo()'; fi
    """

  static func reproducers(
    using toolchain: Toolchain, in dir: AbsolutePath
  ) throws -> ProcessReproducers {
    let outputDir = dir.appending("out")
    return try ProcessReproducers(
      from: nil,
      to: OutputDir(outputDir, categorized: false),
      otherInputs: [], toolchain: toolchain, quickMode: false,
      deleteInputs: false, reprocess: false, reduceReprocessedArgs: false,
      ignoreExisting: true, fileIssues: false, frontendArgs: [], checkOnly: false
    )
  }

  private static func input(
    in dir: AbsolutePath, extraArgs: [String]
  ) throws -> PotentialCrasher {
    PotentialCrasher.typecheck(try FuzzerInput(from: dir.writingInput()))
      .withExtraArgs(Reproducer.Options.parseFrontendArgs(extraArgs))
  }

  private static func customInput(
    in dir: AbsolutePath, frontendArgs: [String]
  ) throws -> PotentialCrasher {
    PotentialCrasher.custom(
      try FuzzerInput(from: dir.writingInput()),
      frontendArgs: Reproducer.Options.parseFrontendArgs(frontendArgs)
    )
  }

  @Test
  func removesTheArgsTheCrashDoesNotNeed() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        case " $* " in *" -needed "*) crash 'swift::foo()' ;; esac
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, extraArgs: [
        "-enable-experimental-feature", "Unneeded", "-needed", "-unneeded",
      ]).withSolverLimits()

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(!reduced.input.options.withSolverLimits)
      #expect(reduced.input.options.extraArgs == [.value("-needed")])
    }
  }

  @Test
  func returnsNilWhenNoArgCanBeRemoved() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        case " $* " in *" -needed "*) crash 'swift::foo()' ;; esac
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, extraArgs: ["-needed"])

      #expect(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil) == nil
      )
    }
  }

  @Test
  func neverSeparatesAnOptionFromItsValue() async throws {
    try await withTemporaryDirectory { dir in
      // Like the frontend, crash only when emitting a module, and fail when
      // '-emit-module-path' takes the input file as its value.
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        while [ $# -gt 0 ]; do
          if [ "$1" = -emit-module-path ]; then
            case "$2" in *.swift) exit 1 ;; esac
            crash 'swift::emitModule()'
          fi
          shift
        done
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, extraArgs: [
        "-emit-module-path", "/dev/null", "-sil-verify-all",
      ])

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(
        reduced.input.options.extraArgs.flatMap(\.rawArgs) ==
          ["-emit-module-path", "/dev/null"]
      )
    }
  }

  @Test
  func keepsTheArgsTheMatchingSignatureNeeds() async throws {
    try await withTemporaryDirectory { dir in
      // Without -flag the compiler still crashes, but with another signature.
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        case " $* " in
          *" -flag "*) crash 'swift::withFlag()' ;;
          *) crash 'swift::withoutFlag()' ;;
        esac
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.input(in: dir, extraArgs: ["-flag"])
      let original = try #require(try await reproducers.checkCrash(of: input))

      #expect(
        try await reproducers.reduceArgs(
          of: input, matchingSignatures: original.signatures
        ) == nil
      )

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.extraArgs.isEmpty)
      #expect(reduced.primarySig != original.primarySig)
    }
  }

  @Test(arguments: ["-emit-module", "-emit-sil"])
  func keepsTheModeAndOutputOfACustomInvocation(mode: String) async throws {
    try await withTemporaryDirectory { dir in
      // The crash needs neither the mode nor -o.
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        case " $* " in *" -needed "*) crash 'swift::foo()' ;; esac
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = try Self.customInput(in: dir, frontendArgs: [
        mode, "-o", "/dev/null", "-enable-experimental-feature", "Unneeded",
        "-needed", "-unneeded",
      ])

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(
        reduced.input.options.frontendArgs.flatMap(\.rawArgs) ==
          [mode, "-o", "/dev/null", "-needed"]
      )
    }
  }

  @Test
  func keepsTheFlagThatOverridesLitsDefault() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(
        running: Self.crashesWithoutValidSalvageDiagnosis, in: dir
      )
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let disable = Self.disableValidSalvageDiagnosis

      let input = try Self.input(in: dir, extraArgs: [disable, "-unneeded"])
      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.extraArgs.flatMap(\.rawArgs) == [disable])

      // Without the extra arguments that a fuzzer input gets, so that only
      // the flag in the frontend arguments turns diagnosis off.
      let customInput = try Self.customInput(in: dir, frontendArgs: [
        "-emit-sil", "-o", "/dev/null", disable, "-unneeded",
      ]).withExtraArgs([])
      let reducedCustom = try #require(
        try await reproducers.reduceArgs(of: customInput, matchingSignatures: nil)
      )
      #expect(
        reducedCustom.input.options.frontendArgs.flatMap(\.rawArgs) ==
          ["-emit-sil", "-o", "/dev/null", disable]
      )
    }
  }

  @Test
  func fuzzerCrashThatNeedsTheFlagKeepsIt() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(
        running: Self.crashesWithoutValidSalvageDiagnosis, in: dir
      )
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = PotentialCrasher.typecheck(
        try FuzzerInput(from: dir.writingInput())
      )

      let crasher = try #require(try await reproducers.checkCrash(of: input))
      #expect(
        try await reproducers.reduceArgs(
          of: crasher.input, matchingSignatures: nil
        ) == nil
      )
      #expect(
        crasher.input.options.extraArgs.flatMap(\.rawArgs) ==
          [Self.disableValidSalvageDiagnosis]
      )
    }
  }

  @Test
  func fuzzerCrashThatDoesNotNeedTheFlagDropsIt() async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        crash 'swift::foo()'
        """, in: dir)
      let reproducers = try Self.reproducers(using: toolchain, in: dir)
      let input = PotentialCrasher.typecheck(
        try FuzzerInput(from: dir.writingInput())
      )

      let reduced = try #require(
        try await reproducers.reduceArgs(of: input, matchingSignatures: nil)
      )
      #expect(reduced.input.options.extraArgs.isEmpty)
    }
  }

  @Test(arguments: [false, true])
  func reprocessReducesTheArgsOnlyWhenAsked(reduceArgs: Bool) async throws {
    try await withTemporaryDirectory { dir in
      let toolchain = try Toolchain.standIn(running: """
        \(Self.crashFunction)
        case " $* " in *" -needed "*) crash 'swift::foo()' ;; esac
        """, in: dir)
      let outputDir = dir.appending("out")
      try outputDir.makeDir()
      let original = """
        // {"frontendArgs":["-emit-module","-o","/dev/null","-needed","-unneeded"],"kind":"custom","signature":"swift::foo()"}
        // RUN: not --crash %target-swift-frontend -emit-module -o /dev/null -needed -unneeded %s
        struct S {}

        """
      try outputDir.appending("foo.swift").write(original)

      try await ProcessReproducers(
        from: nil,
        to: OutputDir(outputDir, categorized: false),
        otherInputs: [], toolchain: toolchain, quickMode: false,
        deleteInputs: false, reprocess: true, reduceReprocessedArgs: reduceArgs,
        ignoreExisting: false, fileIssues: false, frontendArgs: [], checkOnly: true
      ).process()

      // Importing the reproducer renames it to its expected name.
      let files = try outputDir.getDirContents()
      try #require(files.count == 1)
      let contents = String(
        decoding: try outputDir.appending(files[0]).read(), as: UTF8.self
      )
      guard reduceArgs else {
        #expect(contents == original)
        return
      }
      #expect(contents == """
        // {"frontendArgs":["-emit-module","-o","/dev/null","-needed"],"kind":"custom","signature":"swift::foo()"}
        // RUN: not --crash %target-swift-frontend -emit-module -o /dev/null -needed %s
        struct S {}

        """)
    }
  }
}
