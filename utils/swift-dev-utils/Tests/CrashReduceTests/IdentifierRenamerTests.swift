//===--- IdentifierRenamerTests.swift -------------------------------------===//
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

extension IdentifierRenamer {
  /// Shortens the identifiers declared in `sources`, keeping each rename that
  /// `isInteresting` accepts.
  static func shortening(
    _ sources: [String], isInteresting: ([String]) -> Bool = { _ in true }
  ) async -> [String] {
    var renamer = IdentifierRenamer(sources.map { Code($0) })
    await renamer.shortenIdentifiers { isInteresting($0.map(\.text)) }
    return renamer.codes.map(\.text)
  }
}

@Suite
struct IdentifierRenamerTests {
  private static let crasher = """
    struct a<b: Error> {
      let c: b
    }
    class d {
      let e: String
      func dispatch<f>(envelope: a<f>) throws -> Int {
        throw envelope.c
      }
    }
    func g<f>(executor: d) -> (a<[f]>) throws -> Int {
      let fn = d.dispatch as (d) -> (a<[f]>) throws -> Int
      return fn(executor)
    }
    """

  @Test
  func shortensDeclaredNamesInDeclarationOrder() async {
    let renamed = await IdentifierRenamer.shortening([Self.crasher])
    #expect(renamed == ["""
      struct a<b: Error> {
        let c: b
      }
      class d {
        let e: String
        func h<f>(i: a<f>) throws -> Int {
          throw i.c
        }
      }
      func g<f>(j: d) -> (a<[f]>) throws -> Int {
        let k = d.h as (d) -> (a<[f]>) throws -> Int
        return k(j)
      }
      """])
  }

  @Test
  func rejectedRenameIsRevertedAndItsNameReused() async {
    let renamed = await IdentifierRenamer.shortening([Self.crasher]) {
      $0[0].contains("dispatch")
    }
    #expect(renamed == ["""
      struct a<b: Error> {
        let c: b
      }
      class d {
        let e: String
        func dispatch<f>(h: a<f>) throws -> Int {
          throw h.c
        }
      }
      func g<f>(i: d) -> (a<[f]>) throws -> Int {
        let j = d.dispatch as (d) -> (a<[f]>) throws -> Int
        return j(i)
      }
      """])
  }

  @Test
  func skipsKeywordsAndOnlyShortens() async {
    // Every single-letter name and `aa` through `ar` are taken, so the next
    // name is `as`, which is a keyword.
    let taken = "abcdefghijklmnopqrstuvwxyz".map { "\($0)" }
      + "abcdefghijklmnopqr".map { "a\($0)" }
    func declaring(_ names: [String]) -> String {
      names.map { "let \($0) = 0\n" }.joined()
    }
    let renamed = await IdentifierRenamer.shortening(
      [declaring(taken + ["fn", "value"])]
    )
    #expect(renamed == [declaring(taken + ["fn", "at"])])
  }

  @Test
  func renamesConsistentlyAcrossFiles() async {
    let renamed = await IdentifierRenamer.shortening([
      "struct Widget {}\n",
      "let instance = Widget()\n",
    ])
    #expect(renamed == ["struct a {}\n", "let b = a()\n"])
  }

  @Test
  func keepsCompletionTokens() async {
    var seen: [String] = []
    let renamed = await IdentifierRenamer.shortening([
      "struct Widget { func method() {} }\nWidget().#^COMPLETE^#\n"
    ]) {
      seen += $0
      return true
    }
    #expect(renamed == ["struct a { func b() {} }\na().#^COMPLETE^#\n"])
    #expect(!seen.isEmpty)
    #expect(seen.allSatisfy { $0.contains("#^COMPLETE^#") })
  }

  @Test
  func rewritesFilesInPlaceWhileTheyStillCrash() async throws {
    try await withTemporaryDirectory { dir in
      // Crashes while an input still contains `dispatch`.
      let toolchain = try Toolchain.standIn(running: """
        for arg in "$@"; do
          case "$arg" in
            *.swift) grep -q dispatch "$arg" && exit 2 ;;
          esac
        done
        exit 0
        """, in: dir)
      let input = dir.appending("main.swift")
      try input.write("""
        struct Widget { func dispatch() {} }
        let value = Widget()

        """)
      let args = CReduceStep.Args(
        options: .typecheck, toolchain: toolchain, signatures: nil
      )
      try await IdentifierRenamer.shortenIdentifiers(
        in: [input], argsJSON: JSONEncoder().encode(args)
      )
      #expect(String(decoding: try input.read(), as: UTF8.self) == """
        struct a { func dispatch() {} }
        let b = a()

        """)
    }
  }
}
