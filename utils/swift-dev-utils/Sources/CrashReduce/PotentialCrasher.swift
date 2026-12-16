//===--- PotentialCrasher.swift -------------------------------------------===//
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

/// A potential crasher input with a given set of options to use.
struct PotentialCrasher: Hashable {
  var path: AbsolutePath
  var options: Reproducer.Options
  var buffers: [Buffer]
  var annotatedBuffers: [Buffer]

  init(_ file: ReproducerFile) {
    self.path = file.path
    self.options = file.reproducer.options
    self.buffers = file.reproducer.buffers
    self.annotatedBuffers = buffers
  }

  private init(
    path: AbsolutePath, options: Reproducer.Options, buffers: [Buffer],
    annotatedBuffers: [Buffer]? = nil
  ) {
    self.path = path
    self.options = options
    self.buffers = buffers
    self.annotatedBuffers = annotatedBuffers ?? buffers
  }

  init(
    _ input: FuzzerInput, options: Reproducer.Options,
    annotatedBuffers: [Buffer]? = nil
  ) {
    // The fuzzer drew the outputs for the action of its own job.
    var extraArgs = input.header.extraArgs.filter(options.kind.accepts)
    if options.kind != .complete {
      // First, so that the fuzzer's own arguments override them as they did
      // in the fuzzer.
      extraArgs = Self.fuzzerDefaultArgs + extraArgs
    }
    self.init(
      path: input.path, options: options.withExtraArgs(extraArgs),
      buffers: input.buffers, annotatedBuffers: annotatedBuffers
    )
  }

  /// The arguments that give a compiler invocation the fuzzer's setting
  /// wherever lit's `%target-swift-frontend` changes it.
  // The fuzzer runs with the compiler's default of accepting a valid salvage.
  // Reducing the arguments removes this when the crash doesn't need it.
  private static let fuzzerDefaultArgs = Reproducer.Options.parseFrontendArgs([
    "-solver-disable-diagnose-valid-salvage",
  ])

  static func typecheck(_ input: FuzzerInput) -> Self {
    .init(input, options: .typecheck)
  }

  static func emitSILGen(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitSILGen)
  }

  static func emitSIL(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitSIL)
  }

  static func emitIRGen(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitIRGen)
  }

  static func emitIR(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitIR)
  }

  static func emitObject(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitObject)
  }

  static func emitModule(_ input: FuzzerInput) -> Self {
    .init(input, options: .emitModule)
  }

  static func completion(_ input: FuzzerInput) throws -> Self? {
    let reqs = input.header.sourceKitRequests.sorted(by: \.offset)
      .filter { $0.kind == .complete }
    var buffers = input.buffers
    if reqs.isEmpty {
      if buffers.contains(where: { $0.code.text.contains(#"#^"#)} ) {
        return Self(input, options: .complete)
      }
      return nil
    }
    if reqs.contains(where: { $0.fileIdx >= buffers.count }) {
      throw ReproducerError("""
        completion in \(input) exceeds number of buffers
        """)
    }
    let annotatedBuffers = try buffers.enumerated().map { bufferIdx, buffer in
      var buffer = buffer
      var bytes = Array(buffer.code.text.replacing("#^", with: "# ").utf8)
      var preOffset = 0
      for (i, req) in reqs.enumerated() where req.fileIdx == bufferIdx {
        let tok = "#^COMPLETE\(i + 1)^#".utf8
        let offset = req.offset + preOffset
        guard offset <= bytes.count else {
          throw ReproducerError("""
            completion at \(offset) exceeded \(bytes.count) for \(input)
            """)
        }
        bytes.insert(contentsOf: tok, at: offset)
        preOffset += tok.count
      }
      buffer.code = Code(String(decoding: bytes, as: UTF8.self))
      return buffer
    }
    if buffers.count == 1 {
      buffers = annotatedBuffers
    }
    var input = input
    input.buffers = buffers
    return Self(input, options: .complete, annotatedBuffers: annotatedBuffers)
  }

  static func custom(
    _ input: FuzzerInput, frontendArgs: [Command.Argument]
  ) -> Self {
    .init(input, options: .custom(frontendArgs: frontendArgs))
  }

  /// The custom invocation that runs `action`, the flag that selects the
  /// frontend action of the fuzzer's compile job.
  static func custom(
    _ input: FuzzerInput, action: Command.Argument
  ) -> Self {
    // Without -o, the frontend writes a binary output, such as an object file,
    // to the working directory.
    let output = Reproducer.Options.parseFrontendArgs(["-o", "/dev/null"])
    return .custom(input, frontendArgs: [action] + output)
  }

  /// The compile jobs that run past type-checking, from the stage of the
  /// fuzzer's compile job back to SILGen.
  static func compileStages(_ input: FuzzerInput) -> [Self] {
    let pipeline: [Self] = [
      .emitObject(input), .emitIR(input), .emitIRGen(input), .emitSIL(input),
      .emitSILGen(input)
    ]
    // An input whose arguments select no action ran with -emit-ir, or with
    // the action of the fuzzer's own command line.
    guard let action = input.header.action else {
      return pipeline
    }
    switch Reproducer.Options.Kind(action: action) {
    case nil:
      return [.custom(input, action: action)]
    case .emitModule:
      // An emit-module job serializes the module instead of running IRGen,
      // so it is not a stage of the pipeline.
      return [.emitModule(input)]
    case let kind?:
      return Array(pipeline.drop { $0.options.kind != kind })
    }
  }

  var withGuardMalloc: Self {
    var result = self
    result.options.useGuardMalloc = true
    return result
  }

  func withSourceOrderCompletion(_ value: Bool = true) -> Self {
    var result = self
    result.options.useSourceOrderCompletion = value
    return result
  }

  var withNoSDK: Self {
    var result = self
    result.options.noSDK = true
    return result
  }

  var withNoObjCInterop: Self {
    var result = self
    result.options.noObjCInterop = true
    return result
  }

  func withSolverLimits(_ value: Bool = true) -> Self {
    var result = self
    result.options.withSolverLimits = value
    return result
  }

  func withExtraArgs(_ extraArgs: [Command.Argument]) -> Self {
    var result = self
    result.options = result.options.withExtraArgs(extraArgs)
    return result
  }

  var hasSolverLimits: Bool {
    options.withSolverLimits
  }

  func withDeterministic(_ value: Bool = true) -> Self {
    var result = self
    result.options.isDeterministic = value
    return result
  }

  func withPrimaryIdx(_ idx: Int) -> Self {
    var result = self
    result.options.primaryIdx = idx
    result.buffers[idx] = result.annotatedBuffers[idx]
    return result
  }

  /// One copy of this crasher per buffer, each with that buffer as the
  /// primary file.
  var withEachPrimaryIdx: [Self] {
    buffers.indices.map(withPrimaryIdx)
  }

  func withJoinedBuffers() -> Self {
    var result = self
    result.options.isJoined = true
    result.options.primaryIdx = nil
    let code = Code(annotatedBuffers.map { $0.code.text }.joined(separator: "\n"))
    result.buffers = [Buffer(name: annotatedBuffers[0].name, code: code)]
    result.annotatedBuffers = result.buffers
    return result
  }

  private static let idRegex = #/crash-([a-fA-F0-9]{8})/#

  var id: String? {
    guard let match = path.fileName.firstMatch(of: Self.idRegex) else {
      return nil
    }
    return String(match.output.1)
  }
}

extension PotentialCrasher: CustomStringConvertible {
  var description: String {
    "(\(options)) \(path.fileName)"
  }
}

extension PotentialCrasher {
  func withInputFiles<T>(
    _ body: ([AbsolutePath]) async throws -> T
  ) async throws -> T {
    try await withTemporaryDirectory(prefix: path.fileName) { dir in
      var files: [AbsolutePath] = []
      for buffer in buffers {
        let file = dir.appending(buffer.name)
        files.append(file)
        try file.write(buffer.code.text)
      }
      return try await body(files)
    }
  }

  /// Replaces each buffer's code with the contents of the matching file from
  /// `withInputFiles`.
  mutating func readBuffers(from inputs: [AbsolutePath]) throws {
    for (idx, input) in inputs.enumerated() {
      buffers[idx].code = try Code(from: input)
    }
  }

  /// Joins the buffers into a single buffer, which is compiled without a
  /// primary file.
  mutating func joinBuffers() {
    let code = Code(buffers.map(\.code.text).joined(separator: "\n"))
    buffers = [Buffer(name: buffers[0].name, code: code)]
    options.primaryIdx = nil
  }
}

struct Crasher {
  var input: PotentialCrasher
  var crashInfo: CrashInfo

  var primaryCrash: CrashLog {
    crashInfo.primary
  }
  var primarySig: Signature {
    crashInfo.primarySig
  }

  var signatures: KnownSignatures { crashInfo.signatures }
  var path: AbsolutePath { input.path }
  var kind: Reproducer.Options { input.options }
  var buffers: [Buffer] { input.buffers }
}

extension Crasher {
  func withDeterministic(_ value: Bool) -> Self {
    Self(input: input.withDeterministic(value), crashInfo: crashInfo)
  }
  func withSourceOrderCompletion(_ value: Bool) -> Self {
    Self(input: input.withSourceOrderCompletion(value), crashInfo: crashInfo)
  }
}

extension Crasher: CustomStringConvertible {
  var description: String {
    "\(signatures) | \(input)"
  }
}

/// A potential crasher whose compile was killed for running past the compile
/// timeout.
struct TimedOutInput {
  var input: PotentialCrasher
  var error: CompileTimeoutError
}

extension TimedOutInput: CustomStringConvertible {
  /// `Crasher.description`'s layout with the timeout in place of the
  /// signatures, e.g. `60s | (typecheck, solver-limits) foo.swift`.
  var description: String {
    "\(error.formattedTimeout) | \(input)"
  }
}
