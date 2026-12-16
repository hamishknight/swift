//===--- FlagSpec.swift ---------------------------------------------------===//
//
// This source file is part of the Swift.org open source project
//
// Copyright (c) 2024 Apple Inc. and the Swift project authors
// Licensed under Apache License v2.0 with Runtime Library Exception
//
// See https://swift.org/LICENSE.txt for license information
// See https://swift.org/CONTRIBUTORS.txt for the list of Swift project authors
//
//===----------------------------------------------------------------------===//

extension Command {
  public struct FlagSpec: Sendable {
    public let flags: [Element]

    public init(_ flags: [Element]) {
      // Parsing takes the first flag that matches, so try longer names first
      // to prefer e.g '-language-mode' over the joined option '-l'.
      self.flags = flags.sorted(by: { lhs, rhs in
        lhs.flag.name.rawValue.utf8.count > rhs.flag.name.rawValue.utf8.count
      })
    }
  }
}

extension Command {
  public struct OptionSpacingSpec: OptionSet, Sendable {
    public var rawValue: Int
    public init(rawValue: Int) {
      self.rawValue = rawValue
    }
    public init(_ rawValue: Int) {
      self.rawValue = rawValue
    }
    public init(_ optionSpacing: OptionSpacing) {
      switch optionSpacing {
      case .equals:
        self = .equals
      case .unspaced:
        self = .unspaced
      case .spaced:
        self = .spaced
      }
    }
    public static let equals   = Self(1 << 0)
    public static let unspaced = Self(1 << 1)
    public static let spaced   = Self(1 << 2)
  }
}

public extension Command.FlagSpec {
  typealias Flag = Command.Flag
  typealias OptionSpacingSpec = Command.OptionSpacingSpec

  struct Element: Sendable {
    public let flag: Flag
    public let spacing: OptionSpacingSpec

    public init(_ flag: Flag, option: [OptionSpacingSpec]) {
      self.flag = flag
      self.spacing = option.reduce([], { $0.union($1) })
    }

    public init(_ flag: Flag, option: OptionSpacingSpec...) {
      self.init(flag, option: option)
    }
  }
}
