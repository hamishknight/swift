//===--- IdentifierRenamer.swift ------------------------------------------===//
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

public import Foundation
@_spi(RawSyntax) import SwiftSyntax
import SwiftParser

/// Shortens the identifiers declared in a set of Swift source files, which
/// creduce's token renaming often leaves long.
public struct IdentifierRenamer {
  private var files: [File]

  /// Every identifier spelled in any of the files.
  private var usedNames: Set<String>

  init(_ codes: [Code]) {
    let files = codes.map(File.init)
    self.files = files
    self.usedNames = Set(
      files.flatMap { $0.tree.tokens(viewMode: .sourceAccurate) }
        .compactMap(\.identifier?.name)
    )
  }
}

// MARK: - File

extension IdentifierRenamer {
  /// A source file, parsed with its completion tokens replaced.
  private struct File {
    var tree: SourceFileSyntax
    var placeholders: CompletionTokenPlaceholders

    init(_ code: Code) {
      self.placeholders = CompletionTokenPlaceholders(code)
      self.tree = SourceFileSyntax(text: placeholders.text)
    }

    var code: Code {
      placeholders.restoring(tree.description)
    }
  }
}

// MARK: - Renaming

extension IdentifierRenamer {
  /// The current contents of the files.
  var codes: [Code] {
    files.map(\.code)
  }

  /// Renames each declared name to the shortest name not already in use,
  /// in order of first declaration. A name is only renamed if that makes it
  /// shorter, and the rename is only kept if `isInteresting` accepts the
  /// renamed files.
  mutating func shortenIdentifiers(
    isInteresting: ([Code]) async throws -> Bool
  ) async rethrows {
    for name in declaredNames {
      let newName = shortestUnusedName
      guard newName.utf8.count < name.utf8.count else { continue }
      var renamed = self
      renamed.rename(name, to: newName)
      if try await isInteresting(renamed.codes) {
        self = renamed
      }
    }
  }

  /// Shortens the identifiers declared in `files`, rewriting them in place.
  /// Each rename is kept only if the files still pass the creduce
  /// interestingness test that `argsJSON` describes.
  public static func shortenIdentifiers(
    in files: [AbsolutePath], argsJSON: Data
  ) async throws {
    var renamer = Self(try files.map { try Code(from: $0) })
    try await renamer.shortenIdentifiers { codes in
      try Self.write(codes, to: files)
      return try await CReduceStep.check(argsJSON: argsJSON, files: files)
    }
    try Self.write(renamer.codes, to: files)
  }

  private static func write(_ codes: [Code], to files: [AbsolutePath]) throws {
    for (file, code) in zip(files, codes) {
      try file.write(code.text)
    }
  }

  /// The distinct names declared in the files, in order of first declaration.
  private var declaredNames: [String] {
    var seen: Set<String> = []
    return files.flatMap { DeclaredNameCollector.names(in: $0.tree) }
      .filter { seen.insert($0).inserted }
  }

  private mutating func rename(_ name: String, to newName: String) {
    let rewriter = TokenRenamer(name, to: newName)
    for idx in files.indices {
      files[idx].tree = rewriter.rewrite(files[idx].tree)
        .cast(SourceFileSyntax.self)
    }
    usedNames.remove(name)
    usedNames.insert(newName)
  }

  /// The first of `a`...`z`, `aa`, `ab`, ... that is neither a keyword nor
  /// an identifier in any of the files.
  private var shortestUnusedName: String {
    var index = 0
    while true {
      let name = Self.shortName(at: index)
      if !usedNames.contains(name) && !Self.isKeyword(name) {
        return name
      }
      index += 1
    }
  }

  /// The name at `index` in the sequence `a`...`z`, `aa`, `ab`, ...
  private static func shortName(at index: Int) -> String {
    var remaining = index + 1
    var scalars: [Unicode.Scalar] = []
    while remaining > 0 {
      remaining -= 1
      scalars.append(Unicode.Scalar(UInt8(ascii: "a") + UInt8(remaining % 26)))
      remaining /= 26
    }
    return String(String.UnicodeScalarView(scalars.reversed()))
  }

  private static func isKeyword(_ name: String) -> Bool {
    var name = name
    return name.withSyntaxText { Keyword($0) != nil }
  }
}

// MARK: - DeclaredNameCollector

/// Collects the identifiers that introduce a name, rather than refer to one.
private final class DeclaredNameCollector: SyntaxVisitor {
  private var names: [String] = []

  // An instance property since AnyKeyPath isn't Sendable.
  private let declaringKeyPaths: Set<AnyKeyPath> = [
    \ActorDeclSyntax.name,
    \AssociatedTypeDeclSyntax.name,
    \ClassDeclSyntax.name,
    \EnumDeclSyntax.name,
    \FunctionDeclSyntax.name,
    \MacroDeclSyntax.name,
    \PrecedenceGroupDeclSyntax.name,
    \ProtocolDeclSyntax.name,
    \StructDeclSyntax.name,
    \TypeAliasDeclSyntax.name,
    \EnumCaseElementSyntax.name,
    \GenericParameterSyntax.name,
    \IdentifierPatternSyntax.identifier,
    \FunctionParameterSyntax.firstName,
    \FunctionParameterSyntax.secondName,
    \EnumCaseParameterSyntax.firstName,
    \EnumCaseParameterSyntax.secondName,
    \ClosureParameterSyntax.firstName,
    \ClosureParameterSyntax.secondName,
    \ClosureShorthandParameterSyntax.name,
    \ClosureCaptureSyntax.name,
    \AccessorParametersSyntax.name,
    \TupleTypeElementSyntax.firstName,
    \TupleTypeElementSyntax.secondName,
    \LabeledStmtSyntax.label,
  ]

  static func names(in tree: some SyntaxProtocol) -> [String] {
    let collector = Self(viewMode: .sourceAccurate)
    collector.walk(tree)
    return collector.names
  }

  override func visit(_ token: TokenSyntax) -> SyntaxVisitorContinueKind {
    if case .identifier = token.tokenKind, !token.isEditorPlaceholder,
      let keyPath = token.keyPathInParent,
      declaringKeyPaths.contains(keyPath),
      let name = token.identifier?.name
    {
      names.append(name)
    }
    return .skipChildren
  }
}

// MARK: - TokenRenamer

/// Renames every identifier token spelling a given name, whether it declares
/// the name or refers to it.
private final class TokenRenamer: SyntaxRewriter {
  private let name: String
  private let newName: String

  init(_ name: String, to newName: String) {
    self.name = name
    self.newName = newName
    super.init(viewMode: .sourceAccurate)
  }

  override func visit(_ token: TokenSyntax) -> TokenSyntax {
    guard case .identifier = token.tokenKind, token.identifier?.name == name
    else {
      return token
    }
    return token.with(\.tokenKind, .identifier(newName))
  }
}
