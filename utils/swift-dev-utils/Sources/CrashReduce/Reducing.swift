//===--- Reducing.swift ---------------------------------------------------===//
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

import Foundation
import Subprocess
@preconcurrency import SwiftOptions

extension ProcessReproducers {
  /// Writes the arguments for `CReduceStep` to a temporary JSON file.
  private func withCReduceArgs<T>(
    _ options: Reproducer.Options, signatures: KnownSignatures?,
    // FIXME: Shouldn't need @Sendable
    _ body: @Sendable (AbsolutePath) async throws -> T
  ) async throws -> T {
    try await withTemporaryFile { jsonPath in
      let args = CReduceStep.Args(
        options: options, toolchain: toolchain, signatures: signatures
      )
      try jsonPath.write(JSONEncoder().encode(args))
      return try await body(jsonPath)
    }
  }

  private func withCReduceTest<T>(
    _ options: Reproducer.Options, signatures: KnownSignatures?,
    // FIXME: Shouldn't need @Sendable
    _ body: @Sendable (AbsolutePath) async throws -> T
  ) async throws -> T {
    try await withCReduceArgs(options, signatures: signatures) { jsonPath in
      try await withTemporaryFile { scriptPath in
        let script = """
          #!/bin/sh
          exec \(executablePath.rawPath.escaped) creduce-step --args-json-path \
          \(jsonPath.rawPath.escaped)
          """

        try scriptPath.write(script)
        try scriptPath.chmod(.executable)
        return try await body(scriptPath)
      }
    }
  }

  /// Run a cleanup action on a given crasher. This is done in a child process
  /// since we may have a swift-syntax crasher.
  private func cleanup(
    _ crasher: PotentialCrasher, kind: CleanupKind
  ) async throws -> PotentialCrasher {
    var crasher = crasher
    try await crasher.withInputFiles { inputs in
      for (idx, input) in inputs.enumerated() {
        let result = try await run(
          .path(executablePath.storage), arguments: [
            "cleanup", "--kind", kind.rawValue, input.rawPath
          ],
          environment: .custom([:]),
          output: .string(limit: .max)
        )
        guard result.terminationStatus.isSuccess else {
          throw ReproducerError("failed to cleanup \(input.fileName)")
        }
        crasher.buffers[idx].code = Code(
          (result.standardOutput ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        )
      }
    }
    return crasher
  }

  private func creduceCrasher(
    _ crasher: PotentialCrasher, signatures: KnownSignatures?
  ) async throws -> PotentialCrasher {
    guard let creducePath = try? Executable.name("creduce")
      .resolveExecutablePath(in: .inherit)
    else {
      log.warning("creduce not found, will not reduce crasher")
      return crasher
    }
    return try await crasher.withInputFiles { inputs in
      try await withCReduceTest(crasher.options, signatures: signatures) { testPath in
        let result = try await run(
          .path(creducePath), arguments: .init(
            [
              "--tidy",
              "--n", "\(ProcessInfo.processInfo.processorCount)",
              "--not-c", testPath.rawPath
            ] + inputs.map(\.rawPath)
          ),
          workingDirectory: testPath.parentDir!.storage,
          output: .string(limit: .max),
          error: .string(limit: .max),
        )
        guard result.terminationStatus.isSuccess else {
          throw ReproducerError("""
          \(result.standardOutput ?? "")
          \(result.standardError ?? "")

          creduce failed for \(crasher)

          """)
        }
      }
      // Write back the reduced buffers.
      var crasher = crasher
      try crasher.readBuffers(from: inputs)
      return crasher
    }
  }

  /// Shorten the identifiers declared in a crasher. This is done in a child
  /// process since we may have a swift-syntax crasher.
  private func renameIdentifiers(
    _ crasher: PotentialCrasher, signatures: KnownSignatures?
  ) async throws -> PotentialCrasher {
    try await crasher.withInputFiles { inputs in
      try await withCReduceArgs(crasher.options, signatures: signatures) { argsPath in
        let result = try await run(
          .path(executablePath.storage), arguments: .init(
            ["rename-identifiers", "--args-json-path", argsPath.rawPath]
              + inputs.map(\.rawPath)
          ),
          output: .string(limit: .max),
          error: .string(limit: .max),
        )
        guard result.terminationStatus.isSuccess else {
          throw ReproducerError("""
          \(result.standardOutput ?? "")
          \(result.standardError ?? "")

          failed to rename identifiers for \(crasher)

          """)
        }
      }
      var crasher = crasher
      try crasher.readBuffers(from: inputs)
      return crasher
    }
  }

  /// Given a non-deterministic crasher, try some different options to see if
  /// they can make it deterministic.
  func makeDeterministicIfNeeded(_ crasher: Crasher) async throws -> Crasher {
    if crasher.input.options.isDeterministic {
      return crasher
    }
    log.info("checking determinism: \(crasher)".withColor(.gray))

    let input = crasher.input
    let options = input.options

    // Double check that the reproducer is non-deterministic, if it's already
    // deterministic then we're done.
    if let crasher = try await checkDeterministicCrash(of: input) {
      return crasher
    }
    // swift-ide-test runs a random permutation of the completion tokens when
    // run, sometimes that can cause non-determinism. In that case, enforce
    // source order completion.
    // TODO: Ideally we'd use the exact seed expected.
    if options.kind == .complete, !options.useSourceOrderCompletion {
      log.info("\(input) is non-deterministic, trying source order...")
      if let crasher = try await checkDeterministicCrash(
        of: input.withSourceOrderCompletion(true)
      ) {
        return crasher
      }
    }
    // Guard malloc can sometimes help a crasher become deterministic.
    if !options.useGuardMalloc {
      log.info("\(input) is non-deterministic, trying guard malloc...")
      if let crasher = try await checkDeterministicCrash(of: input.withGuardMalloc) {
        return crasher
      }
    }
    log.info("\(input) is non-deterministic")
    return crasher.withDeterministic(false)
  }

  private func reduceCrash(
    of crasher: PotentialCrasher, signatures: KnownSignatures?
  ) async throws -> Reproducer {
    // Check to see if we can reduce the args.
    var crasher = try await reduceArgs(
      of: crasher, matchingSignatures: signatures
    )?.input ?? crasher

    // Then try run creduce.
    crasher = try await creduceCrasher(crasher, signatures: signatures)

    // Make sure we've stripped trivia since e.g RUN lines can interfere
    // with the resulting test case.
    for idx in crasher.buffers.indices {
      crasher.buffers[idx].code = crasher.buffers[idx].code
        .cleanupTrivia(includingWhitespace: true)
    }

    // creduce's token renaming often leaves long identifiers behind. Do this
    // before formatting since shorter names change how lines are wrapped.
    do {
      let renamed = try await renameIdentifiers(crasher, signatures: signatures)
      // The renamer rewrites the files even when it keeps no rename, so its
      // output needs its own check.
      if try await checkCrash(of: renamed, matchingSignatures: signatures) != nil {
        crasher = renamed
      } else {
        log.warning("renaming identifiers lost the crash for \(crasher)")
      }
    } catch {
      log.warning("\(error)")
    }

    // Try cleanup the reproducer.
    for kind: CleanupKind in [.basicFormat, .fix, .swiftFormat] {
      guard
        let newCrasher = try? await cleanup(crasher, kind: kind),
        let _ = try? await checkCrash(
          of: newCrasher, matchingSignatures: signatures
        )
      else {
        continue
      }
      crasher = newCrasher
    }

    // If we have a multi-file crasher, try join it into a single file.
    if crasher.buffers.count > 1 {
      var joinedCrasher = crasher
      joinedCrasher.joinBuffers()
      if let _ = try? await checkCrash(
        of: joinedCrasher, matchingSignatures: signatures
      ) {
        crasher = joinedCrasher
      }
    }

    // Finally do one more trivia cleanup.
    for idx in crasher.buffers.indices {
      crasher.buffers[idx].code = crasher.buffers[idx].code
        .cleanupTrivia(includingWhitespace: false)
    }

    // creduce can remove the code that needed some of the arguments.
    if let reduced = try await reduceArgs(
      of: crasher, matchingSignatures: signatures
    ) {
      crasher = reduced.input
    }

    // Now that we've reduced, double check the crasher is still deterministic.
    var determResult: Crasher?
    if crasher.options.isDeterministic {
      determResult = try await checkDeterministicCrash(of: crasher)
      if determResult == nil {
        log.info("\(crasher) became non-deterministic")
        crasher = crasher.withDeterministic(false)
      }
    }

    // And double check it still actually crashes.
    guard let result = try await checkCrash(
      of: crasher, matchingSignatures: signatures
    ) else {
      guard let signatures,
            let foundCrasher = try await checkCrash(of: crasher)
      else {
        throw ReproducerError(
          "\(crasher) doesn't reproduce after reducing?"
        )
      }
      throw ReproducerError(
            """
            reduced signature \(foundCrasher.primarySig) \
            doesn't match \(signatures.primary)
            """
      )
    }
    // Prefer the deterministic result if we have it since it will likely
    // include more signatures if there are multiple.
    return Reproducer(determResult ?? result)
  }

  private func reduceImpl(_ crasher: Crasher) async throws -> [Reproducer] {
    let signatures = crasher.signatures
    let input = crasher.input

    guard firstNewSignature(signatures) != nil else {
      return []
    }

    log.info("reducing \(crasher)")

    let reduced = try await reduceCrash(of: input, signatures: nil)

    var reproducers: [Reproducer] = []
    reproducers.append(reduced)

    // Sometimes when reducing we go too far end up with a different signature,
    // try again matching the exact signature. We do it this way to potentially
    // get a free extra crasher from the reduction.
    if !signatures.isSuperset(of: reduced.signatures) {
      log.info(
        """
        reduced \(input) to \(reduced.primarySig.shortDescription), \
        reducing preserving signature...
        """
      )
      reproducers.append(try await reduceCrash(of: input, signatures: signatures))
    }
    return reproducers
  }

  /// Moves `input` to the simplest frontend mode, and removes the solver
  /// limits and the custom frontend and extra arguments, that it doesn't need
  /// to crash with one of `signatures` (any crash if `nil`). The frontend mode
  /// and `-o` of a custom invocation are always kept.
  ///
  /// - Returns: The crash with the reduced mode and arguments, or `nil` if
  ///   neither could be reduced.
  func reduceArgs(
    of input: PotentialCrasher, matchingSignatures signatures: KnownSignatures?
  ) async throws -> Crasher? {
    var reduced: Crasher?
    var current: PotentialCrasher { reduced?.input ?? input }

    // A simpler mode drops the arguments its invocation can't take, which
    // leaves fewer arguments to try removing.
    if let crasher = try await reduceMode(
      of: current, matchingSignatures: signatures
    ) {
      reduced = crasher
    }

    // Check to see if we can drop the solver limits.
    if current.options.withSolverLimits, let crasher = try await checkCrash(
      of: current.withSolverLimits(false), matchingSignatures: signatures
    ) {
      reduced = crasher
    }

    if let crasher = try await reduceArgs(
      \.frontendArgs, of: current, matchingSignatures: signatures,
      keeping: \.isKeptInCustomInvocation
    ) {
      reduced = crasher
    }
    if let crasher = try await reduceArgs(
      \.extraArgs, of: current, matchingSignatures: signatures,
      keeping: { _ in false }
    ) {
      reduced = crasher
    }
    return reduced
  }

  /// Moves `input` to the simplest frontend mode that still crashes with one
  /// of `signatures`: first an `.emitModule` invocation in place of a module
  /// emitted as an auxiliary output, then the earliest stage of the compile
  /// pipeline.
  ///
  /// - Returns: The crash in the simpler mode, or `nil` if no simpler mode
  ///   crashes.
  private func reduceMode(
    of input: PotentialCrasher, matchingSignatures signatures: KnownSignatures?
  ) async throws -> Crasher? {
    var reduced: Crasher?
    var current: PotentialCrasher { reduced?.input ?? input }

    if let options = current.options.emittingModuleAsMode,
       let crasher = try await checkCrash(
         of: current.withOptions(options), matchingSignatures: signatures
       ) {
      reduced = crasher
    }
    // Each stage runs the stages before it, so once a stage doesn't crash, no
    // earlier stage will.
    while let options = current.options.previousStage,
          let crasher = try await checkCrash(
            of: current.withOptions(options), matchingSignatures: signatures
          ) {
      reduced = crasher
    }
    return reduced
  }

  /// Removes the arguments at `args` that `input` doesn't need to crash with
  /// one of `signatures`, never removing an argument for which `isKept`
  /// returns `true`.
  ///
  /// - Returns: The crash with the reduced arguments, or `nil` if no argument
  ///   could be removed.
  private func reduceArgs(
    _ args: WritableKeyPath<Reproducer.Options, [Command.Argument]>,
    of input: PotentialCrasher, matchingSignatures signatures: KnownSignatures?,
    keeping isKept: (Command.Argument) -> Bool
  ) async throws -> Crasher? {
    var reduced: Crasher?
    var current: PotentialCrasher { reduced?.input ?? input }

    func checkCrash(removing toRemove: some Sequence<Int>) async throws -> Crasher? {
      let toRemove = Set(toRemove)
      var candidate = current
      candidate.options[keyPath: args] = current.options[keyPath: args]
        .enumerated().filter { !toRemove.contains($0.offset) }.map(\.element)
      return try await self.checkCrash(
        of: candidate, matchingSignatures: signatures
      )
    }
    var removable: [Int] {
      current.options[keyPath: args].indices.filter {
        !isKept(current.options[keyPath: args][$0])
      }
    }

    // First try without any of the removable args.
    guard !removable.isEmpty else { return nil }
    if let crasher = try await checkCrash(removing: removable) {
      return crasher
    }

    // Then try removing pairs of arguments, then singular args.
    for n in [2, 1] {
      outer: while case let removable = removable, !removable.isEmpty {
        for i in removable.indices.dropLast(n - 1) {
          if let crasher = try await checkCrash(removing: removable[i ..< i + n]) {
            reduced = crasher
            continue outer
          }
        }
        break
      }
    }
    return reduced
  }

  func reduce(_ crasher: Crasher) async throws -> [Reproducer] {
    var reproducers: [Reproducer] = []
    let determCrasher = try await makeDeterministicIfNeeded(crasher)
    if determCrasher.input.options != crasher.input.options,
       !determCrasher.signatures.isSuperset(of: crasher.signatures) {
      log.info("""
        determinism changed signature for \(crasher.input) from \
        \(crasher.primarySig.shortDescription) to \
        \(determCrasher.primarySig.shortDescription)
        """)
      reproducers += try await reduceImpl(crasher)
    }
    reproducers += try await reduceImpl(determCrasher)
    return reproducers
  }
}

// MARK: - Arguments kept by reduction

extension Command.Argument {
  /// Whether reducing a custom frontend invocation must keep this argument.
  // The mode decides what the test case does, and without -o the frontend
  // writes the output of a mode such as -emit-module to the working directory.
  fileprivate var isKeptInCustomInvocation: Bool {
    guard !isFrontendMode else { return true }
    guard let flag else { return false }
    return Self.flagsKeptInCustomInvocation.contains(flag)
  }

  // The frontend uses -emit-module as the mode when no mode flag is given.
  private static let flagsKeptInCustomInvocation: Set<Command.Flag> = [
    .swiftc(.emitModule), .swiftc(.o),
  ]
}

// MARK: - Simpler modes

extension Command.Argument {
  /// Whether this argument requests the serialized module as an auxiliary
  /// output.
  fileprivate var isModuleOutput: Bool {
    spelling == "-emit-module" || spelling == "-emit-module-path"
  }
}

extension Reproducer.Options.Kind {
  /// The kind whose invocation stops one stage earlier in the compile
  /// pipeline, or `nil` if this kind is the first stage or not a stage.
  fileprivate var previousStage: Self? {
    switch self {
    case .emitObject: .emitIR
    case .emitIR: .emitIRGen
    // An emit-module job runs the SIL pipeline of an -emit-sil job, then
    // serializes the module instead of printing the SIL.
    case .emitIRGen, .emitModule: .emitSIL
    case .emitSIL: .emitSILGen
    case .emitSILGen: .typecheck
    case .typecheck, .complete, .custom: nil
    }
  }
}

extension Reproducer.Options {
  /// These options with the kind one stage earlier in the compile pipeline,
  /// without the extra arguments that kind's invocation can't take, or `nil`
  /// if there is no earlier stage.
  fileprivate var previousStage: Self? {
    guard let kind = kind.previousStage else { return nil }
    var result = self
    result.kind = kind
    result.extraArgs = extraArgs.filter(kind.accepts)
    return result
  }

  /// These options as an `.emitModule` invocation, without the extra arguments
  /// that request the module as an auxiliary output, or `nil` if no extra
  /// argument requests it.
  fileprivate var emittingModuleAsMode: Self? {
    switch kind {
    case .emitSIL, .emitIRGen, .emitIR, .emitObject:
      break
    // -typecheck, -emit-silgen and completion reject a module output, and the
    // mode of a custom invocation is always kept.
    case .typecheck, .emitSILGen, .emitModule, .complete, .custom:
      return nil
    }
    guard extraArgs.contains(where: \.isModuleOutput) else { return nil }
    var result = self
    result.kind = .emitModule
    result.extraArgs.removeAll(where: \.isModuleOutput)
    return result
  }
}

extension PotentialCrasher {
  fileprivate func withOptions(_ options: Reproducer.Options) -> Self {
    var result = self
    result.options = options
    return result
  }
}
