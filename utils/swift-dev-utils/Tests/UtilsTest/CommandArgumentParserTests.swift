//===--- CommandArgumentParserTests.swift ---------------------------------===//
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
struct CommandArgumentParserTests {
  private static func flag(_ name: String) -> Command.Flag {
    .dash(.init(rawValue: name))
  }

  private static let spec = Command.FlagSpec([
    .init(flag("o"), option: .spaced),
    .init(flag("I"), option: .unspaced, .spaced),
    .init(flag("std"), option: .equals),
    .init(flag("v")),
  ])

  @Test
  func keepsEachOptionWithItsValue() {
    let args = CommandArgumentParser.parse(
      ["-o", "-v", "-v", "-Ifoo", "-I", "bar", "-std=c11", "input"],
      flagSpec: Self.spec
    )
    #expect(args == [
      .option(Self.flag("o"), spacing: .spaced, value: "-v"),
      .flag(Self.flag("v")),
      .option(Self.flag("I"), spacing: .unspaced, value: "foo"),
      .option(Self.flag("I"), spacing: .spaced, value: "bar"),
      .option(Self.flag("std"), spacing: .equals, value: "c11"),
      .value("input"),
    ])
  }

  @Test
  func doesNotSplitOrUnescapeElements() {
    let args = CommandArgumentParser.parse(
      ["-o", #"a "b"\ c"#, "-unknown"], flagSpec: Self.spec
    )
    #expect(args == [
      .option(Self.flag("o"), spacing: .spaced, value: #"a "b"\ c"#),
      .value("-unknown"),
    ])
  }

  @Test
  func spacedOptionWithoutValueIsAFlag() {
    #expect(
      CommandArgumentParser.parse(["-o"], flagSpec: Self.spec) ==
        [.flag(Self.flag("o"))]
    )
  }

  @Test
  func prefersTheLongestMatchingFlag() {
    // '-l' is a prefix of '-language-mode'; '-xyz' is related to neither but
    // must not change which of them is tried first.
    let spec = Command.FlagSpec([
      .init(Self.flag("l"), option: .unspaced, .spaced),
      .init(Self.flag("xyz")),
      .init(Self.flag("language-mode"), option: .spaced),
    ])
    let args = CommandArgumentParser.parse(
      ["-language-mode", "6", "-lfoo"], flagSpec: spec
    )
    #expect(args == [
      .option(Self.flag("language-mode"), spacing: .spaced, value: "6"),
      .option(Self.flag("l"), spacing: .unspaced, value: "foo"),
    ])
  }
}
