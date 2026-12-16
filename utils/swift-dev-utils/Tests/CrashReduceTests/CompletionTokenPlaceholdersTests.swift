//===--- CompletionTokenPlaceholdersTests.swift ---------------------------===//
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
struct CompletionTokenPlaceholdersTests {
  @Test(arguments: [
    "func f() {\n  #^A^#\n}\nfunc g() {\n  #^B^#\n}\n",
    "#^^#\n#^A^#\n#^A^#\n",
    // Placeholders already in the source keep their names.
    "<#CRASH_REDUCE_CC_TOK_#> <#CRASH_REDUCE_CC_TOK_A#> #^^# #^A^#\n",
  ])
  func restoresEachToken(_ source: String) {
    let placeholders = CompletionTokenPlaceholders(Code(source))
    #expect(!placeholders.text.contains("#^"))
    #expect(placeholders.restoring(placeholders.text).text == source)
  }
}
