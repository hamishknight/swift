//===--- Toolchain.swift --------------------------------------------------===//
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

import Darwin
import Foundation
import Subprocess

public struct Toolchain: Sendable, Codable {
  var swiftPath: AbsolutePath
  var swiftIDETestPath: AbsolutePath
  var sdkPath: AbsolutePath

  /// How long a single compiler invocation may run before it's killed and
  /// treated as a timeout rather than a crash.
  var compileTimeout: Duration

  public init(
    swiftPath: AbsolutePath, sdkPath: AbsolutePath, compileTimeout: Duration
  ) {
    self.swiftPath = swiftPath
    self.swiftIDETestPath = swiftPath.parentDir!.appending("swift-ide-test")
    self.sdkPath = sdkPath
    self.compileTimeout = compileTimeout
  }
}

/// Thrown when a compiler invocation runs past the toolchain's compile
/// timeout.
struct CompileTimeoutError: Error {
  var timeout: Duration

  /// The timeout in seconds with an `s` suffix, e.g. `60s`.
  var formattedTimeout: String {
    let (seconds, attoseconds) = timeout.components
    if attoseconds == 0 {
      return "\(seconds)s"
    }
    return "\(Double(seconds) + Double(attoseconds) / 1e18)s"
  }
}

extension CompileTimeoutError: CustomStringConvertible {
  var description: String {
    "compile timed out after \(formattedTimeout)"
  }
}

extension Toolchain {
  /// Compiles `inputs` once.
  ///
  /// - Returns: The crash log if the compiler crashed, `nil` if it exited
  ///   normally.
  /// - Throws: `CompileTimeoutError` if the compiler ran past
  ///   `compileTimeout`; it and its descendants are killed.
  func checkSingleCrash(
    of inputs: [AbsolutePath], options: Reproducer.Options
  ) async throws -> CrashLog? {
    struct CompilerOutput {
      var standardError: [UInt8] = []
      var wasKilledForTimeout = false
    }
    let timeout = compileTimeout
    // Each compile gets its own directory for the /tmp paths in its arguments,
    // as each lit test gets its own %t, so that concurrent compiles don't
    // overwrite an output that an asserts build reads back.
    let result = try await withTemporaryDirectory { temporaryDirectory in
      try await run(
        options.getCommandInvocation(
          for: inputs, temporaryDirectory: temporaryDirectory, with: self
        ),
        output: .discarded
      ) { execution, standardError in
        try await withTaskCancellationHandler {
          try await withThrowingTaskGroup(of: Bool.self) { group in
            group.addTask {
              do {
                try await Task.sleep(for: timeout)
              } catch {
                return false
              }
              execution.killProcessTree()
              return true
            }
            var output = CompilerOutput()
            for try await buffer in standardError {
              buffer.withUnsafeBytes { output.standardError += $0 }
            }
            // stderr closes when the compiler exits, so this only stops a
            // timer that hasn't fired yet.
            group.cancelAll()
            output.wasKilledForTimeout = try await group.next() ?? false
            return output
          }
        } onCancel: {
          execution.killProcessTree()
        }
      }
    }
    // A compile killed because its result is no longer wanted didn't crash.
    try Task.checkCancellation()
    switch result.terminationStatus {
    case .exited(code: 0), .exited(code: 1):
      return nil
    // The timer can fire after the compiler has exited but before stderr is
    // drained; only a compile that died from our SIGKILL timed out.
    case .unhandledException(SIGKILL) where result.value.wasKilledForTimeout:
      throw CompileTimeoutError(timeout: timeout)
    default:
      return CrashLog(from: result.value.standardError)
    }
  }

  private static let determinismIterations = 100

  /// Compiles `inputs`, repeating up to `determinismIterations` times if the
  /// options are non-deterministic.
  ///
  /// - Returns: The first crash matching `signatures` (any crash if `nil`),
  ///   or `nil` if no run crashed.
  /// - Throws: `CompileTimeoutError` if a run timed out before a crash was
  ///   found.
  func checkCrash(
    of inputs: [AbsolutePath], options: Reproducer.Options,
    matchingSignatures signatures: KnownSignatures? = nil
  ) async throws -> CrashLog? {
    @Sendable func checkOnce() async throws -> CrashLog? {
      guard let crash = try await checkSingleCrash(of: inputs, options: options),
            signatures == nil || signatures!.contains(crash.signature) else {
        return nil
      }
      return crash
    }
    if let crash = try await checkOnce() {
      return crash
    }
    if options.isDeterministic {
      return nil
    }
    let worklist = TaskWorklist<Result<CrashLog?, CompileTimeoutError>>(
      maxParallel: 6
    )
    for _ in 1 ..< Self.determinismIterations {
      worklist.addTask {
        do {
          return .success(try await checkOnce())
        } catch let error as CompileTimeoutError {
          return .failure(error)
        } catch {
          return .success(nil)
        }
      }
    }
    for await result in worklist.results {
      // Stop at the first hang rather than letting each remaining run time
      // out too.
      if let crash = try result.get() {
        return crash
      }
    }
    return nil
  }

  /// Compiles `inputs` `determinismIterations` times, gathering every
  /// signature seen.
  ///
  /// - Returns: `nil` if any run didn't crash, including a run after the
  ///   first that timed out.
  /// - Throws: `CompileTimeoutError` if the first run timed out.
  func checkDeterministicCrash(
    of inputs: [AbsolutePath], options: Reproducer.Options
  ) async throws -> CrashInfo? {
    guard let initialCrash = try await checkSingleCrash(
      of: inputs, options: options
    ) else {
      return nil
    }
    let worklist = TaskWorklist<CrashLog?>(
      maxParallel: ProcessInfo.processInfo.processorCount
    )
    for _ in 1 ..< Self.determinismIterations {
      worklist.addTask {
        try? await checkSingleCrash(of: inputs, options: options)
      }
    }
    var crashInfo = CrashInfo(initialCrash)
    for await crash in worklist.results {
      guard let crash else {
        return nil
      }
      crashInfo.add(crash)
    }
    return crashInfo
  }
}

extension Execution {
  /// Sends SIGKILL to the process and to every process descended from it.
  ///
  /// Must only be called before the process has been reaped, since its pid
  /// could otherwise belong to an unrelated process.
  fileprivate func killProcessTree() {
    Self.killProcessTree(rootedAt: processIdentifier.value)
  }

  // The compiler stays in crash-reduce's process group so that Ctrl-C still
  // reaches it, which means its descendants have to be found by walking the
  // tree.
  private static func killProcessTree(rootedAt pid: pid_t) {
    // kill(0, _) would signal crash-reduce's own process group.
    guard pid > 0 else { return }

    // Stop the process before listing its children: a stopped process can't
    // fork a child the walk would miss, or reap one whose pid could then be
    // reused.
    Darwin.kill(pid, SIGSTOP)
    for child in childProcessIDs(of: pid) {
      killProcessTree(rootedAt: child)
    }
    Darwin.kill(pid, SIGKILL)
  }

  private static func childProcessIDs(of pid: pid_t) -> [pid_t] {
    // Given no buffer, this returns an upper bound on the count.
    let capacity = proc_listchildpids(pid, nil, 0)
    guard capacity > 0 else { return [] }
    var pids = [pid_t](repeating: 0, count: Int(capacity))
    let count = pids.withUnsafeMutableBytes {
      proc_listchildpids(pid, $0.baseAddress, Int32($0.count))
    }
    return Array(pids.prefix(Int(max(count, 0))))
  }
}
